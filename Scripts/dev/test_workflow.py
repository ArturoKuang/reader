"""Offline workflow tests run by the same lint gate as the feature index."""
import copy
import json
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from Scripts.dev import benchmark, features, integration


class FeatureTests(unittest.TestCase):
    def test_catalog_and_benchmark(self):
        features.validate(features.FEATURES)
        self.assertEqual(len(benchmark.TASKS), 10)
        for route, _ in benchmark.TASKS.values():
            self.assertIn(route, features.FEATURES)
        result = subprocess.check_output(["./reader", "describe", "markdown"], text=True)
        self.assertIn("App/ReaderAppTests/MarkdownScrollAndHighlightTests.swift",
                      json.loads(result)["tests"])

    def test_reject_drift(self):
        for key, value in [("host", ["FeatureIntegrationTests/testMissing"]),
                           ("core", ["RemovedTests"]), ("sources", ["missing.swift"]),
                           ("journey", "live"), ("checks", ["all"])]:
            with self.subTest(key=key), self.assertRaises((ValueError, FileNotFoundError)):
                features.validate({"bad": dict(features.FEATURES["highlights"], **{key: value})})

    def test_quick_test_filters(self):
        with patch.object(features, "run_test") as run:
            features.quick_test(features.FEATURES["marks"])
            argv = run.call_args.args[0]
            self.assertEqual(argv.count("--filter"), 2)
            self.assertIn(r"\.CoreTests/testMarksRoundTripChordAndHistory$", argv)

    def test_cleanup_after_driver_failure(self):
        calls = []

        def fake(args, **kwargs):
            calls.append(args)
            if "launch" in args:
                return "READY run=owned-run pid=1"
            if "doctor" in args:
                raise RuntimeError("failed doctor")
            return ""

        with patch.object(Path, "exists", return_value=False), patch("builtins.print"), \
                patch("subprocess.check_output", side_effect=fake), self.assertRaises(RuntimeError):
            features.journey("marks")
        self.assertEqual(calls[-1], [features.RV, "--run-id", "owned-run", "cleanup"])

    def test_sessions_require_real_metrics(self):
        row = dict.fromkeys(benchmark.METRICS, 1)
        row.update(task="65")
        benchmark.validate_outcome(row)
        for kwargs in [{"seconds": 0}, {"tokens": -1}, {"interventions": None}, {"first_ci_pass": 2}]:
            with self.assertRaises(ValueError):
                benchmark.validate_outcome(dict(row, **kwargs))

    def test_corpus_summary(self):
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp) / "apptest"
            folder.mkdir()
            (folder / "timing-book.json").write_text('{"lookup": 1.5}')
            with patch.dict("os.environ", GITHUB_STEP_SUMMARY=""):
                result = subprocess.check_output(["python3", "Scripts/ci/render-summary.py", temp], text=True)
            self.assertIn("lookup | 1.50 | book", result)


class IntegrationTests(unittest.TestCase):
    def setUp(self):
        self.info = dict(state="OPEN", isDraft=False, baseRefName="main", baseRefOid="base",
                         headRefOid="head", mergeStateStatus="CLEAN", reviewDecision="APPROVED",
                         statusCheckRollup=[{"__typename": "CheckRun", "name": "checks",
                                             "workflowName": "Checks", "status": "COMPLETED",
                                             "conclusion": "SUCCESS"}])

    def test_refuse_unverified_pr(self):
        self.assertTrue(integration.ready(self.info, "head", "base"))
        for change in [dict(statusCheckRollup=[]), dict(reviewDecision="REVIEW_REQUIRED"),
                       dict(mergeStateStatus="BLOCKED"), dict(mergeStateStatus="UNKNOWN")]:
            self.assertFalse(integration.ready(dict(self.info, **change), "head", "base"))
        for change in [dict(headRefOid="new"), dict(baseRefOid="new"), dict(isDraft=True),
                       dict(baseRefName="other"), dict(reviewDecision="CHANGES_REQUESTED")]:
            with self.assertRaises(RuntimeError):
                integration.ready(dict(self.info, **change), "head", "base")

    def test_skipped_or_failed_check_is_not_green(self):
        for state in ("SKIPPED", "NEUTRAL", "FAILURE", "CANCELLED", "PENDING"):
            info = copy.deepcopy(self.info)
            info["statusCheckRollup"][0]["conclusion"] = state
            if state != "PENDING":
                with self.assertRaises(RuntimeError):
                    integration.ready(info, "head", "base")
            else:
                self.assertFalse(integration.ready(info, "head", "base"))

    def test_preflight_blocks_main_dirty_or_stale(self):
        for answers in [["main"], [""], ["feature", " M changed"]]:
            with patch.object(integration, "git", side_effect=answers), self.assertRaises(RuntimeError):
                integration.local_head()
        with patch.object(integration, "git", side_effect=["change", "older"]), self.assertRaises(RuntimeError):
            integration.check_base("head", "base")

    def test_dry_run_never_invokes_github_or_pushes(self):
        with patch.object(integration, "local_head", return_value=("work", "head")), \
                patch.object(integration, "git", return_value="base"), \
                patch.object(integration, "output") as remote, patch("builtins.print"), \
                patch("subprocess.run") as run:
            integration.finish(SimpleNamespace(dry_run=True))
            remote.assert_not_called()
            run.assert_called_once_with(["Scripts/check.sh", "--plan-pr"], check=True)

    def test_finish_pins_verified_head_and_checks_remote_base_again(self):
        url = "https://github.com/example/reader/pull/1"
        origin = "git@github.com:example/reader.git"
        for main in ("base", "advanced"):
            with self.subTest(main=main), patch("builtins.print"), \
                    patch.object(integration, "local_head", return_value=("work", "head")), \
                    patch.object(integration, "git", side_effect=[
                        "base", "file", "base", origin, origin, "base\trefs/heads/main",
                        main + "\trefs/heads/main",
                    ]), patch("subprocess.run") as run, \
                    patch.object(integration, "output", side_effect=[
                        json.dumps([dict(url=url, isCrossRepository=False)]), json.dumps(self.info),
                        "", json.dumps(dict(state="MERGED", mergeCommit=dict(oid="merge"))),
                    ]) as gh:
                args = SimpleNamespace(dry_run=False)
                if main == "advanced":
                    with self.assertRaises(RuntimeError):
                        integration.finish(args)
                    self.assertEqual(gh.call_count, 2)
                else:
                    integration.finish(args)
                    gh.assert_any_call("gh", "pr", "merge", url, "--merge", "--match-head-commit",
                                       "head", "--repo", "example/reader")
                run.assert_any_call(["git", "push", "origin", "head:refs/heads/work"], check=True)

    def test_overlap_includes_untracked_files(self):
        with tempfile.TemporaryDirectory() as root:
            (Path(root) / ".git").touch()
            block = f"worktree {root}\0HEAD abc\0branch refs/heads/other\0\0"
            with patch.object(integration, "git", side_effect=[block, "base"]), \
                    patch.object(integration, "output", side_effect=["a\0", "b\0"]), \
                    patch("builtins.print") as log:
                integration.overlaps({"a", "b", "c"})
                log.assert_called_once_with("Overlap with other: a, b")
