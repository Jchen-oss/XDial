from __future__ import annotations

from datetime import datetime, timedelta, timezone
import importlib.util
import io
import json
from pathlib import Path
import sqlite3
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
PR_REVIEW_DIR = ROOT / "scripts/pr-review"
if str(PR_REVIEW_DIR) not in sys.path:
    sys.path.insert(0, str(PR_REVIEW_DIR))


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


cindy_script = _load_module("cindy_script", PR_REVIEW_DIR / "cindy_script.py")
scan = _load_module("xdial_pr_scan", PR_REVIEW_DIR / "scan.py")
watch = _load_module("xdial_pr_watch", PR_REVIEW_DIR / "watch.py")

SHA_A = "a" * 40
SHA_B = "b" * 40
NOW = datetime(2026, 12, 1, 12, 0, 0, tzinfo=timezone.utc)


def _all_ci_checks(
    *,
    include_codeql: bool = False,
    codeql_conclusion: str = "SUCCESS",
    fail_job: str | None = None,
    pending_job: str | None = None,
    started_at: str = "2026-12-01T11:00:00Z",
) -> list[dict]:
    nodes = []
    for name in scan.REQUIRED_CI_JOBS:
        if name == pending_job:
            nodes.append(
                {
                    "__typename": "CheckRun",
                    "name": name,
                    "status": "IN_PROGRESS",
                    "conclusion": None,
                    "startedAt": started_at,
                    "completedAt": None,
                    "checkSuite": {"workflowRun": {"workflow": {"name": "CI"}}},
                }
            )
        else:
            conclusion = "FAILURE" if name == fail_job else "SUCCESS"
            nodes.append(
                {
                    "__typename": "CheckRun",
                    "name": name,
                    "status": "COMPLETED",
                    "conclusion": conclusion,
                    "startedAt": started_at,
                    "completedAt": "2026-12-01T11:10:00Z",
                    "checkSuite": {"workflowRun": {"workflow": {"name": "CI"}}},
                }
            )
    if include_codeql:
        nodes.append(
            {
                "__typename": "CheckRun",
                "name": "CodeQL",
                "status": "COMPLETED",
                "conclusion": codeql_conclusion,
                "startedAt": started_at,
                "completedAt": "2026-12-01T11:05:00Z",
                "checkSuite": {"workflowRun": {"workflow": {"name": ""}}},
            }
        )
    return nodes


def _make_pr(
    *,
    number: int = 72,
    author: str = "colleague",
    author_association: str = "MEMBER",
    base_ref: str = "main",
    head_sha: str = SHA_A,
    is_draft: bool = False,
    from_fork: bool = True,
    mergeable: str = "MERGEABLE",
    merge_state_status: str = "CLEAN",
    labels: list[str] | None = None,
    unresolved_threads: int = 0,
    reviews: list[dict] | None = None,
    comments: list[dict] | None = None,
    checks: list[dict] | None = None,
    pushed_at: str = "2026-12-01T10:00:00Z",
) -> dict:
    threads = [{"isResolved": False, "isOutdated": False} for _ in range(unresolved_threads)]
    return {
        "number": number,
        "title": "fix(core): sample fix",
        "url": f"https://github.com/xindong/XDial/pull/{number}",
        "state": "OPEN",
        "isDraft": is_draft,
        "createdAt": "2026-11-30T00:00:00Z",
        "updatedAt": pushed_at,
        "baseRefName": base_ref,
        "headRefName": "fix/sample",
        "headRefOid": head_sha,
        "authorAssociation": author_association,
        "isCrossRepository": from_fork,
        "mergeable": mergeable,
        "mergeStateStatus": merge_state_status,
        "author": {"login": author},
        "labels": {"nodes": [{"name": lbl} for lbl in (labels or [])]},
        "reviewThreads": {"totalCount": len(threads), "nodes": threads},
        "reviews": {"nodes": reviews or []},
        "comments": {"nodes": comments or []},
        "commits": {
            "nodes": [
                {
                    "commit": {
                        "oid": head_sha,
                        "committedDate": pushed_at,
                        "pushedDate": pushed_at,
                        "statusCheckRollup": {
                            "state": "SUCCESS",
                            "contexts": {"nodes": checks if checks is not None else _all_ci_checks()},
                        },
                    }
                }
            ]
        },
    }


def _review(
    *,
    author: str = "dashhuang",
    state: str = "COMMENTED",
    commit_oid: str = SHA_A,
    body: str = "",
    submitted_at: str = "2026-12-01T11:30:00Z",
) -> dict:
    return {
        "state": state,
        "body": body,
        "submittedAt": submitted_at,
        "author": {"login": author},
        "commit": {"oid": commit_oid},
    }


class ReviewMarkerContractTests(unittest.TestCase):
    def test_accepts_only_reviewer_submitted_last_line_matching_head_and_base(self):
        marker_line = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        reviews = [
            # Spoofed by PR author -> ignored
            _review(author="attacker", state="COMMENTED", body=f"LGTM\n{marker_line}"),
            # Pending review -> ignored
            _review(author="dashhuang", state="PENDING", body=marker_line),
            # Marker embedded in middle, not last non-empty line -> ignored
            _review(author="dashhuang", state="COMMENTED", body=f"{marker_line}\nextra trailing text"),
            # Old commit -> ignored
            _review(author="dashhuang", state="COMMENTED", commit_oid=SHA_B, body=marker_line),
            # Wrong base -> ignored
            _review(
                author="dashhuang",
                state="COMMENTED",
                body=f"<!-- xdial-review head={SHA_A} base=xdial-beta kind=bug verdict=pass -->",
            ),
        ]
        self.assertIsNone(scan.parse_review_marker(reviews, head_sha=SHA_A, base_ref="main"))

        # Valid marker with trailing blank lines is accepted
        reviews.append(_review(author="dashhuang", state="APPROVED", body=f"审核通过\n\n{marker_line}\n  \n"))
        parsed = scan.parse_review_marker(reviews, head_sha=SHA_A, base_ref="main")
        self.assertIsNotNone(parsed)
        self.assertEqual(parsed.kind, "bug")
        self.assertEqual(parsed.verdict, "pass")
        self.assertEqual(parsed.review_state, "APPROVED")


class ForkCISafetyTests(unittest.TestCase):
    def test_blocks_sensitive_paths_even_for_org_members(self):
        for bad_path in (
            ".github/workflows/ci.yml",
            "./.github/workflows/ci.yml",
            "/.github/actions/package-size/action.yml",
            "Makefile",
            "scripts/build-android.py",
            "tools/helper.go",
            "go.mod",
            "third_party/sing-box/foo.go",
            "macos/project.yml",
            "android/app/build.gradle.kts",
            "macos/run.sh",
        ):
            safe, reasons = scan.classify_fork_ci_safety(
                author="alice",
                author_association="MEMBER",
                changed_files=["core/config/generator.go", bad_path],
            )
            self.assertFalse(safe, f"expected {bad_path} to be blocked")
            self.assertTrue(any("sensitive" in r for r in reasons))

    def test_blocks_untrusted_first_time_author_unless_locally_trusted(self):
        safe, reasons = scan.classify_fork_ci_safety(
            author="newcomer",
            author_association="FIRST_TIME_CONTRIBUTOR",
            changed_files=["macos/Shared/LocalSOCKSShare.swift"],
        )
        self.assertFalse(safe)
        self.assertTrue(any("untrusted" in r for r in reasons))

        safe_trusted, reasons_trusted = scan.classify_fork_ci_safety(
            author="newcomer",
            author_association="NONE",
            changed_files=["macos/Shared/LocalSOCKSShare.swift"],
            trusted_fork_authors={"newcomer"},
        )
        self.assertTrue(safe_trusted)
        self.assertEqual(reasons_trusted, [])

    def test_allows_member_with_pure_app_and_core_files(self):
        safe, reasons = scan.classify_fork_ci_safety(
            author="howardzhaoyuyao",
            author_association="MEMBER",
            changed_files=["core/config/generator.go", "core/libbox/mobile_underlay_dns.go"],
        )
        self.assertTrue(safe)
        self.assertEqual(reasons, [])


class StateMachineAndMergeGateTests(unittest.TestCase):
    def test_fork_bug_pr_uses_narrow_admin_codeql_exception_only_after_approval(self):
        marker = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        # Before Dash APPROVE review, still needs APPROVE before merge_eligibility turns eligible
        pr_unapproved = _make_pr(
            from_fork=True,
            merge_state_status="BLOCKED",
            checks=_all_ci_checks(include_codeql=False),
            reviews=[_review(state="COMMENTED", body=marker)],
        )
        ev_unapproved = scan.evaluate_pr(pr_unapproved, now=NOW)
        self.assertEqual(ev_unapproved["action"], "ready_to_merge")
        self.assertFalse(ev_unapproved["merge_eligibility"]["eligible"])

        # After Dash APPROVE review on exact head, narrow admin_fork_codeql merge is eligible
        pr_approved = _make_pr(
            from_fork=True,
            merge_state_status="BLOCKED",
            checks=_all_ci_checks(include_codeql=False),
            reviews=[_review(state="APPROVED", body=marker)],
        )
        ev_approved = scan.evaluate_pr(pr_approved, now=NOW)
        self.assertEqual(ev_approved["action"], "ready_to_merge")
        self.assertTrue(ev_approved["merge_eligibility"]["eligible"])
        self.assertEqual(ev_approved["merge_eligibility"]["merge_mode"], "admin_fork_codeql")

    def test_same_repo_pr_blocked_by_codeql_is_never_bypassed(self):
        marker = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        pr = _make_pr(
            from_fork=False,
            merge_state_status="BLOCKED",
            checks=_all_ci_checks(include_codeql=False),
            reviews=[_review(state="APPROVED", body=marker)],
        )
        ev = scan.evaluate_pr(pr, now=NOW)
        self.assertFalse(ev["merge_eligibility"]["eligible"])
        self.assertEqual(ev["action"], "blocked_merge_gate")

    def test_product_pr_requires_dash_approval_even_if_ci_green(self):
        marker_wait = f"<!-- xdial-review head={SHA_A} base=main kind=product verdict=needs_dash -->"
        pr_waiting = _make_pr(
            from_fork=True,
            merge_state_status="CLEAN",
            reviews=[_review(state="COMMENTED", body=marker_wait)],
        )
        ev_waiting = scan.evaluate_pr(pr_waiting, now=NOW)
        self.assertEqual(ev_waiting["action"], "needs_dash")
        self.assertFalse(ev_waiting["needs_agent"])
        self.assertFalse(ev_waiting["merge_eligibility"]["eligible"])

        # Once Dash approves on GitHub, scanner wakes agent to finalize and merge
        pr_approved = _make_pr(
            from_fork=True,
            merge_state_status="CLEAN",
            reviews=[
                _review(state="COMMENTED", body=marker_wait, submitted_at="2026-12-01T11:00:00Z"),
                _review(state="APPROVED", body="LGTM", submitted_at="2026-12-01T11:45:00Z"),
            ],
        )
        ev_approved = scan.evaluate_pr(pr_approved, now=NOW)
        self.assertEqual(ev_approved["action"], "needs_post_approval_finalize")
        self.assertTrue(ev_approved["needs_agent"])

    def test_hold_label_and_unresolved_threads_and_non_main_base_block_merge(self):
        marker = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        ev_hold = scan.evaluate_pr(
            _make_pr(labels=["on-hold"], reviews=[_review(state="APPROVED", body=marker)]),
            now=NOW,
        )
        self.assertEqual(ev_hold["action"], "on_hold")
        self.assertFalse(ev_hold["needs_agent"])
        self.assertFalse(ev_hold["merge_eligibility"]["eligible"])

        ev_threads = scan.evaluate_pr(
            _make_pr(unresolved_threads=1, reviews=[_review(state="APPROVED", body=marker)]),
            now=NOW,
        )
        self.assertEqual(ev_threads["action"], "waiting_author")
        self.assertFalse(ev_threads["merge_eligibility"]["eligible"])

        marker_beta = f"<!-- xdial-review head={SHA_A} base=xdial-beta kind=bug verdict=pass -->"
        ev_beta = scan.evaluate_pr(
            _make_pr(base_ref="xdial-beta", reviews=[_review(state="APPROVED", body=marker_beta)]),
            now=NOW,
        )
        self.assertEqual(ev_beta["action"], "needs_dash")
        self.assertFalse(ev_beta["merge_eligibility"]["eligible"])

    def test_sla_alerts_trigger_after_48h_dash_and_7d_14d_author(self):
        t_49h_ago = (NOW - timedelta(hours=49)).isoformat().replace("+00:00", "Z")
        marker_dash = f"<!-- xdial-review head={SHA_A} base=main kind=product verdict=needs_dash -->"
        ev_dash = scan.evaluate_pr(
            _make_pr(reviews=[_review(state="COMMENTED", body=marker_dash, submitted_at=t_49h_ago)]),
            now=NOW,
        )
        self.assertEqual([a["kind"] for a in ev_dash["sla_alerts"]], ["dash_sla_48h"])
        self.assertTrue(ev_dash["needs_agent"])

        t_8d_ago = (NOW - timedelta(days=8)).isoformat().replace("+00:00", "Z")
        marker_cr = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=changes_requested -->"
        ev_8d = scan.evaluate_pr(
            _make_pr(reviews=[_review(state="CHANGES_REQUESTED", body=marker_cr, submitted_at=t_8d_ago)]),
            now=NOW,
        )
        self.assertEqual([a["kind"] for a in ev_8d["sla_alerts"]], ["author_sla_7d"])
        self.assertTrue(ev_8d["needs_agent"])

        t_15d_ago = (NOW - timedelta(days=15)).isoformat().replace("+00:00", "Z")
        ev_15d = scan.evaluate_pr(
            _make_pr(reviews=[_review(state="CHANGES_REQUESTED", body=marker_cr, submitted_at=t_15d_ago)]),
            now=NOW,
        )
        self.assertEqual([a["kind"] for a in ev_15d["sla_alerts"]], ["author_sla_14d"])
        self.assertTrue(ev_15d["needs_agent"])

    def test_obsolete_or_non_missing_action_required_run_does_not_block_running_ci(self):
        pr = _make_pr(
            number=65,
            author="BarneyZhaoooo",
            author_association="FIRST_TIME_CONTRIBUTOR",
            checks=_all_ci_checks(pending_job="Go (lint + vet + test)", started_at="2026-12-01T11:55:00Z"),
        )
        ev = scan.evaluate_pr(
            pr,
            action_required_runs=[
                {"id": 45125351515, "name": "Claude PR Review", "created_at": "2026-11-23T06:37:26Z"}
            ],
            changed_files=["macos/Shared/LocalSOCKSShare.swift"],
            now=NOW,
        )
        self.assertEqual(ev["action"], "waiting_ci")
        self.assertFalse(ev["needs_agent"])
        self.assertEqual(ev["sla_alerts"], [])


class WatchDispatcherTests(unittest.TestCase):
    def test_dedup_and_reuse_session_and_cleanup_closed(self):
        # Mock Cindy script protocol host responding to two dispatches.
        host_frames = [
            {"protocol": "cindy-script/1", "type": "start", "context": {}},
            {
                "protocol": "cindy-script/1",
                "type": "call_result",
                "id": "py-1",
                "ok": True,
                "result": {"target_session_id": "sess-72"},
            },
            {
                "protocol": "cindy-script/1",
                "type": "call_result",
                "id": "py-2",
                "ok": True,
                "result": {"target_session_id": "sess-72"},
            },
        ]
        reader = io.StringIO("\n".join(json.dumps(f) for f in host_frames) + "\n")
        writer = io.StringIO()
        client = cindy_script.DuplexClient(reader=reader, writer=writer)

        item_v1 = scan.evaluate_pr(_make_pr(number=72), now=NOW)
        self.assertTrue(item_v1["needs_agent"])
        report_v1 = {"scanned_at": NOW.isoformat(), "prs": [item_v1]}

        with sqlite3.connect(":memory:") as db:
            # First run dispatches new session
            r1 = watch.process_report(db, client, report_v1, ROOT)
            self.assertEqual(r1["dispatched"], [72])

            # Identical fingerprint is skipped (0 dispatch)
            r2 = watch.process_report(db, client, report_v1, ROOT)
            self.assertEqual(r2["dispatched"], [])
            self.assertEqual(r2["skipped"], 1)

            # New commit reuses the same session_id
            item_v2 = scan.evaluate_pr(_make_pr(number=72, head_sha=SHA_B), now=NOW)
            r3 = watch.process_report(db, client, {"scanned_at": NOW.isoformat(), "prs": [item_v2]}, ROOT)
            self.assertEqual(r3["dispatched"], [72])

            # Closed PR is pruned without dispatching
            r4 = watch.process_report(db, client, {"scanned_at": NOW.isoformat(), "prs": []}, ROOT)
            self.assertEqual(r4["cleaned_closed"], [72])

        sent = [json.loads(line) for line in writer.getvalue().splitlines() if line.strip()]
        self.assertEqual(len(sent), 2)
        self.assertEqual(sent[0]["params"]["title"], "XDial PR #72 审核")
        self.assertNotIn("target_session_id", sent[0]["params"])
        self.assertEqual(sent[1]["params"]["target_session_id"], "sess-72")


if __name__ == "__main__":
    unittest.main()
