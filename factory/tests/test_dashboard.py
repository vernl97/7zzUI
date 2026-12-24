#!/usr/bin/env python3
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

import dashboard  # noqa: E402
import factory  # noqa: E402


def _init_repo(repo: Path) -> None:
    subprocess.run(["git", "init", "-b", "develop", str(repo)], check=True, capture_output=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.name", "Dash Test"], check=True)
    subprocess.run(["git", "-C", str(repo), "config", "user.email", "dash@example.com"], check=True)
    (repo / "README.md").write_text("base\n")
    (repo / "factory" / "holdouts").mkdir(parents=True, exist_ok=True)
    config = {
        "name": "test-loadout",
        "default_model": "opencode-go/deepseek-v4.1-flash",
        "base_branch": "develop",
        "pre_verify": "true",
        "gates": {"fast": "true"},
        "default_gate": "fast",
        "immutable_paths": ["Loadout.xcodeproj/project.pbxproj"],
        "guarded_paths": ["Shared"],
        "invariants": ["Foundation only"],
        "review_checklist": ["Check layering"],
        "budgets": {"max_workers": 2},
    }
    (repo / "factory" / "config.json").write_text(json.dumps(config, indent=2))
    subprocess.run(["git", "-C", str(repo), "add", "."], check=True)
    subprocess.run(["git", "-C", str(repo), "commit", "-m", "init"], check=True, capture_output=True)


def _sample_ticket(tid: str = "demo-1", **extra) -> dict:
    data = {
        "id": tid,
        "title": f"Demo {tid}",
        "priority": 25,
        "brief": "Implement demo feature",
        "gate": "fast",
        "tasks": [
            {"id": "core", "files": ["Sources/Core.swift"], "prompt": "Core work"},
            {"id": "ui", "depends_on": ["core"], "files": ["Sources/UI.swift"], "prompt": "UI work"},
        ],
    }
    data.update(extra)
    return data


def _http(url: str, method: str = "GET", body: dict | None = None) -> tuple[int, str]:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    headers = {"Content-Type": "application/json"} if body is not None else {}
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, resp.read().decode("utf-8")
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read().decode("utf-8")


class DashboardServerTests(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.repo = self.tmp / "repo"
        self.repo.mkdir()
        _init_repo(self.repo)
        self.paths = factory.FactoryPaths(
            repo_root=self.repo,
            worktree_root=self.tmp / "wts",
            runs_root=self.tmp / "runs",
        )
        self.paths.ensure_dirs()
        self.lock_file = self.tmp / "factory.lock"
        self.state_file = self.tmp / "swarm_status.json"
        self.ui_file = ROOT / "ui" / "index.html"
        self.ctx = dashboard.DashboardContext(
            paths=self.paths,
            lock_file=self.lock_file,
            state_file=self.state_file,
            ui_file=self.ui_file,
        )
        self.server = dashboard.create_server(self.ctx, "127.0.0.1", 0)
        self.host, self.port = self.server.server_address
        self.base = f"http://{self.host}:{self.port}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)
        self._tmp.cleanup()

    def test_other_sites_cannot_reach_it(self):
        def status(method="POST", path="/api/actions/validate", body=b"{}", **headers):
            headers = {name.replace("_", "-"): value for name, value in headers.items()}
            req = urllib.request.Request(
                f"{self.base}{path}", data=body, headers=headers, method=method
            )
            try:
                with urllib.request.urlopen(req, timeout=10) as resp:
                    return resp.status
            except urllib.error.HTTPError as exc:
                exc.close()
                return exc.code

        as_json = {"Content_Type": "application/json"}
        allowed = status(**as_json, Origin=self.base, Sec_Fetch_Site="same-origin")
        self.assertNotIn(allowed, (403, 415))
        self.assertEqual(status(**as_json, Origin="https://evil.example"), 403)
        self.assertEqual(status(**as_json, Origin="null"), 403)
        self.assertEqual(status(**as_json, Sec_Fetch_Site="cross-site"), 403)
        self.assertEqual(status(**as_json, Host=f"evil.example:{self.port}"), 403)
        self.assertEqual(status(Content_Type="text/plain"), 415)
        self.assertEqual(status("GET", "/api/state", None, Host="evil.example"), 403)
        self.assertEqual(status("GET", "/api/state", None, Host=f"localhost:{self.port}"), 200)
        self.assertEqual(
            status("DELETE", "/api/tickets/queue/x", None, Origin="https://evil.example"), 403
        )

    def test_index_and_state_and_reports(self):
        code, html = _http(f"{self.base}/")
        self.assertEqual(code, 200)
        self.assertIn("Software Factory", html)
        self.assertIn('id="brand-title"', html)
        self.assertIn("/api/stream", html)
        self.assertIn('id="wo-title"', html)
        self.assertIn('id="wo-brief"', html)
        self.assertIn("buildWorkOrderFromForm", html)

        rc_plan, plan_body = _http(
            f"{self.base}/api/tickets",
            "POST",
            {
                "id": "auto-plan-demo",
                "title": "Auto plan demo",
                "priority": 50,
                "brief": "Add a small helper and tests",
                "gate": "fast",
                "allow_guarded": False,
                "plan": True,
            },
        )
        self.assertEqual(rc_plan, 201, plan_body)
        self.assertEqual(json.loads(plan_body)["id"], "auto-plan-demo")

        self.state_file.write_text(
            json.dumps(
                {
                    "run_id": "r-123",
                    "started_at": 100.0,
                    "finished_at": 112.0,
                    "log_dir": str(self.paths.runs_dir / "batch-1"),
                    "workers": {
                        "core": {
                            "id": "core",
                            "status": "ok",
                            "steps": 3,
                            "attempt": 1,
                            "tokens": {"input": 100, "output": 50, "reasoning": 0},
                            "last_line": "done",
                        }
                    },
                }
            )
        )
        report_dir = self.paths.runs_dir / "batch-1"
        report_dir.mkdir(parents=True, exist_ok=True)
        (report_dir / "morning-report.md").write_text(
            "# Morning Report\n- **Processed:** 1 ticket(s) (1 ready, 0 blocked)\n"
        )

        code, body = _http(f"{self.base}/api/state")
        self.assertEqual(code, 200)
        state = json.loads(body)
        self.assertEqual(state["config"]["base_branch"], "develop")
        self.assertEqual(state["swarm"]["run_id"], "r-123")
        self.assertEqual(state["swarm"]["total_tokens"], 150)
        self.assertEqual(set(state["lanes"].keys()), set(dashboard.VALID_LANES))
        self.assertEqual(state["reports"][0]["batch_id"], "batch-1")

        rc_rep, rep_body = _http(f"{self.base}/api/reports/batch-1")
        self.assertEqual(rc_rep, 200)
        self.assertIn("Morning Report", json.loads(rep_body)["markdown"])

        rc_bad, _ = _http(f"{self.base}/api/reports/..%2Fsecret")
        self.assertEqual(rc_bad, 400)

    def test_ticket_crud_validation_and_detail_waves(self):
        rc_ok, body = _http(f"{self.base}/api/tickets", "POST", _sample_ticket("t-new"))
        self.assertEqual(rc_ok, 201)
        self.assertEqual(json.loads(body)["id"], "t-new")

        rc_dup, _ = _http(f"{self.base}/api/tickets", "POST", _sample_ticket("t-new"))
        self.assertEqual(rc_dup, 409)

        bad = _sample_ticket("t-bad", gate="missing-gate")
        rc_bad, bad_body = _http(f"{self.base}/api/tickets", "POST", bad)
        self.assertEqual(rc_bad, 400)
        self.assertTrue(json.loads(bad_body)["errors"])

        rc_val, val_body = _http(f"{self.base}/api/actions/validate", "POST", {})
        self.assertEqual(rc_val, 200)
        self.assertTrue(json.loads(val_body)["ok"])

        rc_det, det_body = _http(f"{self.base}/api/tickets/queue/t-new")
        self.assertEqual(rc_det, 200)
        det = json.loads(det_body)
        self.assertEqual(len(det["waves"]), 2)
        self.assertEqual(det["waves"][0][0]["id"], "core")
        self.assertEqual(det["waves"][1][0]["id"], "ui")

        rc_del, _ = _http(f"{self.base}/api/tickets/queue/t-new", "DELETE")
        self.assertEqual(rc_del, 200)
        self.assertFalse((self.paths.queue_dir / "t-new.json").exists())

    def test_diff_logs_and_path_traversal_protection(self):
        # Create a ready ticket with a real branch diff and log file.
        subprocess.run(["git", "-C", str(self.repo), "checkout", "-b", "factory/t-rdy"], check=True, capture_output=True)
        (self.repo / "added.txt").write_text("hello dashboard\n")
        subprocess.run(["git", "-C", str(self.repo), "add", "added.txt"], check=True)
        subprocess.run(["git", "-C", str(self.repo), "commit", "-m", "feat"], check=True, capture_output=True)
        subprocess.run(["git", "-C", str(self.repo), "checkout", "develop"], check=True, capture_output=True)

        log_dir = self.paths.runs_dir / "batch-x" / "t-rdy"
        log_dir.mkdir(parents=True, exist_ok=True)
        log_file = log_dir / "core.log"
        log_file.write_text("line1\nline2\nline3\n")

        (self.paths.ready_dir / "t-rdy.json").write_text(json.dumps(_sample_ticket("t-rdy")))
        (self.paths.ready_dir / "t-rdy.packet.json").write_text(
            json.dumps(
                {
                    "ticket_id": "t-rdy",
                    "status": "ready",
                    "branch": "factory/t-rdy",
                    "base_branch": "develop",
                    "log_dir": str(log_dir),
                }
            )
        )
        (self.paths.ready_dir / "t-rdy.md").write_text("# Delivery Packet\n")

        rc_det, det_body = _http(f"{self.base}/api/tickets/ready/t-rdy")
        self.assertEqual(rc_det, 200)
        det = json.loads(det_body)
        self.assertEqual(det["logs"][0]["name"], "core.log")

        rc_diff, diff_body = _http(f"{self.base}/api/tickets/ready/t-rdy/diff")
        self.assertEqual(rc_diff, 200)
        diff = json.loads(diff_body)
        self.assertTrue(diff["exists"])
        self.assertIn("added.txt", diff["diffstat"])
        self.assertIn("+hello dashboard", diff["diff"])

        qs = urllib.parse.urlencode({"path": str(log_file), "tail": 2})
        rc_log, log_body = _http(f"{self.base}/api/logs?{qs}")
        self.assertEqual(rc_log, 200)
        log_data = json.loads(log_body)
        self.assertEqual(log_data["lines"], ["line2", "line3"])
        self.assertTrue(log_data["truncated"])

        outside = self.tmp / "secret.txt"
        outside.write_text("top secret")
        qs_bad = urllib.parse.urlencode({"path": str(outside)})
        rc_forb, _ = _http(f"{self.base}/api/logs?{qs_bad}")
        self.assertEqual(rc_forb, 403)

        qs_etc = urllib.parse.urlencode({"path": "/etc/passwd"})
        rc_etc, _ = _http(f"{self.base}/api/logs?{qs_etc}")
        self.assertEqual(rc_etc, 403)

    def test_run_lock_dry_run_requeue_and_accept(self):
        (self.paths.queue_dir / "t-run.json").write_text(json.dumps(_sample_ticket("t-run")))
        rc_dry, dry_body = _http(
            f"{self.base}/api/actions/run", "POST", {"dry_run": True, "once": True}
        )
        self.assertEqual(rc_dry, 200, dry_body)
        self.assertIn("dry-run", json.loads(dry_body)["stdout"])

        self.lock_file.write_text(json.dumps({"pid": os.getpid(), "started_at": 0}))
        rc_lock, lock_body = _http(f"{self.base}/api/actions/run", "POST", {"once": True})
        self.assertEqual(rc_lock, 409)
        self.assertIn("already running", json.loads(lock_body)["error"])
        self.lock_file.unlink()

        # Requeue blocked ticket with branch reset.
        subprocess.run(["git", "-C", str(self.repo), "branch", "factory/t-blk"], check=True)
        (self.paths.blocked_dir / "t-blk.json").write_text(json.dumps(_sample_ticket("t-blk")))
        (self.paths.blocked_dir / "t-blk.md").write_text("# Escalation\n")
        rc_req, _ = _http(
            f"{self.base}/api/actions/requeue",
            "POST",
            {"ticket_id": "t-blk", "reset_branch": True},
        )
        self.assertEqual(rc_req, 200)
        self.assertTrue((self.paths.queue_dir / "t-blk.json").is_file())
        self.assertFalse(factory._branch_exists(self.repo, "factory/t-blk"))

        # Accept unmerged ready ticket returns 409, then succeeds after merge.
        subprocess.run(["git", "-C", str(self.repo), "checkout", "-b", "factory/t-acc"], check=True, capture_output=True)
        (self.repo / "acc.txt").write_text("ok\n")
        subprocess.run(["git", "-C", str(self.repo), "add", "acc.txt"], check=True)
        subprocess.run(["git", "-C", str(self.repo), "commit", "-m", "acc"], check=True, capture_output=True)
        subprocess.run(["git", "-C", str(self.repo), "checkout", "develop"], check=True, capture_output=True)
        (self.paths.ready_dir / "t-acc.json").write_text(json.dumps(_sample_ticket("t-acc")))

        rc_unmerged, _ = _http(
            f"{self.base}/api/actions/accept", "POST", {"ticket_id": "t-acc", "force": False}
        )
        self.assertEqual(rc_unmerged, 409)

        subprocess.run(["git", "-C", str(self.repo), "merge", "--no-ff", "--no-edit", "factory/t-acc"], check=True, capture_output=True)
        rc_merged, _ = _http(
            f"{self.base}/api/actions/accept", "POST", {"ticket_id": "t-acc", "force": False}
        )
        self.assertEqual(rc_merged, 200)
        self.assertTrue((self.paths.done_dir / "t-acc.json").is_file())


class SwarmStateDiscoveryTests(unittest.TestCase):
    def test_per_ticket_states_and_stale_threshold(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp) / "swarm_status.json"
            now = time.time()
            base.write_text(json.dumps({"run_id": "old", "started_at": now - 9000, "finished_at": now - 8000, "workers": {}}))
            (Path(tmp) / "swarm_status-t-a.json").write_text(json.dumps({"run_id": "a", "started_at": now - 50, "workers": {}}))
            (Path(tmp) / "swarm_status-t-b.json").write_text(json.dumps({"run_id": "b", "started_at": now - 20, "workers": {}}))
            (Path(tmp) / "swarm_status-t-z.json").write_text(json.dumps({"run_id": "z", "started_at": now - 9000, "finished_at": now - 8000, "workers": {}}))
            states = dashboard._discover_swarm_states(base)
            self.assertEqual([s["run_id"] for s in states], ["a", "b"])

            quiet = {"started_at": now - 60, "workers": {"plan": {"started_at": now - 60, "last_event_at": now - 60}}}
            self.assertFalse(dashboard._is_swarm_stale(quiet))
            quiet["workers"]["plan"]["last_event_at"] = now - 600
            quiet["started_at"] = now - 600
            quiet["workers"]["plan"]["started_at"] = now - 600
            self.assertTrue(dashboard._is_swarm_stale(quiet))

    def test_unfinished_state_of_a_dead_swarm_is_dropped(self):
        # A swarm killed by SIGTERM never writes finished_at; its state must
        # not linger on the dashboard as a "Stale" run.
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp) / "swarm_status.json"
            now = time.time()
            dead = subprocess.Popen([sys.executable, "-c", "pass"])
            dead.wait()
            base.write_text(json.dumps({"run_id": "killed", "pid": dead.pid, "started_at": now - 5000, "workers": {}}))
            (Path(tmp) / "swarm_status-t-a.json").write_text(
                json.dumps({"run_id": "live", "pid": os.getpid(), "started_at": now - 30, "workers": {}})
            )
            states = dashboard._discover_swarm_states(base)
            self.assertEqual([s["run_id"] for s in states], ["live"])

    def test_resolve_dashboard_port_precedence(self):
        self.assertEqual(dashboard.resolve_dashboard_port(None, {}), dashboard.DEFAULT_PORT)
        self.assertEqual(dashboard.resolve_dashboard_port(None, {"dashboard_port": 7421}), 7421)
        self.assertEqual(dashboard.resolve_dashboard_port(7500, {"dashboard_port": 7421}), 7500)

    def test_registry_fallback_filters_by_repo_roots(self):
        with tempfile.TemporaryDirectory() as tmp:
            reg = Path(tmp) / "registry"
            runs_dir = reg / "runs"
            runs_dir.mkdir(parents=True)
            repo_a_runs = Path(tmp) / "repo-a" / "factory" / "runs"
            repo_b_runs = Path(tmp) / "repo-b" / "factory" / "runs"
            repo_a_runs.mkdir(parents=True)
            repo_b_runs.mkdir(parents=True)

            run_a = runs_dir / "run-a.json"
            run_a.write_text(json.dumps({
                "run_id": "a-run",
                "log_dir": str(repo_a_runs / "batch-1" / "t1"),
                "state_file": str(repo_a_runs / "swarm_status.json"),
                "workers": {},
            }))
            os.utime(run_a, (1000, 1000))

            run_b = runs_dir / "run-b.json"
            run_b.write_text(json.dumps({
                "run_id": "b-run",
                "log_dir": str(repo_b_runs / "batch-2" / "t2"),
                "state_file": str(repo_b_runs / "swarm_status.json"),
                "workers": {},
            }))
            os.utime(run_b, (2000, 2000))

            missing_state = repo_a_runs / "swarm_status.json"
            with mock.patch.dict(os.environ, {"SWARM_REGISTRY_DIR": str(reg)}):
                latest = dashboard._discover_latest_swarm_state(
                    missing_state, allowed_roots=[repo_a_runs]
                )
                self.assertIsNotNone(latest)
                self.assertEqual(latest["run_id"], "a-run")

                states = dashboard._discover_swarm_states(
                    missing_state, allowed_roots=[repo_a_runs]
                )
                self.assertEqual([s["run_id"] for s in states], ["a-run"])

                # If only repo_b exists in the registry, repo_a sees nothing.
                run_a.unlink()
                self.assertIsNone(
                    dashboard._discover_latest_swarm_state(
                        missing_state, allowed_roots=[repo_a_runs]
                    )
                )
                self.assertEqual(
                    dashboard._discover_swarm_states(
                        missing_state, allowed_roots=[repo_a_runs]
                    ),
                    [],
                )


if __name__ == "__main__":
    unittest.main()
