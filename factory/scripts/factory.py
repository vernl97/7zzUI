#!/usr/bin/env python3
"""Batch / overnight queue orchestrator for the Loadout Software Factory.

Processes work orders from ``factory/queue/`` on isolated ``factory/<ticket-id>``
git branches/worktrees using ``factory/scripts/swarm.py`` (DeepSeek V4.1 Flash
workers). Completed tickets move to ``factory/ready/`` with a Delivery Packet;
unresolved failures escalate to the Head of Factory in ``factory/blocked/`` with
an Escalation Packet. Stdlib only.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import re
import secrets
import shutil
import signal
import subprocess
import sys
import threading
import time
from dataclasses import dataclass
from pathlib import Path, PurePosixPath
from typing import Callable

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import swarm  # noqa: E402

DEFAULT_LOCK_FILE = "/tmp/loadout-factory.lock"
DEFAULT_STATE_FILE = "/tmp/swarm_status.json"
TICKET_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
PLAN_AUTO = "auto"
DEFAULT_FAST_PATH_MAX_LOCATIONS = 4
DEFAULT_T4_TIMEOUT = 3600
GH_TICKET_RE = re.compile(r"^gh-0*(\d+)-")
LOCATION_BLOCK_RE = re.compile(
    r"\*\*Locations?:?\*\*:?[ \t]*\n((?:[ \t]*[-*][^\n]*(?:\n|$))+)", re.IGNORECASE
)
LOCATION_PATH_RE = re.compile(r"`([^`\s:]+)(?::[^`]*)?`")

# Set when a batch is asked to stop (SIGINT/SIGTERM). Running swarm processes
# are terminated and their tickets go back to the queue as interrupted.
STOP_EVENT = threading.Event()
_CHILDREN: set[subprocess.Popen] = set()
_CHILDREN_LOCK = threading.Lock()
# Serializes git operations on the shared repository (worktree add/remove,
# branch renames) when several tickets run at once.
_GIT_LOCK = threading.Lock()


@dataclass(frozen=True)
class FactoryPaths:
    repo_root: Path
    worktree_root: Path | None = None
    runs_root: Path | None = None

    @property
    def factory_dir(self) -> Path:
        return self.repo_root / "factory"

    @property
    def config_file(self) -> Path:
        return self.factory_dir / "config.json"

    @property
    def queue_dir(self) -> Path:
        return self.factory_dir / "queue"

    @property
    def in_progress_dir(self) -> Path:
        return self.factory_dir / "in-progress"

    @property
    def ready_dir(self) -> Path:
        return self.factory_dir / "ready"

    @property
    def blocked_dir(self) -> Path:
        return self.factory_dir / "blocked"

    @property
    def done_dir(self) -> Path:
        return self.factory_dir / "done"

    @property
    def holdouts_dir(self) -> Path:
        return self.factory_dir / "holdouts"

    @property
    def runs_dir(self) -> Path:
        return self.runs_root or (self.factory_dir / "runs")

    @property
    def worktrees_dir(self) -> Path:
        return self.worktree_root or (self.factory_dir / "worktrees")

    @property
    def default_lock_file(self) -> Path:
        return self.runs_dir / "factory.lock"

    @property
    def default_state_file(self) -> Path:
        return self.runs_dir / "swarm_status.json"

    def ensure_dirs(self) -> None:
        for directory in (
            self.queue_dir,
            self.in_progress_dir,
            self.ready_dir,
            self.blocked_dir,
            self.done_dir,
            self.holdouts_dir,
            self.runs_dir,
            self.worktrees_dir,
        ):
            directory.mkdir(parents=True, exist_ok=True)


def detect_repo_root(start: Path | None = None) -> Path:
    cwd = str(start or Path.cwd())
    proc = subprocess.run(
        ["git", "-C", cwd, "rev-parse", "--show-toplevel"],
        capture_output=True,
        text=True,
        errors="replace",
        timeout=15,
    )
    if proc.returncode != 0 or not proc.stdout.strip():
        raise RuntimeError("not inside a git repository")
    return Path(proc.stdout.strip())


def _git(repo: Path, *args: str, timeout: int = 30) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        capture_output=True,
        text=True,
        errors="replace",
        timeout=timeout,
    )


def _branch_exists(repo: Path, branch: str) -> bool:
    proc = _git(repo, "show-ref", "--verify", "--quiet", f"refs/heads/{branch}")
    return proc.returncode == 0


def _pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def active_lock_info(lock_path: Path) -> dict | None:
    if not lock_path.is_file():
        return None
    try:
        data = json.loads(lock_path.read_text())
        pid = int(data.get("pid") or 0)
    except (OSError, json.JSONDecodeError, ValueError, TypeError):
        return None
    if _pid_alive(pid):
        return {"pid": pid, "started_at": data.get("started_at"), "path": str(lock_path)}
    return None


class FactoryLock:
    """Exclusive PID lockfile with stale-lock recovery."""

    def __init__(self, path: Path):
        self.path = path
        self.acquired = False

    def __enter__(self) -> "FactoryLock":
        existing = active_lock_info(self.path)
        if existing is not None:
            raise RuntimeError(
                f"factory lock '{self.path}' is held by active PID {existing['pid']}"
            )
        self.path.parent.mkdir(parents=True, exist_ok=True)
        payload = json.dumps({"pid": os.getpid(), "started_at": time.time()})
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(payload)
        os.replace(tmp, self.path)
        self.acquired = True
        return self

    def __exit__(self, _exc_type, _exc, _tb) -> None:
        if not self.acquired:
            return
        try:
            data = json.loads(self.path.read_text())
            if int(data.get("pid") or 0) == os.getpid():
                self.path.unlink(missing_ok=True)
        except (OSError, json.JSONDecodeError, ValueError, TypeError):
            pass
        self.acquired = False


def load_config(path: Path) -> dict:
    data = json.loads(path.read_text())
    if not isinstance(data, dict):
        raise ValueError(f"factory config must be a JSON object: {path}")
    return data


def _read_ticket_json(path: Path) -> tuple[dict | None, str | None]:
    try:
        data = json.loads(path.read_text())
    except (OSError, json.JSONDecodeError) as exc:
        return None, f"invalid JSON: {exc}"
    if not isinstance(data, dict):
        return None, "work order must be a JSON object"
    return data, None


def validate_work_order(
    ticket: dict | None,
    config: dict,
    repo_root: Path,
    parse_error: str | None = None,
) -> list[str]:
    """Return a list of validation errors for a work order (empty = valid)."""
    if parse_error:
        return [parse_error]
    if not isinstance(ticket, dict):
        return ["work order must be a JSON object"]

    errors: list[str] = []
    tid = ticket.get("id")
    if not isinstance(tid, str) or not TICKET_ID_RE.match(tid):
        errors.append("missing or invalid 'id' (must match ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$)")

    title = ticket.get("title")
    if not isinstance(title, str) or not title.strip():
        errors.append("missing or empty 'title'")

    brief = ticket.get("brief")
    if not isinstance(brief, str) or not brief.strip():
        errors.append("missing or empty 'brief'")

    has_tasks = ticket.get("tasks") is not None
    plan_value = ticket.get("plan")
    if plan_value is not None and not isinstance(plan_value, bool) and plan_value != PLAN_AUTO:
        errors.append("'plan' must be true, false, or \"auto\"")
    wants_plan = bool(plan_value)
    if has_tasks and wants_plan:
        errors.append("specify either 'tasks' or 'plan', not both")
    elif not has_tasks and not wants_plan:
        errors.append("must specify either a non-empty 'tasks' array or 'plan: \"auto\"' / 'plan: true'")
    elif has_tasks:
        try:
            validated = swarm.validate_tasks(ticket.get("tasks"), label="tasks")
            swarm.compute_waves(validated)
        except ValueError as exc:
            errors.append(str(exc))
            validated = []
        immutable_rules = [
            p
            for p in (swarm._normalize_repo_path(x) for x in (config.get("immutable_paths") or []))
            if p
        ]
        for task in validated:
            for raw_path in swarm.task_declared_paths(task):
                norm = swarm._normalize_repo_path(raw_path)
                if not norm:
                    continue
                for rule in immutable_rules:
                    if swarm._paths_overlap(norm, rule):
                        errors.append(
                            f"task '{task['id']}' declares immutable path '{raw_path}'"
                        )

    gate = ticket.get("gate")
    gates = config.get("gates") if isinstance(config.get("gates"), dict) else {}
    if gate is not None:
        if not isinstance(gate, str) or gate not in gates:
            valid = ", ".join(sorted(gates)) or "(none)"
            errors.append(f"unknown gate '{gate}' (available: {valid})")

    if "priority" in ticket:
        try:
            int(ticket["priority"])
        except (TypeError, ValueError):
            errors.append("'priority' must be an integer")

    if "allow_guarded" in ticket and not isinstance(ticket["allow_guarded"], bool):
        errors.append("'allow_guarded' must be a boolean")

    if "allow_no_tests" in ticket and not isinstance(ticket["allow_no_tests"], bool):
        errors.append("'allow_no_tests' must be a boolean")

    if "holdout_verify" in ticket and ticket["holdout_verify"] is not None:
        if not isinstance(ticket["holdout_verify"], str) or not ticket["holdout_verify"].strip():
            errors.append("'holdout_verify' must be a non-empty string")

    holdout_patch = ticket.get("holdout_patch")
    if holdout_patch is not None:
        if not isinstance(holdout_patch, str) or not holdout_patch.strip():
            errors.append("'holdout_patch' must be a non-empty path string")
        else:
            patch_path = Path(holdout_patch)
            if not patch_path.is_absolute():
                patch_path = repo_root / patch_path
            if not patch_path.is_file():
                errors.append(f"holdout_patch not found: {holdout_patch}")

    if "t4_checks" in ticket and ticket["t4_checks"] is not None:
        if not isinstance(ticket["t4_checks"], list) or not all(
            isinstance(x, str) for x in ticket["t4_checks"]
        ):
            errors.append("'t4_checks' must be a list of strings")

    if "budgets" in ticket and ticket["budgets"] is not None:
        if not isinstance(ticket["budgets"], dict):
            errors.append("'budgets' must be a JSON object")

    return errors


def list_queue_tickets(queue_dir: Path) -> list[tuple[int, str, Path]]:
    """Return queued tickets ordered by ``(priority, filename)``."""
    items: list[tuple[int, str, Path]] = []
    if not queue_dir.is_dir():
        return items
    for path in sorted(queue_dir.glob("*.json")):
        if path.name.startswith("."):
            continue
        ticket, _err = _read_ticket_json(path)
        priority = 100
        if isinstance(ticket, dict) and ticket.get("priority") is not None:
            try:
                priority = int(ticket["priority"])
            except (TypeError, ValueError):
                priority = 100
        items.append((priority, path.name, path))
    items.sort(key=lambda entry: (entry[0], entry[1]))
    return items


def brief_locations(brief: str) -> list[str]:
    """Repo paths listed in a brief's ``**Location:**`` bullet block."""
    match = LOCATION_BLOCK_RE.search(brief or "")
    if not match:
        return []
    found: list[str] = []
    for raw in LOCATION_PATH_RE.findall(match.group(1)):
        norm = swarm._normalize_repo_path(raw)
        if norm and "/" in norm and not norm.startswith("..") and norm not in found:
            found.append(norm)
    return found


def fast_path_tasks(ticket: dict, config: dict, repo_root: Path) -> list[dict] | None:
    """One task straight from the brief for small ``plan: "auto"`` tickets.

    Skips the planner (often 30-50% of a ticket's time) when the brief names at
    most ``fast_path.max_locations`` existing files. Returns None to fall back
    to the planner.
    """
    if ticket.get("plan") != PLAN_AUTO:
        return None
    fast = config.get("fast_path") if isinstance(config.get("fast_path"), dict) else {}
    max_locations = int(fast.get("max_locations", DEFAULT_FAST_PATH_MAX_LOCATIONS))
    listed = brief_locations(str(ticket.get("brief") or ""))
    if not listed or len(listed) > max_locations:
        return None
    locations = [p for p in listed if (repo_root / p).is_file()]
    if not locations:
        return None
    scope: list[str] = []
    # Missing paths (new files, globs like `View*.swift`) contribute their folder.
    for loc in listed:
        parent = str(PurePosixPath(loc).parent)
        if parent not in (".", "") and parent not in scope and parent not in locations:
            scope.append(parent)
    for extra in fast.get("extra_scope") or []:
        norm = swarm._normalize_repo_path(str(extra))
        if norm and norm not in scope and norm not in locations:
            scope.append(norm)
    prompt = (
        "Fix the issue described below end to end in one pass: find and fix the "
        "root cause, add focused Swift Testing coverage, and keep the change "
        "minimal and scoped. The listed files are attached; you may also edit "
        "or add sibling files in the scope directories and package test targets.\n\n"
        + str(ticket.get("brief") or "").strip()
    )
    return [
        {
            "id": "fix",
            "files": locations,
            "scope": scope,
            "acceptance": [
                "The root cause described in the brief is fixed",
                "Focused tests cover the fix and pass",
                "No edits outside the issue's scope",
            ],
            "prompt": prompt,
        }
    ]


def ticket_footprint(ticket: dict | None) -> list[str]:
    """Paths a ticket is expected to touch (brief locations + task files)."""
    if not isinstance(ticket, dict):
        return []
    found = brief_locations(str(ticket.get("brief") or ""))
    tasks = ticket.get("tasks") if isinstance(ticket.get("tasks"), list) else []
    for task in tasks:
        if not isinstance(task, dict):
            continue
        for raw in swarm.task_declared_paths(task):
            norm = swarm._normalize_repo_path(raw)
            if norm and norm not in found:
                found.append(norm)
    return found


def footprints_overlap(a: list[str], b: list[str]) -> bool:
    """True when two tickets may touch the same files.

    An unknown (empty) footprint is treated as overlapping everything, so such
    a ticket never runs alongside another one.
    """
    if not a or not b:
        return True
    return any(swarm._paths_overlap(x, y) for x in a for y in b)


def ticket_state_file(base: str, ticket_id: str, parallel: bool) -> str:
    """Per-ticket live state file when tickets run in parallel."""
    if not parallel:
        return base
    path = Path(base)
    return str(path.with_name(f"{path.stem}-{ticket_id}{path.suffix or '.json'}"))


def build_swarm_command(
    ticket: dict,
    config: dict,
    paths: FactoryPaths,
    worktree_path: Path,
    run_log_dir: Path,
    state_file: str,
) -> list[str]:
    """Build the ``swarm.py`` invocation for a single work order."""
    run_log_dir.mkdir(parents=True, exist_ok=True)
    swarm_script = paths.repo_root / "factory" / "scripts" / "swarm.py"
    cmd = [sys.executable, str(swarm_script)]

    brief_file = run_log_dir / "brief.txt"
    brief_file.write_text(str(ticket.get("brief") or "").strip() + "\n")

    tasks = ticket.get("tasks") if not ticket.get("plan") else fast_path_tasks(ticket, config, paths.repo_root)
    if tasks:
        tasks_file = run_log_dir / "tasks.json"
        tasks_file.write_text(json.dumps(tasks, indent=2))
        cmd.extend(["--tasks-file", str(tasks_file)])
    else:
        cmd.extend(["--plan-file", str(brief_file)])

    cmd.extend(
        [
            "--profile",
            str(paths.config_file),
            "--repo",
            str(worktree_path),
            "--auto-merge",
            "--worktree-on-overlap",
            "--review",
            "--review-brief-file",
            str(brief_file),
            "--log-dir",
            str(run_log_dir / "swarm"),
            "--state-file",
            state_file,
            "--output",
            "json",
        ]
    )

    gates = config.get("gates") if isinstance(config.get("gates"), dict) else {}
    verify_cmd = ticket.get("verify")
    if not verify_cmd:
        gate_name = ticket.get("gate") or config.get("default_gate")
        if gate_name and gate_name in gates:
            verify_cmd = gates[gate_name]
    if verify_cmd:
        cmd.extend(["--verify", str(verify_cmd)])

    pre_verify = ticket.get("pre_verify") or config.get("pre_verify")
    if pre_verify:
        cmd.extend(["--pre-verify", str(pre_verify)])

    if ticket.get("holdout_verify"):
        cmd.extend(["--holdout-verify", str(ticket["holdout_verify"])])
    if ticket.get("holdout_patch"):
        patch_path = Path(str(ticket["holdout_patch"]))
        if not patch_path.is_absolute():
            patch_path = paths.repo_root / patch_path
        cmd.extend(["--holdout-patch", str(patch_path)])

    if ticket.get("allow_guarded"):
        cmd.append("--allow-guarded")

    cfg_budgets = config.get("budgets") if isinstance(config.get("budgets"), dict) else {}
    t_budgets = ticket.get("budgets") if isinstance(ticket.get("budgets"), dict) else {}
    merged = dict(cfg_budgets)
    merged.update(t_budgets)
    flag_map = {
        "max_workers": "--max-workers",
        "worker_timeout": "--timeout",
        "worker_max_time": "--max-time",
        "verify_timeout": "--verify-timeout",
        "repair_rounds": "--repair-rounds",
        "max_total_tokens": "--max-total-tokens",
        "max_run_seconds": "--max-run-seconds",
    }
    for key, flag in flag_map.items():
        if merged.get(key) is not None:
            cmd.extend([flag, str(int(merged[key]))])
    return cmd


def classify_outcome(
    exit_code: int,
    meta: dict | None,
    branch_error: str | None = None,
) -> tuple[str, list[str]]:
    """Classify a ticket run as ``ready`` or ``blocked`` with exact reasons."""
    reasons: list[str] = []
    if branch_error:
        reasons.append(branch_error)
    if meta is None:
        if exit_code != 0:
            reasons.append(f"swarm exited {exit_code} without results.json")
        return ("ready", []) if not reasons else ("blocked", reasons)

    budget = meta.get("budget_exceeded")
    if budget:
        reasons.append(
            f"budget exceeded ({budget.get('kind')}: {budget.get('actual')} > {budget.get('limit')})"
        )

    policy = meta.get("policy") or {}
    imm = policy.get("immutable_violations") or []
    if imm:
        reasons.append(f"immutable path violation: {', '.join(imm[:5])}")
    guarded_blocked = policy.get("guarded_blocked") or []
    if guarded_blocked:
        reasons.append(
            f"guarded path modified without allow_guarded: {', '.join(guarded_blocked[:5])}"
        )

    merges = meta.get("merges") or []
    for merge in merges:
        if not merge.get("ok"):
            label = merge.get("branch") or merge.get("path") or "worktree"
            reasons.append(f"merge failed ({label}): {merge.get('error') or 'conflict'}")

    verify = meta.get("verify")
    if verify:
        if verify.get("skipped"):
            reasons.append(f"verify skipped: {verify.get('reason') or 'unknown'}")
        elif not verify.get("ok"):
            reasons.append(f"verify failed (exit {verify.get('returncode')})")

    holdout = meta.get("holdout_verify")
    if holdout:
        if holdout.get("skipped"):
            reasons.append(f"holdout skipped: {holdout.get('reason') or 'unknown'}")
        elif not holdout.get("ok"):
            reasons.append(f"holdout failed (exit {holdout.get('returncode')})")

    review = meta.get("review")
    if review:
        if review.get("skipped"):
            reasons.append(f"review skipped: {review.get('reason') or 'unknown'}")
        elif review.get("status") != "ok":
            reasons.append(f"review failed (status={review.get('status')})")
        elif review.get("verdict") != "PASS":
            reasons.append(f"review verdict {review.get('verdict') or 'UNKNOWN'}")

    recovered = bool((meta.get("triage") or {}).get("recovered"))
    if not recovered:
        failed_workers = [
            f"{w.get('id')}({w.get('status')})"
            for w in (meta.get("workers") or [])
            if w.get("status") in (*swarm.FAILED_STATUSES, "skipped")
        ]
        if failed_workers:
            reasons.append(f"unresolved workers: {', '.join(failed_workers[:5])}")

    if exit_code != 0 and not reasons:
        reasons.append(f"swarm exited {exit_code}")

    return ("ready", []) if not reasons else ("blocked", reasons)


def _format_packet_md(packet: dict) -> str:
    status = packet["status"].upper()
    heading = "Delivery Packet" if packet["status"] == "ready" else "Escalation Packet (Head of Factory)"
    lines = [
        f"# {heading}: `{packet['ticket_id']}` — {packet.get('title', '')}",
        "",
        f"- **Status:** {status}",
        f"- **Branch:** `{packet['branch']}`",
        f"- **Commit:** `{packet.get('commit') or 'none'}`",
        f"- **Base branch:** `{packet['base_branch']}`",
        f"- **Duration:** {packet.get('duration_seconds', 0):.1f}s",
        f"- **Total tokens:** {packet.get('total_tokens', 0):,}",
        f"- **Requires Head Review (guarded paths):** {'YES' if packet.get('requires_head_review') else 'no'}",
    ]
    if packet.get("guarded_touched"):
        lines.append(f"- **Guarded paths touched:** {', '.join(f'`{p}`' for p in packet['guarded_touched'])}")
    if packet.get("log_dir"):
        lines.append(f"- **Logs:** `{packet['log_dir']}`")
    if packet.get("results_file"):
        lines.append(f"- **Results JSON:** `{packet['results_file']}`")

    if packet.get("failure_reasons"):
        lines.extend(["", "## Escalation Reasons"])
        for reason in packet["failure_reasons"]:
            lines.append(f"- {reason}")

    if packet.get("triage_diagnosis"):
        lines.extend(["", "## Triage Diagnosis", packet["triage_diagnosis"]])

    if packet.get("verify_tail"):
        lines.extend(["", "## Verify Output (tail)", "```", packet["verify_tail"], "```"])

    if packet.get("holdout_tail"):
        lines.extend(["", "## Holdout Output (tail)", "```", packet["holdout_tail"], "```"])

    if packet.get("review_issues"):
        lines.extend(["", "## Review Issues"])
        for issue in packet["review_issues"]:
            lines.append(f"- {issue}")

    if packet.get("review_items"):
        lines.extend(["", "## Reviewer Checklist Verdicts"])
        for item in packet["review_items"]:
            lines.append(f"- [{item.get('status')}] {item.get('index')}. {item.get('text', '')}")

    t4_auto = packet.get("t4_auto")
    if t4_auto:
        state = "PASSED" if t4_auto.get("ok") else "FAILED"
        lines.extend(
            [
                "",
                "## Automated T4 Checks",
                f"- **Result:** {state} (`{t4_auto.get('gate')}` gate, exit {t4_auto.get('returncode')}, "
                f"{float(t4_auto.get('duration_seconds') or 0):.0f}s, commit `{str(t4_auto.get('commit') or '')[:10]}`)",
            ]
        )
        if t4_auto.get("tail"):
            lines.extend(["```", str(t4_auto["tail"]), "```"])

    lines.extend(["", "## Diffstat"])
    if packet.get("diffstat"):
        lines.extend(["```", packet["diffstat"], "```"])
    else:
        lines.append("_(no committed diff against base branch)_")

    if packet["status"] == "ready":
        lines.extend(["", "## T4 Head-of-Factory Verification Checklist"])
        checks = packet.get("t4_checks") or [
            "Run full `swift test` in both packages if not already run in gate",
            "Run `scripts/check-unused.sh` (Periphery)",
            "Inspect previews/simulator via Xcode MCP for touched SwiftUI views",
            "Audit any guarded/SchemaV1 changes for CloudKit additive-only safety",
            f"Merge `{packet['branch']}` into `{packet['base_branch']}` and run `python3 factory/scripts/factory.py accept {packet['ticket_id']}`",
        ]
        for check in checks:
            lines.append(f"- [ ] {check}")
    else:
        lines.extend(
            [
                "",
                "## Next Steps (Head of Factory)",
                f"- Inspect WIP branch: `git diff {packet['base_branch']}..{packet['branch']}`",
                "- Diagnose root cause (never delegate escalation to another model tier)",
                "- Fix directly or split/tighten the work order and harden a gate/checklist (Kaizen)",
                f"- Re-queue if needed: `python3 factory/scripts/factory.py requeue {packet['ticket_id']} --reset-branch`",
            ]
        )
    return "\n".join(lines) + "\n"


def build_packet(
    status: str,
    ticket: dict,
    base_branch: str,
    branch: str,
    commit_sha: str | None,
    diffstat: str,
    meta: dict | None,
    failure_reasons: list[str],
    run_log_dir: Path,
    duration_seconds: float,
) -> tuple[dict, str]:
    policy = (meta or {}).get("policy") or {}
    triage_diag = ""
    if meta and meta.get("triage"):
        diag_worker = (meta["triage"] or {}).get("diagnosis") or {}
        triage_diag = swarm._strip_result_header(diag_worker.get("summary") or "").strip()[:1200]
    verify_tail = ""
    if meta and meta.get("verify") and not meta["verify"].get("ok") and not meta["verify"].get("skipped"):
        verify_tail = str(meta["verify"].get("output_tail") or "")[-1200:]
    holdout_tail = ""
    if meta and meta.get("holdout_verify") and not meta["holdout_verify"].get("ok") and not meta["holdout_verify"].get("skipped"):
        holdout_tail = str(meta["holdout_verify"].get("output_tail") or "")[-1200:]
    review_issues: list[str] = []
    review = (meta or {}).get("review") or {}
    if review and review.get("verdict") not in (None, "PASS"):
        review_issues = [
            line
            for line in swarm._summary_lines(review)
            if not re.match(r"^\s*(?:VERDICT\s*:\s*)?(PASS|FAIL)\b", line, re.IGNORECASE)
            and not re.match(r"^\s*[-*]?\s*\[PASS\]", line, re.IGNORECASE)
        ][:5]
        missing = review.get("review_missing_items") or []
        if missing:
            review_issues.append(f"reviewer gave no verdict for checklist item(s) {', '.join(map(str, missing))}")

    packet = {
        "ticket_id": ticket.get("id") or "unknown",
        "title": ticket.get("title") or "",
        "status": status,
        "base_branch": base_branch,
        "branch": branch,
        "commit": commit_sha,
        "diffstat": diffstat.strip(),
        "duration_seconds": round(duration_seconds, 1),
        "total_tokens": int((meta or {}).get("total_tokens") or 0),
        "requires_head_review": bool(policy.get("requires_head_review")),
        "guarded_touched": list(policy.get("guarded_touched") or []),
        "immutable_violations": list(policy.get("immutable_violations") or []),
        "failure_reasons": list(failure_reasons),
        "triage_diagnosis": triage_diag,
        "verify_tail": verify_tail,
        "holdout_tail": holdout_tail,
        "review_issues": review_issues,
        "review_items": list(review.get("review_items") or []),
        "t4_checks": list(ticket.get("t4_checks") or []),
        "log_dir": str(run_log_dir),
        "results_file": (meta or {}).get("results_file"),
        "created_at": time.time(),
    }
    return packet, _format_packet_md(packet)


def _write_packet(dest_dir: Path, ticket_id: str, packet: dict, md: str) -> None:
    dest_dir.mkdir(parents=True, exist_ok=True)
    (dest_dir / f"{ticket_id}.packet.json").write_text(json.dumps(packet, indent=2) + "\n")
    (dest_dir / f"{ticket_id}.md").write_text(md)


def _signal_group(proc: subprocess.Popen, sig: int) -> None:
    try:
        os.killpg(proc.pid, sig)
    except (ProcessLookupError, PermissionError, OSError):
        pass


def terminate_children(grace_seconds: float = 15.0) -> None:
    """SIGTERM every running swarm process group, then SIGKILL stragglers."""
    with _CHILDREN_LOCK:
        procs = [p for p in _CHILDREN if p.poll() is None]
    for proc in procs:
        _signal_group(proc, signal.SIGTERM)

    def _reap() -> None:
        deadline = time.time() + grace_seconds
        while time.time() < deadline and any(p.poll() is None for p in procs):
            time.sleep(0.25)
        for proc in procs:
            if proc.poll() is None:
                _signal_group(proc, signal.SIGKILL)

    if procs:
        threading.Thread(target=_reap, daemon=True).start()


def default_swarm_runner(cmd: list[str], cwd: Path) -> tuple[int, dict | None, str]:
    """Run ``swarm.py`` in its own process group and parse its JSON stdout."""
    proc = subprocess.Popen(
        cmd,
        cwd=str(cwd),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
        start_new_session=True,
    )
    with _CHILDREN_LOCK:
        _CHILDREN.add(proc)
    try:
        if STOP_EVENT.is_set():
            _signal_group(proc, signal.SIGTERM)
        stdout_text, stderr_text = proc.communicate()
    finally:
        with _CHILDREN_LOCK:
            _CHILDREN.discard(proc)
    return _parse_swarm_output(proc.returncode, stdout_text, stderr_text)


def _parse_swarm_output(returncode: int, stdout_text: str, stderr_text: str) -> tuple[int, dict | None, str]:
    meta = None
    stdout = (stdout_text or "").strip()
    if stdout:
        try:
            meta = json.loads(stdout)
        except json.JSONDecodeError:
            last_line = stdout.splitlines()[-1].strip()
            try:
                meta = json.loads(last_line)
            except json.JSONDecodeError:
                meta = None
    return returncode, meta, (stderr_text or "").strip()


SwarmRunner = Callable[[list[str], Path], tuple[int, dict | None, str]]
# Patched in tests to stub out real swarm runs.
SWARM_RUNNER: SwarmRunner = default_swarm_runner


def _commit_wip(worktree: Path, message: str) -> None:
    dirty = _git(worktree, "status", "--porcelain")
    if dirty.returncode == 0 and dirty.stdout.strip():
        _git(worktree, "add", "-A")
        _git(worktree, "commit", "-m", message)


def _remove_worktree(repo_root: Path, worktree: Path) -> None:
    if worktree.exists():
        _git(repo_root, "worktree", "remove", "--force", str(worktree))
        if worktree.exists():
            shutil.rmtree(worktree, ignore_errors=True)
    _git(repo_root, "worktree", "prune")


def recover_orphaned_tickets(paths: FactoryPaths) -> list[str]:
    """Requeue tickets left in ``in-progress/`` by a crashed or killed batch.

    Call only while holding the factory lock: no live run owns them then. Any
    leftover worktree changes are committed as WIP on the ticket branch, the
    worktree is removed, and the ticket returns to the queue marked
    ``_interrupted`` so the next run backs up the old branch and starts fresh.
    """
    recovered: list[str] = []
    if not paths.in_progress_dir.is_dir():
        return recovered
    for path in sorted(paths.in_progress_dir.glob("*.json")):
        if path.name.startswith("."):
            continue
        ticket, _err = _read_ticket_json(path)
        tid = (
            ticket["id"]
            if isinstance(ticket, dict) and isinstance(ticket.get("id"), str) and ticket["id"].strip()
            else path.stem
        )
        worktree = paths.worktrees_dir / tid
        with _GIT_LOCK:
            if worktree.exists():
                _commit_wip(worktree, f"factory({tid}): WIP [interrupted]")
                _remove_worktree(paths.repo_root, worktree)
        dest = paths.queue_dir / path.name
        if isinstance(ticket, dict):
            ticket["_interrupted"] = True
            dest.write_text(json.dumps(ticket, indent=2) + "\n")
            path.unlink(missing_ok=True)
        else:
            shutil.move(str(path), str(dest))
        recovered.append(tid)
    return recovered


def check_test_presence(
    changed_files: list[str],
    config: dict,
    allow_no_tests: bool = False,
) -> str | None:
    """Return a block reason when package Sources/ Swift files change without tests."""
    policy = config.get("test_presence_policy") or {}
    if not policy.get("enabled") or allow_no_tests:
        return None
    source_prefixes = [str(p) for p in (policy.get("source_prefixes") or []) if p]
    test_prefixes = [str(p) for p in (policy.get("test_prefixes") or []) if p]
    if not source_prefixes:
        return None
    normalized = [
        p
        for p in (swarm._normalize_repo_path(raw) for raw in changed_files)
        if p
    ]
    source_hits = [
        p for p in normalized if p.endswith(".swift") and any(p.startswith(pref) for pref in source_prefixes)
    ]
    if not source_hits:
        return None
    if any(any(p.startswith(pref) for pref in test_prefixes) for p in normalized):
        return None
    sample = ", ".join(source_hits[:3])
    return (
        f"missing tests: modified package Sources/ without updating tests "
        f"({sample}; set allow_no_tests: true to exempt)"
    )


def process_ticket(
    ticket_path: Path,
    config: dict,
    paths: FactoryPaths,
    batch_run_dir: Path,
    base_branch: str,
    state_file: str = DEFAULT_STATE_FILE,
    dry_run: bool = False,
    swarm_runner: SwarmRunner | None = None,
) -> dict:
    """Process one queued ticket end to end on an isolated branch/worktree."""
    paths.ensure_dirs()
    started_at = time.time()
    ticket, parse_error = _read_ticket_json(ticket_path)
    errors = validate_work_order(ticket, config, paths.repo_root, parse_error=parse_error)
    ticket_id = (
        ticket["id"]
        if isinstance(ticket, dict) and isinstance(ticket.get("id"), str) and ticket["id"].strip()
        else ticket_path.stem
    )
    branch = f"factory/{ticket_id}"
    worktree_path = paths.worktrees_dir / ticket_id
    run_log_dir = batch_run_dir / ticket_id

    if dry_run:
        if errors:
            return {
                "ticket_id": ticket_id,
                "status": "invalid",
                "errors": errors,
                "branch": branch,
                "total_tokens": 0,
                "duration_seconds": 0.0,
            }
        assert ticket is not None
        cmd = build_swarm_command(ticket, config, paths, worktree_path, run_log_dir, state_file)
        return {
            "ticket_id": ticket_id,
            "status": "dry-run",
            "branch": branch,
            "worktree": str(worktree_path),
            "command": cmd,
            "total_tokens": 0,
            "duration_seconds": 0.0,
        }

    in_prog_path = paths.in_progress_dir / ticket_path.name
    shutil.move(str(ticket_path), str(in_prog_path))

    if errors:
        dest = paths.blocked_dir / f"{ticket_id}.json"
        shutil.move(str(in_prog_path), str(dest))
        placeholder = ticket if isinstance(ticket, dict) else {"id": ticket_id, "title": ticket_path.stem}
        packet, md = build_packet(
            "blocked",
            placeholder,
            base_branch,
            branch,
            None,
            "",
            None,
            [f"validation failed: {err}" for err in errors],
            run_log_dir,
            time.time() - started_at,
        )
        _write_packet(paths.blocked_dir, ticket_id, packet, md)
        return packet

    assert ticket is not None
    if ticket.pop("_interrupted", None):
        # A previous batch was stopped mid-ticket: keep its WIP branch as a
        # backup and start this ticket fresh.
        in_prog_path.write_text(json.dumps(ticket, indent=2) + "\n")
        with _GIT_LOCK:
            if _branch_exists(paths.repo_root, branch):
                backup = f"factory-interrupted/{ticket_id}-{time.strftime('%Y%m%d-%H%M%S')}"
                _git(paths.repo_root, "branch", "-m", branch, backup)
    if _branch_exists(paths.repo_root, branch):
        dest = paths.blocked_dir / f"{ticket_id}.json"
        shutil.move(str(in_prog_path), str(dest))
        packet, md = build_packet(
            "blocked",
            ticket,
            base_branch,
            branch,
            None,
            "",
            None,
            [f"branch '{branch}' already exists; refusing to overwrite (use requeue --reset-branch)"],
            run_log_dir,
            time.time() - started_at,
        )
        _write_packet(paths.blocked_dir, ticket_id, packet, md)
        return packet

    with _GIT_LOCK:
        if worktree_path.exists():
            _remove_worktree(paths.repo_root, worktree_path)
        wt_add = _git(
            paths.repo_root,
            "worktree",
            "add",
            "-b",
            branch,
            str(worktree_path),
            base_branch,
        )
    if wt_add.returncode != 0:
        dest = paths.blocked_dir / f"{ticket_id}.json"
        shutil.move(str(in_prog_path), str(dest))
        packet, md = build_packet(
            "blocked",
            ticket,
            base_branch,
            branch,
            None,
            "",
            None,
            [f"git worktree add failed: {(wt_add.stderr or wt_add.stdout).strip()[:300]}"],
            run_log_dir,
            time.time() - started_at,
        )
        _write_packet(paths.blocked_dir, ticket_id, packet, md)
        return packet

    exit_code = -1
    meta: dict | None = None
    stderr_text = ""
    status = "blocked"
    reasons: list[str] = []
    commit_sha: str | None = None
    diffstat = ""
    changed_files: list[str] = []

    try:
        cmd = build_swarm_command(ticket, config, paths, worktree_path, run_log_dir, state_file)
        exit_code, meta, stderr_text = (swarm_runner or SWARM_RUNNER)(cmd, worktree_path)
        if meta is None:
            swarm_base = run_log_dir / "swarm"
            if swarm_base.is_dir():
                found = sorted(swarm_base.rglob("results.json"))
                if found:
                    try:
                        meta = json.loads(found[-1].read_text())
                    except (OSError, json.JSONDecodeError):
                        meta = None
        branch_err = None
        if exit_code != 0 and meta is None and stderr_text:
            branch_err = f"swarm exited {exit_code}: {stderr_text.splitlines()[-1][:200]}"
        if STOP_EVENT.is_set():
            status, reasons = "interrupted", ["batch interrupted"]
        else:
            status, reasons = classify_outcome(exit_code, meta, branch_error=branch_err)
    except Exception as exc:  # noqa: BLE001 - park failed ticket cleanly
        status = "interrupted" if STOP_EVENT.is_set() else "blocked"
        reasons = [f"factory runner error: {type(exc).__name__}: {exc}"]
    finally:
        with _GIT_LOCK:
            if worktree_path.exists():
                label = {"ready": None, "interrupted": "interrupted"}.get(status, "blocked")
                msg = (
                    f"factory({ticket_id}): {ticket['title']}"
                    if label is None
                    else f"factory({ticket_id}): WIP [{label}]"
                )
                _commit_wip(worktree_path, msg)
                sha_proc = _git(worktree_path, "rev-parse", "HEAD")
                if sha_proc.returncode == 0 and sha_proc.stdout.strip():
                    commit_sha = sha_proc.stdout.strip()
                _git(paths.repo_root, "worktree", "remove", "--force", str(worktree_path))
            if _branch_exists(paths.repo_root, branch):
                stat_proc = _git(paths.repo_root, "diff", "--stat", f"{base_branch}..{branch}")
                if stat_proc.returncode == 0:
                    diffstat = stat_proc.stdout.strip()
                names_proc = _git(paths.repo_root, "diff", "--name-only", f"{base_branch}..{branch}")
                if names_proc.returncode == 0:
                    changed_files = [line.strip() for line in names_proc.stdout.splitlines() if line.strip()]

    if status == "ready":
        test_reason = check_test_presence(
            changed_files, config, allow_no_tests=bool(ticket.get("allow_no_tests"))
        )
        if test_reason:
            status = "blocked"
            reasons.append(test_reason)

    if status == "interrupted":
        ticket["_interrupted"] = True
        (paths.queue_dir / in_prog_path.name).write_text(json.dumps(ticket, indent=2) + "\n")
        in_prog_path.unlink(missing_ok=True)
        return {
            "ticket_id": ticket_id,
            "title": ticket.get("title") or "",
            "status": "interrupted",
            "branch": branch,
            "commit": commit_sha,
            "failure_reasons": ["batch interrupted; ticket returned to the queue"],
            "total_tokens": int((meta or {}).get("total_tokens") or 0),
            "duration_seconds": round(time.time() - started_at, 1),
        }

    dest_dir = paths.ready_dir if status == "ready" else paths.blocked_dir
    dest_json = dest_dir / f"{ticket_id}.json"
    shutil.move(str(in_prog_path), str(dest_json))
    packet, md = build_packet(
        status,
        ticket,
        base_branch,
        branch,
        commit_sha,
        diffstat,
        meta,
        reasons,
        run_log_dir,
        time.time() - started_at,
    )
    _write_packet(dest_dir, ticket_id, packet, md)
    return packet


def build_morning_report(
    batch_id: str,
    started_at: float,
    finished_at: float,
    outcomes: list[dict],
    total_tokens: int,
    stop_reason: str | None = None,
    in_flight: list[str] | None = None,
) -> str:
    ready = [o for o in outcomes if o.get("status") == "ready"]
    blocked = [o for o in outcomes if o.get("status") == "blocked"]
    interrupted = [o for o in outcomes if o.get("status") == "interrupted"]
    summary = f"{len(ready)} ready, {len(blocked)} blocked"
    if interrupted:
        summary += f", {len(interrupted)} interrupted"
    lines = [
        f"# Loadout Factory Morning Report — `{batch_id}`",
        "",
        f"- **Processed:** {len(outcomes)} ticket(s) ({summary})",
        f"- **Duration:** {finished_at - started_at:.1f}s",
        f"- **Total tokens:** {total_tokens:,}",
    ]
    if stop_reason:
        lines.append(f"- **Stopped early:** {stop_reason}")
    if in_flight:
        lines.append(f"- **Still running:** {', '.join(f'`{t}`' for t in in_flight)}")

    lines.extend(["", "## Ready for Head-of-Factory T4 Review"])
    if not ready:
        lines.append("_(none)_")
    for item in ready:
        flag = " [GUARDED — review required]" if item.get("requires_head_review") else ""
        t4 = item.get("t4_auto")
        if t4:
            flag += " — T4 auto: " + ("passed" if t4.get("ok") else "FAILED")
        lines.append(
            f"- `{item['ticket_id']}` — branch `{item['branch']}` "
            f"({item.get('duration_seconds', 0):.1f}s, {item.get('total_tokens', 0):,} tok){flag}"
        )

    lines.extend(["", "## Blocked / Escalated to Head of Factory"])
    if not blocked:
        lines.append("_(none)_")
    for item in blocked:
        first = (item.get("failure_reasons") or ["unknown failure"])[0]
        lines.append(f"- `{item['ticket_id']}` — branch `{item['branch']}` — {first}")
    if interrupted:
        lines.extend(["", "## Interrupted (back in the queue)"])
        for item in interrupted:
            lines.append(f"- `{item['ticket_id']}` — WIP kept on `{item['branch']}` until the next run backs it up")
    return "\n".join(lines) + "\n"


def _cmd_run(args: argparse.Namespace) -> int:
    repo_root = Path(args.repo).resolve() if args.repo else detect_repo_root()
    paths = FactoryPaths(
        repo_root=repo_root,
        worktree_root=Path(args.worktree_root).resolve() if args.worktree_root else None,
        runs_root=Path(args.runs_dir).resolve() if args.runs_dir else None,
    )
    paths.ensure_dirs()
    config = load_config(paths.config_file)
    base_branch = args.base_branch or str(config.get("base_branch") or "develop")
    batch_id = f"batch-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}"
    batch_run_dir = paths.runs_dir / batch_id
    started_at = time.time()
    parallel = max(1, int(getattr(args, "parallel_tickets", 1) or 1))
    auto_t4 = bool(getattr(args, "auto_t4", False))
    outcomes: list[dict] = []
    in_flight: dict[concurrent.futures.Future, tuple[str, list[str]]] = {}
    total_tokens = 0
    stop_reason: str | None = None
    STOP_EVENT.clear()

    def write_report(final: bool = False) -> Path | None:
        if args.dry_run:
            return None
        batch_run_dir.mkdir(parents=True, exist_ok=True)
        report = build_morning_report(
            batch_id,
            started_at,
            time.time(),
            list(outcomes),
            total_tokens,
            stop_reason,
            in_flight=None if final else sorted(tid for tid, _ in in_flight.values()),
        )
        report_path = batch_run_dir / "morning-report.md"
        report_path.write_text(report)
        return report_path

    base_state_file = args.state_file or str(paths.default_state_file)
    lock_file = Path(args.lock_file) if args.lock_file else paths.default_lock_file

    def process_one(ticket_path: Path, ticket_id: str) -> dict:
        outcome = process_ticket(
            ticket_path,
            config,
            paths,
            batch_run_dir,
            base_branch,
            state_file=ticket_state_file(base_state_file, ticket_id, parallel > 1),
            dry_run=args.dry_run,
        )
        if auto_t4 and not args.dry_run and outcome.get("status") == "ready" and not STOP_EVENT.is_set():
            try:
                outcome["t4_auto"] = run_t4(paths, config, outcome["ticket_id"])
            except Exception as exc:  # noqa: BLE001 - T4 is advisory; keep the batch going
                outcome["t4_auto"] = {"ok": False, "error": f"{type(exc).__name__}: {exc}"}
        return outcome

    def budget_stop() -> str | None:
        if args.max_batch_seconds and (time.time() - started_at) > args.max_batch_seconds:
            return f"max_batch_seconds exceeded ({args.max_batch_seconds}s)"
        if args.max_batch_tokens and total_tokens > args.max_batch_tokens:
            return f"max_batch_tokens exceeded ({total_tokens} > {args.max_batch_tokens})"
        return None

    def _run_loop() -> int:
        nonlocal total_tokens, stop_reason
        if not args.dry_run:
            for tid in recover_orphaned_tickets(paths):
                print(f"factory: recovered interrupted ticket {tid} -> queue")
        if args.ticket:
            matches = [
                p
                for _, _, p in list_queue_tickets(paths.queue_dir)
                if (_read_ticket_json(p)[0] or {}).get("id") == args.ticket
                or p.stem == args.ticket
            ]
            if not matches:
                print(f"Error: ticket '{args.ticket}' not found in {paths.queue_dir}", file=sys.stderr)
                return 2
            queue_snapshot = matches[:1]
        else:
            queue_snapshot = [p for _, _, p in list_queue_tickets(paths.queue_dir)]

        if not queue_snapshot:
            print("factory: queue is empty")
            return 0

        pending: list[tuple[Path, str, list[str]]] = []
        for path in queue_snapshot:
            ticket, _err = _read_ticket_json(path)
            tid = (ticket or {}).get("id") if isinstance((ticket or {}).get("id"), str) else None
            pending.append((path, tid or path.stem, ticket_footprint(ticket)))
        launch_limit = 1 if args.once else max(0, int(args.max_tickets or 0))
        launched = 0

        pool = concurrent.futures.ThreadPoolExecutor(max_workers=parallel)
        try:
            while True:
                while pending and len(in_flight) < parallel and not STOP_EVENT.is_set():
                    if launch_limit and launched >= launch_limit:
                        if not args.once:
                            stop_reason = f"max_tickets reached ({args.max_tickets})"
                        pending.clear()
                        break
                    reason = budget_stop()
                    if reason:
                        stop_reason = reason
                        pending.clear()
                        break
                    running_fps = [fp for _, fp in in_flight.values()]
                    pick = next(
                        (
                            i
                            for i, (_, _, fp) in enumerate(pending)
                            if not any(footprints_overlap(fp, other) for other in running_fps)
                        ),
                        None,
                    )
                    if pick is None:
                        break
                    path, tid, fp = pending.pop(pick)
                    in_flight[pool.submit(process_one, path, tid)] = (tid, fp)
                    launched += 1
                    if not args.dry_run:
                        print(f"factory: started {tid}" + (f" ({len(in_flight)}/{parallel} running)" if parallel > 1 else ""))
                if not in_flight:
                    break
                done, _ = concurrent.futures.wait(
                    list(in_flight), timeout=1.0, return_when=concurrent.futures.FIRST_COMPLETED
                )
                for future in done:
                    tid, _fp = in_flight.pop(future)
                    try:
                        outcome = future.result()
                    except Exception as exc:  # noqa: BLE001 - never lose the batch to one ticket
                        outcome = {
                            "ticket_id": tid,
                            "status": "blocked",
                            "branch": f"factory/{tid}",
                            "failure_reasons": [f"factory runner error: {type(exc).__name__}: {exc}"],
                            "total_tokens": 0,
                        }
                    outcomes.append(outcome)
                    total_tokens += int(outcome.get("total_tokens") or 0)
                    if args.dry_run:
                        print(json.dumps(outcome, indent=2))
                    else:
                        print(
                            f"factory: {outcome['ticket_id']} -> {outcome['status']} "
                            f"branch={outcome['branch']} tokens={outcome.get('total_tokens', 0)}"
                        )
                    write_report()
            if STOP_EVENT.is_set() and stop_reason is None:
                stop_reason = "interrupted"
        finally:
            pool.shutdown(wait=True)
            report_path = write_report(final=True)
            if report_path is not None:
                print(f"factory: report written to {report_path}")

        if STOP_EVENT.is_set():
            return 1
        if any(o.get("status") in ("blocked", "invalid") for o in outcomes):
            return 1
        return 0

    if args.dry_run:
        return _run_loop()

    def _on_signal(signum: int, _frame) -> None:
        if not STOP_EVENT.is_set():
            print(f"factory: signal {signum} received; stopping and requeueing running tickets", file=sys.stderr)
        STOP_EVENT.set()
        terminate_children()

    previous: dict[int, object] = {}
    if threading.current_thread() is threading.main_thread():
        for sig in (signal.SIGINT, signal.SIGTERM):
            previous[sig] = signal.signal(sig, _on_signal)
    try:
        with FactoryLock(lock_file):
            return _run_loop()
    except RuntimeError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1
    finally:
        for sig, handler in previous.items():
            signal.signal(sig, handler)


def run_t4(
    paths: FactoryPaths,
    config: dict,
    ticket_id: str,
    gate: str = "full",
    command_runner: Callable[[str, Path, int], tuple[int, str]] | None = None,
) -> dict:
    """Run the mechanical T4 checks on a ready ticket's branch.

    Checks the branch out in a temporary detached worktree, runs the named gate
    (``full`` by default: full package tests, Periphery, xcodebuild) and stores
    the result as ``t4_auto`` in the ready packet.
    """
    packet_path = paths.ready_dir / f"{ticket_id}.packet.json"
    if not packet_path.is_file():
        raise FileNotFoundError(f"ready packet not found: {packet_path}")
    gates = config.get("gates") if isinstance(config.get("gates"), dict) else {}
    command = gates.get(gate)
    if not command:
        raise ValueError(f"unknown gate '{gate}'")
    branch = f"factory/{ticket_id}"
    if not _branch_exists(paths.repo_root, branch):
        raise ValueError(f"branch '{branch}' does not exist")
    budgets = config.get("budgets") if isinstance(config.get("budgets"), dict) else {}
    timeout = int(budgets.get("t4_timeout") or DEFAULT_T4_TIMEOUT)
    runner = command_runner or _run_shell
    worktree = paths.worktrees_dir / f"t4-{ticket_id}"
    with _GIT_LOCK:
        _remove_worktree(paths.repo_root, worktree)
        added = _git(paths.repo_root, "worktree", "add", "--detach", str(worktree), branch)
    if added.returncode != 0:
        raise RuntimeError(f"git worktree add failed: {(added.stderr or added.stdout).strip()[:300]}")
    started = time.time()
    try:
        sha = _git(worktree, "rev-parse", "HEAD").stdout.strip()
        returncode, output = runner(str(command), worktree, timeout)
    finally:
        with _GIT_LOCK:
            _remove_worktree(paths.repo_root, worktree)
    result = {
        "ok": returncode == 0,
        "returncode": returncode,
        "gate": gate,
        "command": str(command),
        "commit": sha,
        "duration_seconds": round(time.time() - started, 1),
        "tail": output[-2000:],
        "ran_at": time.time(),
    }
    packet = json.loads(packet_path.read_text())
    packet["t4_auto"] = result
    _write_packet(paths.ready_dir, ticket_id, packet, _format_packet_md(packet))
    return result


def _run_shell(command: str, cwd: Path, timeout: int) -> tuple[int, str]:
    try:
        proc = subprocess.run(
            command,
            shell=True,
            cwd=str(cwd),
            capture_output=True,
            text=True,
            errors="replace",
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as exc:
        out = (exc.stdout or "") if isinstance(exc.stdout, str) else ""
        return 124, out + f"\n(timed out after {timeout}s)"
    return proc.returncode, (proc.stdout or "") + (proc.stderr or "")


def _cmd_t4(args: argparse.Namespace) -> int:
    repo_root = Path(args.repo).resolve() if args.repo else detect_repo_root()
    paths = FactoryPaths(repo_root=repo_root)
    paths.ensure_dirs()
    config = load_config(paths.config_file)
    try:
        result = run_t4(paths, config, args.ticket_id, gate=args.gate)
    except (OSError, ValueError, RuntimeError) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1
    print(result["tail"][-1200:])
    print(f"t4 {args.ticket_id}: {'PASSED' if result['ok'] else 'FAILED'} ({result['duration_seconds']:.0f}s)")
    return 0 if result["ok"] else 1


def _cmd_status(args: argparse.Namespace) -> int:
    repo_root = Path(args.repo).resolve() if args.repo else detect_repo_root()
    paths = FactoryPaths(repo_root=repo_root)
    lock_file = Path(args.lock_file) if args.lock_file else paths.default_lock_file
    lock = active_lock_info(lock_file)
    print(f"factory lock: active PID {lock['pid']}" if lock else "factory lock: idle")
    for label, directory in (
        ("queue", paths.queue_dir),
        ("in-progress", paths.in_progress_dir),
        ("ready", paths.ready_dir),
        ("blocked", paths.blocked_dir),
        ("done", paths.done_dir),
    ):
        files = sorted(
            p.name
            for p in (directory.glob("*.json") if directory.is_dir() else [])
            if not p.name.startswith(".") and not p.name.endswith(".packet.json")
        )
        summary = ", ".join(files) if files else "(empty)"
        print(f"{label:<12} {len(files):>3}  {summary}")
    return 0


def _cmd_validate(args: argparse.Namespace) -> int:
    repo_root = Path(args.repo).resolve() if args.repo else detect_repo_root()
    paths = FactoryPaths(repo_root=repo_root)
    config = load_config(paths.config_file)
    targets = (
        [Path(p) for p in args.paths]
        if args.paths
        else [p for _, _, p in list_queue_tickets(paths.queue_dir)]
    )
    if not targets:
        print("validate: no work orders to check")
        return 0
    failed = 0
    for target in targets:
        ticket, err = _read_ticket_json(target)
        errors = validate_work_order(ticket, config, repo_root, parse_error=err)
        if errors:
            failed += 1
            print(f"FAIL {target}")
            for msg in errors:
                print(f"  - {msg}")
        else:
            print(f"ok   {target}")
    return 1 if failed else 0


def _cmd_requeue(args: argparse.Namespace) -> int:
    repo_root = Path(args.repo).resolve() if args.repo else detect_repo_root()
    paths = FactoryPaths(repo_root=repo_root)
    paths.ensure_dirs()
    src = paths.blocked_dir / f"{args.ticket_id}.json"
    if not src.is_file():
        print(f"Error: blocked ticket not found: {src}", file=sys.stderr)
        return 1
    dst = paths.queue_dir / f"{args.ticket_id}.json"
    shutil.move(str(src), str(dst))
    for suffix in (".md", ".packet.json"):
        (paths.blocked_dir / f"{args.ticket_id}{suffix}").unlink(missing_ok=True)
    if args.reset_branch:
        branch = f"factory/{args.ticket_id}"
        wt_path = paths.worktrees_dir / args.ticket_id
        if wt_path.exists():
            _git(repo_root, "worktree", "remove", "--force", str(wt_path))
        if _branch_exists(repo_root, branch):
            proc = _git(repo_root, "branch", "-D", branch)
            if proc.returncode != 0:
                print(f"Error: failed to delete branch {branch}: {proc.stderr.strip()}", file=sys.stderr)
                return 1
    print(f"requeued: {args.ticket_id}")
    return 0


def issue_number_for(ticket_id: str) -> int | None:
    """GitHub issue number encoded in a ``gh-<n>-slug`` ticket id."""
    match = GH_TICKET_RE.match(ticket_id or "")
    return int(match.group(1)) if match else None


def merge_commit_for(repo_root: Path, branch: str, base_branch: str) -> str | None:
    """First merge commit on ``base_branch`` that brought ``branch`` in."""
    if not _branch_exists(repo_root, branch):
        return None
    proc = _git(repo_root, "rev-list", "--merges", "--ancestry-path", "--reverse", f"{branch}..{base_branch}")
    first = (proc.stdout or "").split()
    if proc.returncode == 0 and first:
        return first[0]
    tip = _git(repo_root, "rev-parse", branch)
    return tip.stdout.strip() or None


def default_gh_runner(gh_args: list[str], cwd: Path) -> tuple[int, str, str]:
    try:
        proc = subprocess.run(
            ["gh", *gh_args], cwd=str(cwd), capture_output=True, text=True, errors="replace", timeout=60
        )
    except FileNotFoundError:
        return 127, "", "gh CLI not found"
    return proc.returncode, proc.stdout or "", proc.stderr or ""


# Patched in tests.
GH_RUNNER: Callable[[list[str], Path], tuple[int, str, str]] = default_gh_runner


def _cmd_accept(args: argparse.Namespace) -> int:
    repo_root = Path(args.repo).resolve() if args.repo else detect_repo_root()
    paths = FactoryPaths(repo_root=repo_root)
    paths.ensure_dirs()
    config = load_config(paths.config_file)
    base_branch = args.base_branch or str(config.get("base_branch") or "develop")
    src = paths.ready_dir / f"{args.ticket_id}.json"
    if not src.is_file():
        print(f"Error: ready ticket not found: {src}", file=sys.stderr)
        return 1
    branch = f"factory/{args.ticket_id}"
    if _branch_exists(repo_root, branch) and not args.force:
        merged = _git(repo_root, "merge-base", "--is-ancestor", branch, base_branch)
        if merged.returncode != 0:
            print(
                f"Error: branch '{branch}' is not merged into '{base_branch}' (pass --force to archive anyway)",
                file=sys.stderr,
            )
            return 1
    if getattr(args, "close_issue", False):
        number = issue_number_for(args.ticket_id)
        if number is None:
            print(f"Error: '{args.ticket_id}' is not a gh-<n>-* ticket; cannot close an issue", file=sys.stderr)
            return 1
        sha = merge_commit_for(repo_root, branch, base_branch)
        where = f" in {sha[:10]}" if sha else ""
        comment = f"Fixed on `{base_branch}`{where} (factory ticket `{args.ticket_id}`)."
        rc, _out, err = GH_RUNNER(["issue", "close", str(number), "--comment", comment], repo_root)
        if rc != 0:
            print(f"Error: gh issue close #{number} failed: {err.strip()[:300]}", file=sys.stderr)
            return 1
        print(f"closed GitHub issue #{number}")
    for suffix in (".json", ".md", ".packet.json"):
        item = paths.ready_dir / f"{args.ticket_id}{suffix}"
        if item.is_file():
            shutil.move(str(item), str(paths.done_dir / item.name))
    print(f"accepted: {args.ticket_id}")
    return 0


def _cmd_import_issues(args: argparse.Namespace) -> int:
    import intake  # noqa: PLC0415 - keeps intake optional for the core runner

    repo_root = Path(args.repo).resolve() if args.repo else detect_repo_root()
    paths = FactoryPaths(repo_root=repo_root)
    paths.ensure_dirs()
    config = load_config(paths.config_file)
    try:
        results = intake.import_issues(
            paths, config, label=args.label, limit=args.limit, dry_run=args.dry_run, gh_runner=GH_RUNNER
        )
    except RuntimeError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1
    failed = 0
    for item in results:
        if item["action"] == "invalid":
            failed += 1
            print(f"FAIL #{item['number']}: {'; '.join(item['errors'])}")
        else:
            print(f"{item['action']:<8} #{item['number']} -> {item['ticket_id']}")
    if not results:
        print("import-issues: no matching open issues")
    return 1 if failed else 0


def _cmd_review_eval(args: argparse.Namespace) -> int:
    import review_eval  # noqa: PLC0415 - needs real model calls; loaded only on demand

    repo_root = Path(args.repo).resolve() if args.repo else detect_repo_root()
    paths = FactoryPaths(repo_root=repo_root)
    paths.ensure_dirs()
    config = load_config(paths.config_file)
    fixtures_dir = Path(args.fixtures) if args.fixtures else paths.factory_dir / "tests" / "review_fixtures"
    return review_eval.main(paths, config, fixtures_dir, only=args.only)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Loadout Software Factory batch / overnight queue orchestrator."
    )
    parser.add_argument("--repo", help="Repository root (defaults to git toplevel)")
    parser.add_argument(
        "--lock-file",
        default=None,
        help="Exclusive lockfile path (defaults to <runs-dir>/factory.lock)",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_run = sub.add_parser("run", help="Process queued work orders")
    p_run.add_argument("--once", action="store_true", help="Process only one ticket")
    p_run.add_argument("--ticket", help="Process only the named ticket id")
    p_run.add_argument("--max-tickets", type=int, default=0, help="Max tickets per batch (0 = all)")
    p_run.add_argument("--max-batch-seconds", type=int, default=0, help="Wall-time budget across batch (0 = unlimited)")
    p_run.add_argument("--max-batch-tokens", type=int, default=0, help="Token budget across batch (0 = unlimited)")
    p_run.add_argument("--worktree-root", help="Directory for ticket worktrees")
    p_run.add_argument("--runs-dir", help="Directory for batch run logs and morning reports")
    p_run.add_argument("--base-branch", help="Base git branch (defaults to config base_branch)")
    p_run.add_argument(
        "--state-file",
        default=None,
        help="Live swarm state file (defaults to <runs-dir>/swarm_status.json)",
    )
    p_run.add_argument("--dry-run", action="store_true", help="Validate and print swarm commands without executing")
    p_run.add_argument(
        "--parallel-tickets",
        type=int,
        default=1,
        help="Run up to N tickets at once when their files do not overlap (default 1)",
    )
    p_run.add_argument("--auto-t4", action="store_true", help="Run the full gate (t4) on each ticket that reaches ready/")
    p_run.set_defaults(func=_cmd_run)

    p_status = sub.add_parser("status", help="Show queue counts and lock status")
    p_status.set_defaults(func=_cmd_status)

    p_val = sub.add_parser("validate", help="Validate work order JSON files")
    p_val.add_argument("paths", nargs="*", help="Work order JSON paths (defaults to factory/queue/*.json)")
    p_val.set_defaults(func=_cmd_validate)

    p_req = sub.add_parser("requeue", help="Move a blocked ticket back to queue/")
    p_req.add_argument("ticket_id", help="Blocked ticket id")
    p_req.add_argument("--reset-branch", action="store_true", help="Delete factory/<ticket-id> branch")
    p_req.set_defaults(func=_cmd_requeue)

    p_acc = sub.add_parser("accept", help="Archive a merged ready ticket to done/")
    p_acc.add_argument("ticket_id", help="Ready ticket id")
    p_acc.add_argument("--base-branch", help="Target branch to verify merge ancestry")
    p_acc.add_argument("--force", action="store_true", help="Archive even if branch is not merged")
    p_acc.add_argument(
        "--close-issue",
        action="store_true",
        help="Close the gh-<n> GitHub issue with a comment naming the merge commit",
    )
    p_acc.set_defaults(func=_cmd_accept)

    p_t4 = sub.add_parser("t4", help="Run the mechanical T4 checks (full gate) on a ready ticket")
    p_t4.add_argument("ticket_id", help="Ready ticket id")
    p_t4.add_argument("--gate", default="full", help="Gate name from config.json (default: full)")
    p_t4.set_defaults(func=_cmd_t4)

    p_imp = sub.add_parser("import-issues", help="Create work orders from open GitHub issues")
    p_imp.add_argument("--label", default="bug", help="Issue label to import (default: bug)")
    p_imp.add_argument("--limit", type=int, default=20, help="Max issues to fetch (default 20)")
    p_imp.add_argument("--dry-run", action="store_true", help="Print what would be queued without writing")
    p_imp.set_defaults(func=_cmd_import_issues)

    p_eval = sub.add_parser("review-eval", help="Measure how often the reviewer catches seeded bad diffs")
    p_eval.add_argument("--fixtures", help="Fixtures directory (default: factory/tests/review_fixtures)")
    p_eval.add_argument("--only", action="append", help="Run only the named fixture (repeatable)")
    p_eval.set_defaults(func=_cmd_review_eval)

    args = parser.parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    sys.exit(main())
