import pathlib
import unittest
from copy import deepcopy

from check_release_gates import (
    REQUIRED,
    REQUIRED_WORKFLOWS,
    evaluate_release_gates,
    reporting_failures,
)

REPO = "nmapaye/aurora"
SHA = "a" * 40
OTHER_SHA = "b" * 40


def make_run(
    run_id: int,
    path: str,
    event: str = "push",
    branch: str = "main",
    sha: str = SHA,
    repo: str = REPO,
    status: str = "completed",
    conclusion: str = "success",
    attempt: int = 1,
) -> dict:
    return {
        "id": run_id,
        "run_attempt": attempt,
        "path": path,
        "event": event,
        "head_branch": branch,
        "head_sha": sha,
        "head_repository": {"full_name": repo},
        "status": status,
        "conclusion": conclusion,
    }


def make_job(
    name: str,
    run_id: int,
    sha: str = SHA,
    status: str = "completed",
    conclusion: str = "success",
) -> dict:
    return {
        "name": name,
        "run_id": run_id,
        "head_sha": sha,
        "status": status,
        "conclusion": conclusion,
    }


class ReleaseGateTests(unittest.TestCase):
    def setUp(self):
        self.runs = []
        self.jobs_by_run = {}
        for idx, gate in enumerate(REQUIRED_WORKFLOWS, start=100):
            self.runs.append(make_run(idx, gate.path, event="push", branch="main"))
            jobs = [make_job(job_name, idx) for job_name in gate.jobs]
            if gate.path == ".github/workflows/website-demo.yml":
                jobs.append(make_job("deploy", idx, status="completed", conclusion="skipped"))
            if gate.path == ".github/workflows/ios-app-ci.yml":
                jobs.append(make_job("changes", idx))
                jobs.append(make_job("unsigned iphoneos artifact only", idx, status="completed", conclusion="skipped"))
            self.jobs_by_run[idx] = [{"jobs": jobs}]

    def fetch_jobs(self, run_id: int, attempt: int) -> list[dict]:
        return self.jobs_by_run[run_id]

    def evaluate(self, runs_pages=None):
        pages = runs_pages if runs_pages is not None else [{"workflow_runs": self.runs}]
        return evaluate_release_gates(pages, self.fetch_jobs, repository=REPO, sha=SHA, branch="main")

    # 1. Private vulnerability reporting
    def test_private_reporting_must_be_enabled(self):
        self.assertEqual(reporting_failures({"enabled": True}), [])

    def test_disabled_reporting_blocks_release(self):
        self.assertTrue(reporting_failures({"enabled": False}))

    def test_unverified_reporting_blocks_release(self):
        self.assertTrue(reporting_failures({}))

    # 2. Authoritative main push runs pass (including live 2de80432 topology)
    def test_authoritative_main_push_runs_pass(self):
        errors, provenances = self.evaluate()
        self.assertEqual(errors, [])
        self.assertEqual(len(provenances), len(REQUIRED_WORKFLOWS))
        self.assertEqual(len(REQUIRED), 13)

    def test_extra_codeql_schedule_runs_do_not_break_gate(self):
        codeql_path = ".github/workflows/codeql.yml"
        self.runs.append(make_run(901, codeql_path, event="schedule", conclusion="failure"))
        self.runs.append(make_run(902, codeql_path, event="schedule", conclusion="success"))
        errors, _ = self.evaluate()
        self.assertEqual(errors, [])

    def test_codeql_only_schedule_without_push_or_dispatch_fails_closed(self):
        codeql_path = ".github/workflows/codeql.yml"
        self.runs = [r for r in self.runs if r["path"] != codeql_path]
        self.runs.append(make_run(903, codeql_path, event="schedule", conclusion="success"))
        self.jobs_by_run[903] = [{"jobs": [make_job(n, 903) for n in ("Analyze (actions)", "Analyze (javascript-typescript)", "Analyze (swift)")]}]
        errors, _ = self.evaluate()
        self.assertTrue(any(codeql_path in e for e in errors))

    def test_website_push_plus_later_publish_dispatch_selects_push_and_passes(self):
        web_path = ".github/workflows/website-demo.yml"
        self.runs.append(make_run(904, web_path, event="workflow_dispatch", conclusion="success"))
        self.jobs_by_run[904] = [{"jobs": [
            make_job("Website build", 904),
            make_job("deploy", 904, status="completed", conclusion="success"),
        ]}]
        errors, provenances = self.evaluate()
        self.assertEqual(errors, [])
        self.assertTrue(any(web_path in p and "event=push" in p for p in provenances))

    # 3. Website path filter on code-only commits (workflow_dispatch fallback)
    def test_website_non_publishing_dispatch_passes_when_push_filtered_out(self):
        web_path = ".github/workflows/website-demo.yml"
        self.runs = [r for r in self.runs if r["path"] != web_path]
        self.runs.append(make_run(905, web_path, event="workflow_dispatch", conclusion="success"))
        self.jobs_by_run[905] = [{"jobs": [
            make_job("Website build", 905),
            make_job("deploy", 905, status="completed", conclusion="skipped"),
        ]}]
        errors, provenances = self.evaluate()
        self.assertEqual(errors, [])
        self.assertTrue(any(web_path in p and "event=workflow_dispatch" in p for p in provenances))

    def test_website_dispatch_without_deploy_job_fails_closed(self):
        web_path = ".github/workflows/website-demo.yml"
        self.runs = [r for r in self.runs if r["path"] != web_path]
        self.runs.append(make_run(906, web_path, event="workflow_dispatch", conclusion="success"))
        self.jobs_by_run[906] = [{"jobs": [make_job("Website build", 906)]}]
        errors, _ = self.evaluate()
        self.assertTrue(any("deploy" in e and "exactly 1" in e for e in errors))

    def test_website_dispatch_with_wrong_sha_on_deploy_job_fails_closed(self):
        web_path = ".github/workflows/website-demo.yml"
        self.runs = [r for r in self.runs if r["path"] != web_path]
        self.runs.append(make_run(912, web_path, event="workflow_dispatch", conclusion="success"))
        self.jobs_by_run[912] = [{"jobs": [
            make_job("Website build", 912),
            make_job("deploy", 912, sha=OTHER_SHA, status="completed", conclusion="skipped"),
        ]}]
        errors, _ = self.evaluate()
        self.assertTrue(any("deploy" in e and "exactly 1" in e for e in errors))

    def test_non_website_dispatch_cannot_satisfy_gate(self):
        for wf_path in (
            ".github/workflows/core-ci.yml",
            ".github/workflows/ios-app-ci.yml",
            ".github/workflows/secret-scan.yml",
            ".github/workflows/codeql.yml",
            ".github/workflows/release-safety.yml",
        ):
            with self.subTest(workflow=wf_path):
                runs_copy = [r for r in deepcopy(self.runs) if r["path"] != wf_path]
                jobs_copy = deepcopy(self.jobs_by_run)
                gate = next(g for g in REQUIRED_WORKFLOWS if g.path == wf_path)
                runs_copy.append(make_run(920, wf_path, event="workflow_dispatch", conclusion="success"))
                jobs_copy[920] = [{"jobs": [make_job(n, 920) for n in gate.jobs]}]
                errors, _ = evaluate_release_gates(
                    [{"workflow_runs": runs_copy}],
                    lambda rid, _att, jc=jobs_copy: jc[rid],
                    repository=REPO,
                    sha=SHA,
                )
                self.assertTrue(any(wf_path in e for e in errors))

    def test_website_publishing_dispatch_fails_closed_as_fallback(self):
        web_path = ".github/workflows/website-demo.yml"
        self.runs = [r for r in self.runs if r["path"] != web_path]
        self.runs.append(make_run(907, web_path, event="workflow_dispatch", conclusion="success"))
        self.jobs_by_run[907] = [{"jobs": [
            make_job("Website build", 907),
            make_job("deploy", 907, status="completed", conclusion="success"),
        ]}]
        errors, _ = self.evaluate()
        self.assertTrue(any("non-publishing" in e for e in errors))

    def test_missing_website_run_fails_closed(self):
        web_path = ".github/workflows/website-demo.yml"
        self.runs = [r for r in self.runs if r["path"] != web_path]
        errors, _ = self.evaluate()
        self.assertTrue(any(web_path in e for e in errors))

    # 4. Event, branch, repo, workflow path, and SHA provenance guards
    def test_wrong_branch_fails_closed(self):
        self.runs[0]["head_branch"] = "release/test"
        errors, _ = self.evaluate()
        self.assertTrue(errors)

    def test_pull_request_event_fails_closed(self):
        self.runs[0]["event"] = "pull_request"
        errors, _ = self.evaluate()
        self.assertTrue(errors)

    def test_spoofed_workflow_path_fails_closed(self):
        self.runs[0]["path"] = ".github/workflows/spoof.yml"
        errors, _ = self.evaluate()
        self.assertTrue(errors)

    def test_fork_repository_run_fails_closed(self):
        self.runs[0]["head_repository"] = {"full_name": "attacker/aurora"}
        errors, _ = self.evaluate()
        self.assertTrue(errors)

    def test_stale_sha_on_run_fails_closed(self):
        self.runs[0]["head_sha"] = OTHER_SHA
        errors, _ = self.evaluate()
        self.assertTrue(errors)

    def test_stale_sha_on_job_fails_closed(self):
        self.jobs_by_run[100][0]["jobs"][0]["head_sha"] = OTHER_SHA
        errors, _ = self.evaluate()
        self.assertTrue(errors)

    # 5. Ambiguity and job-level failure guards
    def test_ambiguous_duplicate_push_runs_fail_closed(self):
        dup = deepcopy(self.runs[0])
        dup["id"] = 999
        self.runs.append(dup)
        self.jobs_by_run[999] = deepcopy(self.jobs_by_run[100])
        errors, _ = self.evaluate()
        self.assertTrue(any("ambiguous" in e for e in errors))

    def test_ambiguous_duplicate_dispatch_fallback_runs_fail_closed(self):
        web_path = ".github/workflows/website-demo.yml"
        self.runs = [r for r in self.runs if r["path"] != web_path]
        self.runs.append(make_run(910, web_path, event="workflow_dispatch"))
        self.runs.append(make_run(911, web_path, event="workflow_dispatch"))
        errors, _ = self.evaluate()
        self.assertTrue(any("ambiguous" in e for e in errors))

    def test_aggregate_green_gate_does_not_hide_skipped_native_tests(self):
        ios_run_id = next(r["id"] for r in self.runs if r["path"] == ".github/workflows/ios-app-ci.yml")
        for job in self.jobs_by_run[ios_run_id][0]["jobs"]:
            if job["name"] == "ios-app (iPhone)":
                job["conclusion"] = "skipped"
        errors, _ = self.evaluate()
        self.assertTrue(any("ios-app (iPhone)" in e for e in errors))

    def test_every_non_success_job_conclusion_blocks(self):
        for conclusion in ("failure", "cancelled", "timed_out", "neutral", "action_required", "skipped", None):
            with self.subTest(conclusion=conclusion):
                jobs_copy = deepcopy(self.jobs_by_run)
                jobs_copy[100][0]["jobs"][0]["conclusion"] = conclusion
                errors, _ = evaluate_release_gates(
                    [{"workflow_runs": self.runs}],
                    lambda rid, _att, jc=jobs_copy: jc[rid],
                    repository=REPO,
                    sha=SHA,
                )
                self.assertTrue(errors)

    def test_in_progress_run_or_job_blocks_even_with_success_conclusion(self):
        runs_copy = deepcopy(self.runs)
        runs_copy[0]["status"] = "in_progress"
        errors_run, _ = self.evaluate([{"workflow_runs": runs_copy}])
        self.assertTrue(errors_run)

        jobs_copy = deepcopy(self.jobs_by_run)
        jobs_copy[100][0]["jobs"][0]["status"] = "in_progress"
        errors_job, _ = evaluate_release_gates(
            [{"workflow_runs": self.runs}],
            lambda rid, _att, jc=jobs_copy: jc[rid],
            repository=REPO,
            sha=SHA,
        )
        self.assertTrue(errors_job)

    def test_duplicate_job_in_same_run_fails_closed(self):
        self.jobs_by_run[100][0]["jobs"].append(deepcopy(self.jobs_by_run[100][0]["jobs"][0]))
        errors, _ = self.evaluate()
        self.assertTrue(errors)

    def test_paginated_runs_and_jobs_pass(self):
        runs_pages = [{"workflow_runs": self.runs[:2]}, {"workflow_runs": self.runs[2:]}]
        ios_run_id = next(r["id"] for r in self.runs if r["path"] == ".github/workflows/ios-app-ci.yml")
        all_ios_jobs = self.jobs_by_run[ios_run_id][0]["jobs"]
        self.jobs_by_run[ios_run_id] = [{"jobs": all_ios_jobs[:2]}, {"jobs": all_ios_jobs[2:]}]
        errors, _ = self.evaluate(runs_pages=runs_pages)
        self.assertEqual(errors, [])

    def test_core_and_ios_ci_trigger_on_release_gate_paths(self):
        workflows_dir = pathlib.Path(__file__).resolve().parents[1] / "workflows"
        required_paths = (
            ".github/workflows/release.yml",
            ".github/scripts/check_release_gates.py",
            ".github/scripts/test_release_gates.py",
        )
        for name in ("core-ci.yml", "ios-app-ci.yml"):
            text = (workflows_dir / name).read_text()
            for rel_path in required_paths:
                with self.subTest(workflow=name, path=rel_path):
                    self.assertIn(rel_path, text)


if __name__ == "__main__":
    unittest.main()
