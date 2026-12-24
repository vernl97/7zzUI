#!/usr/bin/env python3
"""Zero-dependency local web dashboard for the Loadout Software Factory.

Serves a single-file Kanban & mission-control UI from ``factory/ui/index.html``
alongside a JSON/SSE API backed by ``factory/scripts/factory.py`` and
``factory/scripts/swarm.py``. Binds strictly to ``127.0.0.1`` by default.
Stdlib only.
"""
from __future__ import annotations

import argparse
import contextlib
import io
import ipaddress
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.parse
import webbrowser
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import factory  # noqa: E402
import swarm  # noqa: E402

DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 7420
VALID_LANES = ("queue", "in-progress", "ready", "blocked", "done")
BATCH_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$")
MAX_DIFF_BYTES = 200_000
MAX_BODY_BYTES = 1_000_000
STALE_SWARM_SECONDS = 180.0
# Finished per-ticket swarms stay on the dashboard this long.
RECENT_SWARM_SECONDS = 600.0
SSE_INTERVAL_SECONDS = 1.0


def _sum_swarm_tokens(swarm_state: dict | None) -> int:
    if not isinstance(swarm_state, dict):
        return 0
    workers = swarm_state.get("workers")
    if isinstance(workers, dict):
        records = list(workers.values())
    elif isinstance(workers, list):
        records = workers
    else:
        records = []
    return swarm.sum_tokens(records)


def _read_json_safe(path: Path) -> dict | None:
    try:
        data = json.loads(path.read_text())
        return data if isinstance(data, dict) else None
    except (OSError, json.JSONDecodeError):
        return None


def _state_belongs_to_roots(state: dict, allowed_roots: list[Path]) -> bool:
    resolved_roots: list[Path] = []
    for root in allowed_roots:
        try:
            resolved_roots.append(root.resolve())
        except OSError:
            continue
    if not resolved_roots:
        return False
    for key in ("log_dir", "state_file"):
        raw = state.get(key)
        if not raw:
            continue
        try:
            candidate = Path(str(raw)).resolve()
        except OSError:
            continue
        for root in resolved_roots:
            if candidate.is_relative_to(root):
                return True
    return False


def _discover_latest_swarm_state(
    state_file: Path,
    allowed_roots: list[Path] | None = None,
) -> dict | None:
    state = _read_json_safe(state_file)
    if state is not None and not _swarm_process_gone(state):
        return state
    runs_dir = swarm.registry_dir() / "runs"
    if not runs_dir.is_dir():
        return None
    candidates = sorted(
        runs_dir.glob("*.json"),
        key=lambda p: p.stat().st_mtime if p.exists() else 0.0,
        reverse=True,
    )
    for cand in candidates[:50]:
        data = _read_json_safe(cand)
        if data is None:
            continue
        if allowed_roots is not None and not _state_belongs_to_roots(data, allowed_roots):
            continue
        return data
    return None


def _ticket_state_files(state_file: Path) -> list[Path]:
    """Per-ticket state files written by ``factory.py run --parallel-tickets``."""
    stem, suffix = state_file.stem, state_file.suffix or ".json"
    try:
        return sorted(state_file.parent.glob(f"{stem}-*{suffix}"))
    except OSError:
        return []


def _swarm_process_gone(state: dict) -> bool:
    """True for an unfinished state whose swarm process no longer exists.

    A swarm killed by a signal (e.g. the factory stopped with SIGTERM) never
    writes ``finished_at``, so without this check its last state would be
    shown as a stale run forever.
    """
    if state.get("finished_at"):
        return False
    try:
        pid = int(state.get("pid") or 0)
    except (TypeError, ValueError):
        return False
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except OSError:
        return False  # e.g. EPERM: the process exists
    return False


def _discover_swarm_states(
    state_file: Path,
    allowed_roots: list[Path] | None = None,
) -> list[dict]:
    """All live (or just-finished) swarm states, oldest first.

    Includes the main state file and any per-ticket siblings. Falls back to
    the newest registry run when nothing else is found.
    """
    now = time.time()
    states: list[dict] = []
    for path in [state_file, *_ticket_state_files(state_file)]:
        data = _read_json_safe(path)
        if data is None:
            continue
        finished = float(data.get("finished_at") or 0.0)
        if path != state_file and finished and now - finished > RECENT_SWARM_SECONDS:
            continue
        if _swarm_process_gone(data):
            continue
        states.append(data)
    if not states:
        latest = _discover_latest_swarm_state(state_file, allowed_roots=allowed_roots)
        return [latest] if latest is not None else []
    if len(states) > 1:
        # With per-ticket files present, drop a finished main file from an old run.
        states = [
            st for st in states
            if not st.get("finished_at") or now - float(st.get("finished_at") or 0) <= RECENT_SWARM_SECONDS
        ] or states
    states.sort(key=lambda st: float(st.get("started_at") or 0.0))
    return states


def _is_swarm_stale(state: dict | None) -> bool:
    if not isinstance(state, dict):
        return False
    if state.get("finished_at"):
        return False
    workers = state.get("workers") or {}
    worker_list = list(workers.values()) if isinstance(workers, dict) else workers
    last_ts = float(state.get("started_at") or 0.0)
    for w in worker_list:
        if isinstance(w, dict):
            last_ts = max(last_ts, float(w.get("last_event_at") or 0.0), float(w.get("started_at") or 0.0))
    if last_ts <= 0:
        return False
    return (time.time() - last_ts) > STALE_SWARM_SECONDS


class DashboardContext:
    """Shared state and repository helpers for the dashboard HTTP server."""

    def __init__(
        self,
        paths: factory.FactoryPaths,
        lock_file: Path,
        state_file: Path,
        ui_file: Path | None = None,
    ):
        self.paths = paths
        self.lock_file = lock_file
        self.state_file = state_file
        self.ui_file = ui_file or (paths.factory_dir / "ui" / "index.html")
        self._proc_lock = threading.Lock()
        self._active_proc: subprocess.Popen | None = None
        self._t4_procs: dict[str, subprocess.Popen] = {}
        self.last_run_meta: dict | None = None
        self.shutdown_event = threading.Event()

    def load_config(self) -> dict:
        if self.paths.config_file.is_file():
            return factory.load_config(self.paths.config_file)
        return {}

    def lane_dir(self, lane: str) -> Path:
        mapping = {
            "queue": self.paths.queue_dir,
            "in-progress": self.paths.in_progress_dir,
            "ready": self.paths.ready_dir,
            "blocked": self.paths.blocked_dir,
            "done": self.paths.done_dir,
        }
        return mapping[lane]

    def _spawned_running(self) -> bool:
        with self._proc_lock:
            if self._active_proc is None:
                return False
            if self._active_proc.poll() is not None:
                self._active_proc = None
                return False
            return True

    def _swarm_roots(self) -> list[Path]:
        return [self.paths.runs_dir, self.paths.repo_root]

    def _allowed_log_roots(self, swarm_state: dict | None = None) -> list[Path]:
        roots: list[Path] = [self.paths.runs_dir, Path("/tmp/swarm_logs")]
        if isinstance(swarm_state, dict) and swarm_state.get("log_dir"):
            roots.append(Path(str(swarm_state["log_dir"])))
        resolved: list[Path] = []
        for root in roots:
            try:
                resolved.append(root.resolve())
            except OSError:
                continue
        return resolved

    def _is_path_allowed(self, target: Path, swarm_state: dict | None = None) -> bool:
        try:
            resolved = target.resolve()
        except OSError:
            return False
        for root in self._allowed_log_roots(swarm_state):
            try:
                if resolved.is_relative_to(root):
                    return True
            except ValueError:
                continue
        return False

    def _ticket_summary(self, lane: str, path: Path, config: dict) -> dict:
        ticket, parse_error = factory._read_ticket_json(path)
        tid = (
            str(ticket["id"])
            if isinstance(ticket, dict) and isinstance(ticket.get("id"), str) and ticket["id"].strip()
            else path.stem
        )
        packet = _read_json_safe(self.lane_dir(lane) / f"{tid}.packet.json")
        tasks = ticket.get("tasks") if isinstance(ticket, dict) and isinstance(ticket.get("tasks"), list) else []
        wave_count = 0
        if tasks:
            try:
                wave_count = len(swarm.compute_waves(swarm.validate_tasks(tasks, label="tasks")))
            except ValueError:
                wave_count = 0
        val_errors: list[str] = []
        if lane == "queue":
            val_errors = factory.validate_work_order(ticket, config, self.paths.repo_root, parse_error=parse_error)

        priority = 100
        if isinstance(ticket, dict) and ticket.get("priority") is not None:
            try:
                priority = int(ticket["priority"])
            except (TypeError, ValueError):
                priority = 100

        base_branch = str(config.get("base_branch") or "develop")
        return {
            "id": tid,
            "lane": lane,
            "filename": path.name,
            "title": (ticket or {}).get("title") or path.stem,
            "priority": priority,
            "gate": (ticket or {}).get("gate") or config.get("default_gate") or "fast",
            "plan": bool((ticket or {}).get("plan")),
            "plan_mode": (
                "auto" if (ticket or {}).get("plan") == factory.PLAN_AUTO
                else "planner" if (ticket or {}).get("plan") else None
            ),
            "task_count": len(tasks),
            "wave_count": wave_count,
            "allow_guarded": bool((ticket or {}).get("allow_guarded")),
            "status": (packet or {}).get("status") or lane,
            "branch": (packet or {}).get("branch") or f"factory/{tid}",
            "base_branch": (packet or {}).get("base_branch") or base_branch,
            "duration_seconds": (packet or {}).get("duration_seconds"),
            "total_tokens": (packet or {}).get("total_tokens"),
            "requires_head_review": bool((packet or {}).get("requires_head_review")),
            "guarded_touched": list((packet or {}).get("guarded_touched") or []),
            "failure_reasons": list((packet or {}).get("failure_reasons") or []),
            "validation_errors": val_errors,
            "has_packet": packet is not None,
            "interrupted": bool((ticket or {}).get("_interrupted")),
            "t4_auto": (packet or {}).get("t4_auto"),
        }

    def list_reports(self) -> list[dict]:
        reports: list[dict] = []
        if not self.paths.runs_dir.is_dir():
            return reports
        for report_path in self.paths.runs_dir.glob("*/morning-report.md"):
            batch_id = report_path.parent.name
            if not BATCH_ID_RE.match(batch_id):
                continue
            try:
                stat = report_path.stat()
                text = report_path.read_text(errors="replace")
            except OSError:
                continue
            summary = ""
            for line in text.splitlines():
                if "Processed:" in line:
                    summary = line.lstrip("-* ").replace("**", "").strip()
                    break
            reports.append(
                {
                    "batch_id": batch_id,
                    "mtime": stat.st_mtime,
                    "summary_line": summary or batch_id,
                }
            )
        reports.sort(key=lambda r: r["mtime"], reverse=True)
        return reports[:25]

    def collect_state(self) -> dict:
        config = self.load_config()
        lock_info = factory.active_lock_info(self.lock_file)
        swarms: list[dict] = []
        for swarm_state in _discover_swarm_states(self.state_file, allowed_roots=self._swarm_roots()):
            summary = dict(swarm_state)
            # A swarm under a live factory lock is busy, not stale: planners and
            # reviewers are often silent for minutes.
            summary["stale"] = lock_info is None and _is_swarm_stale(swarm_state)
            summary["total_tokens"] = _sum_swarm_tokens(swarm_state)
            swarms.append(summary)
        swarm_summary = swarms[-1] if swarms else None

        lanes: dict[str, list[dict]] = {}
        for lane in VALID_LANES:
            directory = self.lane_dir(lane)
            items: list[dict] = []
            if directory.is_dir():
                for path in sorted(directory.glob("*.json")):
                    if path.name.startswith(".") or path.name.endswith(".packet.json"):
                        continue
                    items.append(self._ticket_summary(lane, path, config))
            if lane == "queue":
                items.sort(key=lambda t: (t["priority"], t["filename"]))
            lanes[lane] = items

        return {
            "timestamp": time.time(),
            "config": {
                "name": config.get("name") or "loadout",
                "base_branch": config.get("base_branch") or "develop",
                "default_model": config.get("default_model") or swarm.DEFAULT_MODEL,
                "gates": config.get("gates") or {},
                "default_gate": config.get("default_gate") or "fast",
                "guarded_paths": config.get("guarded_paths") or [],
                "immutable_paths": config.get("immutable_paths") or [],
                "budgets": config.get("budgets") or {},
                "review_checklist": config.get("review_checklist") or [],
            },
            "lock": {
                "active": lock_info is not None,
                "info": lock_info,
                "spawned_running": self._spawned_running(),
                "last_run": self.last_run_meta,
            },
            "swarm": swarm_summary,
            "swarms": swarms,
            "lanes": lanes,
            "reports": self.list_reports(),
            "t4_running": self.t4_running(),
        }

    def get_ticket_detail(self, lane: str, ticket_id: str) -> dict | None:
        if lane not in VALID_LANES or not factory.TICKET_ID_RE.match(ticket_id):
            raise ValueError("invalid lane or ticket id")
        directory = self.lane_dir(lane)
        ticket_path = directory / f"{ticket_id}.json"
        if not ticket_path.is_file():
            # Fallback if filename differs from ticket id inside queue/
            for cand in directory.glob("*.json"):
                if cand.name.endswith(".packet.json"):
                    continue
                data, _ = factory._read_ticket_json(cand)
                if isinstance(data, dict) and data.get("id") == ticket_id:
                    ticket_path = cand
                    break
        if not ticket_path.is_file():
            return None

        config = self.load_config()
        ticket, parse_error = factory._read_ticket_json(ticket_path)
        packet = _read_json_safe(directory / f"{ticket_id}.packet.json")
        md_path = directory / f"{ticket_id}.md"
        packet_md = md_path.read_text(errors="replace") if md_path.is_file() else ""

        waves: list[list[dict]] = []
        wave_error = None
        if isinstance(ticket, dict) and isinstance(ticket.get("tasks"), list):
            try:
                validated = swarm.validate_tasks(ticket["tasks"], label="tasks")
                raw_waves = swarm.compute_waves(validated)
                waves = [
                    [
                        {
                            "id": t["id"],
                            "depends_on": list(t.get("depends_on") or []),
                            "files": list(t.get("files") or []),
                            "scope": list(t.get("scope") or []),
                            "verify": t.get("verify"),
                            "acceptance": list(t.get("acceptance") or [])
                            if isinstance(t.get("acceptance"), list)
                            else ([t["acceptance"]] if t.get("acceptance") else []),
                            "prompt": t.get("prompt") or "",
                            "worktree": t.get("worktree") or False,
                        }
                        for t in wave
                    ]
                    for wave in raw_waves
                ]
            except ValueError as exc:
                wave_error = str(exc)

        logs: list[dict] = []
        swarm_state = _discover_latest_swarm_state(self.state_file, allowed_roots=self._swarm_roots())
        log_dirs: list[Path] = []
        if packet and packet.get("log_dir"):
            log_dirs.append(Path(str(packet["log_dir"])))
        ticket_state = _read_json_safe(
            self.state_file.with_name(f"{self.state_file.stem}-{ticket_id}{self.state_file.suffix or '.json'}")
        )
        if ticket_state is not None:
            swarm_state = ticket_state
        if lane == "in-progress" and isinstance(swarm_state, dict) and swarm_state.get("log_dir"):
            log_dirs.append(Path(str(swarm_state["log_dir"])))

        seen_logs: set[str] = set()
        for ldir in log_dirs:
            if not ldir.is_dir() or not self._is_path_allowed(ldir, swarm_state):
                continue
            for lf in sorted(ldir.rglob("*.log")):
                resolved_str = str(lf.resolve())
                if resolved_str in seen_logs or not self._is_path_allowed(lf, swarm_state):
                    continue
                seen_logs.add(resolved_str)
                try:
                    size = lf.stat().st_size
                except OSError:
                    size = 0
                try:
                    rel = str(lf.relative_to(ldir))
                except ValueError:
                    rel = lf.name
                logs.append({"name": rel, "path": resolved_str, "size": size})

        val_errors = []
        if lane == "queue":
            val_errors = factory.validate_work_order(ticket, config, self.paths.repo_root, parse_error=parse_error)

        return {
            "id": ticket_id,
            "lane": lane,
            "filename": ticket_path.name,
            "ticket": ticket,
            "packet": packet,
            "packet_md": packet_md,
            "waves": waves,
            "wave_error": wave_error,
            "logs": logs,
            "validation_errors": val_errors,
            "branch": (packet or {}).get("branch") or f"factory/{ticket_id}",
            "base_branch": (packet or {}).get("base_branch") or str(config.get("base_branch") or "develop"),
        }

    def get_ticket_diff(self, ticket_id: str) -> dict:
        if not factory.TICKET_ID_RE.match(ticket_id):
            raise ValueError("invalid ticket id")
        config = self.load_config()
        base_branch = str(config.get("base_branch") or "develop")
        branch = f"factory/{ticket_id}"
        if not factory._branch_exists(self.paths.repo_root, branch):
            return {
                "ticket_id": ticket_id,
                "branch": branch,
                "base_branch": base_branch,
                "exists": False,
                "diffstat": "",
                "diff": "",
                "truncated": False,
            }
        stat_proc = factory._git(self.paths.repo_root, "diff", "--stat", f"{base_branch}..{branch}")
        diff_proc = factory._git(self.paths.repo_root, "diff", f"{base_branch}..{branch}")
        raw_diff = diff_proc.stdout if diff_proc.returncode == 0 else ""
        truncated = len(raw_diff.encode("utf-8", errors="replace")) > MAX_DIFF_BYTES
        if truncated:
            raw_diff = raw_diff[:MAX_DIFF_BYTES]
        return {
            "ticket_id": ticket_id,
            "branch": branch,
            "base_branch": base_branch,
            "exists": True,
            "diffstat": stat_proc.stdout.strip() if stat_proc.returncode == 0 else "",
            "diff": raw_diff,
            "truncated": truncated,
        }

    def read_safe_log(self, raw_path: str, tail_lines: int = 200) -> dict:
        if not raw_path:
            raise ValueError("missing 'path' query parameter")
        target = Path(raw_path)
        swarm_state = _discover_latest_swarm_state(self.state_file, allowed_roots=self._swarm_roots())
        if not self._is_path_allowed(target, swarm_state):
            raise PermissionError("log path is outside allowed factory log directories")
        resolved = target.resolve()
        if not resolved.is_file():
            raise FileNotFoundError(f"log file not found: {raw_path}")
        tail_lines = max(1, min(int(tail_lines or 200), 2000))
        content = resolved.read_text(errors="replace")
        all_lines = content.splitlines()
        total = len(all_lines)
        sliced = all_lines[-tail_lines:]
        return {
            "path": str(resolved),
            "lines": sliced,
            "total_lines": total,
            "truncated": total > len(sliced),
        }

    def get_report(self, batch_id: str) -> dict | None:
        if not BATCH_ID_RE.match(batch_id):
            raise ValueError("invalid batch id")
        report_path = (self.paths.runs_dir / batch_id / "morning-report.md").resolve()
        try:
            if not report_path.is_relative_to(self.paths.runs_dir.resolve()):
                raise ValueError("invalid batch path")
        except OSError as exc:
            raise ValueError("invalid batch path") from exc
        if not report_path.is_file():
            return None
        return {
            "batch_id": batch_id,
            "markdown": report_path.read_text(errors="replace"),
        }

    def create_ticket(self, payload: dict) -> tuple[int, dict]:
        self.paths.ensure_dirs()
        config = self.load_config()
        errors = factory.validate_work_order(payload, config, self.paths.repo_root)
        if errors:
            return HTTPStatus.BAD_REQUEST, {"ok": False, "errors": errors}
        tid = str(payload["id"])
        for check_dir in (self.paths.queue_dir, self.paths.in_progress_dir):
            if (check_dir / f"{tid}.json").exists():
                return (
                    HTTPStatus.CONFLICT,
                    {"ok": False, "errors": [f"ticket '{tid}' already exists in {check_dir.name}/"]},
                )
        dest = self.paths.queue_dir / f"{tid}.json"
        dest.write_text(json.dumps(payload, indent=2) + "\n")
        return HTTPStatus.CREATED, {"ok": True, "id": tid, "path": str(dest)}

    def delete_queue_ticket(self, ticket_id: str) -> tuple[int, dict]:
        if not factory.TICKET_ID_RE.match(ticket_id):
            return HTTPStatus.BAD_REQUEST, {"ok": False, "error": "invalid ticket id"}
        target = self.paths.queue_dir / f"{ticket_id}.json"
        if not target.is_file():
            # Fallback by JSON id match.
            for cand in self.paths.queue_dir.glob("*.json"):
                data, _ = factory._read_ticket_json(cand)
                if isinstance(data, dict) and data.get("id") == ticket_id:
                    target = cand
                    break
        if not target.is_file():
            return HTTPStatus.NOT_FOUND, {"ok": False, "error": f"ticket '{ticket_id}' not found in queue/"}
        target.unlink()
        return HTTPStatus.OK, {"ok": True, "deleted": ticket_id}

    def validate_action(self, body: dict) -> tuple[int, dict]:
        config = self.load_config()
        if "ticket" in body:
            ticket = body["ticket"]
            errors = factory.validate_work_order(ticket, config, self.paths.repo_root)
            return HTTPStatus.OK, {"ok": not errors, "results": [{"id": (ticket or {}).get("id"), "ok": not errors, "errors": errors}]}
        results = []
        all_ok = True
        for _, _, path in factory.list_queue_tickets(self.paths.queue_dir):
            ticket, parse_error = factory._read_ticket_json(path)
            errors = factory.validate_work_order(ticket, config, self.paths.repo_root, parse_error=parse_error)
            if errors:
                all_ok = False
            results.append(
                {
                    "id": (ticket or {}).get("id") or path.stem,
                    "filename": path.name,
                    "ok": not errors,
                    "errors": errors,
                }
            )
        return HTTPStatus.OK, {"ok": all_ok, "results": results}

    def run_action(self, body: dict) -> tuple[int, dict]:
        dry_run = bool(body.get("dry_run"))
        once = bool(body.get("once"))
        ticket = body.get("ticket")
        max_tickets = body.get("max_tickets")
        if ticket is not None and (not isinstance(ticket, str) or not factory.TICKET_ID_RE.match(ticket)):
            return HTTPStatus.BAD_REQUEST, {"ok": False, "error": "invalid ticket id"}

        factory_script = self.paths.repo_root / "factory" / "scripts" / "factory.py"
        if not factory_script.is_file():
            factory_script = SCRIPT_DIR / "factory.py"
        cmd = [
            sys.executable,
            str(factory_script),
            "--repo",
            str(self.paths.repo_root),
            "--lock-file",
            str(self.lock_file),
            "run",
            "--state-file",
            str(self.state_file),
        ]
        if self.paths.worktree_root is not None:
            cmd.extend(["--worktree-root", str(self.paths.worktree_root)])
        if self.paths.runs_root is not None:
            cmd.extend(["--runs-dir", str(self.paths.runs_root)])
        if once:
            cmd.append("--once")
        if ticket:
            cmd.extend(["--ticket", ticket])
        if max_tickets is not None:
            try:
                cmd.extend(["--max-tickets", str(max(0, int(max_tickets)))])
            except (TypeError, ValueError):
                return HTTPStatus.BAD_REQUEST, {"ok": False, "error": "max_tickets must be an integer"}

        if dry_run:
            cmd.append("--dry-run")
            proc = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=60)
            return (
                HTTPStatus.OK if proc.returncode == 0 else HTTPStatus.BAD_REQUEST,
                {
                    "ok": proc.returncode == 0,
                    "dry_run": True,
                    "returncode": proc.returncode,
                    "stdout": proc.stdout,
                    "stderr": proc.stderr,
                },
            )

        existing = factory.active_lock_info(self.lock_file)
        if existing is not None:
            return (
                HTTPStatus.CONFLICT,
                {"ok": False, "error": f"factory is already running (PID {existing['pid']})"},
            )

        with self._proc_lock:
            if self._active_proc is not None and self._active_proc.poll() is None:
                return HTTPStatus.CONFLICT, {"ok": False, "error": "factory process already running"}
            self.paths.ensure_dirs()
            run_out = self.paths.runs_dir / "dashboard-last-run.log"
            log_fh = open(run_out, "w", encoding="utf-8", errors="replace")
            proc = subprocess.Popen(
                cmd,
                cwd=str(self.paths.repo_root),
                stdin=subprocess.DEVNULL,
                stdout=log_fh,
                stderr=subprocess.STDOUT,
                start_new_session=True,
            )
            self._active_proc = proc
            self.last_run_meta = {
                "pid": proc.pid,
                "started_at": time.time(),
                "command": cmd,
                "log_file": str(run_out),
            }

            def _wait_and_close() -> None:
                try:
                    rc = proc.wait()
                finally:
                    log_fh.close()
                    with self._proc_lock:
                        if self.last_run_meta and self.last_run_meta.get("pid") == proc.pid:
                            self.last_run_meta["returncode"] = rc
                            self.last_run_meta["finished_at"] = time.time()
                        if self._active_proc is proc:
                            self._active_proc = None

            threading.Thread(target=_wait_and_close, daemon=True).start()

        return HTTPStatus.ACCEPTED, {"ok": True, "pid": proc.pid, "log_file": str(run_out)}

    def _run_factory_cli(self, cli_args: list[str]) -> tuple[int, str, str]:
        out_buf = io.StringIO()
        err_buf = io.StringIO()
        with contextlib.redirect_stdout(out_buf), contextlib.redirect_stderr(err_buf):
            rc = factory.main(["--repo", str(self.paths.repo_root), "--lock-file", str(self.lock_file), *cli_args])
        return rc, out_buf.getvalue().strip(), err_buf.getvalue().strip()

    def requeue_action(self, body: dict) -> tuple[int, dict]:
        tid = body.get("ticket_id")
        if not isinstance(tid, str) or not factory.TICKET_ID_RE.match(tid):
            return HTTPStatus.BAD_REQUEST, {"ok": False, "error": "invalid ticket_id"}
        cli = ["requeue", tid]
        if body.get("reset_branch"):
            cli.append("--reset-branch")
        rc, out, err = self._run_factory_cli(cli)
        status = HTTPStatus.OK if rc == 0 else HTTPStatus.BAD_REQUEST
        return status, {"ok": rc == 0, "message": out or err, "error": err if rc != 0 else None}

    def accept_action(self, body: dict) -> tuple[int, dict]:
        tid = body.get("ticket_id")
        if not isinstance(tid, str) or not factory.TICKET_ID_RE.match(tid):
            return HTTPStatus.BAD_REQUEST, {"ok": False, "error": "invalid ticket_id"}
        cli = ["accept", tid]
        if body.get("force"):
            cli.append("--force")
        if body.get("close_issue"):
            cli.append("--close-issue")
        rc, out, err = self._run_factory_cli(cli)
        if rc == 0:
            return HTTPStatus.OK, {"ok": True, "message": out}
        status = HTTPStatus.CONFLICT if "not merged" in err else HTTPStatus.BAD_REQUEST
        return status, {"ok": False, "error": err or out}


    def t4_action(self, body: dict) -> tuple[int, dict]:
        """Start ``factory.py t4 <id>`` in the background (it can take minutes)."""
        tid = body.get("ticket_id")
        if not isinstance(tid, str) or not factory.TICKET_ID_RE.match(tid):
            return HTTPStatus.BAD_REQUEST, {"ok": False, "error": "invalid ticket_id"}
        if not (self.paths.ready_dir / f"{tid}.packet.json").is_file():
            return HTTPStatus.NOT_FOUND, {"ok": False, "error": "ready ticket not found"}
        with self._proc_lock:
            running = self._t4_procs.get(tid)
            if running is not None and running.poll() is None:
                return HTTPStatus.CONFLICT, {"ok": False, "error": "T4 checks already running for this ticket"}
            factory_script = self.paths.repo_root / "factory" / "scripts" / "factory.py"
            if not factory_script.is_file():
                factory_script = SCRIPT_DIR / "factory.py"
            self.paths.ensure_dirs()
            log_path = self.paths.runs_dir / f"t4-{tid}.log"
            log_fh = open(log_path, "w", encoding="utf-8", errors="replace")
            proc = subprocess.Popen(
                [sys.executable, str(factory_script), "--repo", str(self.paths.repo_root), "t4", tid],
                cwd=str(self.paths.repo_root),
                stdin=subprocess.DEVNULL,
                stdout=log_fh,
                stderr=subprocess.STDOUT,
                start_new_session=True,
            )
            self._t4_procs[tid] = proc
            threading.Thread(target=lambda: (proc.wait(), log_fh.close()), daemon=True).start()
        return HTTPStatus.ACCEPTED, {"ok": True, "pid": proc.pid, "log_file": str(log_path)}

    def t4_running(self) -> list[str]:
        with self._proc_lock:
            return sorted(tid for tid, proc in self._t4_procs.items() if proc.poll() is None)


class FactoryHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(self, server_address, RequestHandlerClass, ctx: DashboardContext):
        self.ctx = ctx
        super().__init__(server_address, RequestHandlerClass)

    def server_close(self) -> None:
        self.ctx.shutdown_event.set()
        super().server_close()


class DashboardHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args) -> None:  # noqa: A002
        return

    @property
    def ctx(self) -> DashboardContext:
        return self.server.ctx  # type: ignore[attr-defined]

    def _send_bytes(self, status: int, content_type: str, body: bytes) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def _send_json(self, status: int, payload: object) -> None:
        raw = json.dumps(payload).encode("utf-8")
        self._send_bytes(status, "application/json; charset=utf-8", raw)

    def _refusal(self) -> str | None:
        """Why this request must not be answered, or None.

        The server listens on this Mac only, but every page open in a browser
        here can reach it, and the actions run commands. So: the Host has to be
        an address or this machine's own name (a rebound DNS name is neither),
        and whatever a browser says about the page behind it has to be us.
        """
        host = (self.headers.get("Host") or "").strip().lower()
        try:
            name = urllib.parse.urlsplit(f"//{host}").hostname or ""
        except ValueError:
            name = ""
        if name not in ("localhost", str(self.server.server_address[0]).lower()):
            try:
                ipaddress.ip_address(name)
            except ValueError:
                return "unknown Host"
        origin = self.headers.get("Origin")
        if origin is not None and origin.strip().lower() != f"http://{host}":
            return "cross-origin request"
        if self.headers.get("Sec-Fetch-Site", "none") not in ("none", "same-origin"):
            return "cross-site request"
        return None

    def _refused(self) -> bool:
        reason = self._refusal()
        if reason is None:
            return False
        # The body, if any, stays unread, so the connection cannot be reused.
        self.close_connection = True
        self._send_json(HTTPStatus.FORBIDDEN, {"ok": False, "error": reason})
        return True

    def _read_json_body(self) -> dict:
        try:
            length = int(self.headers.get("Content-Length") or "0")
        except ValueError as exc:
            raise ValueError("invalid Content-Length") from exc
        if length < 0 or length > MAX_BODY_BYTES:
            raise ValueError("request body too large")
        if length == 0:
            return {}
        raw = self.rfile.read(length)
        data = json.loads(raw.decode("utf-8"))
        if not isinstance(data, dict):
            raise ValueError("JSON body must be an object")
        return data

    def do_GET(self) -> None:  # noqa: N802
        if self._refused():
            return
        parsed = urllib.parse.urlsplit(self.path)
        path = parsed.path
        qs = urllib.parse.parse_qs(parsed.query)

        if path in ("/", "/index.html"):
            if not self.ctx.ui_file.is_file():
                self._send_json(HTTPStatus.NOT_FOUND, {"error": f"UI file missing: {self.ctx.ui_file}"})
                return
            self._send_bytes(
                HTTPStatus.OK,
                "text/html; charset=utf-8",
                self.ctx.ui_file.read_bytes(),
            )
            return

        if path == "/api/state":
            self._send_json(HTTPStatus.OK, self.ctx.collect_state())
            return

        if path == "/api/stream":
            self.send_response(HTTPStatus.OK)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "keep-alive")
            self.end_headers()
            try:
                while not self.ctx.shutdown_event.is_set():
                    data = json.dumps(self.ctx.collect_state(), separators=(",", ":"))
                    msg = f"event: state\ndata: {data}\n\n".encode("utf-8")
                    self.wfile.write(msg)
                    self.wfile.flush()
                    if self.ctx.shutdown_event.wait(SSE_INTERVAL_SECONDS):
                        break
            except (BrokenPipeError, ConnectionResetError, OSError):
                return
            return

        if path == "/api/logs":
            raw_path = (qs.get("path") or [""])[0]
            tail_raw = (qs.get("tail") or ["200"])[0]
            try:
                tail = int(tail_raw)
                self._send_json(HTTPStatus.OK, self.ctx.read_safe_log(raw_path, tail))
            except PermissionError as exc:
                self._send_json(HTTPStatus.FORBIDDEN, {"error": str(exc)})
            except FileNotFoundError as exc:
                self._send_json(HTTPStatus.NOT_FOUND, {"error": str(exc)})
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
            return

        m_report = re.fullmatch(r"/api/reports/([^/]+)", path)
        if m_report:
            batch_id = urllib.parse.unquote(m_report.group(1))
            try:
                report = self.ctx.get_report(batch_id)
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
                return
            if report is None:
                self._send_json(HTTPStatus.NOT_FOUND, {"error": "report not found"})
                return
            self._send_json(HTTPStatus.OK, report)
            return

        m_diff = re.fullmatch(r"/api/tickets/([^/]+)/([^/]+)/diff", path)
        if m_diff:
            lane = urllib.parse.unquote(m_diff.group(1))
            tid = urllib.parse.unquote(m_diff.group(2))
            if lane not in VALID_LANES:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": "invalid lane"})
                return
            try:
                self._send_json(HTTPStatus.OK, self.ctx.get_ticket_diff(tid))
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
            return

        m_ticket = re.fullmatch(r"/api/tickets/([^/]+)/([^/]+)", path)
        if m_ticket:
            lane = urllib.parse.unquote(m_ticket.group(1))
            tid = urllib.parse.unquote(m_ticket.group(2))
            try:
                detail = self.ctx.get_ticket_detail(lane, tid)
            except ValueError as exc:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": str(exc)})
                return
            if detail is None:
                self._send_json(HTTPStatus.NOT_FOUND, {"error": "ticket not found"})
                return
            self._send_json(HTTPStatus.OK, detail)
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"error": "not found"})

    def do_POST(self) -> None:  # noqa: N802
        if self._refused():
            return
        # A plain HTML form can send any body, but not under this type.
        if self.headers.get_content_type() != "application/json":
            self.close_connection = True
            self._send_json(
                HTTPStatus.UNSUPPORTED_MEDIA_TYPE,
                {"ok": False, "error": "Content-Type must be application/json"},
            )
            return
        path = urllib.parse.urlsplit(self.path).path
        try:
            body = self._read_json_body()
        except (ValueError, json.JSONDecodeError) as exc:
            self._send_json(HTTPStatus.BAD_REQUEST, {"ok": False, "error": str(exc)})
            return

        if path == "/api/tickets":
            code, payload = self.ctx.create_ticket(body)
            self._send_json(code, payload)
            return
        if path == "/api/actions/validate":
            code, payload = self.ctx.validate_action(body)
            self._send_json(code, payload)
            return
        if path == "/api/actions/run":
            code, payload = self.ctx.run_action(body)
            self._send_json(code, payload)
            return
        if path == "/api/actions/requeue":
            code, payload = self.ctx.requeue_action(body)
            self._send_json(code, payload)
            return
        if path == "/api/actions/accept":
            code, payload = self.ctx.accept_action(body)
            self._send_json(code, payload)
            return
        if path == "/api/actions/t4":
            code, payload = self.ctx.t4_action(body)
            self._send_json(code, payload)
            return

        self._send_json(HTTPStatus.NOT_FOUND, {"error": "not found"})

    def do_DELETE(self) -> None:  # noqa: N802
        if self._refused():
            return
        path = urllib.parse.urlsplit(self.path).path
        m_del = re.fullmatch(r"/api/tickets/queue/([^/]+)", path)
        if m_del:
            tid = urllib.parse.unquote(m_del.group(1))
            code, payload = self.ctx.delete_queue_ticket(tid)
            self._send_json(code, payload)
            return
        self._send_json(HTTPStatus.NOT_FOUND, {"error": "not found"})


def resolve_dashboard_port(cli_port: int | None, config: dict) -> int:
    if cli_port is not None:
        return cli_port
    raw = config.get("dashboard_port")
    if isinstance(raw, int) and not isinstance(raw, bool) and raw > 0:
        return raw
    return DEFAULT_PORT


def create_server(
    ctx: DashboardContext,
    host: str = DEFAULT_HOST,
    port: int = DEFAULT_PORT,
) -> FactoryHTTPServer:
    return FactoryHTTPServer((host, port), DashboardHandler, ctx)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Local web dashboard for the Loadout Software Factory."
    )
    parser.add_argument("--host", default=DEFAULT_HOST, help="Bind address (default: 127.0.0.1)")
    parser.add_argument(
        "--port",
        type=int,
        default=None,
        help="Bind port (defaults to config dashboard_port or 7420)",
    )
    parser.add_argument("--repo", help="Repository root (defaults to git toplevel)")
    parser.add_argument(
        "--lock-file",
        default=None,
        help="Factory lockfile path (defaults to <runs-dir>/factory.lock)",
    )
    parser.add_argument(
        "--state-file",
        default=None,
        help="Live swarm state file (defaults to <runs-dir>/swarm_status.json)",
    )
    parser.add_argument("--worktree-root", help="Optional override for ticket worktrees")
    parser.add_argument("--runs-dir", help="Optional override for batch runs directory")
    parser.add_argument("--open", action="store_true", help="Open dashboard URL in the default browser")
    args = parser.parse_args(argv)

    repo_root = Path(args.repo).resolve() if args.repo else factory.detect_repo_root()
    paths = factory.FactoryPaths(
        repo_root=repo_root,
        worktree_root=Path(args.worktree_root).resolve() if args.worktree_root else None,
        runs_root=Path(args.runs_dir).resolve() if args.runs_dir else None,
    )
    paths.ensure_dirs()
    config = factory.load_config(paths.config_file) if paths.config_file.is_file() else {}
    port = resolve_dashboard_port(args.port, config)
    lock_file = Path(args.lock_file) if args.lock_file else paths.default_lock_file
    state_file = Path(args.state_file) if args.state_file else paths.default_state_file
    ctx = DashboardContext(
        paths=paths,
        lock_file=lock_file,
        state_file=state_file,
    )
    server = create_server(ctx, args.host, port)
    actual_host, actual_port = server.server_address
    url = f"http://{actual_host}:{actual_port}"
    factory_name = str(config.get("name") or repo_root.name)
    print(f"{factory_name} Factory Dashboard listening on {url}", flush=True)
    if args.open:
        threading.Timer(0.25, lambda: webbrowser.open(url)).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down dashboard...")
    finally:
        server.shutdown()
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
