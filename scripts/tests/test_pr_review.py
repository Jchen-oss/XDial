from __future__ import annotations

import argparse
from datetime import datetime, timedelta, timezone
import importlib.util
import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
from unittest import TestCase, main as unittest_main, mock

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
BASE_SHA = "c" * 40
NOW = datetime(2026, 12, 1, 12, 0, 0, tzinfo=timezone.utc)


def _xdial_main_rules(
    *,
    required_approvals: int = 0,
    extra_unattributed: bool = True,
    require_code_owners: bool = False,
    dismiss_stale: bool = False,
    include_code_scanning: bool = True,
    include_code_quality: bool = True,
    extra_rules: list[dict] | None = None,
) -> list[dict]:
    rules: list[dict] = [
        {"type": "repository_name", "parameters": {"pattern": "^[a-z0-9-]+$"}},
        {"type": "deletion"},
        {"type": "non_fast_forward"},
        {
            "type": "pull_request",
            "parameters": {
                "required_approving_review_count": required_approvals,
                "dismiss_stale_reviews_on_push": dismiss_stale,
                "required_reviewers": [],
                "require_code_owner_review": require_code_owners,
                "require_last_push_approval": False,
                "required_review_thread_resolution": True,
                "require_extra_approval_for_unattributed_changes": extra_unattributed,
                "allowed_merge_methods": ["merge", "squash", "rebase"],
            },
        },
    ]
    if include_code_scanning:
        rules.append(
            {
                "type": "code_scanning",
                "parameters": {
                    "code_scanning_tools": [
                        {
                            "tool": "CodeQL",
                            "security_alerts_threshold": "medium_or_higher",
                            "alerts_threshold": "errors_and_warnings",
                        }
                    ]
                },
            }
        )
    if include_code_quality:
        rules.append({"type": "code_quality", "parameters": {"severity": "warnings"}})
    if extra_rules:
        rules.extend(extra_rules)
    return rules


def _all_ci_checks(
    *,
    include_codeql: bool = False,
    codeql_conclusion: str = "SUCCESS",
    fail_job: str | None = None,
    pending_job: str | None = None,
    started_at: str | None = "2026-12-01T11:00:00Z",
    suite_created_at: str | None = "2026-12-01T11:00:00Z",
) -> list[dict]:
    nodes = []
    for name in scan.REQUIRED_CI_JOBS:
        if name == pending_job:
            nodes.append(
                {
                    "__typename": "CheckRun",
                    "name": name,
                    "status": "QUEUED" if started_at is None else "IN_PROGRESS",
                    "conclusion": None,
                    "startedAt": started_at,
                    "completedAt": None,
                    "checkSuite": {
                        "createdAt": suite_created_at,
                        "workflowRun": {"workflow": {"name": "CI"}},
                    },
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
                    "startedAt": "2026-12-01T11:00:00Z",
                    "completedAt": "2026-12-01T11:10:00Z",
                    "checkSuite": {
                        "createdAt": "2026-12-01T11:00:00Z",
                        "workflowRun": {"workflow": {"name": "CI"}},
                    },
                }
            )
    if include_codeql:
        nodes.append(
            {
                "__typename": "CheckRun",
                "name": "CodeQL",
                "status": "COMPLETED",
                "conclusion": codeql_conclusion,
                "startedAt": "2026-12-01T11:00:00Z",
                "completedAt": "2026-12-01T11:05:00Z",
                "checkSuite": {"createdAt": "2026-12-01T11:00:00Z", "workflowRun": None},
            }
        )
    return nodes


def _make_pr(
    *,
    number: int = 72,
    author: str = "colleague",
    author_association: str = "MEMBER",
    base_ref: str = "main",
    base_ref_oid: str = BASE_SHA,
    base_branch_head_oid: str = BASE_SHA,
    head_sha: str = SHA_A,
    is_draft: bool = False,
    from_fork: bool = True,
    mergeable: str = "MERGEABLE",
    merge_state_status: str = "CLEAN",
    review_decision: str | None = None,
    labels: list[str] | None = None,
    labels_has_next: bool = False,
    unresolved_threads: int = 0,
    threads_total_count: int | None = None,
    threads_has_next: bool = False,
    reviews: list[dict] | None = None,
    reviews_has_next: bool = False,
    comments: list[dict] | None = None,
    checks: list[dict] | None = None,
    checks_has_next: bool = False,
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
        "baseRefOid": base_ref_oid,
        "baseRef": {"target": {"oid": base_branch_head_oid}},
        "headRefName": "fix/sample",
        "headRefOid": head_sha,
        "additions": 42,
        "deletions": 7,
        "changedFiles": 2,
        "authorAssociation": author_association,
        "isCrossRepository": from_fork,
        "mergeable": mergeable,
        "mergeStateStatus": merge_state_status,
        "reviewDecision": review_decision,
        "author": {"login": author},
        "labels": {
            "pageInfo": {"hasNextPage": labels_has_next, "endCursor": None},
            "nodes": [{"name": lbl} for lbl in (labels or [])],
        },
        "reviewThreads": {
            "totalCount": len(threads) if threads_total_count is None else threads_total_count,
            "pageInfo": {"hasNextPage": threads_has_next, "endCursor": None},
            "nodes": threads,
        },
        "reviews": {
            "pageInfo": {"hasNextPage": reviews_has_next, "endCursor": None},
            "nodes": reviews or [],
        },
        "comments": {
            "pageInfo": {"hasNextPage": False, "endCursor": None},
            "nodes": comments or [],
        },
        "commits": {
            "nodes": [
                {
                    "commit": {
                        "oid": head_sha,
                        "committedDate": pushed_at,
                        "pushedDate": pushed_at,
                        "statusCheckRollup": {
                            "state": "SUCCESS",
                            "contexts": {
                                "pageInfo": {"hasNextPage": checks_has_next, "endCursor": None},
                                "nodes": checks if checks is not None else _all_ci_checks(),
                            },
                        },
                    }
                }
            ]
        },
    }


def _review(
    *,
    author: str = "dashhuang",
    author_association: str = "MEMBER",
    state: str = "COMMENTED",
    commit_oid: str = SHA_A,
    body: str = "",
    submitted_at: str = "2026-12-01T11:30:00Z",
) -> dict:
    return {
        "state": state,
        "body": body,
        "submittedAt": submitted_at,
        "authorAssociation": author_association,
        "author": {"login": author},
        "commit": {"oid": commit_oid},
    }


class ReviewMarkerContractTests(TestCase):
    def test_accepts_only_reviewer_submitted_last_line_matching_head_and_base(self):
        marker_line = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        reviews = [
            _review(author="attacker", state="COMMENTED", body=f"LGTM\n{marker_line}"),
            _review(author="dashhuang", state="PENDING", body=marker_line),
            _review(author="dashhuang", state="COMMENTED", body=f"{marker_line}\nextra trailing text"),
            _review(author="dashhuang", state="COMMENTED", commit_oid=SHA_B, body=marker_line),
            _review(
                author="dashhuang",
                state="COMMENTED",
                body=f"<!-- xdial-review head={SHA_A} base=xdial-beta kind=bug verdict=pass -->",
            ),
        ]
        self.assertIsNone(scan.parse_review_marker(reviews, head_sha=SHA_A, base_ref="main"))

        reviews.append(_review(author="dashhuang", state="APPROVED", body=f"审核通过\n\n{marker_line}\n  \n"))
        parsed = scan.parse_review_marker(reviews, head_sha=SHA_A, base_ref="main")
        self.assertIsNotNone(parsed)
        self.assertEqual(parsed.kind, "bug")
        self.assertEqual(parsed.verdict, "pass")
        self.assertEqual(parsed.review_state, "APPROVED")


class ForkCISafetyTests(TestCase):
    def test_blocks_sensitive_paths_including_case_variants_even_for_org_members(self):
        for bad_path in (
            ".github/workflows/ci.yml",
            "./.github/workflows/ci.yml",
            "/.github/actions/package-size/action.yml",
            ".GITHUB/workflows/ci.yml",
            "Makefile",
            "makefile",
            "scripts/build-android.py",
            "tools/helper.go",
            "go.mod",
            "Go.Mod",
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

    def test_rename_from_sensitive_path_and_truncated_file_list_are_blocked(self):
        paths = scan.extract_changed_paths(
            [
                {"filename": "docs/old-build.txt", "previous_filename": "Makefile"},
                {"filename": "core/config/generator.go"},
            ]
        )
        self.assertIn("Makefile", paths)
        self.assertIn("docs/old-build.txt", paths)
        safe, reasons = scan.classify_fork_ci_safety(
            author="alice",
            author_association="MEMBER",
            changed_files=paths,
        )
        self.assertFalse(safe)
        self.assertTrue(any("Makefile" in r for r in reasons))

        safe_trunc, reasons_trunc = scan.classify_fork_ci_safety(
            author="alice",
            author_association="MEMBER",
            changed_files=["core/config/generator.go"],
            files_truncated=True,
        )
        self.assertFalse(safe_trunc)
        self.assertTrue(any("truncated" in r for r in reasons_trunc))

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


class StateMachineAndMergeGateTests(TestCase):
    def test_fork_bug_pr_uses_narrow_admin_codeql_exception_only_when_all_rules_verified(self):
        marker = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        rules = _xdial_main_rules()

        pr_unapproved = _make_pr(
            from_fork=True,
            merge_state_status="BLOCKED",
            checks=_all_ci_checks(include_codeql=False),
            reviews=[_review(state="COMMENTED", body=marker)],
        )
        ev_unapproved = scan.evaluate_pr(
            pr_unapproved,
            branch_rules=rules,
            classic_branch_protection=False,
            now=NOW,
        )
        self.assertEqual(ev_unapproved["action"], "ready_to_merge")
        self.assertTrue(ev_unapproved["merge_eligibility"]["needs_approval_only"])
        self.assertFalse(ev_unapproved["merge_eligibility"]["eligible"])

        pr_approved = _make_pr(
            from_fork=True,
            merge_state_status="BLOCKED",
            checks=_all_ci_checks(include_codeql=False),
            reviews=[_review(state="APPROVED", body=marker)],
        )
        ev_approved = scan.evaluate_pr(
            pr_approved,
            branch_rules=rules,
            classic_branch_protection=False,
            now=NOW,
        )
        self.assertEqual(ev_approved["action"], "ready_to_merge")
        self.assertTrue(ev_approved["merge_eligibility"]["eligible"])
        self.assertEqual(ev_approved["merge_eligibility"]["merge_mode"], "admin_fork_codeql")

    def test_admin_fork_codeql_fails_closed_when_rules_missing_or_any_other_rule_unsatisfied(self):
        marker = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        base_pr = _make_pr(
            from_fork=True,
            merge_state_status="BLOCKED",
            checks=_all_ci_checks(include_codeql=False),
            reviews=[_review(state="APPROVED", body=marker)],
        )

        # 1. Missing branch rules -> fail closed
        ev_no_rules = scan.evaluate_pr(base_pr, branch_rules=None, classic_branch_protection=False, now=NOW)
        self.assertFalse(ev_no_rules["merge_eligibility"]["eligible"])
        self.assertEqual(ev_no_rules["action"], "blocked_merge_gate")

        # 2. Classic branch protection enabled or unknown -> fail closed
        for classic in (True, None):
            ev_classic = scan.evaluate_pr(
                base_pr,
                branch_rules=_xdial_main_rules(),
                classic_branch_protection=classic,
                now=NOW,
            )
            self.assertFalse(ev_classic["merge_eligibility"]["eligible"])

        # 3. No CodeQL / code_quality rule on base -> BLOCKED must be something else -> fail closed
        ev_no_cq = scan.evaluate_pr(
            base_pr,
            branch_rules=_xdial_main_rules(include_code_scanning=False, include_code_quality=False),
            classic_branch_protection=False,
            now=NOW,
        )
        self.assertFalse(ev_no_cq["merge_eligibility"]["eligible"])

        # 4. Unpassed required status check in ruleset -> fail closed
        ev_req_check = scan.evaluate_pr(
            base_pr,
            branch_rules=_xdial_main_rules(
                extra_rules=[
                    {
                        "type": "required_status_checks",
                        "parameters": {
                            "strict_required_status_checks_policy": False,
                            "required_status_checks": [{"context": "Extra Security Gate"}],
                        },
                    }
                ]
            ),
            classic_branch_protection=False,
            now=NOW,
        )
        self.assertFalse(ev_req_check["merge_eligibility"]["eligible"])
        self.assertTrue(any("Extra Security Gate" in b for b in ev_req_check["merge_eligibility"]["blockers"]))

        # 5. Strict required status checks must prove base ancestry (behind_by == 0), not equal baseRefOid
        strict_rules = _xdial_main_rules(
            extra_rules=[
                {
                    "type": "required_status_checks",
                    "parameters": {
                        "strict_required_status_checks_policy": True,
                        "required_status_checks": [{"context": "Go (lint + vet + test)"}],
                    },
                }
            ]
        )
        # Even when baseRefOid == baseRef.target.oid, behind_by=None or behind_by>0 MUST fail closed
        for behind in (None, 2):
            ev_strict = scan.evaluate_pr(
                base_pr,
                branch_rules=strict_rules,
                classic_branch_protection=False,
                base_behind_by=behind,
                now=NOW,
            )
            self.assertFalse(ev_strict["merge_eligibility"]["eligible"], f"expected behind_by={behind} to fail closed")
        # Only behind_by == 0 proves base tip is an ancestor of head_sha
        ev_strict_ok = scan.evaluate_pr(
            base_pr,
            branch_rules=strict_rules,
            classic_branch_protection=False,
            base_behind_by=0,
            now=NOW,
        )
        self.assertTrue(ev_strict_ok["merge_eligibility"]["eligible"])
        self.assertEqual(ev_strict_ok["merge_eligibility"]["merge_mode"], "admin_fork_codeql")

        # 6. Extra approval count (1 + 1 unattributed = 2) not met by 1 approval or outside NONE user
        pr_outside_approver = _make_pr(
            from_fork=True,
            merge_state_status="BLOCKED",
            checks=_all_ci_checks(include_codeql=False),
            reviews=[
                _review(author="dashhuang", author_association="MEMBER", state="APPROVED", body=marker),
                _review(author="stranger", author_association="NONE", state="APPROVED", body="LGTM"),
            ],
        )
        ev_two_needed = scan.evaluate_pr(
            pr_outside_approver,
            branch_rules=_xdial_main_rules(required_approvals=1, extra_unattributed=True),
            classic_branch_protection=False,
            now=NOW,
        )
        self.assertFalse(ev_two_needed["merge_eligibility"]["eligible"])

        # 7. Unsupported branch rule (e.g. required_signatures) -> fail closed even for unapproved bug PR
        ev_sig = scan.evaluate_pr(
            _make_pr(
                from_fork=True,
                merge_state_status="BLOCKED",
                checks=_all_ci_checks(include_codeql=False),
                reviews=[_review(state="COMMENTED", body=marker)],
            ),
            branch_rules=_xdial_main_rules(extra_rules=[{"type": "required_signatures"}]),
            classic_branch_protection=False,
            now=NOW,
        )
        self.assertFalse(ev_sig["merge_eligibility"]["needs_approval_only"])
        self.assertEqual(ev_sig["action"], "blocked_merge_gate")

        # 8. Active CHANGES_REQUESTED from another maintainer -> fail closed
        pr_other_cr = _make_pr(
            from_fork=True,
            merge_state_status="BLOCKED",
            checks=_all_ci_checks(include_codeql=False),
            reviews=[
                _review(author="dashhuang", author_association="MEMBER", state="APPROVED", body=marker),
                _review(author="maintainer2", author_association="MEMBER", state="CHANGES_REQUESTED", body="Fix X"),
            ],
        )
        ev_cr = scan.evaluate_pr(
            pr_other_cr,
            branch_rules=_xdial_main_rules(),
            classic_branch_protection=False,
            now=NOW,
        )
        self.assertFalse(ev_cr["merge_eligibility"]["eligible"])
        self.assertTrue(any("CHANGES_REQUESTED" in b for b in ev_cr["merge_eligibility"]["blockers"]))

        # 9. Non-CodeQL code_scanning tool -> fail closed
        ev_semgrep = scan.evaluate_pr(
            base_pr,
            branch_rules=_xdial_main_rules(
                include_code_scanning=False,
                extra_rules=[
                    {
                        "type": "code_scanning",
                        "parameters": {"code_scanning_tools": [{"tool": "Semgrep"}]},
                    }
                ],
            ),
            classic_branch_protection=False,
            now=NOW,
        )
        self.assertFalse(ev_semgrep["merge_eligibility"]["eligible"])

    def test_same_repo_pr_blocked_by_codeql_is_never_bypassed(self):
        marker = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        pr = _make_pr(
            from_fork=False,
            merge_state_status="BLOCKED",
            checks=_all_ci_checks(include_codeql=False),
            reviews=[_review(state="APPROVED", body=marker)],
        )
        ev = scan.evaluate_pr(
            pr,
            branch_rules=_xdial_main_rules(),
            classic_branch_protection=False,
            now=NOW,
        )
        self.assertFalse(ev["merge_eligibility"]["eligible"])
        self.assertEqual(ev["action"], "blocked_merge_gate")

    def test_truncated_collections_block_merge_even_when_first_page_looks_clean(self):
        marker = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        cases = [
            ("reviewThreads", _make_pr(threads_total_count=105, reviews=[_review(state="APPROVED", body=marker)])),
            ("labels", _make_pr(labels_has_next=True, reviews=[_review(state="APPROVED", body=marker)])),
            ("reviews", _make_pr(reviews_has_next=True, reviews=[_review(state="APPROVED", body=marker)])),
            (
                "statusCheckRollup.contexts",
                _make_pr(checks_has_next=True, reviews=[_review(state="APPROVED", body=marker)]),
            ),
        ]
        for field, pr in cases:
            ev = scan.evaluate_pr(
                pr,
                branch_rules=_xdial_main_rules(),
                classic_branch_protection=False,
                now=NOW,
            )
            self.assertIn(field, ev["truncated_fields"])
            self.assertFalse(ev["merge_eligibility"]["eligible"], f"expected truncation of {field} to block merge")
            self.assertEqual(ev["action"], "blocked_merge_gate")

    def test_hydrate_pr_connections_paginates_all_collections(self):
        pr = _make_pr(
            number=99,
            labels=["review:bug"],
            labels_has_next=True,
            threads_total_count=2,
            threads_has_next=True,
            reviews=[_review(state="COMMENTED", body="first")],
            reviews_has_next=True,
            checks=_all_ci_checks(),
            checks_has_next=True,
        )
        pr["labels"]["pageInfo"]["endCursor"] = "cur-lbl"
        pr["reviewThreads"]["nodes"] = [{"isResolved": True, "isOutdated": False}]
        pr["reviewThreads"]["pageInfo"]["endCursor"] = "cur-thr"
        pr["reviews"]["pageInfo"]["endCursor"] = "cur-rev"
        pr["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["contexts"]["pageInfo"]["endCursor"] = "cur-chk"

        def fake_graphql(query: str, variables: dict, timeout: int = 90):
            if "labels(" in query:
                return {
                    "repository": {
                        "pullRequest": {
                            "labels": {
                                "pageInfo": {"hasNextPage": False, "endCursor": None},
                                "nodes": [{"name": "on-hold"}],
                            }
                        }
                    }
                }
            if "reviewThreads(" in query:
                return {
                    "repository": {
                        "pullRequest": {
                            "reviewThreads": {
                                "totalCount": 2,
                                "pageInfo": {"hasNextPage": False, "endCursor": None},
                                "nodes": [{"isResolved": False, "isOutdated": False}],
                            }
                        }
                    }
                }
            if "reviews(" in query:
                return {
                    "repository": {
                        "pullRequest": {
                            "reviews": {
                                "pageInfo": {"hasNextPage": False, "endCursor": None},
                                "nodes": [_review(state="APPROVED", body="second")],
                            }
                        }
                    }
                }
            if "object(oid:" in query:
                return {
                    "repository": {
                        "object": {
                            "statusCheckRollup": {
                                "contexts": {
                                    "pageInfo": {"hasNextPage": False, "endCursor": None},
                                    "nodes": [
                                        {
                                            "__typename": "CheckRun",
                                            "name": "Extra Check",
                                            "status": "COMPLETED",
                                            "conclusion": "FAILURE",
                                            "startedAt": "2026-12-01T11:00:00Z",
                                            "completedAt": "2026-12-01T11:10:00Z",
                                            "checkSuite": {"createdAt": "2026-12-01T11:00:00Z", "workflowRun": None},
                                        }
                                    ],
                                }
                            }
                        }
                    }
                }
            raise AssertionError(f"unexpected query: {query}")

        with mock.patch.object(scan, "run_graphql", side_effect=fake_graphql):
            hydrated = scan.hydrate_pr_connections("xindong/XDial", pr)

        self.assertEqual(scan.detect_pr_truncation(hydrated), [])
        ev = scan.evaluate_pr(hydrated, now=NOW)
        self.assertIn("on-hold", ev["labels"])
        self.assertEqual(ev["unresolved_threads"], 1)
        self.assertTrue(any("Extra Check" in f for f in ev["checks"]["failed_checks"]))

    def test_distinct_workflows_with_same_check_name_do_not_clobber_failures(self):
        checks = _all_ci_checks() + [
            {
                "__typename": "CheckRun",
                "name": "Analyze (go)",
                "status": "COMPLETED",
                "conclusion": "FAILURE",
                "startedAt": "2026-12-01T11:00:00Z",
                "completedAt": "2026-12-01T11:05:00Z",
                "checkSuite": {
                    "createdAt": "2026-12-01T11:00:00Z",
                    "workflowRun": {"workflow": {"name": "CodeQL - Code Quality"}},
                },
            },
            {
                "__typename": "CheckRun",
                "name": "Analyze (go)",
                "status": "COMPLETED",
                "conclusion": "SUCCESS",
                "startedAt": "2026-12-01T11:00:00Z",
                "completedAt": "2026-12-01T11:06:00Z",
                "checkSuite": {
                    "createdAt": "2026-12-01T11:00:00Z",
                    "workflowRun": {"workflow": {"name": "CodeQL"}},
                },
            },
        ]
        summary = scan.summarize_checks(_make_pr(checks=checks))
        self.assertFalse(summary["all_required_green"])
        self.assertTrue(any("CodeQL - Code Quality/Analyze (go)" in f for f in summary["failed_checks"]))

    def test_final_review_waits_silently_until_author_clears_ci_threads_conflicts_and_bots(self):
        t_70m_ago = (NOW - timedelta(minutes=70)).isoformat().replace("+00:00", "Z")
        t_20m_ago = (NOW - timedelta(minutes=20)).isoformat().replace("+00:00", "Z")
        greptile_done = {"author": {"login": "greptile-apps[bot]"}, "body": f"Reviewed {SHA_A}"}
        codex_done = {
            "author": {"login": "chatgpt-codex-connector[bot]"},
            "body": f'{{"commit_sha":"{SHA_A}","status":"completed"}}',
        }

        cases = [
            ("failed CI", dict(checks=_all_ci_checks(fail_job="Go (lint + vet + test)")), "blocked_ci_failed"),
            ("unresolved threads", dict(unresolved_threads=2), "waiting_author"),
            (
                "pending CI",
                dict(checks=_all_ci_checks(pending_job="Go (lint + vet + test)", started_at="2026-12-01T11:55:00Z")),
                "waiting_ci",
            ),
            ("conflict", dict(mergeable="CONFLICTING"), "blocked_conflict"),
            ("bots still running", dict(pushed_at=t_20m_ago, comments=[greptile_done]), "waiting_bots"),
        ]
        for label, kwargs, expected in cases:
            with self.subTest(label):
                ev = scan.evaluate_pr(_make_pr(**kwargs), now=NOW)
                self.assertEqual(ev["action"], expected)
                self.assertFalse(ev["needs_agent"])
                self.assertEqual(ev["sla_alerts"], [])

        # Everything cleared and both bots done on a fresh head -> final review dispatched.
        ev_ready = scan.evaluate_pr(
            _make_pr(pushed_at=t_20m_ago, comments=[greptile_done, codex_done]), now=NOW
        )
        self.assertEqual(ev_ready["action"], "needs_review")
        self.assertTrue(ev_ready["needs_agent"])

        # An offline bot never blocks forever: after 60 minutes the final review proceeds.
        ev_bot_timeout = scan.evaluate_pr(_make_pr(pushed_at=t_70m_ago, comments=[greptile_done]), now=NOW)
        self.assertEqual(ev_bot_timeout["action"], "needs_review")

        # Waiting on the author past 7 days triggers the one-off reminder.
        t_8d_ago = (NOW - timedelta(days=8)).isoformat().replace("+00:00", "Z")
        ev_stale = scan.evaluate_pr(
            _make_pr(pushed_at=t_8d_ago, checks=_all_ci_checks(fail_job="Go (lint + vet + test)")), now=NOW
        )
        self.assertEqual([a["kind"] for a in ev_stale["sla_alerts"]], ["author_sla_7d"])
        self.assertTrue(ev_stale["needs_agent"])
        self.assertFalse(ev_stale["retryable"])

    def test_product_needs_dash_and_approval_wait_for_ci(self):

        # 2. Product PR waiting on Dash while CI is still running stays in needs_dash (with 48h SLA)
        t_49h_ago = (NOW - timedelta(hours=49)).isoformat().replace("+00:00", "Z")
        marker_wait = f"<!-- xdial-review head={SHA_A} base=main kind=product verdict=needs_dash -->"
        pr_product_pending = _make_pr(
            checks=_all_ci_checks(pending_job="Go (lint + vet + test)", started_at="2026-12-01T11:55:00Z"),
            reviews=[_review(state="COMMENTED", body=marker_wait, submitted_at=t_49h_ago)],
        )
        ev_product = scan.evaluate_pr(pr_product_pending, now=NOW)
        self.assertEqual(ev_product["action"], "needs_dash")
        self.assertEqual([a["kind"] for a in ev_product["sla_alerts"]], ["dash_sla_48h"])
        self.assertTrue(ev_product["needs_agent"])

        # 3. Once Dash approves while CI is still running, PR waits for CI (does not merge prematurely)
        pr_approved_pending = _make_pr(
            checks=_all_ci_checks(pending_job="Go (lint + vet + test)", started_at="2026-12-01T11:55:00Z"),
            reviews=[
                _review(state="COMMENTED", body=marker_wait, submitted_at="2026-12-01T11:00:00Z"),
                _review(state="APPROVED", body="LGTM", submitted_at="2026-12-01T11:50:00Z"),
            ],
        )
        ev_approved_pending = scan.evaluate_pr(pr_approved_pending, now=NOW)
        self.assertEqual(ev_approved_pending["action"], "waiting_ci")
        self.assertFalse(ev_approved_pending["needs_agent"])
        self.assertFalse(ev_approved_pending["merge_eligibility"]["eligible"])

    def test_missing_or_queued_ci_without_started_at_triggers_ci_pending_stale(self):
        marker_pass = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        t_45m_ago = (NOW - timedelta(minutes=45)).isoformat().replace("+00:00", "Z")
        t_5m_ago = (NOW - timedelta(minutes=5)).isoformat().replace("+00:00", "Z")

        # 1. Completely missing required CI jobs -> falls back to pushed_at -> triggers ci_pending_stale
        pr_missing = _make_pr(
            checks=[],
            pushed_at=t_45m_ago,
            reviews=[_review(state="APPROVED", body=marker_pass)],
        )
        ev_missing = scan.evaluate_pr(pr_missing, now=NOW)
        self.assertEqual(ev_missing["action"], "waiting_ci")
        self.assertEqual([a["kind"] for a in ev_missing["sla_alerts"]], ["ci_pending_stale"])
        self.assertTrue(ev_missing["needs_agent"])

        # 2. Queued check with startedAt=None and no suite timestamp -> falls back to pushed_at
        pr_queued_no_ts = _make_pr(
            checks=_all_ci_checks(pending_job="Go (lint + vet + test)", started_at=None, suite_created_at=None),
            pushed_at=t_45m_ago,
            reviews=[_review(state="APPROVED", body=marker_pass)],
        )
        ev_queued_no_ts = scan.evaluate_pr(pr_queued_no_ts, now=NOW)
        self.assertEqual([a["kind"] for a in ev_queued_no_ts["sla_alerts"]], ["ci_pending_stale"])
        self.assertTrue(ev_queued_no_ts["needs_agent"])

        # 3. Freshly queued fork check uses checkSuite.createdAt (5m ago) rather than 8d-old pushed_at
        t_8d_ago = (NOW - timedelta(days=8)).isoformat().replace("+00:00", "Z")
        pr_fresh_queued = _make_pr(
            checks=_all_ci_checks(pending_job="Go (lint + vet + test)", started_at=None, suite_created_at=t_5m_ago),
            pushed_at=t_8d_ago,
            reviews=[_review(state="APPROVED", body=marker_pass)],
        )
        ev_fresh = scan.evaluate_pr(pr_fresh_queued, now=NOW)
        self.assertEqual(ev_fresh["action"], "waiting_ci")
        self.assertEqual(ev_fresh["sla_alerts"], [])
        self.assertFalse(ev_fresh["needs_agent"])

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

    def test_final_review_requires_new_approval_after_needs_dash(self):
        cases = (
            ("2026-12-01T11:20:00Z", "2026-12-01T11:30:00Z", False),
            ("2026-12-01T11:30:00Z", "2026-12-01T11:30:00Z", False),
            ("", "2026-12-01T11:30:00Z", False),
            ("2026-12-01T11:45:00Z", "", False),
            ("2026-12-01T11:45:00Z", "2026-12-01T11:30:00Z", True),
        )
        for kind in ("bug", "product"):
            marker = f"<!-- xdial-review head={SHA_A} base=main kind={kind} verdict=needs_dash -->"
            for approved_at, escalated_at, authorized in cases:
                with self.subTest(kind=kind, approved_at=approved_at, escalated_at=escalated_at):
                    result = scan.evaluate_pr(
                        _make_pr(reviews=[
                            _review(state="APPROVED", submitted_at=approved_at),
                            _review(state="COMMENTED", body=marker, submitted_at=escalated_at),
                        ]),
                        now=NOW,
                    )
                    self.assertEqual(result["dash_approved_on_head"], authorized)
                    expected_action = "needs_post_approval_finalize" if authorized else "needs_dash"
                    self.assertEqual(result["action"], expected_action)
                    self.assertEqual(result["needs_agent"], authorized)
                    self.assertFalse(result["merge_eligibility"]["eligible"])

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
        self.assertFalse(ev_dash["retryable"])

        t_8d_ago = (NOW - timedelta(days=8)).isoformat().replace("+00:00", "Z")
        marker_cr = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=changes_requested -->"
        ev_8d = scan.evaluate_pr(
            _make_pr(reviews=[_review(state="CHANGES_REQUESTED", body=marker_cr, submitted_at=t_8d_ago)]),
            now=NOW,
        )
        self.assertEqual([a["kind"] for a in ev_8d["sla_alerts"]], ["author_sla_7d"])
        self.assertTrue(ev_8d["needs_agent"])
        self.assertFalse(ev_8d["retryable"])

        t_15d_ago = (NOW - timedelta(days=15)).isoformat().replace("+00:00", "Z")
        ev_15d = scan.evaluate_pr(
            _make_pr(reviews=[_review(state="CHANGES_REQUESTED", body=marker_cr, submitted_at=t_15d_ago)]),
            now=NOW,
        )
        self.assertEqual([a["kind"] for a in ev_15d["sla_alerts"]], ["author_sla_14d"])
        self.assertTrue(ev_15d["needs_agent"])

    def test_obsolete_or_non_missing_action_required_run_does_not_block_running_ci(self):
        marker_pass = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        pr = _make_pr(
            number=65,
            author="BarneyZhaoooo",
            author_association="FIRST_TIME_CONTRIBUTOR",
            checks=_all_ci_checks(pending_job="Go (lint + vet + test)", started_at="2026-12-01T11:55:00Z"),
            reviews=[_review(state="APPROVED", body=marker_pass)],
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


def _make_mock_client(num_dispatches: int, session_id: str = "sess-72") -> tuple[cindy_script.DuplexClient, io.StringIO]:
    host_frames: list[dict] = [{"protocol": "cindy-script/1", "type": "start", "context": {}}]
    for i in range(1, num_dispatches + 1):
        host_frames.append(
            {
                "protocol": "cindy-script/1",
                "type": "call_result",
                "id": f"py-{i}",
                "ok": True,
                "result": {"target_session_id": session_id},
            }
        )
    reader = io.StringIO("\n".join(json.dumps(f) for f in host_frames) + "\n")
    writer = io.StringIO()
    return cindy_script.DuplexClient(reader=reader, writer=writer), writer


class WatchDispatcherTests(TestCase):
    def test_dedup_and_reuse_session_and_cleanup_closed(self):
        client, writer = _make_mock_client(2)

        item_v1 = scan.evaluate_pr(_make_pr(number=72), now=NOW)
        self.assertTrue(item_v1["needs_agent"])
        report_v1 = {"scanned_at": NOW.isoformat(), "prs": [item_v1]}

        with sqlite3.connect(":memory:") as db:
            r1 = watch.process_report(db, client, report_v1, ROOT)
            self.assertEqual(r1["dispatched"], [72])

            # Same fingerprint within cooldown is skipped (0 dispatch)
            r2 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=10)).isoformat(), "prs": [item_v1]},
                ROOT,
            )
            self.assertEqual(r2["dispatched"], [])
            self.assertEqual(r2["skipped"], 1)

            # New commit reuses the same session_id
            item_v2 = scan.evaluate_pr(_make_pr(number=72, head_sha=SHA_B), now=NOW)
            r3 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=12)).isoformat(), "prs": [item_v2]},
                ROOT,
            )
            self.assertEqual(r3["dispatched"], [72])

            # Closed PR is pruned without dispatching
            r4 = watch.process_report(db, client, {"scanned_at": NOW.isoformat(), "prs": []}, ROOT)
            self.assertEqual(r4["cleaned_closed"], [72])

        sent = [json.loads(line) for line in writer.getvalue().splitlines() if line.strip()]
        self.assertEqual(len(sent), 2)
        self.assertEqual(sent[0]["params"]["title"], "XDial PR #72 审核")
        self.assertNotIn("target_session_id", sent[0]["params"])
        self.assertEqual(sent[1]["params"]["target_session_id"], "sess-72")

    def test_waiting_state_clears_fingerprint_and_resuming_redispatches_same_session(self):
        client, writer = _make_mock_client(3)
        item_review = scan.evaluate_pr(_make_pr(number=72), now=NOW)
        item_hold = scan.evaluate_pr(_make_pr(number=72, labels=["on-hold"]), now=NOW)

        with sqlite3.connect(":memory:") as db:
            r1 = watch.process_report(db, client, {"scanned_at": NOW.isoformat(), "prs": [item_review]}, ROOT)
            self.assertEqual(r1["dispatched"], [72])

            # Transition to waiting state (on-hold) clears actionable fingerprint while preserving session_id
            r2 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=2)).isoformat(), "prs": [item_hold]},
                ROOT,
            )
            self.assertEqual(r2["dispatched"], [])
            self.assertEqual(r2["skipped"], 1)

            # Removing on-hold returns to identical needs_review fingerprint -> must re-dispatch immediately!
            r3 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=5)).isoformat(), "prs": [item_review]},
                ROOT,
            )
            self.assertEqual(r3["dispatched"], [72])

            held_again = watch.process_report(
                db, client, {"scanned_at": (NOW + timedelta(minutes=7)).isoformat(), "prs": [item_hold]}, ROOT,
            )
            self.assertEqual(held_again["dispatched"], [])
            resumed_again = watch.process_report(
                db, client, {"scanned_at": (NOW + timedelta(minutes=8)).isoformat(), "prs": [item_review]}, ROOT,
            )
            self.assertEqual(resumed_again["dispatched"], [72])

        sent = [json.loads(line) for line in writer.getvalue().splitlines() if line.strip()]
        self.assertEqual(len(sent), 3)
        self.assertEqual([frame["params"]["target_session_id"] for frame in sent[1:]], ["sess-72", "sess-72"])
        self.assertNotEqual(sent[1]["params"]["idempotency_key"], sent[2]["params"]["idempotency_key"])

    def test_delivery_retry_uses_same_key_even_when_scan_time_changes(self):
        client = mock.Mock(spec=cindy_script.DuplexClient)
        client.sessions_dispatch.side_effect = [
            {"target_session_id": "sess-72"},
            cindy_script.RpcError("TRANSPORT_CLOSED", "lost receipt"),
            {"target_session_id": "sess-72"},
        ]
        item_review = scan.evaluate_pr(_make_pr(number=72), now=NOW)
        item_hold = scan.evaluate_pr(_make_pr(number=72, labels=["on-hold"]), now=NOW)

        with sqlite3.connect(":memory:") as db:
            def process(item: dict, minutes: int) -> dict:
                report = {"scanned_at": (NOW + timedelta(minutes=minutes)).isoformat(), "prs": [item]}
                return watch.process_report(db, client, report, ROOT)

            self.assertEqual(process(item_review, 0)["dispatched"], [72])
            self.assertEqual(process(item_hold, 2)["dispatched"], [])
            with self.assertRaisesRegex(cindy_script.RpcError, "lost receipt"):
                process(item_review, 5)
            self.assertEqual(process(item_review, 7)["dispatched"], [72])

        failed_delivery, retried_delivery = client.sessions_dispatch.call_args_list[1:]
        self.assertEqual(failed_delivery.kwargs["idempotency_key"], retried_delivery.kwargs["idempotency_key"])

    def test_failed_retryable_dispatch_retries_with_cooldown_and_escalates_once(self):
        client, writer = _make_mock_client(4)
        item_review = scan.evaluate_pr(_make_pr(number=72), now=NOW)

        with sqlite3.connect(":memory:") as db:
            # Attempt 1
            r1 = watch.process_report(db, client, {"scanned_at": NOW.isoformat(), "prs": [item_review]}, ROOT)
            self.assertEqual(r1["dispatched"], [72])
            self.assertEqual(r1["retried"], [])

            # Inside 30m cooldown -> skipped
            r_cool = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=20)).isoformat(), "prs": [item_review]},
                ROOT,
            )
            self.assertEqual(r_cool["dispatched"], [])

            # Attempt 2 after 35m
            r2 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=35)).isoformat(), "prs": [item_review]},
                ROOT,
            )
            self.assertEqual(r2["dispatched"], [72])
            self.assertEqual(r2["retried"], [72])

            # Attempt 3 after another 35m
            r3 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=70)).isoformat(), "prs": [item_review]},
                ROOT,
            )
            self.assertEqual(r3["dispatched"], [72])
            self.assertEqual(r3["retried"], [72])

            # Still stuck after 3 attempts -> escalate once
            r4 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=105)).isoformat(), "prs": [item_review]},
                ROOT,
            )
            self.assertEqual(r4["dispatched"], [72])
            self.assertEqual(r4["escalated"], [72])

            # Already escalated -> never infinite-loops
            r5 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=180)).isoformat(), "prs": [item_review]},
                ROOT,
            )
            self.assertEqual(r5["dispatched"], [])

        sent = [json.loads(line) for line in writer.getvalue().splitlines() if line.strip()]
        self.assertEqual(len(sent), 4)
        self.assertIn("重试派发 2/3", sent[1]["params"]["message"])
        self.assertIn("重试派发 3/3", sent[2]["params"]["message"])
        self.assertIn("异常升级", sent[3]["params"]["message"])

    def test_non_retryable_sla_reminder_is_not_re_dispatched_after_cooldown(self):
        client, _ = _make_mock_client(1)
        t_49h_ago = (NOW - timedelta(hours=49)).isoformat().replace("+00:00", "Z")
        marker_dash = f"<!-- xdial-review head={SHA_A} base=main kind=product verdict=needs_dash -->"
        item_sla = scan.evaluate_pr(
            _make_pr(number=65, reviews=[_review(state="COMMENTED", body=marker_dash, submitted_at=t_49h_ago)]),
            now=NOW,
        )
        self.assertTrue(item_sla["needs_agent"])
        self.assertFalse(item_sla["retryable"])

        with sqlite3.connect(":memory:") as db:
            r1 = watch.process_report(db, client, {"scanned_at": NOW.isoformat(), "prs": [item_sla]}, ROOT)
            self.assertEqual(r1["dispatched"], [65])
            r2 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(hours=2)).isoformat(), "prs": [item_sla]},
                ROOT,
            )
            self.assertEqual(r2["dispatched"], [])

    def test_sync_ops_checkout_fails_closed_when_fetch_fails(self):
        calls: list[list[str]] = []

        def fake_run(cmd: list[str], **kwargs):
            calls.append(cmd)
            return subprocess.CompletedProcess(cmd, returncode=128, stdout="", stderr="network error")

        with (
            mock.patch.object(subprocess, "check_output", return_value=""),
            mock.patch.object(subprocess, "run", side_effect=fake_run),
        ):
            with self.assertRaises(RuntimeError) as ctx:
                watch.sync_ops_checkout(Path("/tmp/fake-ops"))

        self.assertIn("refusing to run with stale rules", str(ctx.exception))
        self.assertEqual(len(calls), 3)
        self.assertTrue(all("fetch" in cmd for cmd in calls))
        self.assertTrue(all("+refs/heads/main:refs/remotes/origin/main" in cmd for cmd in calls))

    def test_sync_ops_checkout_updates_origin_main_ref_and_head(self):
        git_env = {
            "GIT_AUTHOR_NAME": "Test Bot",
            "GIT_AUTHOR_EMAIL": "test@example.com",
            "GIT_COMMITTER_NAME": "Test Bot",
            "GIT_COMMITTER_EMAIL": "test@example.com",
        }

        def run_git(cwd: Path, *args: str) -> str:
            proc = subprocess.run(
                ["git", "-c", "commit.gpgsign=false", *args],
                cwd=str(cwd),
                capture_output=True,
                text=True,
                check=True,
                env={**os.environ, **git_env},
            )
            return proc.stdout.strip()

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            remote = root / "remote.git"
            seed = root / "seed"
            ops = root / "ops"
            remote.mkdir()
            seed.mkdir()

            run_git(remote, "init", "--bare", "-b", "main")
            run_git(seed, "init", "-b", "main")
            run_git(seed, "remote", "add", "origin", str(remote))

            (seed / "rule.txt").write_text("v1\n", encoding="utf-8")
            run_git(seed, "add", "rule.txt")
            run_git(seed, "commit", "-m", "v1")
            commit_v1 = run_git(seed, "rev-parse", "HEAD")
            run_git(seed, "push", "-q", "origin", "main")

            run_git(root, "clone", "-q", str(remote), str(ops))
            run_git(ops, "checkout", "-q", "--detach", "refs/remotes/origin/main")
            # Remove default fetch refspec so plain `git fetch origin main` only updates FETCH_HEAD.
            run_git(ops, "config", "--unset-all", "remote.origin.fetch")

            (seed / "rule.txt").write_text("v2\n", encoding="utf-8")
            run_git(seed, "add", "rule.txt")
            run_git(seed, "commit", "-m", "v2")
            commit_v2 = run_git(seed, "rev-parse", "HEAD")
            run_git(seed, "push", "-q", "origin", "main")

            self.assertEqual(run_git(ops, "rev-parse", "refs/remotes/origin/main"), commit_v1)
            self.assertEqual(run_git(ops, "rev-parse", "HEAD"), commit_v1)

            watch.sync_ops_checkout(ops)

            self.assertEqual(run_git(ops, "rev-parse", "refs/remotes/origin/main"), commit_v2)
            self.assertEqual(run_git(ops, "rev-parse", "HEAD"), commit_v2)
            self.assertEqual((ops / "rule.txt").read_text(encoding="utf-8"), "v2\n")

    def test_dispatch_prompt_includes_size_and_decision_briefing_requirements(self):
        item = scan.evaluate_pr(_make_pr(number=65), now=NOW)
        prompt = watch.build_dispatch_prompt(item, ROOT)
        self.assertIn('"additions": 42', prompt)
        self.assertIn('"deletions": 7', prompt)
        self.assertIn('"changed_files_count": 2', prompt)
        self.assertIn("4 段式决策简报", prompt)
        self.assertIn("公开仓卫生", prompt)
        self.assertIn("验证盲区", prompt)
        self.assertIn("最终审核", prompt)
        self.assertIn("不要直接退回作者", prompt)
        self.assertNotIn("即使 CI 尚未跑完", prompt)


class CommitBoundSecurityTests(TestCase):
    def test_fetch_commit_changed_files_binds_to_immutable_compare_and_detects_truncation(self):
        captured: list[list[str]] = []

        def fake_run_gh(args: list[str], timeout: int = 90) -> str:
            captured.append(args)
            return json.dumps(
                {
                    "status": "ahead",
                    "behind_by": 0,
                    "files": [
                        {"filename": "docs/old.txt", "previous_filename": "Makefile"},
                        {"filename": "core/config/generator.go"},
                    ],
                }
            )

        with mock.patch.object(scan, "run_gh", side_effect=fake_run_gh):
            paths, truncated = scan.fetch_commit_changed_files(
                "xindong/XDial",
                base_sha=BASE_SHA,
                head_sha=SHA_A,
                expected_count=2,
            )

        self.assertFalse(truncated)
        self.assertIn("Makefile", paths)
        self.assertIn("docs/old.txt", paths)
        self.assertTrue(any(f"compare/{BASE_SHA}...{SHA_A}" in arg for arg in captured[0]))

        # 300+ files hits GitHub compare cap -> fails closed as truncated
        big_files = [{"filename": f"file_{i}.go"} for i in range(scan.COMPARE_FILES_LIMIT)]
        with mock.patch.object(
            scan,
            "run_gh",
            return_value=json.dumps({"status": "ahead", "behind_by": 0, "files": big_files}),
        ):
            _, truncated_big = scan.fetch_commit_changed_files(
                "xindong/XDial",
                base_sha=BASE_SHA,
                head_sha=SHA_A,
            )
        self.assertTrue(truncated_big)

    def test_fetch_base_behind_by_reports_ancestry_or_fails_closed(self):
        with mock.patch.object(
            scan,
            "run_gh",
            return_value=json.dumps({"status": "ahead", "behind_by": 0}),
        ):
            self.assertEqual(scan.fetch_base_behind_by("xindong/XDial", base_sha=BASE_SHA, head_sha=SHA_A), 0)

        with mock.patch.object(
            scan,
            "run_gh",
            return_value=json.dumps({"status": "diverged", "behind_by": 4}),
        ):
            self.assertEqual(scan.fetch_base_behind_by("xindong/XDial", base_sha=BASE_SHA, head_sha=SHA_A), 4)

        with mock.patch.object(scan, "run_gh", side_effect=scan.CommandError("boom")):
            self.assertIsNone(scan.fetch_base_behind_by("xindong/XDial", base_sha=BASE_SHA, head_sha=SHA_A))

    def test_cmd_approve_fork_ci_aborts_if_pr_head_changes_during_validation(self):
        pr_v1 = _make_pr(number=88, author="alice", author_association="MEMBER", head_sha=SHA_A)
        pr_v2 = _make_pr(number=88, author="alice", author_association="MEMBER", head_sha=SHA_B)
        args = argparse.Namespace(
            repo="xindong/XDial",
            config=None,
            pr_number=88,
            head_sha=SHA_A,
            force_dash_approved=False,
            dry_run=False,
        )
        with (
            mock.patch.object(scan, "load_local_config", return_value={}),
            mock.patch.object(scan, "fetch_single_pr", side_effect=[pr_v1, pr_v2]),
            mock.patch.object(
                scan,
                "fetch_commit_changed_files",
                return_value=(["core/config/generator.go"], False),
            ),
            mock.patch.object(scan, "fetch_action_required_runs") as mock_runs,
        ):
            with self.assertRaises(scan.CommandError) as ctx:
                scan.cmd_approve_fork_ci(args)
        self.assertIn("head changed during validation", str(ctx.exception))
        mock_runs.assert_not_called()


class UpgradedWorkflowContractTests(TestCase):
    def test_author_display_resolves_local_aliases_and_org_membership(self):
        pr_member = _make_pr(author="AliceDev", author_association="MEMBER")
        ev_aliased = scan.evaluate_pr(
            pr_member,
            author_aliases={"alicedev": "爱丽丝"},
            now=NOW,
        )
        self.assertEqual(ev_aliased["author_alias"], "爱丽丝")
        self.assertEqual(ev_aliased["author_display"], "爱丽丝 (@AliceDev, MEMBER)")
        self.assertTrue(ev_aliased["is_org_member"])

        ev_unaliased = scan.evaluate_pr(pr_member, now=NOW)
        self.assertIsNone(ev_unaliased["author_alias"])
        self.assertIn("组织成员 MEMBER", ev_unaliased["author_display"])

        pr_ext = _make_pr(author="stranger", author_association="NONE")
        ev_ext = scan.evaluate_pr(pr_ext, external_pr_policy="review", now=NOW)
        self.assertFalse(ev_ext["is_org_member"])
        self.assertIn("外部账号 NONE", ev_ext["author_display"])

    def test_non_org_external_fork_policy_hold_close_and_opt_in_resume(self):
        pr_ext = _make_pr(
            number=90,
            author="outsider",
            author_association="FIRST_TIME_CONTRIBUTOR",
            from_fork=True,
        )

        # Default hold policy -> zero-token external action, no LLM dispatch
        ev_hold = scan.evaluate_pr(pr_ext, now=NOW)
        self.assertEqual(ev_hold["action"], "external_pr_hold")
        self.assertFalse(ev_hold["needs_agent"])
        self.assertTrue(ev_hold["needs_external_action"])

        # Close policy -> zero-token external close
        ev_close = scan.evaluate_pr(pr_ext, external_pr_policy="close", now=NOW)
        self.assertEqual(ev_close["action"], "external_pr_close")
        self.assertFalse(ev_close["needs_agent"])
        self.assertTrue(ev_close["needs_external_action"])

        # Trusted fork author bypasses external hold
        ev_trusted = scan.evaluate_pr(pr_ext, trusted_fork_authors={"outsider"}, now=NOW)
        self.assertEqual(ev_trusted["action"], "needs_review")
        self.assertTrue(ev_trusted["needs_agent"])
        self.assertFalse(ev_trusted["needs_external_action"])

        # Once hold has been applied (review:external + on-hold), PR stays silently on_hold
        # even when stale action_required fork CI runs exist (>30m old).
        t_2h_ago = (NOW - timedelta(hours=2)).isoformat().replace("+00:00", "Z")
        stale_action_req = [{"id": 777, "name": "CI", "created_at": t_2h_ago}]
        pr_ext_no_checks = _make_pr(
            number=90,
            author="outsider",
            author_association="FIRST_TIME_CONTRIBUTOR",
            from_fork=True,
            checks=[],
        )
        ev_hold_with_stale_ci = scan.evaluate_pr(
            pr_ext_no_checks,
            action_required_runs=stale_action_req,
            now=NOW,
        )
        self.assertEqual(ev_hold_with_stale_ci["action"], "external_pr_hold")
        self.assertEqual(ev_hold_with_stale_ci["sla_alerts"], [])
        self.assertFalse(ev_hold_with_stale_ci["needs_agent"])

        pr_held = _make_pr(
            number=90,
            author="outsider",
            author_association="FIRST_TIME_CONTRIBUTOR",
            from_fork=True,
            labels=["review:external", "on-hold"],
            checks=[],
        )
        ev_held = scan.evaluate_pr(
            pr_held,
            action_required_runs=stale_action_req,
            now=NOW,
        )
        self.assertEqual(ev_held["action"], "on_hold")
        self.assertEqual(ev_held["sla_alerts"], [])
        self.assertFalse(ev_held["needs_agent"])
        self.assertFalse(ev_held["needs_external_action"])

        # If Dash manually removes on-hold while review:external stays, it enters normal review
        pr_resumed = _make_pr(
            number=90,
            author="outsider",
            author_association="FIRST_TIME_CONTRIBUTOR",
            from_fork=True,
            labels=["review:external"],
        )
        ev_resumed = scan.evaluate_pr(pr_resumed, now=NOW)
        self.assertEqual(ev_resumed["action"], "needs_review")
        self.assertTrue(ev_resumed["needs_agent"])

    def test_watch_handles_external_pr_at_zero_tokens_without_session_dispatch(self):
        client, writer = _make_mock_client(0)
        ext_item = scan.evaluate_pr(
            _make_pr(number=90, author="outsider", author_association="NONE", from_fork=True),
            external_pr_policy="hold",
            now=NOW,
        )
        handled_calls: list[tuple[int, str, str]] = []

        def fake_ext(ops_dir: Path, number: int, head_sha: str, mode: str) -> dict:
            handled_calls.append((number, head_sha, mode))
            return {"ok": True}

        with sqlite3.connect(":memory:") as db:
            res = watch.process_report(
                db,
                client,
                {"scanned_at": NOW.isoformat(), "prs": [ext_item]},
                ROOT,
                external_handler=fake_ext,
            )
        self.assertEqual(res["external_handled"], [90])
        self.assertEqual(res["dispatched"], [])
        self.assertEqual(handled_calls, [(90, SHA_A, "hold")])
        self.assertEqual(writer.getvalue().strip(), "")

    def test_mergeable_unknown_churn_does_not_retrigger_needs_dash_sla_or_false_block(self):
        t_49h_ago = (NOW - timedelta(hours=49)).isoformat().replace("+00:00", "Z")
        marker_dash = f"<!-- xdial-review head={SHA_A} base=main kind=product verdict=needs_dash -->"

        ev_unknown = scan.evaluate_pr(
            _make_pr(
                number=83,
                mergeable="UNKNOWN",
                merge_state_status="UNKNOWN",
                reviews=[_review(state="COMMENTED", body=marker_dash, submitted_at=t_49h_ago)],
            ),
            author_aliases={"colleague": "小明"},
            now=NOW,
        )
        ev_mergeable = scan.evaluate_pr(
            _make_pr(
                number=83,
                mergeable="MERGEABLE",
                merge_state_status="BLOCKED",
                reviews=[_review(state="COMMENTED", body=marker_dash, submitted_at=t_49h_ago)],
            ),
            author_aliases={"colleague": "小明"},
            now=NOW + timedelta(minutes=5),
        )
        self.assertEqual(ev_unknown["fingerprint"], ev_mergeable["fingerprint"])
        self.assertFalse(ev_unknown["base_needs_agent"])

        # Sibling PR also waiting on Dash is surfaced in lightweight SLA prompt
        sibling = scan.evaluate_pr(
            _make_pr(
                number=92,
                reviews=[_review(state="COMMENTED", body=marker_dash, submitted_at=NOW.isoformat().replace("+00:00", "Z"))],
            ),
            author_aliases={"colleague": "小明"},
            now=NOW,
        )

        client, writer = _make_mock_client(1, session_id="sess-83")
        with sqlite3.connect(":memory:") as db:
            r1 = watch.process_report(
                db,
                client,
                {"scanned_at": NOW.isoformat(), "prs": [ev_unknown, sibling]},
                ROOT,
            )
            self.assertEqual(r1["dispatched"], [83])
            self.assertEqual(r1["sla_reminded"], [83])

            # 5 minutes later, mergeable flips + even if fingerprint were forced different,
            # sent_sla_alerts still prevents any second 48h reminder for the same head_sha.
            mutated = dict(ev_mergeable, fingerprint="forced-diff-fp")
            r2 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=5)).isoformat(), "prs": [mutated, sibling]},
                ROOT,
            )
            self.assertEqual(r2["dispatched"], [])
            self.assertEqual(r2["sla_reminded"], [])

            # Closing PR #83 cleans up both pr_sessions and sent_sla_alerts
            r3 = watch.process_report(
                db,
                client,
                {"scanned_at": (NOW + timedelta(minutes=10)).isoformat(), "prs": [sibling]},
                ROOT,
            )
            self.assertEqual(r3["cleaned_closed"], [83])
            remaining_sla = db.execute("SELECT * FROM sent_sla_alerts WHERE number = 83").fetchall()
            self.assertEqual(remaining_sla, [])

        sent = [json.loads(line) for line in writer.getvalue().splitlines() if line.strip()]
        self.assertEqual(len(sent), 1)
        msg = sent[0]["params"]["message"]
        self.assertIn("一次性 SLA 提醒", msg)
        self.assertIn("小明 (@colleague, MEMBER)", msg)
        self.assertIn("不要调用 `schedule_notify_current_run`", msg)
        self.assertIn('"number": 92', msg)
        self.assertNotIn("idempotency_key", sent[0]["params"])

        # Transient mergeable=UNKNOWN on an otherwise ready bug PR waits quietly instead of blocked_merge_gate
        marker_pass = f"<!-- xdial-review head={SHA_A} base=main kind=bug verdict=pass -->"
        ev_wait_mergeable = scan.evaluate_pr(
            _make_pr(
                mergeable="UNKNOWN",
                merge_state_status="UNKNOWN",
                reviews=[_review(state="APPROVED", body=marker_pass)],
            ),
            now=NOW,
        )
        self.assertEqual(ev_wait_mergeable["action"], "waiting_mergeable")
        self.assertFalse(ev_wait_mergeable["needs_agent"])

    def test_normal_dispatch_includes_unsent_sla_instructions_only_once(self):
        item = dict(
            scan.evaluate_pr(_make_pr(number=83), now=NOW),
            action="blocked_ci_failed",
            needs_agent=True,
            base_needs_agent=True,
            sla_alerts=[{"kind": "author_sla_14d", "age_hours": 360}],
        )
        client, writer = _make_mock_client(2, session_id="sess-83")
        with sqlite3.connect(":memory:") as db:
            first = watch.process_report(db, client, {"prs": [item]}, ROOT)
            self.assertEqual(first["dispatched"], [83])
            self.assertEqual(watch._get_sent_sla_kinds(db, 83, SHA_A), {"author_sla_14d"})

            changed_item = dict(item, fingerprint="changed-action-fingerprint")
            second = watch.process_report(db, client, {"prs": [changed_item]}, ROOT)
            self.assertEqual(second["dispatched"], [83])

        first_message, second_message = [
            json.loads(line)["params"]["message"] for line in writer.getvalue().splitlines()
        ]
        self.assertIn("blocked_ci_failed", first_message)
        self.assertIn("请 Dash 决定继续等待还是关闭", first_message)
        self.assertNotIn("author_sla_14d", second_message)

    def test_post_review_validates_newlines_markers_product_guard_and_syncs_labels(self):
        # Reject double-escaped literal \n with no real newlines
        with self.assertRaises(ValueError):
            scan.build_review_body_with_marker(
                "line1\\nline2",
                head_sha=SHA_A,
                base_ref="main",
                kind="product",
                verdict="needs_dash",
            )

        # Strips duplicate trailing marker and appends exact verified marker
        assembled = scan.build_review_body_with_marker(
            f"初审完成。\n\n<!-- xdial-review head={SHA_B} base=main kind=bug verdict=pass -->\n",
            head_sha=SHA_A,
            base_ref="main",
            kind="product",
            verdict="needs_dash",
        )
        lines = [line for line in assembled.splitlines() if line.strip()]
        self.assertEqual(len(lines), 2)
        self.assertEqual(
            lines[-1],
            f"<!-- xdial-review head={SHA_A} base=main kind=product verdict=needs_dash -->",
        )

        # Product APPROVE without --dash-confirmed is rejected before touching GitHub
        args_unconfirmed = argparse.Namespace(
            repo="xindong/XDial",
            pr_number=83,
            head_sha=SHA_A,
            event="APPROVE",
            kind="product",
            verdict="pass",
            body="批准合入",
            body_file=None,
            dash_confirmed=False,
            sync_labels=True,
            dry_run=False,
        )
        with self.assertRaises(scan.CommandError) as ctx:
            scan.cmd_post_review(args_unconfirmed)
        self.assertIn("--dash-confirmed", str(ctx.exception))

        # Product APPROVE with --dash-confirmed posts JSON via stdin and syncs review:* labels only
        gh_calls: list[tuple[list[str], str | None]] = []

        def fake_run_gh(cmd: list[str], timeout: int = 90, *, stdin_text: str | None = None) -> str:
            gh_calls.append((cmd, stdin_text))
            if "pulls/83/reviews" in " ".join(cmd):
                return json.dumps({"id": 999, "html_url": "https://github.com/xindong/XDial/pull/83#r999"})
            if "repos/xindong/XDial/labels?per_page=100" in " ".join(cmd):
                return "review:product\nreview:approved\nreview:needs-dash\non-hold\n"
            return "{}"

        pr_live = _make_pr(number=83, head_sha=SHA_A, labels=["review:product", "review:needs-dash", "custom"])
        args_confirmed = argparse.Namespace(
            repo="xindong/XDial",
            pr_number=83,
            head_sha=SHA_A,
            event="APPROVE",
            kind="product",
            verdict="pass",
            body="Dash 已确认批准。\n\n认可点：边界清晰。",
            body_file=None,
            dash_confirmed=True,
            sync_labels=True,
            dry_run=False,
        )
        stdout_buf = io.StringIO()
        with (
            mock.patch.object(scan, "fetch_single_pr", return_value=pr_live),
            mock.patch.object(scan, "run_gh", side_effect=fake_run_gh),
            mock.patch.object(sys, "stdout", stdout_buf),
        ):
            rc = scan.cmd_post_review(args_confirmed)
        self.assertEqual(rc, 0)
        receipt = json.loads(stdout_buf.getvalue())
        self.assertEqual(receipt["labels"], {"added": ["review:approved"], "removed": ["review:needs-dash"]})
        review_payload = json.loads(gh_calls[0][1])
        self.assertEqual(review_payload["commit_id"], SHA_A)
        self.assertEqual(review_payload["event"], "APPROVE")
        self.assertTrue(
            review_payload["body"].endswith(
                f"<!-- xdial-review head={SHA_A} base=main kind=product verdict=pass -->"
            )
        )

    def test_post_review_retries_label_sync_without_reposting_review(self):
        args = argparse.Namespace(
            repo="xindong/XDial", pr_number=83, head_sha=SHA_A, event="COMMENT",
            kind="product", verdict="needs_dash", body="请 Dash 确认。", body_file=None,
            dash_confirmed=False, sync_labels=True, dry_run=False,
        )
        pr_live = _make_pr(number=83, head_sha=SHA_A)
        reviews = pr_live["reviews"]["nodes"]
        labels_result = {"added": ["review:product", "review:needs-dash"], "removed": []}

        def publish_review(cmd, *, stdin_text):
            payload = json.loads(stdin_text)
            reviews.append(dict(_review(body=payload["body"]), viewerDidAuthor=True, fullDatabaseId="999"))
            return json.dumps({"id": 999})

        stdout_buf = io.StringIO()
        with (
            mock.patch.object(scan, "fetch_single_pr", return_value=pr_live),
            mock.patch.object(scan, "run_gh", side_effect=publish_review) as publish,
            mock.patch.object(scan, "sync_pr_labels", side_effect=[scan.CommandError("temporary error"), labels_result]) as sync,
            mock.patch.object(sys, "stdout", stdout_buf),
        ):
            with self.assertRaisesRegex(scan.CommandError, "temporary error"):
                scan.cmd_post_review(args)
            self.assertEqual(scan.cmd_post_review(args), 0)

        publish.assert_called_once()
        self.assertEqual(sync.call_count, 2)
        self.assertEqual(json.loads(stdout_buf.getvalue())["review_id"], 999)

    def test_handle_external_is_idempotent_and_refuses_internal_members(self):
        pr_member = _make_pr(number=83, author="colleague", author_association="MEMBER", from_fork=True)
        args = argparse.Namespace(
            repo="xindong/XDial",
            reviewer="dashhuang",
            config=None,
            pr_number=83,
            head_sha=SHA_A,
            mode="hold",
            dry_run=False,
        )
        with (
            mock.patch.object(scan, "load_local_config", return_value={}),
            mock.patch.object(scan, "fetch_single_pr", return_value=pr_member),
        ):
            with self.assertRaises(scan.CommandError):
                scan.cmd_handle_external(args)

        # External PR in hold mode posts notice once and applies review:external + on-hold
        pr_ext = _make_pr(number=90, author="outsider", author_association="NONE", from_fork=True)
        gh_calls: list[tuple[list[str], str | None]] = []

        def fake_run_gh(cmd: list[str], timeout: int = 90, *, stdin_text: str | None = None) -> str:
            gh_calls.append((cmd, stdin_text))
            if "repos/xindong/XDial/labels?per_page=100" in " ".join(cmd):
                return "review:external\non-hold\n"
            return "{}"

        stdout_buf = io.StringIO()
        args_ext = argparse.Namespace(
            repo="xindong/XDial",
            reviewer="dashhuang",
            config=None,
            pr_number=90,
            head_sha=SHA_A,
            mode="hold",
            dry_run=False,
        )
        with (
            mock.patch.object(scan, "load_local_config", return_value={}),
            mock.patch.object(scan, "fetch_single_pr", return_value=pr_ext),
            mock.patch.object(scan, "run_gh", side_effect=fake_run_gh),
            mock.patch.object(sys, "stdout", stdout_buf),
        ):
            rc = scan.cmd_handle_external(args_ext)
        self.assertEqual(rc, 0)
        receipt = json.loads(stdout_buf.getvalue())
        self.assertTrue(receipt["commented"])
        self.assertFalse(receipt["closed"])
        self.assertEqual(receipt["labels"], {"added": ["on-hold", "review:external"], "removed": []})
        self.assertIn(scan.EXTERNAL_NOTICE_MARKER, json.loads(gh_calls[0][1])["body"])

    def test_external_close_failure_stays_eligible_without_reposting_notice(self):
        pr_live = _make_pr(number=90, author="outsider", author_association="NONE", from_fork=True)
        args = argparse.Namespace(
            repo="xindong/XDial", reviewer="dashhuang", config=None, pr_number=90,
            head_sha=SHA_A, mode="close", dry_run=False,
        )
        gh_writes = []

        def apply_write(cmd, *, stdin_text):
            endpoint = cmd[5]
            gh_writes.append(endpoint)
            if endpoint.endswith("/comments"):
                pr_live["comments"]["nodes"].append(json.loads(stdin_text))
            elif endpoint.endswith("/labels"):
                pr_live["labels"]["nodes"].extend({"name": name} for name in json.loads(stdin_text)["labels"])
            elif gh_writes.count(endpoint) == 1:
                raise scan.CommandError("temporary close failure")
            else:
                pr_live["state"] = "CLOSED"
            return "{}"

        with (
            mock.patch.object(scan, "load_local_config", return_value={}),
            mock.patch.object(scan, "fetch_single_pr", return_value=pr_live),
            mock.patch.object(scan, "ensure_labels_exist"),
            mock.patch.object(scan, "run_gh", side_effect=apply_write),
            mock.patch.object(sys, "stdout", io.StringIO()),
        ):
            with self.assertRaisesRegex(scan.CommandError, "temporary close failure"):
                scan.cmd_handle_external(args)
            evaluated = scan.evaluate_pr(pr_live, external_pr_policy="close", now=NOW)
            self.assertEqual(evaluated["action"], "external_pr_close")
            self.assertFalse(evaluated["needs_agent"])
            self.assertEqual(scan.cmd_handle_external(args), 0)

        self.assertEqual(pr_live["state"], "CLOSED")
        self.assertEqual([endpoint.split("/")[-1] for endpoint in gh_writes], ["comments", "labels", "90", "90"])


if __name__ == "__main__":
    unittest_main()
