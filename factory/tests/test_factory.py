#!/usr/bin/env python3
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

import factory  # noqa: E402


def _init_repo(repo: Path) -> None:
    subprocess.run(["git", "init", "-b", "develop", str(repo)], check=True, capture_output=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.name", "Factory Test"], check=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.email", "factory@example.com"], check=True)
    (repo / "README.md").write_text("hello\n")
    (repo / "factory" / "holdouts").mkdir(parents=True, exist_ok=True)
    config = {
        "name": "test-loadout",
        "default_model": "opencode-go/deepseek-v4.1-flash",
        "base_branch": "develop",
        "pre_verify": "true",
        "gates": {"fast": "true", "full": "true"},
        "default_gate": "fast",
        "immutable_paths": ["Loadout.xcodeproj/project.pbxproj"],
        "guarded_paths": ["Shared"],
        "invariants": ["Foundation only in TrainingCore"],
        "review_checklist": ["Check layering"],
        "budgets": {
            "max_workers": 2,
            "worker_timeout": 60,
            "worker_max_time": 120,
            "verify_timeout": 60,
            "repair_rounds": 1,
            "max_total_tokens": 50000,
            "max_run_seconds": 300,
        },
    }
    (repo / "factory" / "config.json").write_text(json.dumps(config, indent=2))
    subprocess.run(["git", "-C", str(repo), "add", "."], check=True)
    subprocess.run(["git", "-C", str(repo), "commit", "-m", "init"], check=True, capture_output=True)


def _valid_ticket(tid: str, priority: int = 50, **extra) -> dict:
    data = {
        "id": tid,
        "title": f"Title {tid}",
        "priority": priority,
        "brief": f"Implement {tid}",
        "gate": "fast",
        "tasks": [
            {
                "id": "core",
                "files": ["Sources/Core.swift"],
                "prompt": "Update core",
            },
            {
                "id": "ui",
                "depends_on": ["core"],
                "files": ["Sources/UI.swift"],
                "prompt": "Update UI",
            },
        ],
    }
    data.update(extra)
    return data


class FactoryValidationTests(unittest.TestCase):
    def test_validate_accepts_valid_and_rejects_bad_orders(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            _init_repo(repo)
            config = factory.load_config(repo / "factory" / "config.json")
            self.assertEqual(factory.validate_work_order(_valid_ticket("good-1"), config, repo), [])
            self.assertEqual(
                factory.validate_work_order(
                    {"id": "plan-1", "title": "Planned", "brief": "Do X", "plan": True},
                    config,
                    repo,
                ),
                [],
            )

            cycle = _valid_ticket(
                "cyc",
                tasks=[
                    {"id": "a", "prompt": "x", "depends_on": ["b"]},
                    {"id": "b", "prompt": "x", "depends_on": ["a"]},
                ],
            )
            self.assertTrue(any("cycle" in e for e in factory.validate_work_order(cycle, config, repo)))

            imm = _valid_ticket(
                "imm",
                tasks=[{"id": "a", "prompt": "x", "files": ["Loadout.xcodeproj/project.pbxproj"]}],
            )
            self.assertTrue(any("immutable" in e for e in factory.validate_work_order(imm, config, repo)))

            bad_gate = _valid_ticket("bg", gate="nonexistent")
            self.assertTrue(any("unknown gate" in e for e in factory.validate_work_order(bad_gate, config, repo)))

            missing_patch = _valid_ticket("mp", holdout_patch="factory/holdouts/missing.patch")
            self.assertTrue(any("holdout_patch" in e for e in factory.validate_work_order(missing_patch, config, repo)))

    def test_queue_priority_ordering(self):
        with tempfile.TemporaryDirectory() as tmp:
            q = Path(tmp)
            (q / "b.json").write_text(json.dumps(_valid_ticket("b", priority=50)))
            (q / "a.json").write_text(json.dumps(_valid_ticket("a", priority=50)))
            (q / "low.json").write_text(json.dumps(_valid_ticket("low", priority=100)))
            (q / "high.json").write_text(json.dumps(_valid_ticket("high", priority=10)))
            ordered = [p.name for _, _, p in factory.list_queue_tickets(q)]
            self.assertEqual(ordered, ["high.json", "a.json", "b.json", "low.json"])


class FactoryBatchAndLifecycleTests(unittest.TestCase):
    def test_ready_and_blocked_tickets_generate_packets_and_preserve_develop(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            repo = tmp_path / "repo"
            repo.mkdir()
            _init_repo(repo)
            paths = factory.FactoryPaths(
                repo_root=repo,
                worktree_root=tmp_path / "wts",
                runs_root=tmp_path / "runs",
            )
            paths.ensure_dirs()
            config = factory.load_config(paths.config_file)
            batch_dir = paths.runs_dir / "batch-test"

            t_ok = paths.queue_dir / "t-ok.json"
            t_ok.write_text(json.dumps(_valid_ticket("t-ok", priority=10, allow_guarded=True)))

            def ok_runner(_cmd, wt: Path):
                (wt / "feature.txt").write_text("implemented\n")
                return (
                    0,
                    {
                        "total_tokens": 1200,
                        "policy": {
                            "immutable_violations": [],
                            "guarded_touched": ["Shared/AppSpacing.swift"],
                            "guarded_blocked": [],
                            "requires_head_review": True,
                        },
                        "verify": {"ok": True, "returncode": 0, "skipped": False},
                        "review": {"status": "ok", "verdict": "PASS", "skipped": False},
                        "workers": [{"id": "core", "status": "ok"}],
                        "results_file": "/tmp/fake-ok/results.json",
                    },
                    "",
                )

            p_ok = factory.process_ticket(
                t_ok, config, paths, batch_dir, "develop", swarm_runner=ok_runner
            )
            self.assertEqual(p_ok["status"], "ready")
            self.assertTrue(p_ok["requires_head_review"])
            self.assertIn("feature.txt", p_ok["diffstat"])
            self.assertTrue((paths.ready_dir / "t-ok.json").is_file())
            self.assertTrue((paths.ready_dir / "t-ok.md").is_file())
            self.assertTrue((paths.ready_dir / "t-ok.packet.json").is_file())
            self.assertIn("GUARDED", (paths.ready_dir / "t-ok.md").read_text().upper())
            self.assertFalse((paths.worktrees_dir / "t-ok").exists())
            self.assertFalse((repo / "feature.txt").exists())

            t_fail = paths.queue_dir / "t-fail.json"
            t_fail.write_text(json.dumps(_valid_ticket("t-fail", priority=20)))

            def fail_runner(_cmd, wt: Path):
                (wt / "wip.txt").write_text("partial work\n")
                return (
                    1,
                    {
                        "total_tokens": 2500,
                        "policy": {
                            "immutable_violations": [],
                            "guarded_touched": ["Shared/AppSpacing.swift"],
                            "guarded_blocked": ["Shared/AppSpacing.swift"],
                            "requires_head_review": True,
                        },
                        "verify": {"ok": False, "returncode": 1, "skipped": False, "output_tail": "test failed"},
                        "triage": {"recovered": False, "diagnosis": {"summary": "## Result\nDiagnosis: missing import"}},
                        "workers": [{"id": "core", "status": "ok"}],
                        "results_file": "/tmp/fake-fail/results.json",
                    },
                    "",
                )

            p_fail = factory.process_ticket(
                t_fail, config, paths, batch_dir, "develop", swarm_runner=fail_runner
            )
            self.assertEqual(p_fail["status"], "blocked")
            self.assertTrue((paths.blocked_dir / "t-fail.json").is_file())
            esc_md = (paths.blocked_dir / "t-fail.md").read_text()
            self.assertIn("Escalation Packet", esc_md)
            self.assertIn("missing import", esc_md)
            self.assertIn("wip.txt", p_fail["diffstat"])
            self.assertFalse((paths.worktrees_dir / "t-fail").exists())
            self.assertFalse((repo / "wip.txt").exists())

            # Morning report covers both outcomes.
            report = factory.build_morning_report("batch-test", 0.0, 10.0, [p_ok, p_fail], 3700)
            self.assertIn("t-ok", report)
            self.assertIn("GUARDED", report)
            self.assertIn("t-fail", report)

            # Requeue blocked ticket with --reset-branch.
            rc = factory.main(["--repo", str(repo), "requeue", "t-fail", "--reset-branch"])
            self.assertEqual(rc, 0)
            self.assertTrue((paths.queue_dir / "t-fail.json").is_file())
            self.assertFalse((paths.blocked_dir / "t-fail.md").exists())
            self.assertFalse(factory._branch_exists(repo, "factory/t-fail"))

            # Accept refuses unmerged branch unless merged or --force.
            rc_refuse = factory.main(["--repo", str(repo), "accept", "t-ok"])
            self.assertEqual(rc_refuse, 1)
            subprocess.run(["git", "-C", str(repo), "merge", "--no-ff", "--no-edit", "factory/t-ok"], check=True, capture_output=True)
            rc_ok = factory.main(["--repo", str(repo), "accept", "t-ok"])
            self.assertEqual(rc_ok, 0)
            self.assertTrue((paths.done_dir / "t-ok.json").is_file())
            self.assertTrue((paths.done_dir / "t-ok.md").is_file())

    def test_dry_run_status_and_lock_contention(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            repo = tmp_path / "repo"
            repo.mkdir()
            _init_repo(repo)
            q_dir = repo / "factory" / "queue"
            q_dir.mkdir(parents=True, exist_ok=True)
            (q_dir / "dry.json").write_text(json.dumps(_valid_ticket("dry")))

            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = factory.main(["--repo", str(repo), "run", "--dry-run"])
            self.assertEqual(rc, 0)
            payload = json.loads(buf.getvalue())
            self.assertEqual(payload["status"], "dry-run")
            self.assertTrue((q_dir / "dry.json").is_file())
            self.assertFalse(factory._branch_exists(repo, "factory/dry"))

            lock_file = tmp_path / "factory.lock"
            lock_file.write_text(json.dumps({"pid": os.getpid(), "started_at": 0}))
            err_buf = io.StringIO()
            with contextlib.redirect_stderr(err_buf):
                rc_locked = factory.main(
                    ["--repo", str(repo), "--lock-file", str(lock_file), "run"]
                )
            self.assertEqual(rc_locked, 1)
            self.assertIn("held by active PID", err_buf.getvalue())

            status_buf = io.StringIO()
            with contextlib.redirect_stdout(status_buf):
                rc_status = factory.main(
                    ["--repo", str(repo), "--lock-file", str(lock_file), "status"]
                )
            self.assertEqual(rc_status, 0)
            self.assertIn("active PID", status_buf.getvalue())
            self.assertIn("dry.json", status_buf.getvalue())

    def test_batch_max_tickets_stops_early(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            repo = tmp_path / "repo"
            repo.mkdir()
            _init_repo(repo)
            q_dir = repo / "factory" / "queue"
            q_dir.mkdir(parents=True, exist_ok=True)
            (q_dir / "t1.json").write_text(json.dumps(_valid_ticket("t1", priority=1)))
            (q_dir / "t2.json").write_text(json.dumps(_valid_ticket("t2", priority=2)))
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = factory.main(
                    [
                        "--repo",
                        str(repo),
                        "--lock-file",
                        str(tmp_path / "f.lock"),
                        "run",
                        "--dry-run",
                        "--max-tickets",
                        "1",
                    ]
                )
            self.assertEqual(rc, 0)
            self.assertEqual(json.loads(buf.getvalue())["ticket_id"], "t1")

    def test_default_lock_and_state_files_are_scoped_per_repo(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo_a = Path(tmp) / "repo-a"
            repo_b = Path(tmp) / "repo-b"
            paths_a = factory.FactoryPaths(repo_root=repo_a)
            paths_b = factory.FactoryPaths(repo_root=repo_b)
            self.assertEqual(paths_a.default_lock_file, paths_a.runs_dir / "factory.lock")
            self.assertEqual(paths_a.default_state_file, paths_a.runs_dir / "swarm_status.json")
            self.assertNotEqual(paths_a.default_lock_file, paths_b.default_lock_file)
            self.assertNotEqual(paths_a.default_state_file, paths_b.default_state_file)


if __name__ == "__main__":
    unittest.main()
