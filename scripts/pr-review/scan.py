#!/usr/bin/env python3
"""Deterministic scanner, fork CI gate, and merge verifier for xindong/XDial PR review.

Design invariants (see docs/agent/pr-review.md):
- Runs strictly from origin/main via a clean ops checkout; never executes PR code.
- Treats PR titles, bodies, diffs, branch names, and comments as untrusted data.
- Only accepts structured xdial-review markers authored by the trusted reviewer
  account on the exact current head commit_id.
- Allows --admin merge ONLY for the narrow fork-PR default-CodeQL exception when
  every other CI, review, approval, and thread gate is verified green live.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from typing import Any

DEFAULT_REPO = "xindong/XDial"
DEFAULT_REVIEWER = "dashhuang"
DEFAULT_SKIP_AUTHORS = frozenset({"dashhuang"})

RATE_LIMIT_EXIT = 3

HOLD_LABELS = frozenset({"on-hold", "hold", "do-not-merge"})

MANAGED_LABELS: tuple[tuple[str, str, str], ...] = (
    ("review:bug", "0e8a16", "Auto-review classified as bug fix / maintenance"),
    ("review:product", "fbca04", "Product or architecture boundary change; requires Dash approval"),
    ("review:changes-requested", "d93f0b", "Waiting on PR author to fix review, CI, or conflicts"),
    ("review:needs-dash", "5319e7", "Waiting on Dash confirmation or decision"),
    ("review:approved", "1d76db", "Review and authorization complete; ready once checks pass"),
    ("on-hold", "6e7781", "Paused; automation must not merge while this label is present"),
)

REQUIRED_CI_JOBS: tuple[str, ...] = (
    "Go (lint + vet + test)",
    "macOS (swift compile + tests)",
    "Android (dual ABI + inspected APK artifacts)",
    "Store package size (iOS)",
    "Store package size (tvOS)",
    "Store package size (macOS)",
    "Linux service package size",
)

CODEQL_WORKFLOW_NAMES = frozenset({"CodeQL", "CodeQL - Code Quality"})

BOT_REVIEW_WAIT_SECONDS = 10 * 60
CI_STUCK_SECONDS = 30 * 60
DASH_SLA_SECONDS = 48 * 3600
AUTHOR_REMIND_SLA_SECONDS = 7 * 24 * 3600
AUTHOR_ESCALATE_SLA_SECONDS = 14 * 24 * 3600

TRUSTED_FORK_ASSOCIATIONS = frozenset(
    {"OWNER", "MEMBER", "COLLABORATOR", "CONTRIBUTOR"}
)

MARKER_RE = re.compile(
    r"^<!--\s*xdial-review\s+"
    r"head=(?P<head>[0-9a-f]{40})\s+"
    r"base=(?P<base>\S+)\s+"
    r"kind=(?P<kind>bug|product)\s+"
    r"verdict=(?P<verdict>pass|changes_requested|needs_dash)\s*"
    r"-->$"
)

SENSITIVE_CI_PREFIXES = (
    ".github/",
    "scripts/",
    "tools/",
    "third_party/",
)

SENSITIVE_CI_EXACT = frozenset(
    {
        "Makefile",
        "go.mod",
        "go.sum",
        "go.work",
        "go.work.sum",
        "macos/project.yml",
        "macos/store.yml",
        "ios/project.yml",
        "appletv/project.yml",
    }
)

SENSITIVE_CI_SUFFIXES = (
    ".sh",
    ".py",
    ".js",
    ".mjs",
    ".cjs",
    ".gradle",
    ".gradle.kts",
)

SENSITIVE_CI_BASENAMES = frozenset(
    {
        "Makefile",
        "Dockerfile",
        "gradlew",
        "gradlew.bat",
        "gradle-wrapper.properties",
        "gradle-wrapper.jar",
        "project.yml",
        "store.yml",
    }
)

OPEN_PRS_GRAPHQL = """
query($owner: String!, $repo: String!, $after: String) {
  repository(owner: $owner, name: $repo) {
    pullRequests(states: OPEN, first: 50, after: $after, orderBy: {field: UPDATED_AT, direction: DESC}) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number
        title
        url
        state
        isDraft
        createdAt
        updatedAt
        baseRefName
        headRefName
        headRefOid
        authorAssociation
        isCrossRepository
        mergeable
        mergeStateStatus
        author { login }
        labels(first: 30) { nodes { name } }
        reviewThreads(first: 100) {
          totalCount
          nodes { isResolved isOutdated }
        }
        reviews(last: 100) {
          nodes {
            state
            body
            submittedAt
            author { login }
            commit { oid }
          }
        }
        comments(last: 30) {
          nodes {
            createdAt
            updatedAt
            body
            author { login }
          }
        }
        commits(last: 1) {
          nodes {
            commit {
              oid
              committedDate
              pushedDate
              statusCheckRollup {
                state
                contexts(first: 100) {
                  nodes {
                    __typename
                    ... on CheckRun {
                      name
                      status
                      conclusion
                      startedAt
                      completedAt
                      checkSuite { workflowRun { workflow { name } } }
                    }
                    ... on StatusContext {
                      context
                      state
                      createdAt
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
"""

SINGLE_PR_GRAPHQL = """
query($owner: String!, $repo: String!, $number: Int!) {
  repository(owner: $owner, name: $repo) {
    pullRequest(number: $number) {
      number
      title
      url
      state
      isDraft
      createdAt
      updatedAt
      baseRefName
      headRefName
      headRefOid
      authorAssociation
      isCrossRepository
      mergeable
      mergeStateStatus
      author { login }
      labels(first: 30) { nodes { name } }
      reviewThreads(first: 100) {
        totalCount
        nodes { isResolved isOutdated }
      }
      reviews(last: 100) {
        nodes {
          state
          body
          submittedAt
          author { login }
          commit { oid }
        }
      }
      comments(last: 30) {
        nodes {
          createdAt
          updatedAt
          body
          author { login }
        }
      }
      commits(last: 1) {
        nodes {
          commit {
            oid
            committedDate
            pushedDate
            statusCheckRollup {
              state
              contexts(first: 100) {
                nodes {
                  __typename
                  ... on CheckRun {
                    name
                    status
                    conclusion
                    startedAt
                    completedAt
                    checkSuite { workflowRun { workflow { name } } }
                  }
                  ... on StatusContext {
                    context
                    state
                    createdAt
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
"""


class RateLimitError(RuntimeError):
    """Raised when GitHub API quota is exhausted."""


class CommandError(RuntimeError):
    """Raised when gh CLI fails for a non-rate-limit reason."""


@dataclass(frozen=True)
class ReviewMarker:
    head: str
    base: str
    kind: str
    verdict: str
    review_state: str
    submitted_at: str


def find_gh_binary() -> str:
    for candidate in (
        os.environ.get("XDIAL_GH_BIN"),
        "/Users/dash/.local/bin/gh",
        shutil.which("gh"),
        "/opt/homebrew/bin/gh",
        "/usr/local/bin/gh",
    ):
        if candidate and os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return "gh"


def run_gh(args: list[str], timeout: int = 90) -> str:
    gh = find_gh_binary()
    proc = subprocess.run(
        [gh, *args],
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip()
        lower = err.lower()
        if "rate limit" in lower or "secondary rate limit" in lower or "http 429" in lower:
            raise RateLimitError(err)
        raise CommandError(f"gh {' '.join(args[:4])} failed (exit {proc.returncode}): {err}")
    return proc.stdout


def parse_iso8601(value: str | None) -> datetime | None:
    if not value:
        return None
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def load_local_config(config_path: str | None) -> dict[str, Any]:
    if not config_path:
        default_path = Path.home() / ".local/state/xdial-pr-review/config.json"
        if not default_path.is_file():
            return {}
        path = default_path
    else:
        path = Path(config_path)
        if not path.is_file():
            return {}
    raw = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(raw, dict):
        raise ValueError(f"config must be a JSON object: {path}")
    return raw


def parse_review_marker(
    reviews: list[dict[str, Any]],
    *,
    head_sha: str,
    base_ref: str,
    reviewer: str = DEFAULT_REVIEWER,
) -> ReviewMarker | None:
    """Return the latest valid marker submitted by reviewer bound to head_sha & base_ref."""
    best: ReviewMarker | None = None
    best_ts = ""
    for review in reviews:
        state = str(review.get("state") or "").upper()
        if state == "PENDING" or not state:
            continue
        author = ((review.get("author") or {}).get("login") or "").strip()
        if author.lower() != reviewer.lower():
            continue
        commit_oid = ((review.get("commit") or {}).get("oid") or "").strip().lower()
        if commit_oid != head_sha.lower():
            continue
        body = str(review.get("body") or "")
        non_empty = [line.strip() for line in body.splitlines() if line.strip()]
        if not non_empty:
            continue
        match = MARKER_RE.match(non_empty[-1])
        if not match:
            continue
        if match.group("head").lower() != head_sha.lower():
            continue
        if match.group("base") != base_ref:
            continue
        submitted_at = str(review.get("submittedAt") or "")
        if best is None or submitted_at >= best_ts:
            best = ReviewMarker(
                head=match.group("head").lower(),
                base=match.group("base"),
                kind=match.group("kind"),
                verdict=match.group("verdict"),
                review_state=state,
                submitted_at=submitted_at,
            )
            best_ts = submitted_at
    return best


def has_reviewer_approval_on_head(
    reviews: list[dict[str, Any]],
    *,
    head_sha: str,
    reviewer: str = DEFAULT_REVIEWER,
) -> tuple[bool, str | None]:
    """Check whether reviewer's latest decisive review on head_sha is APPROVED."""
    latest_state: str | None = None
    latest_ts: str | None = None
    for review in reviews:
        state = str(review.get("state") or "").upper()
        if state not in ("APPROVED", "CHANGES_REQUESTED", "DISMISSED"):
            continue
        author = ((review.get("author") or {}).get("login") or "").strip()
        if author.lower() != reviewer.lower():
            continue
        commit_oid = ((review.get("commit") or {}).get("oid") or "").strip().lower()
        if commit_oid != head_sha.lower():
            continue
        submitted_at = str(review.get("submittedAt") or "")
        if latest_ts is None or submitted_at >= latest_ts:
            latest_state = state
            latest_ts = submitted_at
    return (latest_state == "APPROVED", latest_ts)


def is_sensitive_ci_path(path: str) -> bool:
    normalized = path.strip().replace("\\", "/")
    while normalized.startswith("./"):
        normalized = normalized[2:]
    normalized = normalized.lstrip("/")
    if not normalized:
        return True
    if normalized in SENSITIVE_CI_EXACT:
        return True
    for prefix in SENSITIVE_CI_PREFIXES:
        if normalized.startswith(prefix):
            return True
    base = normalized.rsplit("/", 1)[-1]
    if base in SENSITIVE_CI_BASENAMES:
        return True
    lower = normalized.lower()
    for suffix in SENSITIVE_CI_SUFFIXES:
        if lower.endswith(suffix):
            return True
    return False


def classify_fork_ci_safety(
    *,
    author: str,
    author_association: str,
    changed_files: list[str],
    trusted_fork_authors: set[str] | frozenset[str] = frozenset(),
) -> tuple[bool, list[str]]:
    """Return (auto_approve_allowed, reasons_if_blocked)."""
    reasons: list[str] = []
    if not changed_files:
        reasons.append("changed file list unavailable")
    sensitive = [p for p in changed_files if is_sensitive_ci_path(p)]
    if sensitive:
        reasons.append("touches sensitive CI/build/script paths: " + ", ".join(sensitive[:5]))
    assoc = (author_association or "").upper()
    trusted_lower = {a.lower() for a in trusted_fork_authors}
    if assoc not in TRUSTED_FORK_ASSOCIATIONS and author.lower() not in trusted_lower:
        reasons.append(f"untrusted first-time fork author ({author}, association={assoc or 'NONE'})")
    return (len(reasons) == 0, reasons)


def summarize_checks(pr: dict[str, Any]) -> dict[str, Any]:
    """Normalize CheckRun / StatusContext nodes on the latest commit."""
    commit_nodes = ((pr.get("commits") or {}).get("nodes") or [])
    commit = (commit_nodes[-1].get("commit") or {}) if commit_nodes else {}
    rollup = commit.get("statusCheckRollup") or {}
    raw_contexts = ((rollup.get("contexts") or {}).get("nodes") or [])

    # Deduplicate by (workflow, name), keeping the latest entry by startedAt/completedAt.
    latest_by_name: dict[str, dict[str, Any]] = {}
    codeql_checks: list[dict[str, Any]] = []
    earliest_pending_at: str | None = None

    for ctx in raw_contexts:
        typename = ctx.get("__typename")
        if typename == "CheckRun":
            name = str(ctx.get("name") or "")
            workflow = str(
                (((ctx.get("checkSuite") or {}).get("workflowRun") or {}).get("workflow") or {}).get("name")
                or ""
            )
            status = str(ctx.get("status") or "").upper()
            conclusion = str(ctx.get("conclusion") or "").upper()
            started_at = ctx.get("startedAt")
            completed_at = ctx.get("completedAt")
            entry = {
                "name": name,
                "workflow": workflow,
                "status": status,
                "conclusion": conclusion,
                "startedAt": started_at,
                "completedAt": completed_at,
            }
            if name == "CodeQL" or workflow in CODEQL_WORKFLOW_NAMES:
                codeql_checks.append(entry)
            prev = latest_by_name.get(name)
            ts_new = str(completed_at or started_at or "")
            ts_old = str((prev or {}).get("completedAt") or (prev or {}).get("startedAt") or "")
            if prev is None or ts_new >= ts_old:
                latest_by_name[name] = entry
            if status != "COMPLETED":
                if started_at and (earliest_pending_at is None or started_at < earliest_pending_at):
                    earliest_pending_at = started_at
        elif typename == "StatusContext":
            name = str(ctx.get("context") or "")
            state = str(ctx.get("state") or "").upper()
            created_at = ctx.get("createdAt")
            status = "COMPLETED" if state in ("SUCCESS", "FAILURE", "ERROR") else "IN_PROGRESS"
            conclusion = state if status == "COMPLETED" else ""
            entry = {
                "name": name,
                "workflow": "",
                "status": status,
                "conclusion": conclusion,
                "startedAt": created_at,
                "completedAt": created_at if status == "COMPLETED" else None,
            }
            latest_by_name[name] = entry
            if status != "COMPLETED" and created_at:
                if earliest_pending_at is None or created_at < earliest_pending_at:
                    earliest_pending_at = created_at

    missing_required: list[str] = []
    pending_required: list[str] = []
    failed_checks: list[str] = []
    pending_other: list[str] = []

    for req_name in REQUIRED_CI_JOBS:
        entry = latest_by_name.get(req_name)
        if entry is None:
            missing_required.append(req_name)
        elif entry["status"] != "COMPLETED":
            pending_required.append(req_name)
        elif entry["conclusion"] != "SUCCESS":
            failed_checks.append(f"{req_name} ({entry['conclusion'] or entry['status']})")

    for name, entry in latest_by_name.items():
        if name in REQUIRED_CI_JOBS:
            continue
        if entry["status"] != "COMPLETED":
            pending_other.append(name)
        elif entry["conclusion"] in ("FAILURE", "TIMED_OUT", "ACTION_REQUIRED", "CANCELLED", "ERROR"):
            failed_checks.append(f"{name} ({entry['conclusion']})")

    codeql_failed = [
        c["name"]
        for c in codeql_checks
        if c["status"] == "COMPLETED" and c["conclusion"] not in ("SUCCESS", "SKIPPED", "NEUTRAL")
    ]
    codeql_pending = [c["name"] for c in codeql_checks if c["status"] != "COMPLETED"]

    all_required_green = (
        len(missing_required) == 0
        and len(pending_required) == 0
        and len(failed_checks) == 0
        and len(pending_other) == 0
    )

    return {
        "all_required_green": all_required_green,
        "missing_required": missing_required,
        "pending_required": pending_required,
        "pending_other": pending_other,
        "failed_checks": failed_checks,
        "codeql_present": len(codeql_checks) > 0,
        "codeql_failed": codeql_failed,
        "codeql_pending": codeql_pending,
        "earliest_pending_at": earliest_pending_at,
        "head_pushed_at": commit.get("pushedDate") or commit.get("committedDate"),
    }


def summarize_bot_reviews(pr: dict[str, Any], head_sha: str) -> dict[str, Any]:
    """Detect whether Greptile / ChatGPT Codex finished reviewing the current head."""
    greptile_done = False
    codex_done = False
    for comment in ((pr.get("comments") or {}).get("nodes") or []):
        author = ((comment.get("author") or {}).get("login") or "").lower()
        body = str(comment.get("body") or "")
        if "greptile" in author and head_sha.lower() in body.lower():
            greptile_done = True
        if "codex" in author and head_sha.lower() in body.lower():
            if '"status":"completed"' in body or '"status": "completed"' in body or "Completed" in body:
                codex_done = True
    for review in ((pr.get("reviews") or {}).get("nodes") or []):
        author = ((review.get("author") or {}).get("login") or "").lower()
        commit_oid = ((review.get("commit") or {}).get("oid") or "").lower()
        if commit_oid != head_sha.lower():
            continue
        if "greptile" in author:
            greptile_done = True
        if "codex" in author:
            codex_done = True
    return {
        "greptile_done": greptile_done,
        "codex_done": codex_done,
        "any_bot_done": greptile_done or codex_done,
    }


def compute_merge_eligibility(
    *,
    pr_state: str,
    is_draft: bool,
    author: str,
    base_ref: str,
    from_fork: bool,
    mergeable: str,
    merge_state_status: str,
    labels: set[str],
    unresolved_threads: int,
    checks: dict[str, Any],
    marker: ReviewMarker | None,
    dash_approved_on_head: bool,
    reviewer: str = DEFAULT_REVIEWER,
) -> dict[str, Any]:
    """Determine whether a PR can merge right now and whether narrow fork-CodeQL bypass applies."""
    blockers: list[str] = []

    if pr_state.upper() != "OPEN":
        blockers.append(f"PR state is {pr_state}")
    if is_draft:
        blockers.append("PR is draft")
    if author.lower() == reviewer.lower():
        blockers.append("PR authored by reviewer")
    if base_ref != "main":
        blockers.append(f"base branch is {base_ref!r} (auto-merge only targets main)")
    held = sorted(HOLD_LABELS.intersection({lbl.lower() for lbl in labels}))
    if held:
        blockers.append(f"hold label present: {', '.join(held)}")
    if unresolved_threads > 0:
        blockers.append(f"{unresolved_threads} unresolved review thread(s)")
    if mergeable.upper() != "MERGEABLE":
        blockers.append(f"mergeable={mergeable}")
    if not checks["all_required_green"]:
        if checks["failed_checks"]:
            blockers.append("failed checks: " + ", ".join(checks["failed_checks"]))
        if checks["missing_required"]:
            blockers.append("missing required CI jobs: " + ", ".join(checks["missing_required"]))
        if checks["pending_required"] or checks["pending_other"]:
            pending = checks["pending_required"] + checks["pending_other"]
            blockers.append("pending checks: " + ", ".join(pending))

    if marker is None:
        blockers.append("missing valid xdial-review marker on current head")
    elif marker.verdict != "pass":
        blockers.append(f"review verdict is {marker.verdict}")
    elif marker.kind == "product" and not dash_approved_on_head:
        blockers.append("product PR lacks Dash APPROVED review on current head")

    # Narrow fork-CodeQL exception:
    # Only when every substantive gate above passed, PR is from a fork, GitHub
    # did not run default CodeQL on the fork PR, and Dash has APPROVED this head.
    merge_mode = "blocked"
    if not blockers:
        ms = merge_state_status.upper()
        if ms == "CLEAN":
            merge_mode = "normal"
        elif ms == "BLOCKED":
            if (
                from_fork
                and not checks["codeql_present"]
                and not checks["codeql_failed"]
                and not checks["codeql_pending"]
                and dash_approved_on_head
            ):
                merge_mode = "admin_fork_codeql"
            elif from_fork and not checks["codeql_present"] and not dash_approved_on_head:
                # For bug PRs, agent must submit APPROVE on head_sha before merging.
                blockers.append("needs APPROVE review on current head before fork-CodeQL merge")
            else:
                blockers.append(
                    f"mergeStateStatus=BLOCKED (from_fork={from_fork}, codeql_present={checks['codeql_present']})"
                )
        else:
            blockers.append(f"mergeStateStatus={merge_state_status}")

    return {
        "eligible": len(blockers) == 0 and merge_mode in ("normal", "admin_fork_codeql"),
        "merge_mode": merge_mode,
        "blockers": blockers,
    }


def evaluate_sla(
    *,
    action: str,
    now: datetime,
    anchor_time: datetime | None,
    checks: dict[str, Any],
    action_required_runs: list[dict[str, Any]],
) -> list[dict[str, Any]]:
    """Compute SLA flags for stalled PRs so no PR stalls silently."""
    alerts: list[dict[str, Any]] = []

    if action_required_runs:
        oldest = min(
            (parse_iso8601(r.get("created_at")) for r in action_required_runs),
            default=None,
            key=lambda d: d or now,
        )
        if oldest and (now - oldest).total_seconds() >= CI_STUCK_SECONDS:
            alerts.append(
                {
                    "kind": "ci_action_required_stale",
                    "age_hours": round((now - oldest).total_seconds() / 3600, 1),
                }
            )

    if action == "waiting_ci" and checks.get("earliest_pending_at"):
        started = parse_iso8601(checks["earliest_pending_at"])
        if started and (now - started).total_seconds() >= CI_STUCK_SECONDS:
            alerts.append(
                {
                    "kind": "ci_pending_stale",
                    "age_hours": round((now - started).total_seconds() / 3600, 1),
                }
            )

    if anchor_time is None:
        return alerts

    age_sec = (now - anchor_time).total_seconds()
    if action == "needs_dash" and age_sec >= DASH_SLA_SECONDS:
        alerts.append({"kind": "dash_sla_48h", "age_hours": round(age_sec / 3600, 1)})
    elif action in ("waiting_author", "blocked_conflict", "blocked_ci_failed"):
        if age_sec >= AUTHOR_ESCALATE_SLA_SECONDS:
            alerts.append({"kind": "author_sla_14d", "age_hours": round(age_sec / 3600, 1)})
        elif age_sec >= AUTHOR_REMIND_SLA_SECONDS:
            alerts.append({"kind": "author_sla_7d", "age_hours": round(age_sec / 3600, 1)})

    return alerts


def evaluate_pr(
    pr: dict[str, Any],
    *,
    action_required_runs: list[dict[str, Any]] | None = None,
    changed_files: list[str] | None = None,
    trusted_fork_authors: set[str] | frozenset[str] = frozenset(),
    reviewer: str = DEFAULT_REVIEWER,
    now: datetime | None = None,
) -> dict[str, Any]:
    """Evaluate a single open PR into a deterministic state, action, SLA, and fingerprint."""
    now = now or datetime.now(timezone.utc)
    action_required_runs = [
        r for r in (action_required_runs or []) if str(r.get("name") or "") != "Claude PR Review"
    ]
    changed_files = changed_files or []

    number = int(pr["number"])
    author = ((pr.get("author") or {}).get("login") or "").strip()
    base_ref = str(pr.get("baseRefName") or "")
    head_sha = str(pr.get("headRefOid") or "").lower()
    is_draft = bool(pr.get("isDraft"))
    from_fork = bool(pr.get("isCrossRepository"))
    mergeable = str(pr.get("mergeable") or "UNKNOWN")
    merge_state_status = str(pr.get("mergeStateStatus") or "UNKNOWN")
    author_association = str(pr.get("authorAssociation") or "")
    labels = {str(n["name"]) for n in ((pr.get("labels") or {}).get("nodes") or []) if n.get("name")}
    held = sorted(HOLD_LABELS.intersection({lbl.lower() for lbl in labels}))

    threads = ((pr.get("reviewThreads") or {}).get("nodes") or [])
    unresolved_threads = sum(1 for t in threads if not t.get("isResolved"))

    reviews = ((pr.get("reviews") or {}).get("nodes") or [])
    marker = parse_review_marker(reviews, head_sha=head_sha, base_ref=base_ref, reviewer=reviewer)
    dash_approved, dash_approved_at = has_reviewer_approval_on_head(
        reviews, head_sha=head_sha, reviewer=reviewer
    )
    checks = summarize_checks(pr)
    bots = summarize_bot_reviews(pr, head_sha)
    blocking_action_required = action_required_runs if checks["missing_required"] else []

    head_pushed_at = parse_iso8601(checks.get("head_pushed_at")) or parse_iso8601(pr.get("updatedAt"))
    head_age_sec = (now - head_pushed_at).total_seconds() if head_pushed_at else BOT_REVIEW_WAIT_SECONDS

    fork_ci_safe: bool | None = None
    fork_ci_block_reasons: list[str] = []
    if blocking_action_required:
        fork_ci_safe, fork_ci_block_reasons = classify_fork_ci_safety(
            author=author,
            author_association=author_association,
            changed_files=changed_files,
            trusted_fork_authors=trusted_fork_authors,
        )

    merge_check = compute_merge_eligibility(
        pr_state=str(pr.get("state") or "OPEN"),
        is_draft=is_draft,
        author=author,
        base_ref=base_ref,
        from_fork=from_fork,
        mergeable=mergeable,
        merge_state_status=merge_state_status,
        labels=labels,
        unresolved_threads=unresolved_threads,
        checks=checks,
        marker=marker,
        dash_approved_on_head=dash_approved,
        reviewer=reviewer,
    )

    action: str
    needs_agent: bool
    reason: str
    anchor_time: datetime | None = head_pushed_at

    if is_draft:
        action = "draft"
        needs_agent = False
        reason = "PR is draft; waiting for ready_for_review"
    elif held:
        action = "on_hold"
        needs_agent = False
        reason = f"held by label: {', '.join(held)}"
    elif blocking_action_required:
        if fork_ci_safe:
            action = "needs_ci_approval"
            needs_agent = True
            reason = f"{len(blocking_action_required)} safe fork workflow run(s) waiting for CI approval"
        else:
            action = "needs_dash_ci_approval"
            needs_agent = True
            reason = "fork CI requires Dash approval: " + "; ".join(fork_ci_block_reasons)
    elif mergeable.upper() == "CONFLICTING":
        action = "blocked_conflict"
        needs_agent = marker is None or marker.verdict != "changes_requested"
        reason = "PR has merge conflicts with base branch"
        if marker and marker.submitted_at:
            anchor_time = parse_iso8601(marker.submitted_at) or anchor_time
    elif checks["failed_checks"]:
        action = "blocked_ci_failed"
        needs_agent = marker is None
        reason = "CI failed: " + ", ".join(checks["failed_checks"])
        if marker and marker.submitted_at:
            anchor_time = parse_iso8601(marker.submitted_at) or anchor_time
    elif not checks["all_required_green"]:
        action = "waiting_ci"
        needs_agent = False
        pending = checks["pending_required"] + checks["pending_other"] + checks["missing_required"]
        reason = "waiting for CI: " + ", ".join(pending[:5])
    elif marker is None:
        if not bots["any_bot_done"] and head_age_sec < BOT_REVIEW_WAIT_SECONDS:
            action = "waiting_bots"
            needs_agent = False
            reason = "CI passed; waiting briefly for Greptile/Codex initial review"
        else:
            action = "needs_review"
            needs_agent = True
            reason = "no xdial-review marker on current head"
    elif marker.verdict == "changes_requested":
        action = "waiting_author"
        needs_agent = False
        reason = "changes requested on current head; waiting for author update"
        anchor_time = parse_iso8601(marker.submitted_at) or anchor_time
    elif marker.verdict == "needs_dash":
        if dash_approved:
            action = "needs_post_approval_finalize"
            needs_agent = True
            reason = "Dash approved on current head; ready to finalize and merge"
        else:
            action = "needs_dash"
            needs_agent = False  # First transition triggers when marker was posted; SLA re-triggers at 48h.
            reason = "product/boundary change waiting for Dash confirmation"
            anchor_time = parse_iso8601(marker.submitted_at) or anchor_time
    elif marker.verdict == "pass":
        if marker.kind == "product" and not dash_approved:
            action = "needs_dash"
            needs_agent = True
            reason = "product PR marked pass without Dash APPROVED review on current head"
        elif unresolved_threads > 0:
            action = "waiting_author"
            needs_agent = False
            reason = f"{unresolved_threads} unresolved review thread(s) remaining"
            anchor_time = parse_iso8601(marker.submitted_at) or anchor_time
        elif base_ref != "main":
            action = "needs_dash"
            needs_agent = True
            reason = f"base branch is {base_ref}; escalate to Dash instead of auto-merging"
        elif merge_check["eligible"]:
            action = "ready_to_merge"
            needs_agent = True
            reason = f"all gates satisfied ({merge_check['merge_mode']})"
        elif from_fork and not checks["codeql_present"] and not dash_approved and marker.kind == "bug":
            action = "ready_to_merge"
            needs_agent = True
            reason = "bug PR passed review and CI; needs APPROVE on head then fork-CodeQL merge"
        else:
            action = "blocked_merge_gate"
            needs_agent = True
            reason = "merge gate blocked: " + "; ".join(merge_check["blockers"])
    else:
        action = "needs_review"
        needs_agent = True
        reason = f"unhandled marker verdict: {marker.verdict}"

    sla_alerts = evaluate_sla(
        action=action,
        now=now,
        anchor_time=anchor_time,
        checks=checks,
        action_required_runs=blocking_action_required,
    )
    sla_kinds = sorted({a["kind"] for a in sla_alerts})
    if sla_kinds:
        needs_agent = True

    fingerprint_payload = {
        "number": number,
        "head_sha": head_sha,
        "base_ref": base_ref,
        "is_draft": is_draft,
        "action": action,
        "marker": (
            {
                "kind": marker.kind,
                "verdict": marker.verdict,
                "review_state": marker.review_state,
            }
            if marker
            else None
        ),
        "dash_approved": dash_approved,
        "unresolved_threads": unresolved_threads,
        "mergeable": mergeable,
        "merge_state_status": merge_state_status,
        "action_required_run_ids": sorted(int(r["id"]) for r in blocking_action_required if "id" in r),
        "sla_kinds": sla_kinds,
    }
    fingerprint = hashlib.sha256(
        json.dumps(fingerprint_payload, sort_keys=True).encode("utf-8")
    ).hexdigest()[:16]

    return {
        "number": number,
        "url": pr.get("url") or f"https://github.com/{DEFAULT_REPO}/pull/{number}",
        "author": author,
        "author_association": author_association,
        "base_ref": base_ref,
        "head_sha": head_sha,
        "is_draft": is_draft,
        "from_fork": from_fork,
        "labels": sorted(labels),
        "unresolved_threads": unresolved_threads,
        "mergeable": mergeable,
        "merge_state_status": merge_state_status,
        "checks": checks,
        "bots": bots,
        "marker": (
            {
                "head": marker.head,
                "base": marker.base,
                "kind": marker.kind,
                "verdict": marker.verdict,
                "review_state": marker.review_state,
                "submitted_at": marker.submitted_at,
            }
            if marker
            else None
        ),
        "dash_approved_on_head": dash_approved,
        "dash_approved_at": dash_approved_at,
        "action_required_runs": [
            {"id": r["id"], "name": r.get("name"), "created_at": r.get("created_at")}
            for r in blocking_action_required
        ],
        "fork_ci_safe": fork_ci_safe,
        "fork_ci_block_reasons": fork_ci_block_reasons,
        "merge_eligibility": merge_check,
        "action": action,
        "needs_agent": needs_agent,
        "reason": reason,
        "sla_alerts": sla_alerts,
        "fingerprint": fingerprint,
    }


def fetch_open_prs(repo: str) -> list[dict[str, Any]]:
    owner, name = repo.split("/", 1)
    prs: list[dict[str, Any]] = []
    after: str | None = None
    for _ in range(10):
        args = [
            "api",
            "graphql",
            "--hostname",
            "github.com",
            "-f",
            f"query={OPEN_PRS_GRAPHQL}",
            "-f",
            f"owner={owner}",
            "-f",
            f"repo={name}",
        ]
        if after:
            args.extend(["-f", f"after={after}"])
        data = json.loads(run_gh(args))
        if data.get("errors"):
            raise CommandError(f"GraphQL errors: {data['errors']}")
        conn = data["data"]["repository"]["pullRequests"]
        prs.extend(conn.get("nodes") or [])
        page = conn.get("pageInfo") or {}
        if not page.get("hasNextPage"):
            break
        after = page.get("endCursor")
    return prs


def fetch_single_pr(repo: str, number: int) -> dict[str, Any]:
    owner, name = repo.split("/", 1)
    args = [
        "api",
        "graphql",
        "--hostname",
        "github.com",
        "-f",
        f"query={SINGLE_PR_GRAPHQL}",
        "-f",
        f"owner={owner}",
        "-f",
        f"repo={name}",
        "-F",
        f"number={number}",
    ]
    data = json.loads(run_gh(args))
    if data.get("errors"):
        raise CommandError(f"GraphQL errors: {data['errors']}")
    pr = data["data"]["repository"]["pullRequest"]
    if not pr:
        raise CommandError(f"PR #{number} not found in {repo}")
    return pr


def fetch_action_required_runs(repo: str) -> dict[str, list[dict[str, Any]]]:
    """Return map head_sha -> list of action_required workflow runs."""
    raw = run_gh(
        [
            "api",
            "--hostname",
            "github.com",
            f"repos/{repo}/actions/runs?status=action_required&per_page=100",
        ]
    )
    parsed = json.loads(raw)
    by_sha: dict[str, list[dict[str, Any]]] = {}
    for run in parsed.get("workflow_runs") or []:
        sha = str(run.get("head_sha") or "").lower()
        if not sha:
            continue
        by_sha.setdefault(sha, []).append(
            {
                "id": run["id"],
                "name": run.get("name") or "",
                "created_at": run.get("created_at") or "",
                "head_sha": sha,
            }
        )
    return by_sha


def fetch_pr_changed_files(repo: str, number: int) -> list[str]:
    raw = run_gh(
        [
            "api",
            "--hostname",
            "github.com",
            "--paginate",
            f"repos/{repo}/pulls/{number}/files?per_page=100",
            "--jq",
            ".[].filename",
        ]
    )
    return [line.strip() for line in raw.splitlines() if line.strip()]


def cmd_scan(args: argparse.Namespace) -> int:
    config = load_local_config(args.config)
    skip_authors = {a.lower() for a in config.get("skip_authors", list(DEFAULT_SKIP_AUTHORS))}
    trusted_fork_authors = set(config.get("trusted_fork_authors", []))
    reviewer = str(config.get("reviewer") or args.reviewer)

    open_prs = fetch_open_prs(args.repo)
    candidates = [
        pr
        for pr in open_prs
        if ((pr.get("author") or {}).get("login") or "").lower() not in skip_authors
    ]

    action_req_by_sha = fetch_action_required_runs(args.repo) if candidates else {}

    evaluated: list[dict[str, Any]] = []
    for pr in candidates:
        head_sha = str(pr.get("headRefOid") or "").lower()
        req_runs = action_req_by_sha.get(head_sha, [])
        changed_files = fetch_pr_changed_files(args.repo, int(pr["number"])) if req_runs else []
        evaluated.append(
            evaluate_pr(
                pr,
                action_required_runs=req_runs,
                changed_files=changed_files,
                trusted_fork_authors=trusted_fork_authors,
                reviewer=reviewer,
            )
        )

    evaluated.sort(key=lambda item: item["number"])
    report = {
        "repo": args.repo,
        "reviewer": reviewer,
        "scanned_at": datetime.now(timezone.utc).isoformat(),
        "open_count": len(evaluated),
        "actionable_count": sum(1 for item in evaluated if item["needs_agent"]),
        "prs": evaluated,
    }
    text = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        out_path = Path(args.output)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = out_path.with_suffix(out_path.suffix + f".tmp.{os.getpid()}")
        tmp.write_text(text, encoding="utf-8")
        tmp.replace(out_path)
    else:
        sys.stdout.write(text)
    return 0


def cmd_ensure_labels(args: argparse.Namespace) -> int:
    raw = run_gh(
        [
            "api",
            "--hostname",
            "github.com",
            "--paginate",
            f"repos/{args.repo}/labels?per_page=100",
            "--jq",
            ".[].name",
        ]
    )
    existing = {line.strip().lower() for line in raw.splitlines() if line.strip()}
    created: list[str] = []
    for name, color, description in MANAGED_LABELS:
        if name.lower() in existing:
            continue
        run_gh(
            [
                "api",
                "--hostname",
                "github.com",
                "-X",
                "POST",
                f"repos/{args.repo}/labels",
                "-f",
                f"name={name}",
                "-f",
                f"color={color}",
                "-f",
                f"description={description}",
            ]
        )
        created.append(name)
    print(json.dumps({"ok": True, "created": created}, ensure_ascii=False))
    return 0


def cmd_approve_fork_ci(args: argparse.Namespace) -> int:
    config = load_local_config(args.config)
    trusted_fork_authors = set(config.get("trusted_fork_authors", []))
    pr = fetch_single_pr(args.repo, args.pr_number)
    live_sha = str(pr.get("headRefOid") or "").lower()
    if live_sha != args.head_sha.lower():
        raise CommandError(
            f"head SHA mismatch for PR #{args.pr_number}: expected {args.head_sha}, live is {live_sha}"
        )
    if str(pr.get("state") or "").upper() != "OPEN" or pr.get("isDraft"):
        raise CommandError(f"PR #{args.pr_number} is closed or draft; refusing CI approval")

    changed_files = fetch_pr_changed_files(args.repo, args.pr_number)
    author = ((pr.get("author") or {}).get("login") or "").strip()
    safe, reasons = classify_fork_ci_safety(
        author=author,
        author_association=str(pr.get("authorAssociation") or ""),
        changed_files=changed_files,
        trusted_fork_authors=trusted_fork_authors,
    )
    if not safe and not args.force_dash_approved:
        raise CommandError(
            f"refusing automatic fork CI approval for PR #{args.pr_number}: {'; '.join(reasons)}"
        )

    runs = fetch_action_required_runs(args.repo).get(live_sha, [])
    approved_ids: list[int] = []
    for run in runs:
        run_id = int(run["id"])
        if not args.dry_run:
            run_gh(
                [
                    "api",
                    "--hostname",
                    "github.com",
                    "-X",
                    "POST",
                    f"repos/{args.repo}/actions/runs/{run_id}/approve",
                ]
            )
        approved_ids.append(run_id)
    print(
        json.dumps(
            {
                "ok": True,
                "pr": args.pr_number,
                "head_sha": live_sha,
                "dry_run": args.dry_run,
                "approved_run_ids": approved_ids,
            },
            ensure_ascii=False,
        )
    )
    return 0


def cmd_merge(args: argparse.Namespace) -> int:
    config = load_local_config(args.config)
    reviewer = str(config.get("reviewer") or args.reviewer)
    pr = fetch_single_pr(args.repo, args.pr_number)
    live_sha = str(pr.get("headRefOid") or "").lower()
    if live_sha != args.head_sha.lower():
        raise CommandError(
            f"head SHA mismatch for PR #{args.pr_number}: expected {args.head_sha}, live is {live_sha}"
        )

    evaluated = evaluate_pr(pr, reviewer=reviewer)
    elig = evaluated["merge_eligibility"]
    if not elig["eligible"]:
        raise CommandError(
            f"PR #{args.pr_number} is NOT eligible to merge: {'; '.join(elig['blockers'])}"
        )

    merge_mode = elig["merge_mode"]
    merge_cmd = [
        "pr",
        "merge",
        str(args.pr_number),
        "--repo",
        args.repo,
        "--merge",
        "--match-head-commit",
        live_sha,
    ]
    if merge_mode == "admin_fork_codeql":
        merge_cmd.append("--admin")

    if not args.dry_run:
        run_gh(merge_cmd, timeout=120)

    print(
        json.dumps(
            {
                "ok": True,
                "pr": args.pr_number,
                "head_sha": live_sha,
                "merge_mode": merge_mode,
                "dry_run": args.dry_run,
            },
            ensure_ascii=False,
        )
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="xindong/XDial automated PR review helper")
    parser.add_argument("--repo", default=DEFAULT_REPO, help="GitHub owner/repo")
    parser.add_argument("--reviewer", default=DEFAULT_REVIEWER, help="Trusted reviewer GitHub login")
    parser.add_argument("--config", default=None, help="Optional local config JSON path")
    sub = parser.add_subparsers(dest="command", required=True)

    p_scan = sub.add_parser("scan", help="Scan open non-reviewer PRs and print JSON state")
    p_scan.add_argument("--output", default=None, help="Write JSON report atomically to this path")
    p_scan.set_defaults(func=cmd_scan)

    p_labels = sub.add_parser("ensure-labels", help="Create managed review:* labels if missing")
    p_labels.set_defaults(func=cmd_ensure_labels)

    p_ci = sub.add_parser("approve-fork-ci", help="Approve action_required workflow runs for a safe fork PR")
    p_ci.add_argument("pr_number", type=int)
    p_ci.add_argument("head_sha")
    p_ci.add_argument("--force-dash-approved", action="store_true", help="Override safety check after explicit Dash approval")
    p_ci.add_argument("--dry-run", action="store_true")
    p_ci.set_defaults(func=cmd_approve_fork_ci)

    p_merge = sub.add_parser("merge", help="Verify all merge gates live and merge PR")
    p_merge.add_argument("pr_number", type=int)
    p_merge.add_argument("head_sha")
    p_merge.add_argument("--dry-run", action="store_true")
    p_merge.set_defaults(func=cmd_merge)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except RateLimitError as exc:
        print(f"rate limited: {exc}", file=sys.stderr)
        return RATE_LIMIT_EXIT
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
