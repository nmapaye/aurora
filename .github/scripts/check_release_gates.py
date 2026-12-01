#!/usr/bin/env python3
"""Require authoritative, executed CI workflow runs and jobs at the exact commit before signing or uploading."""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import re
import subprocess
import sys
from typing import Callable


@dataclass(frozen=True)
class WorkflowGate:
    path: str
    jobs: tuple[str, ...]
    allow_dispatch_fallback: bool = True
    require_non_publishing_on_dispatch: bool = False


REQUIRED_WORKFLOWS: tuple[WorkflowGate, ...] = (
    WorkflowGate(
        path=".github/workflows/core-ci.yml",
        jobs=("Swift Core gate", "swift-core (Linux)", "swift-core (macOS)"),
        allow_dispatch_fallback=False,
    ),
    WorkflowGate(
        path=".github/workflows/ios-app-ci.yml",
        jobs=("iOS App gate", "ios-app (iPhone)", "ios-app (iPad)", "privacy manifest"),
        allow_dispatch_fallback=False,
    ),
    WorkflowGate(
        path=".github/workflows/secret-scan.yml",
        jobs=("gitleaks",),
        allow_dispatch_fallback=False,
    ),
    WorkflowGate(
        path=".github/workflows/codeql.yml",
        jobs=("Analyze (actions)", "Analyze (javascript-typescript)", "Analyze (swift)"),
        allow_dispatch_fallback=False,
    ),
    WorkflowGate(
        path=".github/workflows/release-safety.yml",
        jobs=("Release safety",),
        allow_dispatch_fallback=False,
    ),
    WorkflowGate(
        path=".github/workflows/website-demo.yml",
        jobs=("Website build",),
        allow_dispatch_fallback=True,
        require_non_publishing_on_dispatch=True,
    ),
)

REQUIRED: tuple[str, ...] = tuple(
    job for gate in REQUIRED_WORKFLOWS for job in gate.jobs
)


def _extract_runs(pages: list[dict]) -> list[dict]:
    runs: list[dict] = []
    for page in pages:
        items = page.get("workflow_runs")
        if not isinstance(items, list):
            raise ValueError("workflow_runs list missing from API response")
        runs.extend(items)
    return runs


def _extract_jobs(pages: list[dict]) -> list[dict]:
    jobs: list[dict] = []
    for page in pages:
        items = page.get("jobs")
        if not isinstance(items, list):
            raise ValueError("jobs list missing from API response")
        jobs.extend(items)
    return jobs


def _is_valid_id(value: object) -> bool:
    return isinstance(value, int) and not isinstance(value, bool) and value >= 1


def select_authoritative_run(
    gate: WorkflowGate,
    runs: list[dict],
    repository: str,
    sha: str,
    branch: str = "main",
) -> tuple[dict | None, str | None]:
    """Select the single authoritative main run for a workflow, failing closed on missing or ambiguous runs."""
    allowed_events = {"push", "workflow_dispatch"} if gate.allow_dispatch_fallback else {"push"}
    expected_repo = repository.lower()

    candidates = [
        run for run in runs
        if run.get("path") == gate.path
        and run.get("head_sha") == sha
        and run.get("head_branch") == branch
        and (run.get("head_repository") or {}).get("full_name", "").lower() == expected_repo
        and run.get("event") in allowed_events
    ]

    push_runs = [r for r in candidates if r.get("event") == "push"]
    dispatch_runs = [r for r in candidates if r.get("event") == "workflow_dispatch"]

    if len(push_runs) > 1:
        return None, f"{gate.path}: ambiguous main push runs at {sha}; expected 1, found {len(push_runs)}"
    if len(push_runs) == 1:
        return push_runs[0], None

    if not gate.allow_dispatch_fallback:
        return None, f"{gate.path}: missing authoritative main push run at {sha}"

    if len(dispatch_runs) == 0:
        return None, f"{gate.path}: missing authoritative main push or workflow_dispatch run at {sha}"
    if len(dispatch_runs) > 1:
        return None, f"{gate.path}: ambiguous main workflow_dispatch runs at {sha}; expected 1, found {len(dispatch_runs)}"
    return dispatch_runs[0], None


def evaluate_release_gates(
    runs_pages: list[dict],
    fetch_jobs: Callable[[int, int], list[dict]],
    repository: str,
    sha: str,
    branch: str = "main",
) -> tuple[list[str], list[str]]:
    """Verify every required workflow run and job at exact repository/branch/SHA. Returns (errors, provenances)."""
    runs = _extract_runs(runs_pages)
    errors: list[str] = []
    provenances: list[str] = []

    for gate in REQUIRED_WORKFLOWS:
        run, sel_error = select_authoritative_run(gate, runs, repository=repository, sha=sha, branch=branch)
        if sel_error is not None or run is None:
            errors.append(sel_error or f"{gate.path}: missing authoritative run")
            continue

        run_id = run.get("id")
        attempt = run.get("run_attempt")
        if not _is_valid_id(run_id) or not _is_valid_id(attempt):
            errors.append(f"{gate.path}: authoritative run is missing valid id or run_attempt")
            continue

        run_status = run.get("status")
        run_conclusion = run.get("conclusion")
        if run_status != "completed" or run_conclusion != "success":
            errors.append(
                f"{gate.path} (run {run_id}, event {run.get('event')}): {run_status}/{run_conclusion}; executed success required"
            )
            continue

        jobs = _extract_jobs(fetch_jobs(run_id, attempt))
        gate_ok = True

        for job_name in gate.jobs:
            matches = [
                job for job in jobs
                if job.get("name") == job_name
                and job.get("head_sha") == sha
                and job.get("run_id") == run_id
            ]
            if len(matches) != 1:
                errors.append(
                    f"{gate.path} -> {job_name}: expected 1 job in run {run_id} for {sha}, found {len(matches)}"
                )
                gate_ok = False
            elif matches[0].get("status") != "completed" or matches[0].get("conclusion") != "success":
                errors.append(
                    f"{gate.path} -> {job_name}: {matches[0].get('status')}/{matches[0].get('conclusion')}; executed success required"
                )
                gate_ok = False

        if gate.require_non_publishing_on_dispatch and run.get("event") == "workflow_dispatch":
            deploy_jobs = [
                job for job in jobs
                if job.get("name") == "deploy"
                and job.get("head_sha") == sha
                and job.get("run_id") == run_id
            ]
            if len(deploy_jobs) != 1:
                errors.append(
                    f"{gate.path} -> deploy: workflow_dispatch fallback requires exactly 1 skipped deploy job in run {run_id}, found {len(deploy_jobs)}"
                )
                gate_ok = False
            else:
                d_status = deploy_jobs[0].get("status")
                d_conclusion = deploy_jobs[0].get("conclusion")
                if d_status != "completed" or d_conclusion != "skipped":
                    errors.append(
                        f"{gate.path} -> deploy: workflow_dispatch fallback must be a non-publishing build (deploy completed/skipped), got {d_status}/{d_conclusion}"
                    )
                    gate_ok = False

        if gate_ok:
            provenances.append(
                f"{gate.path} | run={run_id} attempt={attempt} | event={run.get('event')} | branch={branch} | sha={sha} | jobs={','.join(gate.jobs)}"
            )

    return errors, provenances


def reporting_failures(settings: dict) -> list[str]:
    return (
        []
        if settings.get("enabled") is True
        else ["Private vulnerability reporting is disabled or unverified; enable the documented private channel before beta"]
    )


def _gh_api_slurp(endpoint: str) -> list[dict]:
    result = subprocess.run(
        ["gh", "api", "--method", "GET", "--paginate", "--slurp", endpoint],
        check=True,
        capture_output=True,
        text=True,
        timeout=60,
    )
    parsed = json.loads(result.stdout)
    if not isinstance(parsed, list):
        raise ValueError("expected paginated JSON array")
    return parsed


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--sha", required=True)
    parser.add_argument("--branch", default="main")
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", args.repository) or not re.fullmatch(r"[0-9a-f]{40}", args.sha):
        parser.error("expected owner/repository and a full lowercase commit SHA")
    if not args.branch or any(ch.isspace() for ch in args.branch):
        parser.error("expected a valid branch name")

    runs_endpoint = f"repos/{args.repository}/actions/runs?head_sha={args.sha}&per_page=100"
    try:
        runs_pages = _gh_api_slurp(runs_endpoint)

        def fetch_jobs(run_id: int, attempt: int) -> list[dict]:
            return _gh_api_slurp(f"repos/{args.repository}/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")

        errors, provenances = evaluate_release_gates(
            runs_pages=runs_pages,
            fetch_jobs=fetch_jobs,
            repository=args.repository,
            sha=args.sha,
            branch=args.branch,
        )
        reporting = subprocess.run(
            ["gh", "api", "--method", "GET", f"repos/{args.repository}/private-vulnerability-reporting"],
            check=True,
            capture_output=True,
            text=True,
            timeout=60,
        )
        errors += reporting_failures(json.loads(reporting.stdout))
    except (subprocess.SubprocessError, OSError, ValueError, KeyError, TypeError):
        # Do not print provider output: failure diagnostics need no credentials.
        print("::error::Could not verify release checks; signing and upload remain blocked")
        return 1

    for error in errors:
        print(f"::error::{error}")
    if not errors:
        for line in provenances:
            print(line)
        print(f"All {len(REQUIRED)} mandatory jobs across {len(REQUIRED_WORKFLOWS)} authoritative {args.branch} workflows executed successfully for {args.sha}")
    return int(bool(errors))


if __name__ == "__main__":
    sys.exit(main())
