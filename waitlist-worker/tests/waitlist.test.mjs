import assert from "node:assert/strict";
import test from "node:test";
import worker from "../src/index.js";

const origin = "https://aurora.nmapaye.com";
const valid = { success: true, hostname: "aurora.nmapaye.com", action: "waitlist" };
function request(body, headers = {}, method = "POST", path = "/signup") {
  return new Request("https://aurora-waitlist.example.test" + path, {
    method,
    headers: { Origin: origin, "Content-Type": "application/json", ...headers },
    ...(method === "POST" ? { body: typeof body === "string" ? body : JSON.stringify(body) } : {}),
  });
}
function setup(t, { verification = valid, failStorage = false } = {}) {
  const writes = new Map();
  const calls = [];
  t.mock.method(globalThis, "fetch", async (url, options) => {
    assert.equal(String(url), "https://challenges.cloudflare.com/turnstile/v0/siteverify");
    calls.push(options.body.get("response"));
    if (verification instanceof Error) throw verification;
    return Response.json(verification);
  });
  const env = {
    TURNSTILE_SECRET: "fake-secret-for-local-test",
    DB: {
      prepare(sql) {
        assert.match(sql, /ON CONFLICT\(email\) DO NOTHING/);
        return {
          bind(email, timestamp) {
            return { async run() {
              if (failStorage) throw Error("fake storage failure");
              if (!writes.has(email)) writes.set(email, timestamp);
            } };
          },
        };
      },
    },
  };
  return { env, writes, calls };
}
const submit = (email = "Coffee@Example.test") => ({ email, token: "fake-test-token" });

test("accepts a verified signup, normalizes and deduplicates email, exposes no address", async (t) => {
  const { env, writes, calls } = setup(t);
  const r = await worker.fetch(request(submit()), env);
  assert.equal(r.status, 200);
  assert.equal(r.headers.get("Cache-Control"), "no-store");
  assert.deepEqual(await r.json(), { ok: true });
  assert.equal((await worker.fetch(request(submit(" coffee@example.test ")), env)).status, 200);
  assert.deepEqual(calls, ["fake-test-token", "fake-test-token"]);
  assert.deepEqual([...writes.keys()], ["coffee@example.test"]);
  assert.ok(!Number.isNaN(Date.parse(writes.get("coffee@example.test"))));
});
test("allows the intended browser preflight; no public read endpoint", async (t) => {
  const { env, writes, calls } = setup(t);
  const options = await worker.fetch(request("", {}, "OPTIONS"), env);
  assert.equal(options.status, 204);
  assert.equal(options.headers.get("Access-Control-Allow-Origin"), origin);
  assert.equal((await worker.fetch(request("", {}, "GET"), env)).status, 404);
  assert.equal((await worker.fetch(request(submit(), {}, "POST", "/other"), env)).status, 404);
  assert.equal(writes.size, 0);
  assert.equal(calls.length, 0);
});
test("rejects unintended origins and body formats before any signup", async (t) => {
  const { env, writes, calls } = setup(t);
  for (const [r, code] of [
    [request(submit(), { Origin: "https://staging.example.test" }), 403],
    [request(submit(), { "Content-Type": "text/plain" }), 415],
    [request("{"), 400],
    [request(submit("not-an-email")), 400],
    [request({ email: "coffee@example.test" }), 400],
    [request("🌅".repeat(1025)), 413],
  ]) assert.equal((await worker.fetch(r, env)).status, code);
  assert.equal(writes.size, 0);
  assert.equal(calls.length, 0);
});
for (const [name, verification] of [
  ["no hostname", { success: true, action: "waitlist" }],
  ["different hostname", { ...valid, hostname: "staging.example.test" }],
  ["different action", { ...valid, action: "other" }],
  ["failed verification", { ...valid, success: false }],
  ["verification unavailable", new Error("fake network failure")],
]) {
  test(`does not save when Turnstile returns ${name}`, async (t) => {
    const { env, writes } = setup(t, { verification });
    const r = await worker.fetch(request(submit()), env);
    assert.equal(r.status, 403);
    assert.equal(writes.size, 0);
  });
}
test("storage failure and missing configuration are never reported as a signup", async (t) => {
  const { env, writes } = setup(t, { failStorage: true });
  const r = await worker.fetch(request(submit()), env);
  assert.equal(r.status, 503);
  assert.deepEqual(await r.json(), { ok: false, error: "unavailable" });
  assert.equal((await worker.fetch(request(submit()), {})).status, 503);
  assert.equal(writes.size, 0);
});
