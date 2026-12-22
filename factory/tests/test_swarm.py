#!/usr/bin/env python3
import contextlib
import io
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

import swarm  # noqa: E402


def jsonl(*events) -> str:
    return "\n".join(json.dumps(event) for event in events)


class ParseEventsTests(unittest.TestCase):
    def test_keeps_only_final_message(self):
        raw = jsonl(
            {"type": "step_start", "sessionID": "s", "part": {"id": "p1", "type": "step-start", "messageID": "m1"}},
            {"type": "text", "part": {"id": "t1", "type": "text", "messageID": "m1", "text": "checking"}},
            {
                "type": "tool_use",
                "part": {
                    "id": "u1",
                    "type": "tool",
                    "tool": "shell",
                    "messageID": "m1",
                    "state": {"status": "completed", "input": {"command": "ls"}, "metadata": {"metadata": {"exit": 0}}},
                },
            },
            {"type": "step_finish", "part": {"reason": "tool-calls", "tokens": {"input": 10, "output": 2, "reasoning": 1, "cache": {"read": 5, "write": 0}}}},
            {"type": "step_start", "part": {"id": "p2", "type": "step-start", "messageID": "m2"}},
            {"type": "text", "part": {"id": "t2", "type": "text", "messageID": "m2", "text": "## Result"}},
            {"type": "text", "part": {"id": "t2", "type": "text", "messageID": "m2", "text": "## Result\ndone"}},
            {"type": "step_finish", "part": {"reason": "stop", "tokens": {"input": 20, "output": 5, "reasoning": 0, "cache": {"read": 7, "write": 1}}}},
        )
        parsed = swarm.parse_worker_events(raw)
        self.assertEqual(parsed["summary"], "## Result\ndone")
        self.assertTrue(parsed["stopped_cleanly"])
        self.assertEqual(parsed["steps"], 2)
        self.assertEqual(
            parsed["tokens"],
            {"input": 30, "output": 7, "reasoning": 1, "cache_read": 12, "cache_write": 1},
        )
        self.assertEqual(parsed["tool_failures"], [])
        self.assertEqual(parsed["session_id"], "s")

    def test_reports_failed_tool_and_unclean_stop(self):
        raw = jsonl(
            {
                "type": "tool_use",
                "part": {
                    "id": "u1",
                    "type": "tool",
                    "tool": "shell",
                    "state": {
                        "status": "error",
                        "input": {"command": "cargo test"},
                        "error": "boom",
                        "metadata": {"metadata": {"exit": 101}},
                    },
                },
            },
            {"type": "step_finish", "part": {"reason": "tool-calls", "tokens": {}}},
        )
        parsed = swarm.parse_worker_events(raw)
        self.assertEqual(parsed["summary"], "")
        self.assertFalse(parsed["stopped_cleanly"])
        self.assertEqual(parsed["tool_failures"][0]["tool"], "shell")
        self.assertEqual(parsed["tool_failures"][0]["exit"], 101)

    def test_merges_cumulative_text_snapshots(self):
        raw = jsonl(
            {"type": "text", "part": {"id": "a", "type": "text", "messageID": "m1", "text": "Hello"}},
            {"type": "text", "part": {"id": "b", "type": "text", "messageID": "m1", "text": "Hello world"}},
            {"type": "step_finish", "part": {"reason": "stop", "tokens": {}}},
        )
        self.assertEqual(swarm.parse_worker_events(raw)["summary"], "Hello world")

    def test_empty_output(self):
        parsed = swarm.parse_worker_events("")
        self.assertEqual(parsed["summary"], "")
        self.assertIsNone(parsed["stopped_cleanly"])
        self.assertFalse(parsed["result_found"])
        self.assertIsNone(parsed["error_message"])

    def test_top_level_error_event_message(self):
        raw = jsonl(
            {"type": "error", "sessionID": "",
             "error": {"type": "unknown", "message": "File not found: macos/X.swift"}},
        )
        parsed = swarm.parse_worker_events(raw)
        self.assertEqual(parsed["error_message"], "File not found: macos/X.swift")

    def test_notify_failure_writes_first_line_to_stderr(self):
        buf = io.StringIO()
        with contextlib.redirect_stderr(buf):
            swarm._notify_failure("w1", "error", "exit 1: boom\nsecond line")
        out = buf.getvalue()
        self.assertTrue(out.startswith("swarm: w1 error: exit 1: boom"))
        self.assertNotIn("second line", out)

    def test_extracts_last_result_block_and_ignores_trailing_message(self):
        raw = jsonl(
            {"type": "text", "part": {"id": "t1", "type": "text", "messageID": "m1", "text": "I checked the code."}},
            {"type": "text", "part": {"id": "t2", "type": "text", "messageID": "m2", "text": "Here is the report.\n\n## Result\nFound 2 unchecked paths.\n- a.rs:10\n- b.rs:20"}},
            {"type": "text", "part": {"id": "t3", "type": "text", "messageID": "m3", "text": "Done."}},
            {"type": "step_finish", "part": {"reason": "stop", "tokens": {}}},
        )
        parsed = swarm.parse_worker_events(raw)
        self.assertTrue(parsed["result_found"])
        self.assertEqual(
            parsed["summary"],
            "## Result\nFound 2 unchecked paths.\n- a.rs:10\n- b.rs:20",
        )

    def test_result_block_is_capped_at_eight_lines(self):
        result = "\n".join(f"line {index}" for index in range(12))
        raw = jsonl(
            {"type": "text", "part": {"id": "t1", "type": "text", "messageID": "m1", "text": f"## Result\n{result}"}},
        )
        parsed = swarm.parse_worker_events(raw)
        self.assertEqual(parsed["summary"].count("\n"), 7)
        self.assertTrue(parsed["summary"].startswith("## Result"))

    def test_missing_result_keeps_full_final_message(self):
        raw = jsonl(
            {"type": "text", "part": {"id": "t1", "type": "text", "messageID": "m1", "text": "plain answer"}},
        )
        parsed = swarm.parse_worker_events(raw)
        self.assertEqual(parsed["summary"], "plain answer")
        self.assertFalse(parsed["result_found"])


class GitScopeTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.repo = self._tmp.name
        self.git("init", "-q")
        self.git("config", "user.email", "t@t.t")
        self.git("config", "user.name", "t")
        self.write("a.txt", "a\n")
        self.write("b.txt", "b\n")
        self.write("folder/c.txt", "c\n")
        self.git("add", ".")
        self.git("commit", "-qm", "init")

    def tearDown(self):
        self._tmp.cleanup()

    def git(self, *args):
        return subprocess.run(
            ("git",) + args, cwd=self.repo, check=True, capture_output=True, text=True
        ).stdout

    def write(self, path, content):
        target = Path(self.repo, path)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content)

    def test_detects_and_attributes_changes(self):
        before = swarm.git_snapshot(self.repo)
        self.assertIsNotNone(before)

        self.write("a.txt", "a\nmore\n")
        self.write("new.txt", "x\ny\n")
        after = swarm.git_snapshot(self.repo)
        changed = swarm.changed_paths(before, after)
        self.assertEqual(set(changed), {"a.txt", "new.txt"})

        declared = swarm.declared_files([{"id": "w1", "files": ["a.txt"]}], self.repo)
        self.assertEqual(declared, {"a.txt": ["w1"]})
        self.assertEqual(
            swarm._file_line_counts(self.repo, "a.txt", after["status"].get("a.txt")),
            (1, 0),
        )
        self.assertEqual(
            swarm._file_line_counts(self.repo, "new.txt", after["status"].get("new.txt")),
            (2, 0),
        )

    def test_detects_second_edit_to_already_dirty_file(self):
        self.write("a.txt", "a\none\n")
        before = swarm.git_snapshot(self.repo)
        self.write("a.txt", "a\none\ntwo\n")
        after = swarm.git_snapshot(self.repo)
        self.assertIn("a.txt", swarm.changed_paths(before, after))

    def test_untracked_directory_maps_to_declared_file(self):
        before = swarm.git_snapshot(self.repo)
        self.write("space dir/f.txt", "hi")
        after = swarm.git_snapshot(self.repo)
        self.assertIn("space dir/", swarm.changed_paths(before, after))
        declared = swarm.declared_files(
            [{"id": "w2", "files": ["space dir/f.txt"]}], self.repo
        )
        self.assertEqual(swarm._owners_for("space dir/", declared), ["w2"])

    def test_task_cwd_resolves_declared_paths(self):
        declared = swarm.declared_files(
            [{"id": "w3", "cwd": "folder", "files": ["c.txt"]}], self.repo
        )
        self.assertEqual(declared, {"folder/c.txt": ["w3"]})

    def test_scope_field_is_declared_but_not_attached(self):
        task = {"id": "repair", "scope": ["a.txt", "folder/c.txt"]}
        self.assertEqual(
            swarm.declared_files([task], self.repo),
            {"a.txt": ["repair"], "folder/c.txt": ["repair"]},
        )
        self.assertEqual(swarm.task_declared_paths(task), ["a.txt", "folder/c.txt"])

    def test_attachable_files_skips_missing_paths(self):
        task = {"id": "w", "files": ["a.txt", "to-create.swift", "folder/c.txt"]}
        self.assertEqual(
            swarm.attachable_files(task, self.repo), ["a.txt", "folder/c.txt"]
        )

    def test_attachable_files_skips_directories_and_oversized_files(self):
        with open(Path(self.repo, "big.bin"), "wb") as handle:
            handle.truncate(swarm.MAX_ATTACH_BYTES + 1)
        with open(Path(self.repo, "limit.bin"), "wb") as handle:
            handle.truncate(swarm.MAX_ATTACH_BYTES)
        task = {
            "id": "w",
            "files": ["folder", "folder/", "big.bin", "limit.bin", "a.txt"],
        }
        self.assertEqual(
            swarm.attachable_files(task, self.repo), ["limit.bin", "a.txt"]
        )

    def test_declared_directory_owns_files_inside_it(self):
        declared = swarm.declared_files(
            [
                {"id": "dir", "files": ["folder/"]},
                {"id": "file", "files": ["folder/c.txt"]},
            ],
            self.repo,
        )
        self.assertEqual(swarm._owners_for("folder/new/d.txt", declared), ["dir"])
        self.assertEqual(swarm._owners_for("folder/new/", declared), ["dir"])
        self.assertEqual(
            swarm._owners_for("folder/c.txt", declared), ["file", "dir"]
        )
        self.assertEqual(swarm._owners_for("folder-other/c.txt", declared), [])

    def test_declared_repo_root_owns_everything(self):
        declared = swarm.declared_files([{"id": "all", "files": ["."]}], self.repo)
        self.assertEqual(swarm._owners_for("folder/c.txt", declared), ["all"])

    def test_numstat_lookup_avoids_extra_git_call(self):
        counts = swarm._file_line_counts(
            self.repo, "not-a-real-path.txt", None, {"not-a-real-path.txt": (7, 2)}
        )
        self.assertEqual(counts, (7, 2))


class StateTrackerTests(unittest.TestCase):
    def test_throttles_last_line_updates_but_flushes_status_changes(self):
        with tempfile.TemporaryDirectory() as directory:
            state_file = Path(directory, "state.json")
            tracker = swarm.StateTracker(
                [{"id": "w1"}],
                "model",
                str(state_file),
                "run",
                Path(directory),
                flush_interval=60.0,
            )
            tracker.update("w1", last_line="working quietly")
            self.assertEqual(json.loads(state_file.read_text())["workers"]["w1"]["status"], "queued")
            tracker.update("w1", status="running", last_line="started")
            state = json.loads(state_file.read_text())
            self.assertEqual(state["workers"]["w1"]["status"], "running")
            tracker.finish()
            self.assertIsNotNone(json.loads(state_file.read_text())["finished_at"])

    def test_add_worker_registers_repair_member(self):
        with tempfile.TemporaryDirectory() as directory:
            state_file = Path(directory, "state.json")
            tracker = swarm.StateTracker(
                [{"id": "w1"}], "model", str(state_file), "run", Path(directory)
            )
            tracker.add_worker(
                {"id": "repair-1", "model": "opencode-go/deepseek-v4.1-flash"},
                "model",
            )
            worker = json.loads(state_file.read_text())["workers"]["repair-1"]
            self.assertEqual(worker["status"], "queued")
            self.assertEqual(worker["model"], "opencode-go/deepseek-v4.1-flash")

    def test_schema_v2_static_and_live_fields(self):
        with tempfile.TemporaryDirectory() as directory:
            state_file = Path(directory, "state.json")
            tracker = swarm.StateTracker(
                [
                    {
                        "id": "w1",
                        "worktree": True,
                        "agent": "reviewer",
                        "files": ["src/a.py"],
                        "_order": 3,
                        "_attempt": 2,
                    },
                    {"id": "w2", "timeout": 120},
                ],
                "model",
                str(state_file),
                "run",
                Path(directory),
                default_timeout=300,
            )
            state = json.loads(state_file.read_text())
            self.assertEqual(state["schema_version"], 2)
            w1 = state["workers"]["w1"]
            self.assertEqual(w1["timeout"], 300)          # default applied
            self.assertEqual(w1["worktree"], True)
            self.assertEqual(w1["agent"], "reviewer")
            self.assertEqual(w1["files"], ["src/a.py"])
            self.assertEqual(w1["order"], 3)
            self.assertEqual(w1["attempt"], 2)
            self.assertEqual(w1["cwd"], ".")
            self.assertEqual(w1["steps"], 0)
            self.assertEqual(w1["tokens"]["input"], 0)
            self.assertIsNone(w1["session_id"])
            self.assertEqual(state["workers"]["w2"]["timeout"], 120)  # per-task wins

    def test_add_worker_carries_v2_fields(self):
        with tempfile.TemporaryDirectory() as directory:
            state_file = Path(directory, "state.json")
            tracker = swarm.StateTracker(
                [{"id": "w1"}], "model", str(state_file), "run", Path(directory)
            )
            tracker.add_worker(
                {"id": "repair-1", "timeout": 600, "worktree": "fix-x"},
                "model",
                300,
            )
            worker = json.loads(state_file.read_text())["workers"]["repair-1"]
            self.assertEqual(worker["timeout"], 600)
            self.assertEqual(worker["worktree"], "fix-x")
            self.assertEqual(worker["steps"], 0)
            self.assertEqual(worker["tokens"]["output"], 0)

    def test_registry_mirror_written_and_updated(self):
        with tempfile.TemporaryDirectory() as directory:
            state_file = Path(directory) / "custom" / "state.json"
            registry_file = Path(directory) / "registry" / "runs" / "run-x.json"
            tracker = swarm.StateTracker(
                [{"id": "w1"}], "model", str(state_file), "run-x", Path(directory),
                registry_file=registry_file,
            )
            mirrored = json.loads(registry_file.read_text())
            self.assertEqual(mirrored["run_id"], "run-x")
            self.assertEqual(mirrored["pid"], os.getpid())
            self.assertEqual(mirrored["state_file"], str(state_file))
            tracker.finish()
            self.assertIsNotNone(json.loads(registry_file.read_text())["finished_at"])


class AccumulatorSnapshotTests(unittest.TestCase):
    def test_snapshot_matches_result_totals(self):
        acc = swarm.WorkerEventAccumulator()
        for line in jsonl(
            {"type": "step_start", "sessionID": "sess-9", "part": {"id": "p1", "type": "step-start"}},
            {"type": "text", "part": {"id": "t1", "type": "text", "messageID": "m1", "text": "## Result\ndone"}},
            {"type": "step_finish", "part": {"reason": "tool-calls", "tokens": {"input": 10, "output": 2, "reasoning": 1, "cache": {"read": 5, "write": 0}}}},
        ).splitlines():
            acc.feed_line(line)
        snap = acc.snapshot()
        self.assertEqual(snap["steps"], 1)
        self.assertEqual(snap["session_id"], "sess-9")
        self.assertEqual(snap["tokens"]["input"], 10)
        self.assertEqual(snap["tokens"]["cache_read"], 5)
        result = acc.result()
        self.assertEqual(result["steps"], snap["steps"])
        self.assertEqual(result["tokens"], snap["tokens"])
        self.assertEqual(result["session_id"], snap["session_id"])


class HelperTests(unittest.TestCase):
    def test_verify_skip_reason(self):
        self.assertEqual(
            swarm._verify_skip_reason(
                [{"id": "a", "status": "error"}, {"id": "b", "status": "ok"}], False
            ),
            "worker(s) failed: a",
        )
        self.assertIsNone(
            swarm._verify_skip_reason([{"id": "a", "status": "timeout"}], True)
        )
        self.assertIsNone(
            swarm._verify_skip_reason([{"id": "a", "status": "ok"}], False)
        )
        self.assertEqual(
            swarm._verify_skip_reason([{"id": "a", "status": "stalled"}], False),
            "worker(s) failed: a",
        )

    def test_service_detection_uses_status_output(self):
        with mock.patch("swarm.subprocess.run") as run:
            run.return_value = mock.Mock(returncode=0, stdout="http://127.0.0.1:1234\n", stderr="")
            self.assertTrue(swarm._opencode_service_running())
            run.return_value = mock.Mock(returncode=0, stdout="", stderr="")
            self.assertFalse(swarm._opencode_service_running())

    def test_reads_tasks_from_stdin(self):
        with mock.patch("swarm.sys.stdin", io.StringIO('[{"id": "a"}]')):
            self.assertEqual(swarm._read_tasks_text("-"), '[{"id": "a"}]')

    def test_refuses_terminal_stdin(self):
        terminal = mock.Mock()
        terminal.isatty.return_value = True
        with mock.patch("swarm.sys.stdin", terminal):
            with self.assertRaises(OSError):
                swarm._read_tasks_text("-")


class CoordinationTests(unittest.TestCase):
    def test_sibling_brief_lists_other_workers_and_excludes_self(self):
        tasks = [
            {"id": "edit", "files": ["src/a.py"]},
            {"id": "audit"},
            {"id": "isolated", "files": ["src/b.py"], "worktree": True},
        ]
        brief = swarm.build_sibling_brief(tasks, "edit")
        self.assertIn("- audit — no declared paths", brief)
        self.assertIn("- isolated — src/b.py [isolated worktree]", brief)
        self.assertNotIn("- edit —", brief)
        self.assertIn("Do not modify paths owned by another worker", brief)

    def test_sibling_brief_is_capped(self):
        tasks = [{"id": f"w{index}", "files": [f"f{index}.py"]} for index in range(12)]
        brief = swarm.build_sibling_brief(tasks, "w0")
        self.assertEqual(brief.count("- w"), swarm.MAX_SIBLING_BRIEFS)
        self.assertIn("and 3 more workers", brief)

    def test_sibling_brief_does_not_suppress_report_contract(self):
        task = {
            "prompt": "Fix the parser.",
            "_brief": "Report a needed path in `## Result` instead.",
        }
        prompt = swarm._compose_prompt(task, True)
        self.assertIn("Fix the parser.", prompt)
        self.assertIn(swarm.REPORT_CONTRACT, prompt)

    def test_real_result_header_suppresses_contract(self):
        prompt = swarm._with_contract("Do it.\n\n## Result\ndone", True)
        self.assertEqual(prompt, "Do it.\n\n## Result\ndone")

    def test_overlap_detects_same_file_and_parent_directory(self):
        tasks = [
            {"id": "a", "files": ["src/a.py"]},
            {"id": "b", "files": ["src/a.py"]},
            {"id": "c", "files": ["src/dir"]},
            {"id": "d", "files": ["src/dir/x.py"]},
            {"id": "e", "files": ["src/e.py"]},
            {"id": "f", "files": ["src/e.py"], "worktree": True},
        ]
        conflicts = swarm.overlapping_tasks(tasks)
        self.assertIn("a", conflicts)
        self.assertIn("b", conflicts)
        self.assertIn("c", conflicts)
        self.assertIn("d", conflicts)
        self.assertNotIn("e", conflicts)
        self.assertNotIn("f", conflicts)

    def test_repair_prompt_keeps_task_and_failure_evidence(self):
        prompt = swarm._repair_prompt(
            {"prompt": "Fix the parser."},
            {"status": "error", "error": "boom", "summary": "## Result\nfailed"},
        )
        self.assertTrue(prompt.startswith("Fix the parser."))
        self.assertIn("## Previous attempt", prompt)
        self.assertIn("Status: error", prompt)
        self.assertIn("Error: boom", prompt)
        self.assertIn("failed", prompt)
        self.assertNotIn("## Result", prompt)

    def test_repair_worker_prompt_includes_verify_and_worker_evidence(self):
        prompt = swarm.build_repair_worker_prompt(
            {"command": "pytest", "returncode": 1, "output_tail": "1 failed"},
            [
                {
                    "id": "edit",
                    "status": "ok",
                    "files_changed": [{"path": "a.py"}],
                    "summary": "## Result\ntests pass",
                }
            ],
        )
        self.assertIn("pytest", prompt)
        self.assertIn("1 failed", prompt)
        self.assertIn("- edit: ok; changed a.py; tests pass", prompt)
        self.assertIn("Re-run the verification command", prompt)

    def test_stall_expiry(self):
        self.assertTrue(swarm._stall_expired(100.0, 130.0, 20))
        self.assertFalse(swarm._stall_expired(100.0, 115.0, 20))
        self.assertFalse(swarm._stall_expired(100.0, 300.0, 0))


class TimeoutTests(unittest.TestCase):
    def test_effective_limits(self):
        self.assertEqual(swarm._effective_limits({}, 300, 1800), (300, 1800))
        self.assertEqual(
            swarm._effective_limits({"timeout": 600, "max_time": 3600}, 300, 1800),
            (600, 3600),
        )
        self.assertEqual(
            swarm._effective_limits({"timeout": 0, "max_time": 0}, 300, 1800), (0, 0)
        )
        self.assertEqual(
            swarm._effective_limits({"timeout": "bad", "max_time": None}, 300, 1800),
            (300, 1800),
        )
        self.assertEqual(
            swarm._effective_limits({"timeout": -5}, 300, 1800), (0, 1800)
        )

    def test_escalated_timeout(self):
        self.assertEqual(swarm._escalated_timeout(300, 1.5, 1), 300)
        self.assertEqual(swarm._escalated_timeout(300, 1.5, 2), 450)
        self.assertEqual(swarm._escalated_timeout(300, 1.5, 3), 675)
        self.assertEqual(swarm._escalated_timeout(0, 1.5, 2), 0)
        self.assertEqual(swarm._escalated_timeout(300, 0.5, 2), 300)
        self.assertEqual(swarm._escalated_timeout(300, "bad", 2), 300)

    def test_human_duration(self):
        self.assertEqual(swarm._human_duration(0), "0s")
        self.assertEqual(swarm._human_duration(45), "45s")
        self.assertEqual(swarm._human_duration(90), "1.5 min")
        self.assertEqual(swarm._human_duration(300), "5 min")
        self.assertEqual(swarm._human_duration(450), "7.5 min")
        self.assertEqual(swarm._human_duration(1800), "30 min")

    def test_time_budget_block(self):
        block = swarm._time_budget_block(300, 1800)
        self.assertIn("## Time budget", block)
        self.assertIn("30 min total", block)
        self.assertIn("5 min without producing output", block)
        self.assertIn("targeted builds", block)
        self.assertEqual(swarm._time_budget_block(0, 0), "")

    def test_compose_prompt_adds_budget_once(self):
        prompt = swarm._compose_prompt({"id": "w", "prompt": "do it"}, False, 300, 1800)
        self.assertIn("## Time budget", prompt)
        self.assertEqual(prompt.count("## Time budget"), 1)
        self.assertNotIn(swarm.REPORT_CONTRACT, prompt)
        with_contract = swarm._compose_prompt(
            {"id": "w", "prompt": "do it"}, True, 300, 1800
        )
        self.assertIn("## Result", with_contract)
        existing = swarm._compose_prompt(
            {"id": "w", "prompt": "do it\n\n## Time budget\nmine"}, False, 300, 1800
        )
        self.assertEqual(existing.count("## Time budget"), 1)

    def _run_fake(self, script, *, timeout=1, max_time=0, stall=0, task=None):
        task = dict(task or {})
        task.setdefault("id", "w")
        task.setdefault("prompt", "do the work")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            bindir = tmp_path / "bin"
            bindir.mkdir()
            exe = bindir / "opencode"
            exe.write_text(script)
            exe.chmod(0o755)
            log_dir = tmp_path / "logs"
            log_dir.mkdir()
            tracker = swarm.StateTracker(
                [task], "model", str(tmp_path / "state.json"), "run", log_dir,
                default_timeout=timeout, default_max_time=max_time,
            )
            old_path = os.environ.get("PATH", "")
            os.environ["PATH"] = f"{bindir}:{old_path}"
            try:
                return swarm.run_worker(
                    task, "model", timeout, max_time, 1200, log_dir, tracker,
                    True, False, False, stall,
                )
            finally:
                os.environ["PATH"] = old_path

    def test_busy_worker_survives_idle_timeout(self):
        script = """#!/usr/bin/env python3
import json
import time
for i in range(6):
    part = {"id": "t", "type": "text", "messageID": "m", "text": f"working {i}"}
    print(json.dumps({"type": "text", "part": part}), flush=True)
    time.sleep(0.3)
print(json.dumps({"type": "step_finish", "part": {"id": "f", "type": "step-finish", "reason": "stop"}}), flush=True)
"""
        result = self._run_fake(script, timeout=1, max_time=0)
        self.assertEqual(result["status"], "ok")
        self.assertGreaterEqual(result["duration_seconds"], 1.0)

    def test_idle_timeout_salvages_partial_summary(self):
        script = """#!/usr/bin/env python3
import json
import time
part = {"id": "t", "type": "text", "messageID": "m", "text": "half done"}
print(json.dumps({"type": "text", "part": part}), flush=True)
time.sleep(5)
"""
        result = self._run_fake(script, timeout=1, max_time=0)
        self.assertEqual(result["status"], "timeout")
        self.assertIn("idle", result["error"])
        self.assertIn("half done", result["summary"])
        self.assertEqual(result["last_activity"], "half done")
        self.assertGreaterEqual(result["idle_seconds"], 0.5)

    def test_max_time_cap_kills_busy_worker(self):
        script = """#!/usr/bin/env python3
import json
import time
while True:
    part = {"id": "t", "type": "text", "messageID": "m", "text": "still going"}
    print(json.dumps({"type": "text", "part": part}), flush=True)
    time.sleep(0.15)
"""
        result = self._run_fake(script, timeout=30, max_time=1)
        self.assertEqual(result["status"], "timeout")
        self.assertIn("max time 1s", result["error"])
        self.assertIn("still going", result["summary"])

    def test_stall_salvages_partial_summary(self):
        script = """#!/usr/bin/env python3
import json
import time
part = {"id": "t", "type": "text", "messageID": "m", "text": "half done"}
print(json.dumps({"type": "text", "part": part}), flush=True)
time.sleep(5)
"""
        result = self._run_fake(script, timeout=30, max_time=0, stall=1)
        self.assertEqual(result["status"], "stalled")
        self.assertIn("stalled", result["error"])
        self.assertIn("half done", result["summary"])

    def test_retry_escalates_timeout_through_main(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            bindir = tmp_path / "bin"
            bindir.mkdir()
            argv_log = tmp_path / "argv.log"
            exe = bindir / "opencode"
            exe.write_text(
                "#!/usr/bin/env python3\n"
                "import sys\n"
                f"with open({str(argv_log)!r}, 'a') as handle:\n"
                "    handle.write(repr(sys.argv) + '\\n')\n"
                "sys.exit(1)\n"
            )
            exe.chmod(0o755)
            tasks_file = tmp_path / "tasks.json"
            tasks_file.write_text(
                json.dumps([{"id": "w", "prompt": "do the thing"}])
            )
            state_file = tmp_path / "state.json"
            log_dir = tmp_path / "logs"
            argv = [
                "swarm.py", "--tasks-file", str(tasks_file), "--timeout", "300",
                "--max-time", "0", "--repair-rounds", "1", "--standalone", "--no-git",
                "--no-triage",
                "--state-file", str(state_file), "--log-dir", str(log_dir), "--output", "json",
            ]
            old_path = os.environ.get("PATH", "")
            os.environ["PATH"] = f"{bindir}:{old_path}"
            try:
                with mock.patch.object(sys, "argv", argv), contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaises(SystemExit) as caught:
                        swarm.main()
            finally:
                os.environ["PATH"] = old_path
            self.assertEqual(caught.exception.code, 1)
            state = json.loads(state_file.read_text())
            self.assertEqual(state["workers"]["w"]["timeout"], 450)
            self.assertEqual(state["workers"]["w"]["attempt"], 2)
            lines = argv_log.read_text().splitlines()
            run_lines = [line for line in lines if "'run'" in line]
            self.assertEqual(len(run_lines), 2)
            self.assertIn("#retry1", lines[1])

    def _run_fake_keep(self, script, *, timeout=5, max_time=0, stall=0, task_extra=None):
        tmpdir = tempfile.TemporaryDirectory()
        self.addCleanup(tmpdir.cleanup)
        tmp_path = Path(tmpdir.name)
        bindir = tmp_path / "bin"
        bindir.mkdir()
        exe = bindir / "opencode"
        exe.write_text(script)
        exe.chmod(0o755)
        log_dir = tmp_path / "logs"
        log_dir.mkdir()
        task = {"id": "w", "prompt": "do the work", **(task_extra or {})}
        tracker = swarm.StateTracker(
            [task], "model", str(tmp_path / "state.json"), "run", log_dir,
            default_timeout=timeout, default_max_time=max_time,
        )
        old_path = os.environ.get("PATH", "")
        os.environ["PATH"] = f"{bindir}:{old_path}"
        try:
            result = swarm.run_worker(
                task, "model", timeout, max_time, 1200, log_dir, tracker,
                True, False, False, stall, kill_grace=0,
            )
        finally:
            os.environ["PATH"] = old_path
        return result

    def test_live_transcript_is_written(self):
        script = """#!/usr/bin/env python3
import json
print(json.dumps({"type": "text", "part": {"id": "t", "type": "text", "messageID": "m", "text": "## Result\\ndone"}}), flush=True)
print(json.dumps({"type": "step_finish", "part": {"id": "f", "type": "step-finish", "reason": "stop"}}), flush=True)
"""
        result = self._run_fake_keep(script, timeout=5, max_time=0)
        self.assertEqual(result["status"], "ok")
        live = Path(result["live_log_file"]).read_text()
        self.assertIn('"type": "text"', live)
        self.assertIn('"type": "step_finish"', live)
        self.assertTrue(Path(result["log_file"]).exists())
        self.assertEqual(swarm._ACTIVE_PROCS, set())

    def test_review_summary_is_never_truncated(self):
        # A long review (VERDICT first, 8 checklist lines) must reach the verdict
        # parser whole; the default 1200-char tail cut used to drop the VERDICT
        # line and early items (GH #30 was blocked with verdict UNKNOWN).
        review = "## Result\\nVERDICT: PASS\\n" + "\\n".join(
            f"- [PASS] {n}. " + "evidence " * 30 for n in range(1, 9)
        )
        script = f"""#!/usr/bin/env python3
import json
text = "{review}"
print(json.dumps({{"type": "text", "part": {{"id": "t", "type": "text", "messageID": "m", "text": text}}}}), flush=True)
print(json.dumps({{"type": "step_finish", "part": {{"id": "f", "type": "step-finish", "reason": "stop"}}}}), flush=True)
"""
        checklist = [f"item {n}" for n in range(1, 9)]
        cut = self._run_fake_keep(script)
        self.assertNotEqual(
            swarm.resolve_review_verdict(cut["summary"], checklist, strict=True)[0], "PASS"
        )
        task = swarm.build_review_task(
            "review", "brief", [], ["a.py"], None, "/repo", "model", 300, 600
        )
        self.assertEqual(task["_max_output_chars"], 0)
        whole = self._run_fake_keep(
            script, task_extra={"_max_output_chars": 0, "_review": True}
        )
        verdict, items, missing = swarm.resolve_review_verdict(
            whole["summary"], checklist, strict=True
        )
        self.assertEqual((verdict, len(items), missing), ("PASS", 8, []))

    def test_sibling_ticket_worktrees_are_never_treated_as_worker_worktrees(self):
        # With --parallel-tickets a sibling ticket's worktree can appear in the
        # repo-wide worktree list mid-wave; GH #41's swarm merged and removed
        # GH #44's ticket worktree that way.
        ticket = {"branch": "refs/heads/factory/gh-44-library-detail-views-snapshot"}
        backup = {"branch": "refs/heads/factory-interrupted/gh-30-x-20261221"}
        worker = {"branch": "refs/heads/opencode/brave-otter"}
        self.assertTrue(swarm._is_ticket_worktree(ticket))
        self.assertTrue(swarm._is_ticket_worktree(backup))
        self.assertFalse(swarm._is_ticket_worktree(worker))
        self.assertFalse(swarm._is_ticket_worktree({}))
        self.assertFalse(swarm._is_ticket_worktree(None))

    def test_terminate_process_group_escalates_after_grace(self):
        proc = subprocess.Popen(
            [sys.executable, "-c",
             "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); "
             "print('ready', flush=True); time.sleep(10)"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            start_new_session=True,
        )
        try:
            self.assertEqual(proc.stdout.readline().strip(), "ready")
            started = time.monotonic()
            swarm._terminate_process_group(proc, grace=0.2)
            proc.wait(timeout=3)
            self.assertGreaterEqual(time.monotonic() - started, 0.1)
            self.assertEqual(proc.returncode, -signal.SIGKILL)
        finally:
            if proc.poll() is None:
                proc.kill()
            proc.stdout.close()
            proc.stderr.close()

    def test_terminate_process_group_returns_early(self):
        proc = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(10)"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            start_new_session=True,
        )
        try:
            started = time.monotonic()
            swarm._terminate_process_group(proc, grace=5)
            proc.wait(timeout=3)
            self.assertLess(time.monotonic() - started, 1.5)
            self.assertNotEqual(proc.returncode, 0)
        finally:
            if proc.poll() is None:
                proc.kill()
            proc.stdout.close()
            proc.stderr.close()

    def test_verify_survives_when_it_keeps_outputting(self):
        with tempfile.TemporaryDirectory() as directory:
            result = swarm.run_verify(
                directory,
                "printf 'tick\\n'; sleep 0.4; printf 'tick\\n'; sleep 0.4; "
                "printf 'tick\\n'; sleep 0.4",
                timeout=1,
                max_time=0,
            )
        self.assertTrue(result["ok"])
        self.assertFalse(result["timed_out"])
        self.assertEqual(swarm._ACTIVE_PROCS, set())

    def test_verify_idle_timeout(self):
        with tempfile.TemporaryDirectory() as directory:
            result = swarm.run_verify(
                directory, "printf 'start\\n'; sleep 5", timeout=1, max_time=0
            )
        self.assertFalse(result["ok"])
        self.assertTrue(result["timed_out"])
        self.assertIn("Timed out after 1s idle", result["output_tail"])
        self.assertEqual(swarm._ACTIVE_PROCS, set())

    def test_verify_max_time_cap(self):
        with tempfile.TemporaryDirectory() as directory:
            result = swarm.run_verify(
                directory,
                "while true; do echo tick; sleep 0.2; done",
                timeout=30,
                max_time=1,
            )
        self.assertFalse(result["ok"])
        self.assertTrue(result["timed_out"])
        self.assertIn("Exceeded max time 1s", result["output_tail"])
        self.assertEqual(swarm._ACTIVE_PROCS, set())


class DigestTests(unittest.TestCase):
    def meta(self, **worker):
        base_worker = {
            "id": "audit",
            "status": "ok",
            "model": "opencode-go/deepseek-v4.1-flash",
            "duration_seconds": 3.2,
            "worktree": False,
            "summary": "## Result\nFound 2 unchecked paths.\n- a.rs:10\n- b.rs:20",
            "result_found": True,
            "error": None,
            "tool_failures": [],
            "files_changed": [],
        }
        base_worker.update(worker)
        return {
            "run_id": "run-1",
            "duration_seconds": 3.2,
            "workers": [base_worker],
            "git": {
                "available": True,
                "out_of_scope": [],
                "unattributed_changes": [],
                "new_worktrees": [],
            },
            "verify": None,
            "results_file": "/tmp/results.json",
            "log_dir": "/tmp/logs",
        }

    def render(self, meta, max_chars=6000):
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            swarm.print_summary(meta, max_chars)
        return buffer.getvalue()

    def test_read_only_summary_is_printed(self):
        output = self.render(self.meta())
        self.assertIn("report", output)
        self.assertIn("Found 2 unchecked paths.", output)
        self.assertIn("a.rs:10", output)

    def test_edit_worker_summary_is_compact(self):
        output = self.render(
            self.meta(
                id="edit",
                summary="## Result\nFiles changed: a.rs\ncargo test passed",
                files_changed=[{"path": "a.rs", "added": 2, "removed": 1}],
            )
        )
        self.assertIn("cargo test passed", output)
        self.assertNotIn("Files changed: a.rs", output)

    def test_file_list_is_capped(self):
        files = [
            {"path": f"f{index}.rs", "added": 1, "removed": 0}
            for index in range(10)
        ]
        output = self.render(self.meta(files_changed=files))
        self.assertIn("f7.rs", output)
        self.assertNotIn("f8.rs", output)
        self.assertIn("+2 more", output)

    def test_verify_skip_is_reported(self):
        meta = self.meta()
        meta["verify"] = {
            "command": "cargo test",
            "ok": False,
            "returncode": None,
            "duration_seconds": 0.0,
            "skipped": True,
            "reason": "worker(s) failed: audit",
        }
        output = self.render(meta)
        self.assertIn("verify: skipped", output)

    def test_digest_hard_cap(self):
        output = self.render(self.meta(), max_chars=120)
        self.assertLessEqual(len(output), 200)
        self.assertIn("digest truncated", output)

    def test_repairs_and_auto_worktree_are_reported(self):
        meta = self.meta()
        meta["auto_worktree"] = ["audit"]
        meta["repairs"] = [
            {
                "round": 1,
                "retried": ["audit"],
                "repair_worker": "repair-1",
                "verify_ok": True,
            }
        ]
        meta["verify_history"] = [{"ok": False}, {"ok": True}]
        output = self.render(meta)
        self.assertIn("auto-worktree: audit (overlapping scopes)", output)
        self.assertIn("repair 1: retried audit; repair-1; verify ok", output)
        self.assertIn("verify attempts: FAILED → ok", output)

    def test_stalled_worker_is_counted_and_explained(self):
        output = self.render(
            self.meta(status="stalled", error="Worker stalled: no output for 90s.")
        )
        self.assertIn("1 stalled", output)
        self.assertIn("Worker stalled", output)

    def test_timeout_partial_line_is_reported(self):
        output = self.render(self.meta(
            status="timeout",
            error="Worker timed out after 300s idle (no new events).",
            summary="## Result\nkept A\nleft B",
        ))
        self.assertIn("! Partial: kept A", output)

    def test_retry_budget_line_is_reported(self):
        meta = self.meta()
        meta["repairs"] = [{
            "round": 1,
            "retried": ["audit"],
            "repair_worker": None,
            "verify_ok": None,
            "budgets": ["audit 300s→450s (cap 1800s→2700s)"],
        }]
        output = self.render(meta)
        self.assertIn("repair 1: retried audit", output)
        self.assertIn("timeout: audit 300s→450s (cap 1800s→2700s)", output)

    def test_warning_partial_is_reported(self):
        output = self.render(self.meta(
            status="warning",
            error="Worker stopped without a clean finish (reason=tool-calls).",
            summary="## Result\npartial work\nleft: tests",
        ))
        self.assertIn("! Partial: partial work", output)

    def test_review_pass_fail_skipped_and_issues(self):
        meta = self.meta()
        meta["review"] = {
            "status": "ok",
            "verdict": "PASS",
            "duration_seconds": 2.5,
            "summary": "## Result\nVERDICT: PASS\nlooks good",
        }
        output = self.render(meta)
        self.assertIn("review: PASS (2.5s)", output)
        self.assertNotIn("looks good", output)

        meta["review"] = {
            "status": "ok",
            "verdict": "FAIL",
            "duration_seconds": 3.0,
            "summary": "## Result\nVERDICT: FAIL\n- a.py: off by one\n- tests missing",
        }
        output = self.render(meta)
        self.assertIn("review: FAIL (3.0s)", output)
        self.assertIn("! - a.py: off by one", output)
        self.assertIn("! - tests missing", output)
        self.assertNotIn("VERDICT: FAIL", output)

        meta["review"] = {"skipped": True, "reason": "verify failed"}
        output = self.render(meta)
        self.assertIn("review: skipped (verify failed)", output)

    def test_triage_lines_and_plan_summary(self):
        meta = self.meta()
        meta["plan"] = {"summary": "Add parser tests", "tasks": 2}
        meta["triage"] = {
            "diagnosis": {
                "status": "ok",
                "summary": "## Result\nDiagnosis: stale fixture\nFix: update fixture.py",
            },
            "fix": {"status": "ok", "duration_seconds": 3.1, "error": None},
            "recovered": True,
        }
        output = self.render(meta)
        self.assertIn("plan: Add parser tests", output)
        self.assertIn("triage: Diagnosis: stale fixture", output)
        self.assertIn("triage-fix: ok (3.1s) recovered", output)
        self.assertNotIn("Fix: update fixture.py", output)

        meta["triage"]["recovered"] = False
        output = self.render(meta)
        self.assertIn("triage-fix: ok (3.1s)", output)
        self.assertNotIn("recovered", output)
        self.assertIn("! Fix: update fixture.py", output)


class DelegationFeatureTests(unittest.TestCase):
    def test_deepseek_flash_is_default_for_every_role(self):
        self.assertEqual(swarm.DEFAULT_MODEL, "opencode-go/deepseek-v4.1-flash")
        for constant in (
            swarm.DEFAULT_REPAIR_MODEL,
            swarm.DEFAULT_REVIEW_MODEL,
            swarm.DEFAULT_PLANNER_MODEL,
            swarm.DEFAULT_TRIAGE_MODEL,
        ):
            self.assertEqual(constant, "opencode-go/deepseek-v4.1-flash")

    def test_acceptance_criteria_are_rendered_before_budget_and_contract(self):
        task = {
            "id": "w",
            "prompt": "Fix the parser.",
            "acceptance": ["cargo test -p parse passes", "no new warnings"],
        }
        prompt = swarm._compose_prompt(task, True, 300, 1800)
        self.assertIn("## Acceptance criteria", prompt)
        self.assertIn("- cargo test -p parse passes", prompt)
        self.assertIn("- no new warnings", prompt)
        self.assertLess(
            prompt.index("## Acceptance criteria"), prompt.index("## Time budget")
        )
        self.assertLess(
            prompt.index("## Time budget"), prompt.rindex("## Result")
        )

    def test_acceptance_string_and_existing_header_are_handled(self):
        prompt = swarm._compose_prompt(
            {"id": "w", "prompt": "Do it.", "acceptance": "tests pass"}, True
        )
        self.assertIn("- tests pass", prompt)
        existing = swarm._compose_prompt(
            {
                "id": "w",
                "prompt": "Do it.\n\n## Acceptance criteria\n- mine",
                "acceptance": ["theirs"],
            },
            False,
        )
        self.assertEqual(existing.count("## Acceptance criteria"), 1)
        self.assertNotIn("theirs", existing)
        self.assertEqual(swarm._acceptance_block({}), "")

    def test_review_prompt_task_and_verdict_parser(self):
        prompt = swarm.build_review_prompt(
            "Make the parser reject empty input",
            [
                {
                    "id": "edit",
                    "status": "ok",
                    "files_changed": [{"path": "parse.py"}],
                    "summary": "## Result\nadded validation",
                }
            ],
            ["parse.py", "parse_test.py"],
            {"command": "pytest", "ok": True, "returncode": 0},
        )
        self.assertIn("Make the parser reject empty input", prompt)
        self.assertIn("parse.py", prompt)
        self.assertIn("parse_test.py", prompt)
        self.assertIn("passed (exit 0): `pytest`", prompt)
        self.assertIn("VERDICT: PASS", prompt)
        self.assertIn("Do not modify any files", prompt)

        task = swarm.build_review_task(
            "review",
            "brief",
            [],
            ["a.py"],
            None,
            "/repo",
            "opencode-go/deepseek-v4.1-flash",
            300,
            600,
        )
        self.assertEqual(task["id"], "review")
        self.assertTrue(task["_no_contract"])
        self.assertNotIn("files", task)
        self.assertNotIn("scope", task)

        self.assertEqual(swarm.parse_review_verdict("## Result\nVERDICT: PASS\nok"), "PASS")
        self.assertEqual(
            swarm.parse_review_verdict("## Result\nVERDICT: FAIL\n- a.py: bug"), "FAIL"
        )
        self.assertEqual(swarm.parse_review_verdict("## Result\nPASS"), "PASS")
        self.assertEqual(swarm.parse_review_verdict("## Result\nlooks fine"), "UNKNOWN")

    def test_review_items_force_fail_and_strict_missing_items(self):
        checklist = ["Layering", "File size", "Tests"]
        all_pass = "## Result\nVERDICT: PASS\n- [PASS] 1. ok a.swift:1\n- [PASS] 2. ok\n- [PASS] 3. ok"
        verdict, items, missing = swarm.resolve_review_verdict(all_pass, checklist)
        self.assertEqual((verdict, len(items), missing), ("PASS", 3, []))

        one_fail = "## Result\nVERDICT: PASS\n- [PASS] 1. ok\n- [FAIL] 2) b.swift is 512 lines\n- [PASS] 3. ok"
        verdict, items, _ = swarm.resolve_review_verdict(one_fail, checklist)
        self.assertEqual(verdict, "FAIL")
        self.assertEqual(items[1], {"index": 2, "status": "FAIL", "text": "b.swift is 512 lines"})

        partial = "## Result\nVERDICT: PASS\n- [PASS] 1. ok"
        self.assertEqual(swarm.resolve_review_verdict(partial, checklist)[0], "PASS")
        verdict, _, missing = swarm.resolve_review_verdict(partial, checklist, strict=True)
        self.assertEqual((verdict, missing), ("FAIL", [2, 3]))
        self.assertEqual(swarm.resolve_review_verdict("## Result\nVERDICT: PASS", [], strict=True)[0], "PASS")

    def test_review_skip_reason_and_failure(self):
        self.assertEqual(
            swarm.review_skip_reason([{"id": "a", "status": "error"}], None),
            "worker(s) failed: a",
        )
        self.assertEqual(
            swarm.review_skip_reason(
                [], {"ok": False, "command": "pytest", "returncode": 1}
            ),
            "verify failed",
        )
        self.assertIn(
            "verify skipped",
            swarm.review_skip_reason([], {"skipped": True, "reason": "worker failed"}),
        )
        self.assertIsNone(swarm.review_skip_reason([{"id": "a", "status": "ok"}], None))
        self.assertFalse(swarm.review_failed(None))
        self.assertFalse(swarm.review_failed({"skipped": True}))
        self.assertFalse(
            swarm.review_failed({"status": "ok", "verdict": "PASS"})
        )
        self.assertTrue(swarm.review_failed({"status": "ok", "verdict": "FAIL"}))
        self.assertTrue(swarm.review_failed({"status": "ok", "verdict": "UNKNOWN"}))
        self.assertTrue(swarm.review_failed({"status": "error", "verdict": None}))

    def test_triage_prompt_includes_logs_and_failure_evidence(self):
        tasks = [
            {"id": "edit", "prompt": "Fix parse.py", "acceptance": ["tests pass"]}
        ]
        results = [
            {
                "id": "edit",
                "status": "timeout",
                "error": "Worker timed out after 300s idle",
                "log_file": "/tmp/logs/edit.log",
                "summary": "## Result\npartial",
            }
        ]
        prompt = swarm.build_triage_prompt(
            "Fix the parser",
            tasks,
            results,
            {
                "command": "pytest",
                "ok": False,
                "returncode": 1,
                "output_tail": "1 failed",
            },
            {
                "status": "ok",
                "verdict": "FAIL",
                "summary": "## Result\nVERDICT: FAIL\n- parse.py: missing case",
            },
            ["parse.py"],
        )
        self.assertIn("Do not modify any files", prompt)
        self.assertIn("Fix the parser", prompt)
        self.assertIn("/tmp/logs/edit.log", prompt)
        self.assertIn("1 failed", prompt)
        self.assertIn("parse.py: missing case", prompt)
        self.assertIn("Diagnosis:", prompt)
        self.assertIn("Fix:", prompt)

        task = swarm.build_triage_task(
            "triage",
            "brief",
            tasks,
            results,
            None,
            None,
            [],
            "/repo",
            "opencode-go/deepseek-v4.1-flash",
            300,
            600,
        )
        self.assertTrue(task["_no_contract"])
        self.assertEqual(task["id"], "triage")

    def test_triage_fix_prompt_and_task(self):
        prompt = swarm.build_triage_fix_prompt(
            "Fix the parser",
            [{"id": "edit", "prompt": "Fix parse.py"}],
            [{"id": "edit", "status": "ok", "summary": "## Result\ndone"}],
            {"command": "pytest", "ok": False, "returncode": 1, "output_tail": "boom"},
            None,
            "## Result\nDiagnosis: missing import\nFix: add import to parse.py",
            ["parse.py"],
        )
        self.assertIn("Diagnosis: missing import", prompt)
        self.assertIn("add import to parse.py", prompt)
        self.assertIn("`pytest`", prompt)
        self.assertIn("do not revert unrelated changes", prompt.lower())

        task = swarm.build_triage_fix_task(
            "triage-fix",
            "brief",
            [{"id": "edit", "prompt": "Fix parse.py"}],
            [],
            None,
            None,
            "Diagnosis: x",
            ["parse.py"],
            ["parse.py"],
            "/repo",
            "opencode-go/deepseek-v4.1-flash",
            600,
            1800,
        )
        self.assertEqual(task["id"], "triage-fix")
        self.assertEqual(task["scope"], ["parse.py"])
        self.assertTrue(task["_triage_fix"])

    def test_planner_prompt_task_and_plan_loader(self):
        with tempfile.TemporaryDirectory() as tmp:
            plan_path = Path(tmp, "planned_tasks.json")
            prompt = swarm.build_planner_prompt("Add a parser test", plan_path)
            self.assertIn("Add a parser test", prompt)
            self.assertIn(str(plan_path), prompt)
            self.assertIn('"acceptance"', prompt)
            self.assertIn("Do not modify any repository files", prompt)
            self.assertIn("opencode-go/deepseek-v4.1-flash", prompt)
            self.assertIn("Omit `model`", prompt)
            self.assertIn("no fixed cap", prompt)
            self.assertNotIn("1-5", prompt)

            task = swarm.build_planner_task(
                "Add a parser test",
                plan_path,
                "/repo",
                "opencode-go/deepseek-v4.1-flash",
                600,
                1800,
            )
            self.assertEqual(task["id"], "plan")
            self.assertTrue(task["_no_contract"])

            plan_path.write_text(
                json.dumps(
                    {
                        "summary": "Add tests",
                        "verify": "pytest",
                        "tasks": [
                            {
                                "id": "tests",
                                "prompt": "Add tests",
                                "model": "opencode-go/deepseek-v4.1-flash",
                            }
                        ],
                    }
                )
            )
            plan = swarm.load_plan_file(plan_path)
            self.assertEqual(plan["summary"], "Add tests")
            self.assertEqual(plan["verify"], "pytest")
            self.assertEqual(
                plan["tasks"][0]["model"], "opencode-go/deepseek-v4.1-flash"
            )

            plan_path.write_text(
                '```json\n[{"id": "only", "prompt": "Do it"}]\n```'
            )
            plan = swarm.load_plan_file(plan_path)
            self.assertIsNone(plan["verify"])
            self.assertEqual(plan["summary"], "")
            self.assertEqual(plan["tasks"][0]["id"], "only")

            plan_path.write_text("not json")
            with self.assertRaises(ValueError):
                swarm.load_plan_file(plan_path)
            with self.assertRaises(ValueError):
                swarm.load_plan_file(Path(tmp, "missing.json"))

    def test_validate_tasks_normalizes_and_rejects_bad_input(self):
        tasks = swarm.validate_tasks([{"prompt": "Do it"}])
        self.assertEqual(tasks[0]["id"], "worker-0")
        self.assertEqual(tasks[0]["_order"], 0)
        for bad in (
            [],
            {"prompt": "not a list"},
            [{"id": "a", "prompt": "x"}, {"id": "a", "prompt": "y"}],
            [{"id": "a"}],
        ):
            with self.assertRaises(ValueError):
                swarm.validate_tasks(bad)


PIPELINE_OPENCODE_SCRIPT = r'''#!/usr/bin/env python3
import json
import os
import re
import sys

argv = sys.argv

def arg(name):
    return argv[argv.index(name) + 1] if name in argv else None

title = arg("--title") or ""
prompt = argv[argv.index("--") + 1] if "--" in argv else ""
log_path = os.environ.get("FAKE_ARGV_LOG")
if log_path:
    with open(log_path, "a") as handle:
        handle.write(repr(argv) + "\n")

if title == "swarm:plan":
    match = re.search(r"Write the plan JSON to: `([^`]+)`", prompt)
    path = match.group(1)
    plan = {
        "summary": "Plan summary",
        "verify": None,
        "tasks": [
            {
                "id": "work",
                "prompt": "Do the work.",
                "files": ["a.txt"],
                "acceptance": ["human-readable result"],
            }
        ],
    }
    with open(path, "w") as handle:
        json.dump(plan, handle)
    text = "## Result\nplan written"
elif title == "swarm:review":
    verdict = os.environ.get("FAKE_REVIEW_RESULT") or "VERDICT: PASS\nlooks good"
    text = "## Result\n" + verdict
elif title == "swarm:review-2":
    verdict = os.environ.get("FAKE_REVIEW2_RESULT") or "VERDICT: PASS\nlooks good"
    text = "## Result\n" + verdict
elif title == "swarm:triage":
    text = "## Result\nDiagnosis: missing marker\nFix: create fixed.txt"
elif title == "swarm:triage-fix":
    with open("fixed.txt", "w") as handle:
        handle.write("ok\n")
    text = "## Result\ncreated fixed.txt"
else:
    text = "## Result\ndone"

print(json.dumps({"type": "text", "part": {"id": "t", "type": "text", "messageID": "m", "text": text}}), flush=True)
print(json.dumps({"type": "step_finish", "part": {"id": "f", "type": "step-finish", "reason": "stop", "tokens": {"input": 1, "output": 1}}}), flush=True)
'''


class PipelineIntegrationTests(unittest.TestCase):
    def _run_main(self, extra_args, tmp_path, env=None):
        bindir = tmp_path / "bin"
        bindir.mkdir(exist_ok=True)
        exe = bindir / "opencode"
        exe.write_text(PIPELINE_OPENCODE_SCRIPT)
        exe.chmod(0o755)
        argv = ["swarm.py", *extra_args]
        old_path = os.environ.get("PATH", "")
        old_env = {key: os.environ.get(key) for key in (env or {})}
        os.environ["PATH"] = f"{bindir}:{old_path}"
        for key, value in (env or {}).items():
            os.environ[key] = value
        stdout, stderr = io.StringIO(), io.StringIO()
        code = 0
        try:
            with mock.patch.object(sys, "argv", argv), contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                try:
                    swarm.main()
                except SystemExit as exc:
                    if exc.code is None:
                        code = 0
                    elif isinstance(exc.code, int):
                        code = exc.code
                    else:
                        code = 1
        finally:
            os.environ["PATH"] = old_path
            for key, value in old_env.items():
                if value is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = value
        return code, stdout.getvalue(), stderr.getvalue()

    def test_planner_mode_generates_tasks_and_review_brief(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            code, out, err = self._run_main(
                [
                    "--plan", "Do the work",
                    "--review",
                    "--standalone", "--no-git", "--no-triage", "--repair-rounds", "0",
                    "--state-file", str(tmp_path / "state.json"),
                    "--log-dir", str(tmp_path / "logs"),
                    "--output", "json",
                ],
                tmp_path,
            )
            self.assertEqual(code, 0, err)
            meta = json.loads(out)
            self.assertEqual(meta["plan"]["summary"], "Plan summary")
            self.assertEqual([w["id"] for w in meta["workers"]], ["work"])
            self.assertEqual(meta["workers"][0]["status"], "ok")
            self.assertEqual(
                meta["workers"][0]["model"], "opencode-go/deepseek-v4.1-flash"
            )
            self.assertEqual(meta["review"]["verdict"], "PASS")
            self.assertTrue(Path(meta["plan"]["log_file"]).exists())

    def test_review_fail_is_reported_and_fails_exit(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            tasks_file = tmp_path / "tasks.json"
            tasks_file.write_text(
                json.dumps([{"id": "work", "prompt": "Do something", "files": ["a.txt"]}])
            )
            code, out, err = self._run_main(
                [
                    "--tasks-file", str(tasks_file),
                    "--review", "--review-brief", "Do something",
                    "--standalone", "--no-git", "--no-triage", "--repair-rounds", "0",
                    "--state-file", str(tmp_path / "state.json"),
                    "--log-dir", str(tmp_path / "logs"),
                    "--output", "json",
                ],
                tmp_path,
                env={"FAKE_REVIEW_RESULT": "VERDICT: FAIL\n- a.txt: wrong behavior"},
            )
            self.assertEqual(code, 1, err)
            meta = json.loads(out)
            self.assertEqual(meta["review"]["verdict"], "FAIL")
            self.assertIn("a.txt: wrong behavior", meta["review"]["summary"])

    def test_triage_and_fix_recover_a_failed_verify(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            tasks_file = tmp_path / "tasks.json"
            tasks_file.write_text(
                json.dumps([{"id": "work", "prompt": "Do something", "files": ["a.txt"]}])
            )
            argv_log = tmp_path / "argv.log"
            code, out, err = self._run_main(
                [
                    "--tasks-file", str(tasks_file),
                    "--repo", str(tmp_path),
                    "--verify", "test -f fixed.txt",
                    "--standalone", "--no-git", "--repair-rounds", "0",
                    "--state-file", str(tmp_path / "state.json"),
                    "--log-dir", str(tmp_path / "logs"),
                    "--output", "json",
                ],
                tmp_path,
                env={"FAKE_ARGV_LOG": str(argv_log)},
            )
            self.assertEqual(code, 0, err)
            meta = json.loads(out)
            self.assertTrue(meta["triage"]["recovered"])
            self.assertEqual(meta["triage"]["diagnosis"]["status"], "ok")
            self.assertEqual(meta["triage"]["fix"]["status"], "ok")
            self.assertEqual(
                [attempt["ok"] for attempt in meta["verify_history"]], [False, True]
            )
            titles = argv_log.read_text()
            self.assertIn("swarm:triage", titles)
            self.assertIn("swarm:triage-fix", titles)

    def test_triage_fix_can_recover_a_failed_review(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            tasks_file = tmp_path / "tasks.json"
            tasks_file.write_text(
                json.dumps([{"id": "work", "prompt": "Do something", "files": ["a.txt"]}])
            )
            argv_log = tmp_path / "argv.log"
            code, out, err = self._run_main(
                [
                    "--tasks-file", str(tasks_file),
                    "--repo", str(tmp_path),
                    "--review", "--review-brief", "Do something",
                    "--standalone", "--no-git", "--repair-rounds", "0",
                    "--state-file", str(tmp_path / "state.json"),
                    "--log-dir", str(tmp_path / "logs"),
                    "--output", "json",
                ],
                tmp_path,
                env={
                    "FAKE_ARGV_LOG": str(argv_log),
                    "FAKE_REVIEW_RESULT": "VERDICT: FAIL\n- a.txt: wrong behavior",
                },
            )
            self.assertEqual(code, 0, err)
            meta = json.loads(out)
            self.assertEqual(meta["review"]["verdict"], "PASS")
            self.assertTrue(meta["triage"]["recovered"])
            titles = argv_log.read_text()
            self.assertIn("swarm:review", titles)
            self.assertIn("swarm:triage", titles)
            self.assertIn("swarm:triage-fix", titles)
            self.assertIn("swarm:review-2", titles)


class WaveDAGTests(unittest.TestCase):
    def test_compute_waves_orders_dependencies_and_preserves_order(self):
        tasks = [
            {"id": "ui", "prompt": "ui", "depends_on": ["persistence", "shared"]},
            {"id": "core", "prompt": "core"},
            {"id": "shared", "prompt": "shared"},
            {"id": "persistence", "prompt": "p", "depends_on": ["core"]},
        ]
        validated = swarm.validate_tasks(tasks)
        waves = swarm.compute_waves(validated)
        self.assertEqual(
            [[t["id"] for t in wave] for wave in waves],
            [["core", "shared"], ["persistence"], ["ui"]],
        )

    def test_compute_waves_rejects_cycles_self_and_unknown_deps(self):
        with self.assertRaises(ValueError):
            swarm.compute_waves([{"id": "a", "prompt": "x", "depends_on": ["missing"]}])
        with self.assertRaises(ValueError):
            swarm.compute_waves([{"id": "a", "prompt": "x", "depends_on": ["a"]}])
        with self.assertRaises(ValueError):
            swarm.compute_waves(
                [
                    {"id": "a", "prompt": "x", "depends_on": ["b"]},
                    {"id": "b", "prompt": "x", "depends_on": ["a"]},
                ]
            )

    def test_build_upstream_context_includes_files_and_summary(self):
        ctx = swarm.build_upstream_context(
            {"id": "ui", "depends_on": ["core"]},
            {
                "core": {
                    "status": "ok",
                    "files_changed": [{"path": "Sources/Core.swift"}],
                    "summary": "## Result\nAdded clampHelper(seconds:).\nAll tests passed.",
                }
            },
        )
        self.assertIn("## Upstream results", ctx)
        self.assertIn("Sources/Core.swift", ctx)
        self.assertIn("clampHelper(seconds:)", ctx)

    def test_main_runs_waves_and_skips_downstream_on_upstream_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            fake_bin = tmp_path / "bin"
            fake_bin.mkdir()
            prompt_log = tmp_path / "prompts.jsonl"
            opencode = fake_bin / "opencode"
            opencode.write_text(
                f"""#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
title = args[args.index("--title") + 1] if "--title" in args else ""
prompt = args[-1]
with open({str(prompt_log)!r}, "a") as fh:
    fh.write(json.dumps({{"title": title, "prompt": prompt}}) + "\\n")
if title == "swarm:w1-fail":
    print(json.dumps({{"type": "error", "error": {{"message": "boom"}}}}))
    sys.exit(1)
print(json.dumps({{"type": "text", "part": {{"id": "t1", "type": "text", "messageID": "m1", "text": "## Result\\nok from " + title}}}}))
print(json.dumps({{"type": "step_finish", "part": {{"reason": "stop", "tokens": {{"input": 5, "output": 2, "reasoning": 0}}}}}}))
"""
            )
            opencode.chmod(0o755)
            tasks_file = tmp_path / "tasks.json"
            tasks_file.write_text(
                json.dumps(
                    [
                        {"id": "w1-ok", "prompt": "Wave 1 ok"},
                        {"id": "w1-fail", "prompt": "Wave 1 fail"},
                        {"id": "w2-after-ok", "prompt": "Wave 2 ok", "depends_on": ["w1-ok"]},
                        {"id": "w2-after-fail", "prompt": "Wave 2 blocked", "depends_on": ["w1-fail"]},
                    ]
                )
            )
            env = dict(os.environ)
            env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
            proc = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "swarm.py"),
                    "--tasks-file",
                    str(tasks_file),
                    "--repo",
                    str(tmp_path),
                    "--no-git",
                    "--no-triage",
                    "--repair-rounds",
                    "0",
                    "--standalone",
                    "--state-file",
                    str(tmp_path / "state.json"),
                    "--log-dir",
                    str(tmp_path / "logs"),
                    "--output",
                    "json",
                ],
                cwd=tmp_path,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 1)
            meta = json.loads(proc.stdout)
            by_id = {w["id"]: w for w in meta["workers"]}
            self.assertEqual(by_id["w1-ok"]["status"], "ok")
            self.assertEqual(by_id["w1-fail"]["status"], "error")
            self.assertEqual(by_id["w2-after-ok"]["status"], "ok")
            self.assertEqual(by_id["w2-after-fail"]["status"], "skipped")
            self.assertIn("w1-fail", by_id["w2-after-fail"]["error"])
            entries = [json.loads(line) for line in prompt_log.read_text().splitlines()]
            w2_ok_prompt = next(e["prompt"] for e in entries if e["title"] == "swarm:w2-after-ok")
            self.assertIn("## Upstream results", w2_ok_prompt)
            self.assertIn("ok from swarm:w1-ok", w2_ok_prompt)


class PerTaskVerifyTests(unittest.TestCase):
    def test_per_task_verify_failure_marks_worker_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            fake_bin = tmp_path / "bin"
            fake_bin.mkdir()
            opencode = fake_bin / "opencode"
            opencode.write_text(
                """#!/usr/bin/env python3
import json
print(json.dumps({"type": "text", "part": {"id": "t1", "type": "text", "messageID": "m1", "text": "## Result\\ndone"}}))
print(json.dumps({"type": "step_finish", "part": {"reason": "stop", "tokens": {"input": 3, "output": 1, "reasoning": 0}}}))
"""
            )
            opencode.chmod(0o755)
            tasks_file = tmp_path / "tasks.json"
            tasks_file.write_text(
                json.dumps(
                    [
                        {
                            "id": "t1",
                            "prompt": "do work",
                            "verify": f"{sys.executable} -c \"import sys; print('bad'); sys.exit(2)\"",
                        },
                        {
                            "id": "t2",
                            "prompt": "depends on t1",
                            "depends_on": ["t1"],
                        },
                    ]
                )
            )
            env = dict(os.environ)
            env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
            proc = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "swarm.py"),
                    "--tasks-file",
                    str(tasks_file),
                    "--repo",
                    str(tmp_path),
                    "--no-git",
                    "--no-triage",
                    "--repair-rounds",
                    "0",
                    "--standalone",
                    "--state-file",
                    str(tmp_path / "state.json"),
                    "--log-dir",
                    str(tmp_path / "logs"),
                    "--output",
                    "json",
                ],
                cwd=tmp_path,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 1)
            meta = json.loads(proc.stdout)
            by_id = {w["id"]: w for w in meta["workers"]}
            self.assertEqual(by_id["t1"]["status"], "error")
            self.assertIn("task verify failed", by_id["t1"]["error"])
            self.assertEqual(by_id["t2"]["status"], "skipped")


def _init_git_repo(repo: Path, branch: str = "main") -> None:
    subprocess.run(["git", "init", "-b", branch, str(repo)], check=True, capture_output=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.name", "Test"], check=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.email", "test@example.com"], check=True)
    (repo / "base.txt").write_text("line1\n")
    subprocess.run(["git", "-C", str(repo), "add", "base.txt"], check=True)
    subprocess.run(["git", "-C", str(repo), "commit", "-m", "initial"], check=True, capture_output=True)


class AutoMergeTests(unittest.TestCase):
    def test_merges_two_clean_worktree_branches(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            repo = tmp_path / "repo"
            repo.mkdir()
            _init_git_repo(repo)
            before = swarm.git_snapshot(str(repo))["worktrees"]
            wt1 = tmp_path / "wt1"
            wt2 = tmp_path / "wt2"
            subprocess.run(["git", "-C", str(repo), "worktree", "add", "-b", "wt-one", str(wt1)], check=True, capture_output=True)
            subprocess.run(["git", "-C", str(repo), "worktree", "add", "-b", "wt-two", str(wt2)], check=True, capture_output=True)
            (wt1 / "one.txt").write_text("hello one\n")
            (wt2 / "two.txt").write_text("hello two\n")
            after = swarm.git_snapshot(str(repo))["worktrees"]
            outcomes = swarm.merge_wave_worktrees(str(repo), before, after)
            self.assertEqual(len(outcomes), 2)
            self.assertTrue(all(o["ok"] for o in outcomes))
            self.assertTrue((repo / "one.txt").is_file())
            self.assertTrue((repo / "two.txt").is_file())
            self.assertFalse(wt1.exists())
            self.assertFalse(wt2.exists())

    def test_conflict_invokes_resolver_and_aborts_on_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            repo = tmp_path / "repo"
            repo.mkdir()
            _init_git_repo(repo)
            before = swarm.git_snapshot(str(repo))["worktrees"]
            wt1 = tmp_path / "wt1"
            subprocess.run(["git", "-C", str(repo), "worktree", "add", "-b", "wt-conflict", str(wt1)], check=True, capture_output=True)
            (repo / "base.txt").write_text("main change\n")
            subprocess.run(["git", "-C", str(repo), "commit", "-am", "main"], check=True, capture_output=True)
            (wt1 / "base.txt").write_text("branch change\n")
            after = swarm.git_snapshot(str(repo))["worktrees"]

            def failing_resolver(_task):
                return {"status": "error", "error": "cannot resolve"}

            outcomes = swarm.merge_wave_worktrees(
                str(repo), before, after, spawn_resolver=failing_resolver
            )
            self.assertEqual(len(outcomes), 1)
            self.assertFalse(outcomes[0]["ok"])
            self.assertEqual((repo / "base.txt").read_text(), "main change\n")

            def passing_resolver(task):
                self.assertIn("base.txt", task["scope"])
                (repo / "base.txt").write_text("main change\nbranch change\n")
                return {"status": "ok"}

            outcomes_ok = swarm.merge_wave_worktrees(
                str(repo), before, after, spawn_resolver=passing_resolver
            )
            self.assertTrue(outcomes_ok[0]["ok"])
            self.assertTrue(outcomes_ok[0]["resolved"])
            self.assertEqual((repo / "base.txt").read_text(), "main change\nbranch change\n")


class PolicyAndHoldoutTests(unittest.TestCase):
    def test_check_path_policies_immutable_and_guarded(self):
        blocked = swarm.check_path_policies(
            ["Loadout.xcodeproj/project.pbxproj", "Shared/AppSpacing.swift", "Loadout/App.swift"],
            ["Loadout.xcodeproj/project.pbxproj"],
            ["Shared"],
            allow_guarded=False,
        )
        self.assertEqual(blocked["immutable_violations"], ["Loadout.xcodeproj/project.pbxproj"])
        self.assertEqual(blocked["guarded_touched"], ["Shared/AppSpacing.swift"])
        self.assertEqual(blocked["guarded_blocked"], ["Shared/AppSpacing.swift"])
        self.assertTrue(blocked["requires_head_review"])

        allowed = swarm.check_path_policies(
            ["Shared/AppSpacing.swift"],
            ["Loadout.xcodeproj/project.pbxproj"],
            ["Shared"],
            allow_guarded=True,
        )
        self.assertEqual(allowed["immutable_violations"], [])
        self.assertEqual(allowed["guarded_blocked"], [])
        self.assertTrue(allowed["requires_head_review"])

    def test_holdout_patch_applies_and_reverts_cleanly_on_pass_and_fail(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            repo = tmp_path / "repo"
            repo.mkdir()
            _init_git_repo(repo)
            patch = tmp_path / "holdout.patch"
            patch.write_text(
                "diff --git a/holdout_dir/test_secret.py b/holdout_dir/test_secret.py\n"
                "new file mode 100644\n"
                "index 0000000..1111111\n"
                "--- /dev/null\n"
                "+++ b/holdout_dir/test_secret.py\n"
                "@@ -0,0 +1,2 @@\n"
                "+import sys\n"
                "+assert 'ok' in open('base.txt').read()\n"
            )
            fail_res = swarm.run_holdout_check(
                str(repo),
                f"{sys.executable} holdout_dir/test_secret.py",
                str(patch),
            )
            self.assertFalse(fail_res["ok"])
            self.assertTrue(fail_res["patch_applied"])
            self.assertFalse((repo / "holdout_dir" / "test_secret.py").exists())
            self.assertFalse((repo / "holdout_dir").exists())

            (repo / "base.txt").write_text("ok value\n")
            subprocess.run(["git", "-C", str(repo), "commit", "-am", "ok"], check=True, capture_output=True)
            pass_res = swarm.run_holdout_check(
                str(repo),
                f"{sys.executable} holdout_dir/test_secret.py",
                str(patch),
            )
            self.assertTrue(pass_res["ok"])
            self.assertFalse((repo / "holdout_dir" / "test_secret.py").exists())
            self.assertEqual(swarm._git(str(repo), "status", "--porcelain").strip(), "")

    def test_profile_and_review_checklist_injected(self):
        prompt = swarm.build_review_prompt(
            "brief",
            [],
            ["a.swift"],
            {"command": "ok", "ok": True, "returncode": 0},
            review_checklist=["Check additive-only schema", "Check <= 400 lines"],
        )
        self.assertIn("## Review checklist", prompt)
        self.assertIn("1. Check additive-only schema", prompt)
        self.assertIn("2. Check <= 400 lines", prompt)
        self.assertIn("- [FAIL] <n>.", prompt)

        composed = swarm._compose_prompt(
            {"prompt": "Do task"},
            report_contract=False,
            invariants=["Foundation only in TrainingCore"],
        )
        self.assertIn("## Project invariants", composed)
        self.assertIn("Foundation only in TrainingCore", composed)

    def test_pre_verify_runs_before_verify(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            fake_bin = tmp_path / "bin"
            fake_bin.mkdir()
            opencode = fake_bin / "opencode"
            opencode.write_text(
                """#!/usr/bin/env python3
import json
print(json.dumps({"type": "text", "part": {"id": "t1", "type": "text", "messageID": "m1", "text": "## Result\\ndone"}}))
print(json.dumps({"type": "step_finish", "part": {"reason": "stop", "tokens": {"input": 1, "output": 1, "reasoning": 0}}}))
"""
            )
            opencode.chmod(0o755)
            tasks_file = tmp_path / "tasks.json"
            tasks_file.write_text(json.dumps([{"id": "w", "prompt": "work"}]))
            marker = tmp_path / "formatted.flag"
            env = dict(os.environ)
            env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
            proc = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "swarm.py"),
                    "--tasks-file",
                    str(tasks_file),
                    "--repo",
                    str(tmp_path),
                    "--no-git",
                    "--no-triage",
                    "--repair-rounds",
                    "0",
                    "--standalone",
                    "--pre-verify",
                    f"{sys.executable} -c \"open({str(marker)!r}, 'w').write('ok')\"",
                    "--verify",
                    f"{sys.executable} -c \"import pathlib, sys; sys.exit(0 if pathlib.Path({str(marker)!r}).is_file() else 1)\"",
                    "--state-file",
                    str(tmp_path / "state.json"),
                    "--log-dir",
                    str(tmp_path / "logs"),
                    "--output",
                    "json",
                ],
                cwd=tmp_path,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            meta = json.loads(proc.stdout)
            self.assertTrue(meta["pre_verify"]["ok"])
            self.assertTrue(meta["verify"]["ok"])


class BudgetCircuitBreakerTests(unittest.TestCase):
    def test_sum_tokens_and_check_budget(self):
        total = swarm.sum_tokens(
            [
                {"tokens": {"input": 10, "output": 5, "reasoning": 3, "cache_read": 99}},
                {"tokens": {"input": 4, "output": 6, "reasoning": 0}},
            ]
        )
        self.assertEqual(total, 28)
        self.assertIsNone(swarm.check_budget(total, time.time(), 100, 60))
        tok_breach = swarm.check_budget(total, time.time(), 20, 60)
        self.assertEqual(tok_breach["kind"], "tokens")
        time_breach = swarm.check_budget(total, time.time() - 10, 100, 5)
        self.assertEqual(time_breach["kind"], "time")

    def test_main_stops_next_wave_when_token_budget_exceeded(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            fake_bin = tmp_path / "bin"
            fake_bin.mkdir()
            opencode = fake_bin / "opencode"
            opencode.write_text(
                """#!/usr/bin/env python3
import json
print(json.dumps({"type": "text", "part": {"id": "t1", "type": "text", "messageID": "m1", "text": "## Result\\ndone"}}))
print(json.dumps({"type": "step_finish", "part": {"reason": "stop", "tokens": {"input": 100, "output": 50, "reasoning": 0}}}))
"""
            )
            opencode.chmod(0o755)
            tasks_file = tmp_path / "tasks.json"
            tasks_file.write_text(
                json.dumps(
                    [
                        {"id": "w1", "prompt": "wave 1"},
                        {"id": "w2", "prompt": "wave 2", "depends_on": ["w1"]},
                    ]
                )
            )
            env = dict(os.environ)
            env["PATH"] = f"{fake_bin}:{env.get('PATH', '')}"
            proc = subprocess.run(
                [
                    sys.executable,
                    str(ROOT / "scripts" / "swarm.py"),
                    "--tasks-file",
                    str(tasks_file),
                    "--repo",
                    str(tmp_path),
                    "--no-git",
                    "--no-triage",
                    "--repair-rounds",
                    "0",
                    "--standalone",
                    "--max-total-tokens",
                    "100",
                    "--state-file",
                    str(tmp_path / "state.json"),
                    "--log-dir",
                    str(tmp_path / "logs"),
                    "--output",
                    "json",
                ],
                cwd=tmp_path,
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(proc.returncode, 1)
            meta = json.loads(proc.stdout)
            self.assertEqual(meta["budget_exceeded"]["kind"], "tokens")
            self.assertEqual(meta["total_tokens"], 150)
            by_id = {w["id"]: w for w in meta["workers"]}
            self.assertEqual(by_id["w1"]["status"], "ok")
            self.assertEqual(by_id["w2"]["status"], "skipped")


if __name__ == "__main__":
    unittest.main()
