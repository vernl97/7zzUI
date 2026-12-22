#!/usr/bin/env python3
"""Tests for the fast path, parallel scheduling, interrupt recovery, T4,
issue import and issue closing added to factory.py."""
import contextlib
import io
import json
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import factory  # noqa: E402
import intake  # noqa: E402
from test_factory import _init_repo  # noqa: E402

OK_META = {
    "total_tokens": 100,
    "policy": {"immutable_violations": [], "guarded_touched": [], "guarded_blocked": [], "requires_head_review": False},
    "verify": {"ok": True, "returncode": 0, "skipped": False},
    "review": {
        "status": "ok",
        "verdict": "PASS",
        "skipped": False,
        "review_items": [{"index": 1, "status": "PASS", "text": "layering ok (a.swift:1)"}],
    },
    "workers": [{"id": "fix", "status": "ok"}],
}


def _brief(*locations: str) -> str:
    lines = "\n".join(f"- `{loc}:10-20`" for loc in locations)
    return f"Fix GitHub Issue #1: thing\n\n**Severity:** High\n\n**Location:**\n{lines}\n\n**Root Cause:**\nbug"


def _ticket(tid: str, locations: list[str], priority: int = 50, plan=True) -> dict:
    return {"id": tid, "title": f"Title {tid}", "priority": priority, "brief": _brief(*locations), "gate": "fast", "plan": plan}


class RepoCase(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.repo = self.tmp / "repo"
        self.repo.mkdir()
        _init_repo(self.repo)
        self.paths = factory.FactoryPaths(
            repo_root=self.repo, worktree_root=self.tmp / "wts", runs_root=self.tmp / "runs"
        )
        self.paths.ensure_dirs()
        self.config = factory.load_config(self.paths.config_file)
        self._saved_runner = factory.SWARM_RUNNER
        self._saved_gh = factory.GH_RUNNER
        factory.STOP_EVENT.clear()

    def tearDown(self):
        factory.SWARM_RUNNER = self._saved_runner
        factory.GH_RUNNER = self._saved_gh
        factory.STOP_EVENT.clear()
        self._tmp.cleanup()

    def queue(self, ticket: dict) -> Path:
        path = self.paths.queue_dir / f"{ticket['id']}.json"
        path.write_text(json.dumps(ticket))
        return path

    def run_cli(self, *extra: str) -> tuple[int, str]:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(io.StringIO()):
            rc = factory.main(
                [
                    "--repo", str(self.repo), "--lock-file", str(self.tmp / "f.lock"), "run",
                    "--worktree-root", str(self.paths.worktrees_dir), "--runs-dir", str(self.paths.runs_dir),
                    "--state-file", str(self.tmp / "state.json"), *extra,
                ]
            )
        return rc, buf.getvalue()

    def report(self) -> str:
        reports = sorted(self.paths.runs_dir.glob("batch-*/morning-report.md"))
        self.assertTrue(reports, "no morning report written")
        return reports[-1].read_text()


class FastPathTests(RepoCase):
    def test_brief_locations_parses_paths_and_strips_line_ranges(self):
        brief = (
            "**Location:**\n- `Loadout/A.swift:107-128`\n- `Pkg/B.swift:1-2, 40-50` (`funcName`)\n"
            "- `Loadout/A.swift:3`\n\n**Root Cause:**\n`Other/C.swift`"
        )
        self.assertEqual(factory.brief_locations(brief), ["Loadout/A.swift", "Pkg/B.swift"])
        self.assertEqual(factory.brief_locations("no locations"), [])

    def test_auto_plan_uses_single_task_for_small_briefs(self):
        for rel in ("Sources/A.swift", "Sources/B.swift"):
            (self.repo / rel).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / rel).write_text("x\n")
        small = _ticket("small", ["Sources/A.swift", "Sources/B.swift"], plan="auto")
        tasks = factory.fast_path_tasks(small, self.config, self.repo)
        self.assertEqual(len(tasks), 1)
        self.assertEqual(tasks[0]["files"], ["Sources/A.swift", "Sources/B.swift"])
        self.assertIn("Sources", tasks[0]["scope"])
        self.assertNotIn("depends_on", tasks[0])

        log_dir = self.tmp / "logs-small"
        cmd = factory.build_swarm_command(small, self.config, self.paths, self.repo, log_dir, "/tmp/s.json")
        self.assertIn("--tasks-file", cmd)
        self.assertNotIn("--plan-file", cmd)
        self.assertEqual(json.loads((log_dir / "tasks.json").read_text())[0]["id"], "fix")

        forced = _ticket("forced", ["Sources/A.swift"], plan=True)
        self.assertIsNone(factory.fast_path_tasks(forced, self.config, self.repo))
        self.assertIn("--plan-file", factory.build_swarm_command(forced, self.config, self.paths, self.repo, self.tmp / "l2", "/tmp/s.json"))

        big = _ticket("big", [f"Sources/F{i}.swift" for i in range(5)], plan="auto")
        for i in range(5):
            (self.repo / f"Sources/F{i}.swift").write_text("x\n")
        self.assertIsNone(factory.fast_path_tasks(big, self.config, self.repo))
        missing = _ticket("missing", ["Sources/Nope.swift"], plan="auto")
        self.assertIsNone(factory.fast_path_tasks(missing, self.config, self.repo))
        mixed = _ticket("mixed", ["Sources/A.swift", "Other/New*.swift"], plan="auto")
        (self.repo / "Other").mkdir()
        task = factory.fast_path_tasks(mixed, self.config, self.repo)[0]
        self.assertEqual(task["files"], ["Sources/A.swift"])
        self.assertIn("Other", task["scope"])
        too_many = _ticket("too-many", ["Sources/A.swift"] + [f"Gone/G{i}.swift" for i in range(4)], plan="auto")
        self.assertIsNone(factory.fast_path_tasks(too_many, self.config, self.repo))

    def test_plan_value_validation(self):
        self.assertEqual(factory.validate_work_order(_ticket("a", ["x/y.swift"], plan="auto"), self.config, self.repo), [])
        errors = factory.validate_work_order(_ticket("b", ["x/y.swift"], plan="sometimes"), self.config, self.repo)
        self.assertTrue(any("'plan' must be" in e for e in errors))


class SchedulingTests(RepoCase):
    def test_parallel_run_never_overlaps_tickets_sharing_files(self):
        self.queue(_ticket("t-a", ["Sources/Shared.swift"], priority=1))
        self.queue(_ticket("t-b", ["Sources/Shared.swift"], priority=2))
        self.queue(_ticket("t-c", ["Sources/Other.swift"], priority=3))
        lock = threading.Lock()
        active: set[str] = set()
        overlaps: list[set[str]] = []
        state_files: dict[str, str] = {}

        def runner(cmd, wt: Path):
            tid = wt.name
            state_files[tid] = cmd[cmd.index("--state-file") + 1]
            with lock:
                active.add(tid)
                overlaps.append(set(active))
            time.sleep(0.4)
            (wt / f"{tid}.txt").write_text("done\n")
            with lock:
                active.discard(tid)
            return 0, dict(OK_META), ""

        factory.SWARM_RUNNER = runner
        rc, _out = self.run_cli("--parallel-tickets", "2")
        self.assertEqual(rc, 0)
        self.assertFalse(any({"t-a", "t-b"} <= s for s in overlaps), overlaps)
        self.assertTrue(any(len(s) == 2 for s in overlaps), "expected two tickets to run at once")
        self.assertEqual(sorted(p.stem for p in self.paths.ready_dir.glob("t-*.json") if not p.name.endswith(".packet.json")), ["t-a", "t-b", "t-c"])
        self.assertTrue(state_files["t-a"].endswith("state-t-a.json"))
        self.assertNotEqual(state_files["t-a"], state_files["t-c"])

    def test_unknown_footprint_runs_alone(self):
        self.assertTrue(factory.footprints_overlap([], ["a.swift"]))
        self.assertFalse(factory.footprints_overlap(["Sources/a.swift"], ["Sources/b.swift"]))
        self.assertTrue(factory.footprints_overlap(["Sources"], ["Sources/b.swift"]))

    def test_report_is_written_after_each_ticket(self):
        self.queue(_ticket("t1", ["a/1.swift"], priority=1))
        self.queue(_ticket("t2", ["a/2.swift"], priority=2))
        seen: list[str] = []

        def runner(_cmd, wt: Path):
            if wt.name == "t2":
                seen.append(self.report())
            return 0, dict(OK_META), ""

        factory.SWARM_RUNNER = runner
        rc, _ = self.run_cli()
        self.assertEqual(rc, 0)
        self.assertIn("`t1`", seen[0])
        self.assertIn("Processed:** 2 ticket(s)", self.report())


class InterruptTests(RepoCase):
    def test_interrupt_requeues_running_ticket_and_next_run_backs_up_branch(self):
        self.queue(_ticket("t1", ["a/1.swift"], priority=1))
        self.queue(_ticket("t2", ["a/2.swift"], priority=2))

        def interrupted(_cmd, wt: Path):
            (wt / "partial.txt").write_text("half done\n")
            factory.STOP_EVENT.set()
            return -15, None, ""

        factory.SWARM_RUNNER = interrupted
        rc, _ = self.run_cli()
        self.assertEqual(rc, 1)
        requeued = json.loads((self.paths.queue_dir / "t1.json").read_text())
        self.assertTrue(requeued["_interrupted"])
        self.assertTrue((self.paths.queue_dir / "t2.json").is_file(), "t2 must not start after a stop")
        self.assertFalse(any(self.paths.in_progress_dir.glob("*.json")))
        report = self.report()
        self.assertIn("Stopped early:** interrupted", report)
        self.assertIn("Interrupted (back in the queue)", report)
        log = factory._git(self.repo, "log", "-1", "--format=%s", "factory/t1").stdout
        self.assertIn("WIP [interrupted]", log)

        factory.STOP_EVENT.clear()
        factory.SWARM_RUNNER = lambda _cmd, _wt: (0, dict(OK_META), "")
        rc2, _ = self.run_cli("--ticket", "t1")
        self.assertEqual(rc2, 0)
        self.assertTrue((self.paths.ready_dir / "t1.json").is_file())
        self.assertNotIn("_interrupted", json.loads((self.paths.ready_dir / "t1.json").read_text()))
        backups = factory._git(self.repo, "branch", "--list", "factory-interrupted/*").stdout
        self.assertIn("factory-interrupted/t1-", backups)

    def test_orphaned_in_progress_ticket_is_recovered(self):
        ticket = _ticket("orphan", ["a/1.swift"])
        (self.paths.in_progress_dir / "orphan.json").write_text(json.dumps(ticket))
        wt = self.paths.worktrees_dir / "orphan"
        factory._git(self.repo, "worktree", "add", "-b", "factory/orphan", str(wt), "develop")
        (wt / "leftover.txt").write_text("crash\n")

        recovered = factory.recover_orphaned_tickets(self.paths)
        self.assertEqual(recovered, ["orphan"])
        self.assertTrue(json.loads((self.paths.queue_dir / "orphan.json").read_text())["_interrupted"])
        self.assertFalse((self.paths.in_progress_dir / "orphan.json").exists())
        self.assertFalse(wt.exists())
        files = factory._git(self.repo, "show", "--name-only", "--format=", "factory/orphan").stdout
        self.assertIn("leftover.txt", files)


class T4AndAcceptTests(RepoCase):
    def _ready(self, tid: str) -> None:
        def runner(_cmd, wt: Path):
            (wt / f"{tid}.txt").write_text("fix\n")
            return 0, dict(OK_META), ""

        packet = factory.process_ticket(
            self.queue(_ticket(tid, ["a/1.swift"])), self.config, self.paths, self.paths.runs_dir / "b", "develop",
            swarm_runner=runner,
        )
        self.assertEqual(packet["status"], "ready")

    def test_run_t4_records_result_in_packet(self):
        self._ready("t4-ok")
        calls = []

        def fake(command, cwd, timeout):
            calls.append((command, (cwd / "t4-ok.txt").is_file()))
            return 0, "check-full: PASS"

        result = factory.run_t4(self.paths, self.config, "t4-ok", command_runner=fake)
        self.assertTrue(result["ok"])
        self.assertEqual(calls, [("true", True)])
        packet = json.loads((self.paths.ready_dir / "t4-ok.packet.json").read_text())
        self.assertTrue(packet["t4_auto"]["ok"])
        self.assertIn("Automated T4 Checks", (self.paths.ready_dir / "t4-ok.md").read_text())
        self.assertIn("Reviewer Checklist Verdicts", (self.paths.ready_dir / "t4-ok.md").read_text())
        self.assertFalse((self.paths.worktrees_dir / "t4-t4-ok").exists())

    def test_accept_close_issue_only_with_flag(self):
        for tid in ("gh-07-thing", "gh-08-other"):
            self._ready(tid)
            factory._git(self.repo, "merge", "--no-ff", "-m", f"merge {tid}", f"factory/{tid}")
        calls = []
        factory.GH_RUNNER = lambda args, cwd: (calls.append(args) or (0, "", ""))
        with contextlib.redirect_stdout(io.StringIO()):
            rc_plain = factory.main(["--repo", str(self.repo), "accept", "gh-07-thing"])
            rc_close = factory.main(["--repo", str(self.repo), "accept", "gh-08-other", "--close-issue"])
        self.assertEqual((rc_plain, rc_close), (0, 0))
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][:3], ["issue", "close", "8"])
        self.assertIn("Fixed on `develop` in", calls[0][-1])
        self.assertTrue((self.paths.done_dir / "gh-08-other.json").is_file())

    def test_accept_close_issue_failure_keeps_ticket_ready(self):
        self._ready("gh-09-fail")
        factory._git(self.repo, "merge", "--no-ff", "-m", "merge", "factory/gh-09-fail")
        factory.GH_RUNNER = lambda args, cwd: (1, "", "HTTP 404")
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            rc = factory.main(["--repo", str(self.repo), "accept", "gh-09-fail", "--close-issue"])
        self.assertEqual(rc, 1)
        self.assertTrue((self.paths.ready_dir / "gh-09-fail.json").is_file())


class ImportIssuesTests(RepoCase):
    def test_imports_new_issues_and_skips_existing(self):
        (self.paths.factory_dir / "templates").mkdir(parents=True, exist_ok=True)
        (self.paths.factory_dir / "templates" / "brief-constraints.md").write_text("Implementation constraints:\n- Keep it small.\n")
        (self.paths.done_dir / "gh-05-old.json").write_text("{}")
        issues = [
            {"number": 5, "title": "Old", "body": "x", "labels": [{"name": "bug"}], "url": "u5"},
            {
                "number": 60,
                "title": '"Automatic" muscle metric is hardcoded to Volume, hiding things',
                "body": "**Severity:** High\n\n**Location:**\n- `Loadout/Features/X.swift:1-2`\n",
                "labels": [{"name": "bug"}],
                "url": "https://example.invalid/60",
            },
        ]
        gh_calls = []

        def gh(args, cwd):
            gh_calls.append(args)
            return 0, json.dumps(issues), ""

        dry = intake.import_issues(self.paths, self.config, dry_run=True, gh_runner=gh)
        self.assertEqual([(r["number"], r["action"]) for r in dry], [(5, "skipped"), (60, "would-add")])
        self.assertFalse(list(self.paths.queue_dir.glob("gh-60-*.json")))
        self.assertIn("--label", gh_calls[0])

        intake.import_issues(self.paths, self.config, gh_runner=gh)
        ticket = json.loads((self.paths.queue_dir / "gh-60-automatic-muscle-metric-is-hardcoded.json").read_text())
        self.assertEqual(ticket["priority"], 70)
        self.assertEqual(ticket["plan"], "auto")
        self.assertTrue(ticket["title"].startswith("GH #60: "))
        self.assertTrue(ticket["brief"].startswith("Fix GitHub Issue #60: "))
        self.assertIn("Implementation constraints:", ticket["brief"])
        self.assertTrue(any("RenderPreview" in c for c in ticket["t4_checks"]))
        self.assertEqual(factory.validate_work_order(ticket, self.config, self.repo), [])

        again = intake.import_issues(self.paths, self.config, gh_runner=gh)
        self.assertEqual({r["action"] for r in again}, {"skipped"})


class TestPresencePolicyTests(RepoCase):
    POLICY = {
        "test_presence_policy": {
            "enabled": True,
            "source_prefixes": [
                "Packages/TrainingCore/Sources/",
                "Packages/LoadoutPersistence/Sources/",
                "Packages/LoadoutShared/Sources/",
                "Packages/LoadoutFeatures/Sources/",
            ],
            "test_prefixes": [
                "Packages/TrainingCore/Tests/",
                "Packages/LoadoutPersistence/Tests/",
                "Packages/LoadoutShared/Tests/",
                "Packages/LoadoutFeatures/Tests/",
                "LoadoutUITests/",
            ],
        }
    }

    def test_validate_work_order_allow_no_tests(self):
        base = {
            "id": "tp-check",
            "title": "Check test presence validation",
            "brief": "Verify allow_no_tests accepts bool and rejects non-bool.",
            "tasks": [{"id": "t1", "files": ["Loadout/App"], "prompt": "noop"}],
        }
        self.assertEqual(
            factory.validate_work_order({**base, "allow_no_tests": True}, self.config, self.repo), []
        )
        self.assertEqual(
            factory.validate_work_order({**base, "allow_no_tests": False}, self.config, self.repo), []
        )
        errors = factory.validate_work_order({**base, "allow_no_tests": "yes"}, self.config, self.repo)
        self.assertIn("'allow_no_tests' must be a boolean", errors)

    def test_check_test_presence_rules(self):
        src = "Packages/LoadoutFeatures/Sources/LoadoutFeatures/History/NewModel.swift"
        pkg_test = "Packages/LoadoutFeatures/Tests/LoadoutFeaturesTests/NewModelTests.swift"
        ui_test = "LoadoutUITests/LoadoutUITestsScenarios.swift"
        app_view = "Loadout/Features/History/SomeView.swift"

        reason = factory.check_test_presence([src], self.POLICY)
        self.assertIsNotNone(reason)
        self.assertIn("missing tests:", reason)
        self.assertIn("NewModel.swift", reason)

        self.assertIsNone(factory.check_test_presence([src, pkg_test], self.POLICY))
        self.assertIsNone(factory.check_test_presence([src, ui_test], self.POLICY))
        self.assertIsNone(factory.check_test_presence([src], self.POLICY, allow_no_tests=True))
        self.assertIsNone(factory.check_test_presence([app_view], self.POLICY))
        self.assertIsNone(factory.check_test_presence([src], {"test_presence_policy": {"enabled": False}}))
        self.assertIsNone(factory.check_test_presence([src], {}))


if __name__ == "__main__":
    unittest.main()
