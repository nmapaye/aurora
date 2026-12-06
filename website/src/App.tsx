import { useEffect, useId, useRef, useState, type FormEvent } from "react";
import {
  KSS_LABEL,
  KSS_OPTIONS,
  kssRating,
  parseKssSelection,
  type KssValue,
} from "./kss";

const githubUrl = "https://github.com/nmapaye/aurora";

// Waitlist: an email form backed by a Cloudflare Worker (see waitlist-worker/),
// with a Turnstile check against bots. Both values below are public by design;
// the Turnstile secret lives only in the Worker. While either is empty, the site
// falls back to a plain email link. No trackers or ads.
export const waitlistEndpoint = import.meta.env.VITE_AURORA_WAITLIST_ENDPOINT?.trim() ?? "";
export const turnstileSiteKey = import.meta.env.VITE_AURORA_TURNSTILE_SITE_KEY?.trim() ?? "";
function configuredWaitlistEndpoint(value: string): boolean {
  try {
    const url = new URL(value);
    return url.protocol === "https:" && url.pathname === "/signup"
      && !url.username && !url.password && !url.search && !url.hash;
  } catch {
    return false;
  }
}
export const waitlistFormEnabled = configuredWaitlistEndpoint(waitlistEndpoint) && turnstileSiteKey !== "";
const waitlistEmail = "nmapaye@outlook.com";
const waitlistBody = "Please add this email address to the Aurora waitlist for beta and launch updates. No other information is needed.";
export const waitlistMailto = `mailto:${waitlistEmail}?subject=${encodeURIComponent(
  "Aurora waitlist",
)}&body=${encodeURIComponent(waitlistBody)}`;

const features = [
  {
    title: "Save and Undo",
    body: "Log caffeine and sleep. Undo a saved entry from its receipt.",
  },
  {
    title: "Clearly labeled",
    body: "Records, estimates and reaction-test results, each labeled.",
  },
  {
    title: "Apple Health, optional",
    body: "Each Health permission is a separate choice. Imported records stay read-only.",
  },
  {
    title: "Calendar, with approval",
    body: "Calendar changes happen when you approve them.",
  },
  {
    title: "Reaction test",
    body: "A short reaction test that records your reaction times.",
  },
  {
    title: "Exports and reminders",
    body: "Export anytime. Reminders start when you turn them on.",
  },
];

type SleepState = "missing" | "recorded";
type CaffeineState = "missing" | "recorded";

export default function App() {
  const [kss, setKss] = useState<KssValue | null>(null);
  const kssInputId = useId();
  const kssHelpId = useId();
  const [sleep, setSleep] = useState<SleepState>("missing");
  const [caffeine, setCaffeine] = useState<CaffeineState>("missing");

  return (
    <div className="site-shell">
      <a className="skip-link" href="#main">
        Skip to content
      </a>

      <header className="topbar">
        <a className="brand" href="#top">
          <img
            className="brand-mark"
            src="aurora-mark.svg"
            alt=""
            aria-hidden="true"
          />
          <span className="brand-copy">
            <strong>Aurora</strong>
            <span>By Nathaniel Mapaye</span>
          </span>
        </a>
        <nav className="topnav" aria-label="Primary">
          <a href="#features">Features</a>
          <a href="#preview">Preview</a>
          <a href="#release">Release</a>
          <a href="privacy.html">Privacy</a>
          <a
            className="nav-cta"
            href={githubUrl}
            target="_blank"
            rel="noreferrer"
          >
            GitHub
          </a>
        </nav>
      </header>

      <main id="main">
        <section id="top" className="hero" aria-labelledby="hero-title">
          <div className="hero-copy">
            <h1 id="hero-title">
              Every cup,
              <br />
              mapped to bedtime.
            </h1>
            <p className="hero-text">
              Log a cup. Watch it fade. Know your last call.
            </p>
            <div className="hero-actions">
              <a className="button button-primary" href="#waitlist">
                Join the waitlist <Arrow />
              </a>
              <a className="button button-secondary" href="#preview">
                Try the preview
              </a>
            </div>
          </div>
          <figure className="hero-product">
            <div className="product-frame">
              <div className="product-title">
                <img src="aurora-mark.svg" alt="" width="30" height="30" />
                <span>Aurora</span>
                <span className="product-time">Today</span>
              </div>
              <EnergyCard
                sleep="recorded"
                caffeine="recorded"
                kss={kss}
                announce={false}
              />
              <div className="product-footer">
                <span>Sleep</span>
                <span>Caffeine</span>
                <span>Reaction test</span>
              </div>
            </div>
            <figcaption>
              Interactive illustration: sample sleep and caffeine, your own KSS
              rating. Everything stays in this browser tab.
            </figcaption>
          </figure>
          <div className="hero-meta">
            <span>Coming soon for iPhone &amp; iPad</span>
            <span>Native app. On-device.</span>
          </div>
        </section>

        <div className="statement">
          <p>
            One honest record
            <br />
            <span>at a time.</span>
          </p>
          <a href="#features" aria-label="Explore Aurora features">
            <Arrow direction="down" />
          </a>
        </div>

        <section
          id="features"
          className="section"
          aria-labelledby="features-title"
        >
          <div className="section-heading">
            <h2 id="features-title">
              Logged or estimated.
              <br />
              Always labeled.
            </h2>
          </div>
          <ul className="feature-grid">
            {features.map((item) => (
              <li key={item.title} className="feature-row">
                <h3>{item.title}</h3>
                <p>{item.body}</p>
              </li>
            ))}
          </ul>
        </section>

        <section
          id="preview"
          className="section preview-section"
          aria-labelledby="preview-title"
        >
          <div className="section-heading">
            <h2 id="preview-title">
              Missing stays
              <br />
              missing.
            </h2>
            <p>
              Rate how sleepy you feel. Explore sleep and caffeine records
              alongside your check-in.
            </p>
          </div>

          <div className="preview-layout">
            <fieldset className="card preview-controls">
              <legend>Explore your day</legend>
              <div className="kss-field">
                <label htmlFor={kssInputId}>Your sleepiness rating</label>
                <p id={kssHelpId} className="control-help">
                  Think about the last five minutes. Higher means sleepier.
                </p>
                <select
                  id={kssInputId}
                  aria-describedby={kssHelpId}
                  value={kss ?? ""}
                  onChange={(event) =>
                    setKss(parseKssSelection(event.target.value))
                  }
                >
                  <option value="">Choose your rating</option>
                  {KSS_OPTIONS.map((option) => (
                    <option key={option.value} value={option.value}>
                      {option.value} — {option.interpretation}
                    </option>
                  ))}
                </select>
              </div>
              <ToggleRow
                label="Last night's sleep"
                checked={sleep === "recorded"}
                onChange={(on) => setSleep(on ? "recorded" : "missing")}
                onText="7 h 10 m"
              />
              <ToggleRow
                label="Coffee this morning"
                checked={caffeine === "recorded"}
                onChange={(on) => setCaffeine(on ? "recorded" : "missing")}
                onText="95 mg"
              />
              <button
                type="button"
                className="button button-secondary full-width"
                onClick={() => {
                  setSleep("missing");
                  setCaffeine("missing");
                  setKss(null);
                }}
              >
                Clear preview
              </button>
            </fieldset>

            <EnergyCard sleep={sleep} caffeine={caffeine} kss={kss} />
          </div>
          <details className="preview-notes">
            <summary>About KSS and this preview</summary>
            <p>
              The Karolinska Sleepiness Scale (1–9) records how sleepy you feel.
              It is a self-rating, separate from your sleep and caffeine records,
              from performance testing and from medical diagnosis. This demo runs
              on sample values, apart from Aurora’s model and Apple Health.
            </p>
            <p>
              Scale labels: Åkerstedt Miley, Kecklund &amp; Åkerstedt (2016),{" "}
              <a href="https://doi.org/10.1007/s41105-016-0048-8">
                KSS versions A and B
              </a>
              ,{" "}
              <a href="https://creativecommons.org/licenses/by/4.0/">
                CC BY 4.0
              </a>
              .
            </p>
          </details>
        </section>

        <section
          id="release"
          className="section release-section"
          aria-labelledby="release-title"
        >
          <div className="section-heading">
            <h2 id="release-title">
              Free beta first.
              <br />
              Then US$4.99, once.
            </h2>
          </div>
          <div className="release-grid">
            <article className="release-card">
              <h3>Planned</h3>
              <ul>
                <li>Paid upfront, US$4.99, on the App Store</li>
                <li>iPhone and iPad, iOS 17 or later</li>
                <li>A free TestFlight beta before release</li>
              </ul>
            </article>
            <article className="release-card" id="waitlist">
              <h3>Waitlist</h3>
              <p>Get an email when the free beta or the App Store version is ready.</p>
              {waitlistFormEnabled ? (
                <WaitlistForm />
              ) : (
                <a className="button button-primary" href={waitlistMailto}>
                  Email to join <Arrow />
                </a>
              )}
              <a className="text-link" href="privacy.html#waitlist">
                How your email is used
              </a>
            </article>
            <article className="release-card">
              <h3>On your device</h3>
              <p>
                Your records, estimates and AI all stay on your device.
              </p>
              <a className="text-link" href="privacy.html">
                Read the privacy policy
              </a>
            </article>
          </div>
        </section>
      </main>

      <footer className="site-footer">
        <a className="footer-brand" href="https://nmapaye.com">
          A product by <strong>Nathaniel Mapaye</strong>
          <Arrow />
        </a>
        <p className="footer-note">Informational only, for general wellness. Ask a doctor for medical advice.</p>
        <nav aria-label="Footer">
          <a href="privacy.html">Privacy Policy</a>
          <a href="terms.html">Terms</a>
          <a href="support.html">Support</a>
          <a href={githubUrl} target="_blank" rel="noreferrer">
            GitHub
          </a>
        </nav>
      </footer>
    </div>
  );
}

function ToggleRow({
  label,
  checked,
  onChange,
  onText,
}: {
  label: string;
  checked: boolean;
  onChange: (checked: boolean) => void;
  onText: string;
}) {
  return (
    <label className="toggle-row">
      <span className="toggle-copy">
        <span>{label}</span>
        <small>{checked ? onText : "No record"}</small>
      </span>
      <input
        type="checkbox"
        aria-label={label}
        role="switch"
        className="toggle"
        checked={checked}
        onChange={(event) => onChange(event.target.checked)}
      />
    </label>
  );
}

export function EnergyCard({
  sleep,
  caffeine,
  kss,
  announce = true,
}: {
  sleep: SleepState;
  caffeine: CaffeineState;
  kss: KssValue | null;
  announce?: boolean;
}) {
  const titleId = useId();
  const hasSleep = sleep === "recorded";
  const hasCaffeine = caffeine === "recorded";
  const rating = kssRating(kss);

  return (
    <article
      className="card energy-card"
      aria-labelledby={titleId}
      aria-live={announce ? "polite" : undefined}
    >
      <div className="energy-card-header">
        <h3 id={titleId}>Energy</h3>
        <span className="badge">Demo</span>
      </div>

      <div className="energy-lead">
        <span className="metric-label">{KSS_LABEL}</span>
        {rating ? (
          <>
            <strong className="hero-value">
              {rating.value}
              <span className="unit"> / 9</span>
            </strong>
            <p className="evidence">{rating.interpretation}</p>
          </>
        ) : (
          <>
            <strong className="hero-value muted">Not rated</strong>
            <p className="evidence">
              Choose your sleepiness rating in the preview.
            </p>
          </>
        )}
      </div>

      <dl className="metric-list">
        <div className="metric-row">
          <dt>Sleep, last 24 h</dt>
          <dd className={hasSleep ? undefined : "muted"}>
            {hasSleep ? "7 h 10 m" : "No record"}
          </dd>
        </div>
        <div className="metric-row">
          <dt>Caffeine today</dt>
          <dd className={hasCaffeine ? undefined : "muted"}>
            {hasCaffeine ? "95 mg" : "No record"}
          </dd>
        </div>
      </dl>
    </article>
  );
}

function Arrow({ direction = "right" }: { direction?: "right" | "down" }) {
  return (
    <svg
      className={`arrow arrow-${direction}`}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth="2"
      aria-hidden="true"
    >
      <path d="M4 12h15M12 5l7 7-7 7" />
    </svg>
  );
}

type TurnstileApi = {
  render: (el: HTMLElement, opts: Record<string, unknown>) => string;
  reset: (id?: string) => void;
  remove: (id?: string) => void;
};

declare global {
  interface Window {
    turnstile?: TurnstileApi;
  }
}

const turnstileScript = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";

function loadTurnstile(): Promise<TurnstileApi> {
  if (window.turnstile) return Promise.resolve(window.turnstile);
  return new Promise((resolve, reject) => {
    const existing = document.querySelector<HTMLScriptElement>(`script[src="${turnstileScript}"]`);
    const script = existing ?? document.createElement("script");
    const done = () => (window.turnstile ? resolve(window.turnstile) : reject(new Error("turnstile")));
    script.addEventListener("load", done, { once: true });
    script.addEventListener("error", () => reject(new Error("turnstile")), { once: true });
    if (!existing) {
      script.src = turnstileScript;
      script.async = true;
      document.head.appendChild(script);
    }
  });
}

type WaitlistState = "idle" | "sending" | "done" | "error";

function WaitlistForm() {
  const inputId = useId();
  const widgetRef = useRef<HTMLDivElement>(null);
  const widgetId = useRef<string | undefined>(undefined);
  const [token, setToken] = useState("");
  const [email, setEmail] = useState("");
  const [state, setState] = useState<WaitlistState>("idle");
  const [message, setMessage] = useState("");

  useEffect(() => {
    let cancelled = false;
    loadTurnstile()
      .then((api) => {
        if (cancelled || !widgetRef.current) return;
        widgetId.current = api.render(widgetRef.current, {
          sitekey: turnstileSiteKey,
          action: "waitlist",
          callback: (t: string) => setToken(t),
          "expired-callback": () => setToken(""),
          "error-callback": () => setToken(""),
        });
      })
      .catch(() => {
        if (!cancelled) {
          setState("error");
          setMessage("Reload the page to run the spam check again, or email me to join.");
        }
      });
    return () => {
      cancelled = true;
      if (widgetId.current) window.turnstile?.remove(widgetId.current);
    };
  }, []);

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!token) {
      setState("error");
      setMessage("Please finish the quick check above the button first.");
      return;
    }
    if (state === "sending") return;
    setState("sending");
    setMessage("");
    try {
      const res = await fetch(waitlistEndpoint, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email: email.trim(), token }),
      });
      const data = (await res.json().catch(() => ({}))) as { ok?: boolean; error?: string };
      if (res.ok && data.ok) {
        setEmail("");
        setState("done");
        setMessage("You're on the list. I'll email you when the beta or App Store release is ready.");
        return;
      }
      setState("error");
      setMessage(
        data.error === "invalid_email"
          ? "Check the email address and try again."
          : "Please try again, or email me to join.",
      );
    } catch {
      setState("error");
      setMessage("Please try again, or email me to join.");
    } finally {
      setToken("");
      if (widgetId.current && widgetRef.current) window.turnstile?.reset(widgetId.current);
    }
  }

  if (state === "done") {
    return (
      <p className="waitlist-status waitlist-status-ok" role="status">
        {message}
      </p>
    );
  }

  return (
    <form className="waitlist-form" onSubmit={submit} noValidate={false}>
      <label className="waitlist-label" htmlFor={inputId}>
        Email address
      </label>
      <input
        id={inputId}
        className="waitlist-input"
        type="email"
        name="email"
        autoComplete="email"
        aria-describedby={`${inputId}-privacy`}
        inputMode="email"
        maxLength={254}
        required
        value={email}
        onChange={(e) => setEmail(e.target.value)}
        placeholder="you@example.com"
      />
      <p id={`${inputId}-privacy`}>
        Join to receive beta and launch updates about Aurora only. You can ask to be removed anytime.
      </p>
      <div className="waitlist-check" ref={widgetRef} />
      <button className="button button-primary" type="submit" disabled={state === "sending"}>
        {state === "sending" ? "Joining…" : "Join the waitlist"} <Arrow />
      </button>
      <p className="waitlist-status" role="status" aria-live="polite">
        {message}
        {state === "error" ? (
          <>
            {" "}
            <a className="text-link" href={waitlistMailto}>
              Email me instead
            </a>
          </>
        ) : null}
      </p>
    </form>
  );
}
