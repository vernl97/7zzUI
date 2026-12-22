#!/usr/bin/env python3
"""Run parallel OpenCode workers and print a compact result digest.

Workers are invoked with ``opencode run --format json``. Only the final
assistant message, token totals, and failing tool calls are surfaced, so
the orchestrator never pays for the full streamed transcript. Full logs and a
machine-readable ``results.json`` are written to a per-run directory.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import re
import secrets
import signal
import subprocess
import sys
import threading
import time
from collections import Counter
from pathlib import Path

ANSI_RE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
RESULT_RE = re.compile(r"^##\s+Result\b", re.IGNORECASE | re.MULTILINE)
DEFAULT_MODEL = "opencode-go/deepseek-v4.1-flash"
DEFAULT_REPAIR_MODEL = "opencode-go/deepseek-v4.1-flash"
DEFAULT_REVIEW_MODEL = "opencode-go/deepseek-v4.1-flash"
DEFAULT_PLANNER_MODEL = "opencode-go/deepseek-v4.1-flash"
DEFAULT_TRIAGE_MODEL = "opencode-go/deepseek-v4.1-flash"
DEFAULT_REPAIR_TIMEOUT = 600
DEFAULT_REVIEW_TIMEOUT = 300
DEFAULT_PLANNER_TIMEOUT = 600
DEFAULT_TRIAGE_TIMEOUT = 300
DEFAULT_TIMEOUT = 300
DEFAULT_MAX_TIME = 1800
DEFAULT_RETRY_TIMEOUT_FACTOR = 1.5
DEFAULT_STATE_FILE = "/tmp/swarm_status.json"
DEFAULT_LOG_DIR = "/tmp/swarm_logs"
DEFAULT_MAX_DIGEST_CHARS = 6000
KILL_GRACE_SECONDS = 5.0
MAX_FILES_PER_WORKER = 8
MAX_SCOPE_ENTRIES = 10
MAX_WORKTREE_ENTRIES = 8
MAX_SIBLING_BRIEFS = 8
MAX_SIBLING_SCOPE = 4
MAX_ATTACH_BYTES = 10 * 1024 * 1024  # opencode rejects larger --file inputs
FAILED_STATUSES = ("error", "timeout", "stalled")
STATE_FLUSH_INTERVAL = 0.25
STATE_SCHEMA_VERSION = 2
DEFAULT_REGISTRY_ROOT = "/tmp"


def registry_dir() -> Path:
    """Shared per-user directory where every run mirrors its live state.

    Sessions can pass different ``--state-file`` paths (e.g. under their own
    temp dir), but watch.py can always find runs here. Override the root with
    ``SWARM_REGISTRY_DIR``.
    """
    override = os.environ.get("SWARM_REGISTRY_DIR")
    if override:
        return Path(override)
    uid = os.getuid() if hasattr(os, "getuid") else "user"
    return Path(DEFAULT_REGISTRY_ROOT) / f"deepseek-swarm-{uid}"


def registry_state_file(run_id: str) -> Path:
    return registry_dir() / "runs" / f"{run_id}.json"

REPORT_CONTRACT = (
    "Before finishing, end your final message with a section titled `## Result` "
    "of at most 8 lines: files changed, commands run and whether they passed, and "
    "any blockers. Do not include code blocks, diffs, or narration."
)


# --------------------------------------------------------------------------- #
# Small helpers
# --------------------------------------------------------------------------- #
def _truncate_tail(text: str, max_chars: int, log_path: Path) -> str:
    """Keep the end of the output, where the useful summary usually lives."""
    if max_chars <= 0 or len(text) <= max_chars:
        return text
    omitted = len(text) - max_chars
    return (
        f"... [truncated {omitted} chars from start; full output: {log_path}]\n"
        f"{text[-max_chars:]}"
    )


def _short_error(value) -> str:
    if value is None:
        return ""
    if isinstance(value, str):
        return value.strip()[:400]
    try:
        return json.dumps(value)[:400]
    except (TypeError, ValueError):
        return str(value)[:400]


def _extract_result(text: str, max_lines: int = 8) -> tuple[str, bool]:
    """Return the last ``## Result`` block, or the whole text when absent.

    The block is capped at ``max_lines`` lines (the worker report contract);
    ``max_lines <= 0`` keeps it whole, which reviews need for their checklist.
    """
    matches = list(RESULT_RE.finditer(text))
    if not matches:
        return text, False
    section = text[matches[-1].start():].strip()
    if not section:
        return text, False
    lines = section.splitlines()
    if max_lines > 0 and len(lines) > max_lines:
        section = "\n".join(lines[:max_lines]).rstrip()
    return section, True


def _salvage_text(text: str) -> str:
    """Prefer a streamed ``## Result`` block over a long partial transcript."""
    section, found = _extract_result(text or "")
    return section if found else (text or "")


def _with_contract(prompt: str, enabled: bool) -> str:
    # Match a real section header, not an inline mention such as "report it in
    # `## Result`" from the sibling brief.
    if not enabled or RESULT_RE.search(prompt):
        return prompt
    return f"{prompt.rstrip()}\n\n{REPORT_CONTRACT}"


def _short_model(model: str) -> str:
    return model.split("/", 1)[-1] if "/" in model else model


# --------------------------------------------------------------------------- #
# Prompt composition: report contract and sibling ownership briefs
# --------------------------------------------------------------------------- #
def task_declared_paths(task: dict) -> list[str]:
    """Return the task's declared paths without duplicates."""
    paths: list[str] = []
    for raw in list(task.get("files") or []) + list(task.get("scope") or []):
        if isinstance(raw, str) and raw and raw not in paths:
            paths.append(raw)
    return paths


def attachable_files(task: dict, cwd: str) -> list[str]:
    """Declared ``files`` under ``cwd`` that opencode accepts as ``--file``.

    opencode exits immediately on a missing (to-be-created) path, a directory,
    a special file, or a file over 10 MiB. Those stay declared edit scope but
    are not attached.
    """
    attachable = []
    for raw in task.get("files") or []:
        if not isinstance(raw, str) or not raw:
            continue
        path = Path(cwd, raw)
        try:
            if path.is_file() and path.stat().st_size <= MAX_ATTACH_BYTES:
                attachable.append(raw)
        except OSError:
            continue
    return attachable


def _scope_label(task: dict) -> str:
    paths = task_declared_paths(task)
    if not paths:
        return "no declared paths"
    cwd = str(task.get("cwd") or ".")
    shown = []
    for raw in paths[:MAX_SIBLING_SCOPE]:
        if os.path.isabs(raw) or cwd in ("", "."):
            shown.append(raw)
        else:
            shown.append(f"{cwd.rstrip('/')}/{raw}")
    label = ", ".join(shown)
    if len(paths) > MAX_SIBLING_SCOPE:
        label += f" (+{len(paths) - MAX_SIBLING_SCOPE} more)"
    return label


def build_sibling_brief(tasks: list[dict], current_id: str) -> str:
    """Short ownership map injected into each worker prompt (one-way, t=0).

    The block is generated from the task list, not by the orchestrator, so it
    costs no extra model turn. It is advisory only; the git scope check still
    enforces ownership after the run.
    """
    others = [task for task in tasks if task.get("id") != current_id]
    if not others:
        return ""
    lines = [
        "## Sibling workers",
        "Your job is only the task above. Other workers own:",
    ]
    for task in others[:MAX_SIBLING_BRIEFS]:
        marker = " [isolated worktree]" if task.get("worktree") else ""
        lines.append(f"- {task['id']} — {_scope_label(task)}{marker}")
    if len(others) > MAX_SIBLING_BRIEFS:
        lines.append(f"- … and {len(others) - MAX_SIBLING_BRIEFS} more workers")
    lines.append(
        "Do not modify paths owned by another worker. If you need one, report "
        "it in `## Result` instead of editing it."
    )
    return "\n".join(lines)


def _human_duration(seconds: int) -> str:
    seconds = max(0, int(seconds))
    if seconds < 90:
        return f"{seconds}s"
    minutes = seconds / 60
    if minutes < 10:
        return f"{minutes:.1f} min".replace(".0 ", " ")
    return f"{minutes:.0f} min"


def _time_budget_block(idle_timeout: int, max_time: int) -> str:
    parts = []
    if max_time > 0:
        parts.append(f"{_human_duration(max_time)} total")
    if idle_timeout > 0:
        parts.append(
            f"stop and report if you go {_human_duration(idle_timeout)} "
            "without producing output"
        )
    if not parts:
        return ""
    return (
        "## Time budget\n"
        f"You have {'; '.join(parts)}. Prefer targeted builds and tests over "
        "full clean builds, keep the tree buildable, and if you are running "
        "low on time, stop and report what is done and what remains in "
        "`## Result`."
    )


def _acceptance_block(task: dict) -> str:
    """Render the optional ``acceptance`` task field as a prompt section."""
    acceptance = task.get("acceptance")
    if isinstance(acceptance, str):
        items = [acceptance.strip()] if acceptance.strip() else []
    elif isinstance(acceptance, list):
        items = [str(item).strip() for item in acceptance if str(item).strip()]
    else:
        items = []
    if not items:
        return ""
    lines = ["## Acceptance criteria"]
    lines.extend(f"- {item}" for item in items)
    return "\n".join(lines)


def _invariants_block(invariants: list[str] | None) -> str:
    """Render project invariants injected from a factory profile."""
    items = [str(item).strip() for item in (invariants or []) if str(item).strip()]
    if not items:
        return ""
    lines = ["## Project invariants"]
    lines.extend(f"- {item}" for item in items)
    return "\n".join(lines)


def load_profile(path: str | Path) -> dict:
    """Load a repo-local factory profile JSON file."""
    data = json.loads(Path(path).read_text())
    if not isinstance(data, dict):
        raise ValueError(f"factory profile must be a JSON object: {path}")
    return data


def _compose_prompt(
    task: dict,
    report_contract: bool,
    idle_timeout: int = 0,
    max_time: int = 0,
    invariants: list[str] | None = None,
) -> str:
    prompt = task["prompt"].rstrip()
    upstream = task.get("_upstream") or ""
    if upstream and "## Upstream results" not in prompt:
        prompt = f"{prompt}\n\n{upstream}"
    inv_block = _invariants_block(invariants if invariants is not None else task.get("_invariants"))
    if inv_block and "## Project invariants" not in prompt:
        prompt = f"{prompt}\n\n{inv_block}"
    brief = task.get("_brief") or ""
    if brief:
        prompt = f"{prompt}\n\n{brief}"
    acceptance = _acceptance_block(task)
    if acceptance and "## Acceptance criteria" not in prompt:
        prompt = f"{prompt}\n\n{acceptance}"
    budget = _time_budget_block(idle_timeout, max_time)
    if budget and "## Time budget" not in prompt:
        prompt = f"{prompt}\n\n{budget}"
    return _with_contract(prompt, report_contract)


# --------------------------------------------------------------------------- #
# DAG waves, upstream context, path policies, and budget circuit breakers
# --------------------------------------------------------------------------- #
def _normalize_repo_path(path: str) -> str:
    raw = str(path or "").strip()
    if not raw:
        return ""
    norm = os.path.normpath(raw)
    if norm.startswith("./"):
        norm = norm[2:]
    return "" if norm == "." else norm


def compute_waves(tasks: list[dict]) -> list[list[dict]]:
    """Topologically group tasks into parallel waves using ``depends_on``.

    Validates dependency types, unknown references, self-dependencies, and
    cycles. Preserves original ``_order`` within each wave.
    """
    if not tasks:
        return []
    by_id: dict[str, dict] = {}
    for index, task in enumerate(tasks):
        tid = task["id"]
        by_id[tid] = task
        task.setdefault("_order", index)

    deps_by_id: dict[str, list[str]] = {}
    has_any_dep = False
    for task in tasks:
        tid = task["id"]
        raw_deps = task.get("depends_on")
        if raw_deps is None:
            deps_by_id[tid] = []
            continue
        if not isinstance(raw_deps, list):
            raise ValueError(f"task '{tid}' depends_on must be a list of task ids.")
        cleaned: list[str] = []
        for dep in raw_deps:
            if not isinstance(dep, str) or not dep.strip():
                raise ValueError(f"task '{tid}' has an invalid depends_on entry.")
            dep = dep.strip()
            if dep == tid:
                raise ValueError(f"task '{tid}' cannot depend on itself.")
            if dep not in by_id:
                raise ValueError(f"task '{tid}' depends on unknown task '{dep}'.")
            if dep not in cleaned:
                cleaned.append(dep)
        if cleaned:
            has_any_dep = True
        deps_by_id[tid] = cleaned

    if not has_any_dep:
        return [sorted(tasks, key=lambda t: t.get("_order", 0))]

    remaining: set[str] = set(by_id)
    done: set[str] = set()
    waves: list[list[dict]] = []
    while remaining:
        ready = sorted(
            (by_id[tid] for tid in remaining if all(d in done for d in deps_by_id[tid])),
            key=lambda t: t.get("_order", 0),
        )
        if not ready:
            cycle_ids = ", ".join(sorted(remaining))
            raise ValueError(f"dependency cycle detected among tasks: {cycle_ids}.")
        waves.append(ready)
        for task in ready:
            remaining.remove(task["id"])
            done.add(task["id"])
    return waves


def build_upstream_context(task: dict, completed_by_id: dict[str, dict]) -> str:
    """Summarize completed upstream dependency results for a downstream task."""
    raw_deps = task.get("depends_on") or []
    deps = [str(d).strip() for d in raw_deps if str(d).strip() in completed_by_id]
    if not deps:
        return ""
    lines = ["## Upstream results"]
    for dep_id in deps:
        res = completed_by_id[dep_id]
        lines.append(f"### {dep_id} ({res.get('status', 'unknown')})")
        changed = [entry["path"] for entry in (res.get("files_changed") or []) if entry.get("path")]
        if changed:
            shown = ", ".join(changed[:10])
            if len(changed) > 10:
                shown += f" (+{len(changed) - 10} more)"
            lines.append(f"Files changed: {shown}")
        summary_lines = _summary_lines(res)[:6]
        if summary_lines:
            lines.extend(summary_lines)
        elif not changed:
            lines.append("(no summary)")
    return "\n".join(lines)


def check_path_policies(
    changed: list[str],
    immutable_paths: list[str] | None,
    guarded_paths: list[str] | None,
    allow_guarded: bool = False,
) -> dict:
    """Evaluate changed repo-relative paths against immutable and guarded rules."""
    imm_rules = [p for p in (_normalize_repo_path(x) for x in (immutable_paths or [])) if p]
    grd_rules = [p for p in (_normalize_repo_path(x) for x in (guarded_paths or [])) if p]
    immutable_violations: list[str] = []
    guarded_touched: list[str] = []
    for raw_path in changed:
        norm = _normalize_repo_path(raw_path)
        if not norm:
            continue
        if any(_paths_overlap(norm, rule) for rule in imm_rules):
            immutable_violations.append(raw_path)
        if any(_paths_overlap(norm, rule) for rule in grd_rules):
            guarded_touched.append(raw_path)
    immutable_violations = sorted(set(immutable_violations))
    guarded_touched = sorted(set(guarded_touched))
    guarded_blocked = [] if allow_guarded else list(guarded_touched)
    return {
        "immutable_violations": immutable_violations,
        "guarded_touched": guarded_touched,
        "guarded_blocked": guarded_blocked,
        "requires_head_review": bool(guarded_touched),
        "allow_guarded": bool(allow_guarded),
    }


def sum_tokens(records: list[dict]) -> int:
    """Sum input + output + reasoning tokens across worker/aux result dicts."""
    total = 0
    for rec in records:
        if not isinstance(rec, dict):
            continue
        tok = rec.get("tokens") or {}
        if not isinstance(tok, dict):
            continue
        for key in ("input", "output", "reasoning"):
            try:
                total += int(tok.get(key) or 0)
            except (TypeError, ValueError):
                pass
    return total


def check_budget(
    total_tokens: int,
    started_at: float,
    max_total_tokens: int = 0,
    max_run_seconds: int = 0,
) -> dict | None:
    """Return a breach descriptor when token or wall-time budget is exceeded."""
    if max_total_tokens and max_total_tokens > 0 and total_tokens > max_total_tokens:
        return {
            "kind": "tokens",
            "limit": int(max_total_tokens),
            "actual": int(total_tokens),
        }
    elapsed = time.time() - started_at
    if max_run_seconds and max_run_seconds > 0 and elapsed > max_run_seconds:
        return {
            "kind": "time",
            "limit": int(max_run_seconds),
            "actual": round(elapsed, 1),
        }
    return None


def _parse_patch_paths(patch_text: str) -> tuple[list[str], list[str]]:
    """Return ``(tracked_paths, new_paths)`` referenced by a unified diff."""
    tracked: list[str] = []
    new_files: list[str] = []
    prev_minus: str | None = None
    for line in patch_text.splitlines():
        if line.startswith("--- "):
            prev_minus = line[4:].strip().split("\t", 1)[0]
        elif line.startswith("+++ "):
            plus = line[4:].strip().split("\t", 1)[0]
            if plus == "/dev/null":
                if prev_minus and prev_minus.startswith("a/"):
                    p = prev_minus[2:]
                    if p not in tracked:
                        tracked.append(p)
            elif plus.startswith("b/"):
                p = plus[2:]
                if prev_minus == "/dev/null":
                    if p not in new_files:
                        new_files.append(p)
                elif p not in tracked:
                    tracked.append(p)
            prev_minus = None
    return tracked, new_files


def _list_untracked(repo: str) -> set[str]:
    out = _git(repo, "ls-files", "--others", "--exclude-standard", "-z")
    if not out:
        return set()
    return {item for item in out.split("\0") if item}


def _sanitize_holdout_tail(text: str, patch_path: str | None) -> str:
    cleaned = text or ""
    if patch_path:
        cleaned = cleaned.replace(patch_path, "<holdout-patch>")
        base = os.path.basename(patch_path)
        if base:
            cleaned = cleaned.replace(base, "<holdout-patch>")
    return cleaned[-1500:]


def run_holdout_check(
    repo: str,
    holdout_verify: str,
    holdout_patch: str | None = None,
    timeout: int = 600,
    max_time: int = 0,
) -> dict:
    """Run black-box holdout verification, applying and always reverting a patch."""
    if not holdout_patch:
        res = run_verify(repo, holdout_verify, timeout, max_time)
        res["holdout"] = True
        res["patch_applied"] = False
        return res

    patch_file = Path(holdout_patch)
    if not patch_file.is_absolute():
        patch_file = Path(repo) / patch_file
    if not patch_file.is_file():
        return {
            "command": holdout_verify,
            "ok": False,
            "returncode": -1,
            "duration_seconds": 0.0,
            "output_tail": f"holdout patch not found: {holdout_patch}",
            "timed_out": False,
            "holdout": True,
            "patch_applied": False,
        }

    patch_abs = str(patch_file.resolve())
    try:
        patch_text = patch_file.read_text(errors="replace")
    except OSError as exc:
        return {
            "command": holdout_verify,
            "ok": False,
            "returncode": -1,
            "duration_seconds": 0.0,
            "output_tail": f"cannot read holdout patch: {exc}",
            "timed_out": False,
            "holdout": True,
            "patch_applied": False,
        }
    tracked_paths, new_paths = _parse_patch_paths(patch_text)

    check_proc = subprocess.run(
        ["git", "-C", repo, "apply", "--check", patch_abs],
        capture_output=True,
        text=True,
        errors="replace",
        timeout=30,
    )
    if check_proc.returncode != 0:
        detail = _sanitize_holdout_tail(check_proc.stderr.strip(), patch_abs)
        return {
            "command": holdout_verify,
            "ok": False,
            "returncode": check_proc.returncode,
            "duration_seconds": 0.0,
            "output_tail": f"holdout patch check failed: {detail}",
            "timed_out": False,
            "holdout": True,
            "patch_applied": False,
        }

    before_untracked = _list_untracked(repo)
    apply_proc = subprocess.run(
        ["git", "-C", repo, "apply", patch_abs],
        capture_output=True,
        text=True,
        errors="replace",
        timeout=30,
    )
    if apply_proc.returncode != 0:
        detail = _sanitize_holdout_tail(apply_proc.stderr.strip(), patch_abs)
        return {
            "command": holdout_verify,
            "ok": False,
            "returncode": apply_proc.returncode,
            "duration_seconds": 0.0,
            "output_tail": f"holdout patch apply failed: {detail}",
            "timed_out": False,
            "holdout": True,
            "patch_applied": False,
        }

    try:
        res = run_verify(repo, holdout_verify, timeout, max_time)
        res["holdout"] = True
        res["patch_applied"] = True
        res["output_tail"] = _sanitize_holdout_tail(res.get("output_tail") or "", patch_abs)
        return res
    finally:
        revert_proc = subprocess.run(
            ["git", "-C", repo, "apply", "-R", patch_abs],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=30,
        )
        if revert_proc.returncode != 0 and tracked_paths:
            subprocess.run(
                ["git", "-C", repo, "checkout", "--", *tracked_paths],
                capture_output=True,
                text=True,
                errors="replace",
                timeout=30,
            )
        after_untracked = _list_untracked(repo)
        leaked = set(new_paths) | (after_untracked - before_untracked)
        for rel in sorted(leaked):
            full = Path(repo) / rel
            try:
                if full.is_file() or full.is_symlink():
                    full.unlink()
                    # Clean up now-empty parent dirs created by the patch inside repo.
                    parent = full.parent
                    repo_root = Path(repo).resolve()
                    while parent.resolve() != repo_root:
                        try:
                            parent.rmdir()
                        except OSError:
                            break
                        parent = parent.parent
            except OSError:
                pass


def _build_merge_resolve_prompt(branch: str, conflicted_files: list[str]) -> str:
    files_block = "\n".join(f"- {path}" for path in conflicted_files)
    return "\n".join(
        [
            f"Merging worktree branch `{branch}` produced git merge conflicts.",
            "Resolve the conflicts cleanly in the files below, preserving both "
            "sides' intended changes. Do not leave any conflict markers "
            "(`<<<<<<<`, `=======`, `>>>>>>>`).",
            "",
            "## Conflicted files",
            files_block,
            "",
            "Only edit the conflicted files listed above. Do not commit or abort "
            "the merge; the runner will verify and commit once conflicts are gone.",
        ]
    )


TICKET_BRANCH_PREFIXES = ("factory/", "factory-interrupted/")


def _is_ticket_worktree(info) -> bool:
    """True for a factory ticket worktree (branch ``factory/<id>``), which a
    swarm must never commit, merge or remove as if it were its own worker's."""
    branch = info.get("branch") if isinstance(info, dict) else None
    if not isinstance(branch, str):
        return False
    return branch.removeprefix("refs/heads/").startswith(TICKET_BRANCH_PREFIXES)


def merge_wave_worktrees(
    repo: str,
    before_worktrees: dict[str, dict],
    after_worktrees: dict[str, dict],
    spawn_resolver=None,
    resolve_model: str = DEFAULT_REPAIR_MODEL,
    resolve_timeout: int = DEFAULT_REPAIR_TIMEOUT,
    resolve_max_time: int = 0,
    invariants: list[str] | None = None,
) -> list[dict]:
    """Commit and merge newly created wave worktrees back into ``repo``."""
    new_paths = sorted(set(after_worktrees) - set(before_worktrees))
    outcomes: list[dict] = []
    for index, wt_path in enumerate(new_paths, start=1):
        info = after_worktrees.get(wt_path) or {}
        raw_branch = info.get("branch") if isinstance(info, dict) else None
        if not raw_branch or not isinstance(raw_branch, str):
            outcomes.append(
                {
                    "path": wt_path,
                    "branch": None,
                    "ok": False,
                    "resolved": False,
                    "error": "worktree is on a detached HEAD; cannot auto-merge",
                }
            )
            continue
        branch = raw_branch.removeprefix("refs/heads/")
        if not Path(wt_path).exists():
            outcomes.append(
                {
                    "path": wt_path,
                    "branch": branch,
                    "ok": False,
                    "resolved": False,
                    "error": f"worktree path does not exist: {wt_path}",
                }
            )
            continue

        status_out = _git(wt_path, "status", "--porcelain")
        if status_out and status_out.strip():
            subprocess.run(
                ["git", "-C", wt_path, "add", "-A"],
                capture_output=True,
                text=True,
                errors="replace",
                timeout=30,
            )
            commit_proc = subprocess.run(
                ["git", "-C", wt_path, "commit", "-m", f"swarm: {branch}"],
                capture_output=True,
                text=True,
                errors="replace",
                timeout=30,
            )
            if commit_proc.returncode != 0:
                outcomes.append(
                    {
                        "path": wt_path,
                        "branch": branch,
                        "ok": False,
                        "resolved": False,
                        "error": f"failed to commit worktree changes: {commit_proc.stderr.strip()[:300]}",
                    }
                )
                continue

        merge_proc = subprocess.run(
            ["git", "-C", repo, "merge", "--no-ff", "--no-edit", branch],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=60,
        )
        resolved = False
        if merge_proc.returncode != 0:
            conflict_out = _git(repo, "diff", "--name-only", "--diff-filter=U") or ""
            conflicted = [line.strip() for line in conflict_out.splitlines() if line.strip()]
            if conflicted and spawn_resolver is not None:
                resolve_task = {
                    "id": f"merge-resolve-{index}",
                    "prompt": _build_merge_resolve_prompt(branch, conflicted),
                    "model": resolve_model,
                    "timeout": resolve_timeout,
                    "max_time": resolve_max_time,
                    "cwd": repo,
                    "scope": list(conflicted),
                    "_order": 5_000 + index,
                    "_merge_resolve": True,
                    "_invariants": list(invariants or []),
                }
                res = spawn_resolver(resolve_task)
                if res.get("status") == "ok":
                    has_markers = False
                    for rel in conflicted:
                        full = Path(repo) / rel
                        if full.is_file():
                            text = full.read_text(errors="replace")
                            if (
                                "<<<<<<<" in text
                                or ">>>>>>>" in text
                            ):
                                has_markers = True
                                break
                    if not has_markers:
                        subprocess.run(
                            ["git", "-C", repo, "add", "--", *conflicted],
                            capture_output=True,
                            text=True,
                            errors="replace",
                            timeout=30,
                        )
                remaining_out = _git(repo, "diff", "--name-only", "--diff-filter=U") or ""
                remaining = [line.strip() for line in remaining_out.splitlines() if line.strip()]
                if res.get("status") == "ok" and not remaining:
                    commit_merge = subprocess.run(
                        [
                            "git",
                            "-C",
                            repo,
                            "commit",
                            "--no-edit",
                            "-m",
                            f"swarm: resolve merge conflict from {branch}",
                        ],
                        capture_output=True,
                        text=True,
                        errors="replace",
                        timeout=30,
                    )
                    if commit_merge.returncode == 0:
                        resolved = True
                    else:
                        _git(repo, "merge", "--abort")
                        outcomes.append(
                            {
                                "path": wt_path,
                                "branch": branch,
                                "ok": False,
                                "resolved": False,
                                "conflicted": conflicted,
                                "error": f"failed committing resolved merge: {commit_merge.stderr.strip()[:300]}",
                            }
                        )
                        continue
                else:
                    _git(repo, "merge", "--abort")
                    outcomes.append(
                        {
                            "path": wt_path,
                            "branch": branch,
                            "ok": False,
                            "resolved": False,
                            "conflicted": remaining or conflicted,
                            "error": f"unresolved merge conflict (resolver status={res.get('status')})",
                        }
                    )
                    continue
            else:
                _git(repo, "merge", "--abort")
                outcomes.append(
                    {
                        "path": wt_path,
                        "branch": branch,
                        "ok": False,
                        "resolved": False,
                        "conflicted": conflicted,
                        "error": (merge_proc.stderr or merge_proc.stdout).strip()[:300]
                        or "git merge failed",
                    }
                )
                continue

        subprocess.run(
            ["git", "-C", repo, "worktree", "remove", "--force", wt_path],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=30,
        )
        subprocess.run(
            ["git", "-C", repo, "branch", "-D", branch],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=30,
        )
        outcomes.append(
            {
                "path": wt_path,
                "branch": branch,
                "ok": True,
                "resolved": resolved,
            }
        )
    return outcomes


# --------------------------------------------------------------------------- #
# Plan checks: overlapping write scopes
# --------------------------------------------------------------------------- #
def _path_parts(value: str) -> list[str]:
    return [part for part in Path(value).parts if part not in ("", ".")]


def _paths_overlap(first: str, second: str) -> bool:
    """True for the same path, or when one path is a parent of the other."""
    first_norm, second_norm = os.path.normcase(first), os.path.normcase(second)
    if first_norm == second_norm:
        return True
    first_parts, second_parts = _path_parts(first_norm), _path_parts(second_norm)
    if not first_parts or not second_parts:
        return False
    if len(first_parts) > len(second_parts):
        first_parts, second_parts = second_parts, first_parts
    return second_parts[: len(first_parts)] == first_parts


def _task_scope_paths(task: dict, root: str | None = None) -> list[str]:
    cwd = task.get("cwd", ".")
    base = os.path.join(root, cwd) if root else cwd
    resolved = []
    for raw in task_declared_paths(task):
        path = raw if os.path.isabs(raw) else os.path.join(base, raw)
        resolved.append(os.path.normpath(path))
    return resolved


def overlapping_tasks(
    tasks: list[dict], root: str | None = None
) -> dict[str, list[str]]:
    """Map worker id -> overlapping declared paths, ignoring worktree workers.

    Worktree-isolated workers do not share the main workspace, so they cannot
    collide with anyone.
    """
    scopes = {task["id"]: _task_scope_paths(task, root) for task in tasks}
    conflicts: dict[str, set[str]] = {}
    for index, first in enumerate(tasks):
        if first.get("worktree"):
            continue
        for second in tasks[index + 1:]:
            if second.get("worktree"):
                continue
            for first_path in scopes[first["id"]]:
                for second_path in scopes[second["id"]]:
                    if _paths_overlap(first_path, second_path):
                        conflicts.setdefault(first["id"], set()).add(first_path)
                        conflicts.setdefault(second["id"], set()).add(second_path)
    return {worker_id: sorted(paths) for worker_id, paths in conflicts.items()}


def _stall_expired(last_output_at: float, now: float, stall_timeout: int) -> bool:
    return stall_timeout > 0 and (now - last_output_at) > stall_timeout


def _as_int(value, default: int = 0) -> int:
    try:
        return int(value)
    except (TypeError, ValueError):
        return int(default or 0)


def _effective_limits(
    task: dict, default_timeout: int, default_max_time: int
) -> tuple[int, int]:
    """Return ``(idle_timeout, max_time)`` for a task, both in seconds.

    ``idle_timeout`` is how long a worker may go without a new event before it
    is killed; ``max_time`` is an absolute cap. ``0`` disables either limit.
    """
    idle = _as_int(task.get("timeout", default_timeout), default_timeout)
    cap = _as_int(task.get("max_time", default_max_time), default_max_time)
    return max(0, idle), max(0, cap)


def _escalated_timeout(base: int, factor: float, attempt: int) -> int:
    """Grow a retry budget by ``factor`` per attempt (attempt 1 keeps ``base``)."""
    base = max(0, _as_int(base))
    if base == 0:
        return 0
    try:
        factor = float(factor)
    except (TypeError, ValueError):
        factor = 1.0
    factor = max(1.0, factor)
    return int(round(base * (factor ** max(0, attempt - 1))))


_ACTIVE_PROCS: set[subprocess.Popen] = set()
_ACTIVE_LOCK = threading.Lock()


def _register_proc(proc: subprocess.Popen) -> None:
    with _ACTIVE_LOCK:
        _ACTIVE_PROCS.add(proc)


def _unregister_proc(proc: subprocess.Popen) -> None:
    with _ACTIVE_LOCK:
        _ACTIVE_PROCS.discard(proc)


def _kill_process_group(proc: subprocess.Popen) -> None:
    try:
        os.killpg(proc.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def _terminate_process_group(
    proc: subprocess.Popen, grace: float = KILL_GRACE_SECONDS
) -> None:
    """SIGTERM the group, wait up to ``grace`` seconds, then SIGKILL."""
    if grace <= 0:
        _kill_process_group(proc)
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    deadline = time.monotonic() + grace
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.1)
    _kill_process_group(proc)


def _install_signal_handlers() -> None:
    """Stop every active worker group when the runner itself is interrupted."""

    def _handle(signum, _frame):
        with _ACTIVE_LOCK:
            procs = [proc for proc in _ACTIVE_PROCS if proc.poll() is None]
        for proc in procs:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        deadline = time.monotonic() + KILL_GRACE_SECONDS
        while time.monotonic() < deadline:
            if all(proc.poll() is not None for proc in procs):
                break
            time.sleep(0.1)
        for proc in procs:
            _kill_process_group(proc)
        raise SystemExit(128 + signum)

    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            signal.signal(sig, _handle)
        except (ValueError, OSError):
            pass


# --------------------------------------------------------------------------- #
# Repair prompts (verifier feedback loop)
# --------------------------------------------------------------------------- #
def _strip_result_header(text: str) -> str:
    return re.sub(
        r"^\s*##\s+Result\b[ \t]*\n?", "", text or "", count=1, flags=re.IGNORECASE
    ).strip()


def _repair_prompt(task: dict, previous: dict) -> str:
    """Same task plus the failed attempt's evidence, for a bounded retry."""
    body = _strip_result_header(previous.get("summary") or "")
    lines = [
        task["prompt"].rstrip(),
        "",
        "## Previous attempt",
        f"Status: {previous.get('status')}",
    ]
    if previous.get("error"):
        lines.append(f"Error: {str(previous['error']).strip()[:800]}")
    if body:
        lines.append("Report:")
        lines.append(body[:1200])
    lines.extend(
        [
            "",
            "This is a retry. Inspect the current workspace first, keep work "
            "that is already correct, and fix only what failed.",
        ]
    )
    return "\n".join(lines)


def build_repair_worker_prompt(
    verify: dict, results: list[dict], invariants: list[str] | None = None
) -> str:
    """Brief for the worker that fixes a failed verification command."""
    label = "holdout verification" if verify.get("holdout") else "verification"
    lines = [
        f"A parallel swarm run failed its {label} command. Fix the smallest "
        "set of files needed so the command passes.",
        f"Verification command: `{verify.get('command')}`",
        f"Exit code: {verify.get('returncode')}",
        "Verification output (tail):",
        "```",
        (verify.get("output_tail") or "(no output)")[-2000:],
        "```",
        "",
        "Worker results:",
    ]
    for worker in results:
        changed = ", ".join(
            entry["path"] for entry in (worker.get("files_changed") or [])[:5]
        )
        summary = _strip_result_header(worker.get("summary") or "").splitlines()
        line = f"- {worker['id']}: {worker.get('status')}"
        if changed:
            line += f"; changed {changed}"
        if summary:
            line += f"; {summary[0][:160]}"
        lines.append(line)
    inv_block = _invariants_block(invariants)
    if inv_block:
        lines.extend(["", inv_block])
    lines.extend(
        [
            "",
            "Do not revert unrelated work. Re-run the verification command "
            "yourself and do not finish until it passes, or explain precisely "
            "why it cannot.",
        ]
    )
    return "\n".join(lines)


def build_repair_task(
    round_number: int,
    verify: dict,
    results: list[dict],
    scope: list[str],
    repo: str | None,
    model: str,
    timeout: int,
    max_time: int,
    invariants: list[str] | None = None,
) -> dict:
    return {
        "id": f"repair-{round_number}",
        "prompt": build_repair_worker_prompt(verify, results, invariants=invariants),
        "model": model,
        "timeout": timeout,
        "max_time": max_time,
        "cwd": repo or ".",
        "scope": list(scope),
        "_order": 10_000 + round_number,
        "_repair": True,
    }


# --------------------------------------------------------------------------- #
# Review gate, failure triage, and requirement-driven planning
# --------------------------------------------------------------------------- #
def _aux_max_time(timeout: int, default_max_time: int) -> int:
    """Auxiliary workers get at least their idle timeout as an absolute cap."""
    if default_max_time <= 0:
        return 0
    return max(timeout, default_max_time)


def _summary_lines(worker: dict) -> list[str]:
    text = _strip_result_header(worker.get("summary") or "")
    return [line.strip() for line in text.splitlines() if line.strip()]


def _worker_evidence_line(worker: dict) -> str:
    changed = ", ".join(
        entry["path"] for entry in (worker.get("files_changed") or [])[:5]
    )
    summary = _summary_lines(worker)
    line = f"- {worker['id']}: {worker.get('status')}"
    if worker.get("error"):
        first = str(worker["error"]).splitlines()[0][:160]
        line += f"; error {first}"
    if changed:
        line += f"; changed {changed}"
    if summary:
        line += f"; {summary[0][:160]}"
    return line


def _format_changed_paths(changed: list[str], limit: int = 20) -> list[str]:
    if not changed:
        return ["- (none detected)"]
    lines = [f"- {path}" for path in changed[:limit]]
    if len(changed) > limit:
        lines.append(f"- … and {len(changed) - limit} more")
    return lines


def build_review_prompt(
    brief: str,
    results: list[dict],
    changed: list[str],
    verify: dict | None,
    review_checklist: list[str] | None = None,
) -> str:
    """Read-only reviewer prompt for a completed run."""
    lines = [
        "You are a read-only reviewer for a completed OpenCode swarm run.",
        "Do not modify any files. Inspect the repository, the changed files, "
        "and the diff (for example with `git diff --stat` and `git diff -- <path>`).",
        "",
        "## Original request / acceptance criteria",
        brief.strip() or "(not provided)",
        "",
        "## Changed files",
        *_format_changed_paths(changed),
        "",
        "## Verification",
    ]
    if verify and not verify.get("skipped"):
        state = "passed" if verify.get("ok") else "failed"
        lines.append(
            f"- {state} (exit {verify.get('returncode')}): `{verify.get('command')}`"
        )
    elif verify and verify.get("skipped"):
        lines.append(f"- skipped ({verify.get('reason') or 'worker failed'})")
    else:
        lines.append("- not configured")
    lines.extend(["", "## Worker results"])
    for worker in results:
        lines.append(_worker_evidence_line(worker))
    checklist_items = [
        str(item).strip() for item in (review_checklist or []) if str(item).strip()
    ]
    if checklist_items:
        lines.extend(["", "## Review checklist"])
        lines.extend(f"{n}. {item}" for n, item in enumerate(checklist_items, 1))
    lines.extend(
        [
            "",
            "## Review instructions",
            "Before deciding, run `git diff --stat` and `git diff` yourself and "
            "read every changed hunk, including tests. Do not rely on the worker "
            "summaries above: they are claims, not evidence.",
            "Check that the changes satisfy the original request and acceptance "
            "criteria, and flag bugs, missing or weakened tests, invariant "
            "violations, or scope creep. Be strict: a plausible-looking change "
            "that leaves the root cause unfixed is a FAIL.",
            "End your final message with a section titled `## Result` whose first "
            "line is exactly `VERDICT: PASS` or `VERDICT: FAIL`.",
        ]
    )
    if checklist_items:
        lines.append(
            "After the VERDICT line, write exactly one line per checklist item, "
            "in order, in this form: `- [PASS] <n>. <evidence with file:line>` or "
            "`- [FAIL] <n>. <problem with file:line>`. Any FAIL item means "
            "`VERDICT: FAIL`."
        )
    else:
        lines.append(
            "If FAIL, follow with up to 5 concise issue lines naming the file and "
            "problem."
        )
    lines.append("Do not include code blocks, diffs, or narration in `## Result`.")
    return "\n".join(lines)


def parse_review_verdict(summary: str) -> str:
    """Return PASS, FAIL, or UNKNOWN from a reviewer's Result block."""
    text = _strip_result_header(summary or "")
    match = re.search(r"VERDICT\s*:\s*(PASS|FAIL)\b", text, re.IGNORECASE)
    if match:
        return match.group(1).upper()
    match = re.search(r"^\s*(PASS|FAIL)\b", text, re.IGNORECASE | re.MULTILINE)
    if match:
        return match.group(1).upper()
    return "UNKNOWN"


REVIEW_ITEM_RE = re.compile(
    r"^\s*[-*]?\s*\[(PASS|FAIL)\]\s*(\d+)\s*[.):-]?\s*(.*)$", re.IGNORECASE
)


def parse_review_items(summary: str) -> list[dict]:
    """Parse ``- [PASS|FAIL] <n>. evidence`` checklist lines from a review."""
    text = _strip_result_header(summary or "")
    items: dict[int, dict] = {}
    for line in text.splitlines():
        match = REVIEW_ITEM_RE.match(line)
        if not match:
            continue
        index = int(match.group(2))
        items.setdefault(
            index,
            {
                "index": index,
                "status": match.group(1).upper(),
                "text": match.group(3).strip()[:300],
            },
        )
    return [items[key] for key in sorted(items)]


def resolve_review_verdict(
    summary: str, checklist: list[str] | None = None, strict: bool = False
) -> tuple[str, list[dict], list[int]]:
    """Combine the VERDICT line with per-item lines.

    Any ``[FAIL]`` item forces FAIL. With ``strict``, a checklist item that has
    no line at all also forces FAIL. Returns ``(verdict, items, missing)``.
    """
    verdict = parse_review_verdict(summary)
    items = parse_review_items(summary)
    count = len([c for c in (checklist or []) if str(c).strip()])
    covered = {item["index"] for item in items}
    missing = [n for n in range(1, count + 1) if n not in covered]
    if any(item["status"] == "FAIL" for item in items):
        verdict = "FAIL"
    elif strict and missing:
        verdict = "FAIL"
    return verdict, items, missing


def build_review_task(
    review_id: str,
    brief: str,
    results: list[dict],
    changed: list[str],
    verify: dict | None,
    repo: str | None,
    model: str,
    timeout: int,
    max_time: int,
    review_checklist: list[str] | None = None,
) -> dict:
    return {
        "id": review_id,
        "prompt": build_review_prompt(
            brief, results, changed, verify, review_checklist=review_checklist
        ),
        "model": model,
        "timeout": timeout,
        "max_time": max_time,
        "cwd": repo or ".",
        "_order": 20_000,
        "_review": True,
        "_no_contract": True,
        # Never truncate the reviewer's answer: the VERDICT and per-item
        # [PASS]/[FAIL] lines are parsed from it, and a tail cut drops them.
        "_max_output_chars": 0,
        "_log_name": review_id,
        "_title": f"swarm:{review_id}",
    }


def _task_evidence_lines(tasks: list[dict]) -> list[str]:
    lines = []
    for task in tasks:
        prompt = " ".join(str(task.get("prompt") or "").split())[:400]
        acceptance = task.get("acceptance")
        if isinstance(acceptance, str):
            criteria = acceptance.strip()
        elif isinstance(acceptance, list):
            criteria = "; ".join(str(item).strip() for item in acceptance if str(item).strip())
        else:
            criteria = ""
        line = f"- {task.get('id')}: {prompt}"
        if criteria:
            line += f" [acceptance: {criteria[:200]}]"
        lines.append(line)
    return lines


def build_triage_prompt(
    brief: str,
    tasks: list[dict],
    results: list[dict],
    verify: dict | None,
    review: dict | None,
    changed: list[str],
) -> str:
    """Read-only diagnosis prompt for a run that still has failures."""
    lines = [
        "You are a read-only triage worker for a failed OpenCode swarm run.",
        "Do not modify any files. Inspect the logs, the repository state, and the "
        "relevant diffs so a follow-up editing worker can fix the failure.",
        "",
        "## Original request / acceptance criteria",
        brief.strip() or "(not provided)",
        "",
        "## Tasks",
        *_task_evidence_lines(tasks),
        "",
        "## Failure evidence",
        "Worker results:",
    ]
    for worker in results:
        line = _worker_evidence_line(worker)
        if worker.get("status") in FAILED_STATUSES and worker.get("log_file"):
            line += f"; log {worker['log_file']}"
        lines.append(line)
    if verify:
        if verify.get("skipped"):
            lines.append(f"- verify skipped: {verify.get('reason')}")
        else:
            state = "passed" if verify.get("ok") else "failed"
            lines.append(
                f"- verify {state} (exit {verify.get('returncode')}): "
                f"`{verify.get('command')}`"
            )
            if not verify.get("ok") and verify.get("output_tail"):
                tail = verify["output_tail"][-1200:]
                lines.append("  output tail:")
                lines.extend(f"    {line}" for line in tail.splitlines()[-12:])
    if review:
        if review.get("skipped"):
            lines.append(f"- review skipped: {review.get('reason')}")
        else:
            lines.append(
                f"- review status {review.get('status')}, verdict "
                f"{review.get('verdict')}"
            )
            for line in _summary_lines(review)[:8]:
                lines.append(f"    {line[:200]}")
    lines.extend(["", "## Changed files", *_format_changed_paths(changed)])
    lines.extend(
        [
            "",
            "Return a compact `## Result` block (no code blocks, diffs, or narration):",
            "Diagnosis: <one-line root cause>",
            "Fix: <up to 5 concise steps a follow-up editing worker should take, "
            "naming files>",
        ]
    )
    return "\n".join(lines)


def build_triage_task(
    triage_id: str,
    brief: str,
    tasks: list[dict],
    results: list[dict],
    verify: dict | None,
    review: dict | None,
    changed: list[str],
    repo: str | None,
    model: str,
    timeout: int,
    max_time: int,
) -> dict:
    return {
        "id": triage_id,
        "prompt": build_triage_prompt(brief, tasks, results, verify, review, changed),
        "model": model,
        "timeout": timeout,
        "max_time": max_time,
        "cwd": repo or ".",
        "_order": 30_000,
        "_triage": True,
        "_no_contract": True,
        "_log_name": triage_id,
        "_title": f"swarm:{triage_id}",
    }


def build_triage_fix_prompt(
    brief: str,
    tasks: list[dict],
    results: list[dict],
    verify: dict | None,
    review: dict | None,
    diagnosis: str,
    changed: list[str],
    invariants: list[str] | None = None,
) -> str:
    lines = [
        "A swarm run still has failures after automatic retries. Use the triage "
        "diagnosis below to fix the smallest set of files needed so the run "
        "succeeds.",
        "",
        "## Original request / acceptance criteria",
        brief.strip() or "(not provided)",
        "",
        "## Tasks",
        *_task_evidence_lines(tasks),
        "",
        "## Failure evidence",
    ]
    for worker in results:
        lines.append(_worker_evidence_line(worker))
    if verify and not verify.get("skipped"):
        state = "passed" if verify.get("ok") else "failed"
        lines.append(f"- verify {state}: `{verify.get('command')}`")
        if not verify.get("ok") and verify.get("output_tail"):
            lines.append(verify["output_tail"][-1200:])
    if review and not review.get("skipped"):
        lines.append(f"- review verdict {review.get('verdict')}")
        for line in _summary_lines(review)[:5]:
            lines.append(f"  {line[:200]}")
    lines.extend(
        [
            "",
            "## Triage diagnosis",
            _strip_result_header(diagnosis)[:2000] or "(empty)",
            "",
            "## Changed files",
            *_format_changed_paths(changed),
        ]
    )
    inv_block = _invariants_block(invariants)
    if inv_block:
        lines.extend(["", inv_block])
    lines.extend(
        [
            "",
            "Keep work that is already correct and do not revert unrelated changes. "
            "Edit only files related to the failure or create the minimum new files "
            "needed. Re-run the relevant check yourself and do not finish until it "
            "passes, or explain precisely why it cannot.",
        ]
    )
    return "\n".join(lines)


def build_triage_fix_task(
    fix_id: str,
    brief: str,
    tasks: list[dict],
    results: list[dict],
    verify: dict | None,
    review: dict | None,
    diagnosis: str,
    changed: list[str],
    scope: list[str],
    repo: str | None,
    model: str,
    timeout: int,
    max_time: int,
    invariants: list[str] | None = None,
) -> dict:
    return {
        "id": fix_id,
        "prompt": build_triage_fix_prompt(
            brief,
            tasks,
            results,
            verify,
            review,
            diagnosis,
            changed,
            invariants=invariants,
        ),
        "model": model,
        "timeout": timeout,
        "max_time": max_time,
        "cwd": repo or ".",
        "scope": list(scope),
        "_order": 30_001,
        "_triage_fix": True,
        "_log_name": fix_id,
        "_title": f"swarm:{fix_id}",
    }


def build_planner_prompt(
    requirement: str, plan_file: Path, invariants: list[str] | None = None
) -> str:
    lines = [
        "You are planning a parallel OpenCode swarm run. Do not modify any "
        "repository files. Your only file write is the plan JSON below.",
        "",
        "## Original request",
        requirement.strip(),
        "",
        "## Plan file",
        f"Write the plan JSON to: `{plan_file}`",
        "",
        "Design the independent, non-overlapping tasks that together satisfy "
        "the request. Choose how many tasks (workers) the work needs; there is "
        "no fixed cap. Split where workstreams are genuinely independent and "
        "use `depends_on` to order dependent layers into waves. Each task runs "
        "in its own worker in this repository. Omit `model` to use the run's "
        "default worker (`opencode-go/deepseek-v4.1-flash`).",
        "",
        "Each task object has:",
        '- "id": short unique kebab-case id',
        '- "prompt": self-contained instructions: exact goal, paths to read '
        "and edit (relative to the repo root), constraints, what done means, "
        "and the targeted command to run. Tell the worker not to touch paths "
        "owned by sibling tasks and to report blockers in `## Result`.",
        '- "files": list of repo-relative paths the worker owns (disjoint '
        "between tasks in the same wave; include files to create; a directory "
        "covers everything under it but is not attached as context)",
        '- "scope": optional list of additional owned paths (not attached as '
        "context)",
        '- "depends_on": optional list of upstream task ids that must complete '
        "first (forms execution waves)",
        '- "verify": optional fast shell command run after this task succeeds',
        '- "acceptance": list of concise, checkable acceptance criteria',
        '- "model": optional; omit for the default model or use '
        "`opencode-go/deepseek-v4.1-flash`",
        '- "worktree": optional boolean if a task needs isolation',
        "",
        "Write exactly this JSON object (no markdown fences, no commentary):",
        '{"summary": "one-line plan", "verify": "single shell command run in '
        'the repo root after all workers, or null", "tasks": [...]}',
    ]
    inv_block = _invariants_block(invariants)
    if inv_block:
        lines.extend(["", inv_block])
    lines.extend(
        [
            "",
            "Rules:",
            "- Prefer ONE task when the change touches 6 files or fewer. Split "
            "only into truly independent tasks: every extra task and wave adds "
            "minutes of overhead and a merge step.",
            "- Never split a fix from the tests that cover it.",
            "- Choose verify only when one fast command can validate the combined "
            "result; it must be a shell command string or null.",
            "- Do not use any model other than the default (omitted) or "
            "`opencode-go/deepseek-v4.1-flash`.",
            "- Do not ask workers to commit, push, or modify unrelated paths.",
            "- After writing the file, end your final message with `## Result` and "
            f"one line: plan written to {plan_file}.",
        ]
    )
    return "\n".join(lines)


def build_planner_task(
    requirement: str,
    plan_file: Path,
    repo: str | None,
    model: str,
    timeout: int,
    max_time: int,
    invariants: list[str] | None = None,
) -> dict:
    return {
        "id": "plan",
        "prompt": build_planner_prompt(requirement, plan_file, invariants=invariants),
        "model": model,
        "timeout": timeout,
        "max_time": max_time,
        "cwd": repo or ".",
        "_planner": True,
        "_no_contract": True,
        "_log_name": "plan",
        "_title": "swarm:plan",
    }


def load_plan_file(path: Path) -> dict:
    """Read and loosely parse the planner's JSON output file."""
    try:
        text = path.read_text()
    except OSError as exc:
        raise ValueError(f"planner did not write {path}: {exc}") from exc
    stripped = text.strip()
    if not stripped:
        raise ValueError(f"planner wrote an empty plan file: {path}")
    candidates = [stripped]
    fenced = re.search(r"```(?:json)?\s*(.*?)```", stripped, re.DOTALL)
    if fenced:
        candidates.insert(0, fenced.group(1).strip())
    data = None
    for candidate in candidates:
        try:
            data = json.loads(candidate)
            break
        except json.JSONDecodeError:
            continue
    if data is None:
        raise ValueError(f"planner plan file is not valid JSON: {path}")
    summary = ""
    verify = None
    if isinstance(data, list):
        raw_tasks = data
    elif isinstance(data, dict):
        raw_tasks = data.get("tasks")
        if isinstance(data.get("summary"), str):
            summary = data["summary"].strip()
        if isinstance(data.get("verify"), str) and data["verify"].strip():
            verify = data["verify"].strip()
    else:
        raise ValueError("planner plan must be a JSON object with a tasks array")
    if not isinstance(raw_tasks, list) or not raw_tasks:
        raise ValueError("planner plan has no tasks array")
    tasks = []
    for item in raw_tasks:
        if not isinstance(item, dict):
            raise ValueError("planner task is not an object")
        task = {
            key: value
            for key, value in item.items()
            if not str(key).startswith("_")
        }
        tasks.append(task)
    return {"summary": summary, "verify": verify, "tasks": tasks}


def validate_tasks(raw_tasks: object, label: str = "tasks file") -> list[dict]:
    """Validate a raw task array and normalize ids/_order."""
    if not isinstance(raw_tasks, list) or not raw_tasks:
        raise ValueError(f"{label} must contain a non-empty JSON array.")
    seen_ids: set[str] = set()
    tasks: list[dict] = []
    for index, raw in enumerate(raw_tasks):
        if not isinstance(raw, dict):
            raise ValueError(f"{label} task {index} must be a JSON object.")
        task = dict(raw)
        task.setdefault("id", f"worker-{index}")
        task["_order"] = index
        worker_id = task["id"]
        if not isinstance(worker_id, str) or not worker_id:
            raise ValueError(f"{label} task {index} has an invalid id.")
        if worker_id in seen_ids:
            raise ValueError(f"duplicate task id '{worker_id}'.")
        if not task.get("prompt"):
            raise ValueError(f"task '{worker_id}' has no prompt.")
        seen_ids.add(worker_id)
        tasks.append(task)
    # Validate depends_on references and acyclicity up front.
    compute_waves(tasks)
    return tasks


def review_skip_reason(results: list[dict], verify: dict | None) -> str | None:
    failed = [
        worker["id"]
        for worker in results
        if worker.get("status") in FAILED_STATUSES
    ]
    if failed:
        return f"worker(s) failed: {', '.join(failed)}"
    if verify and verify.get("skipped"):
        return f"verify skipped: {verify.get('reason') or 'worker failed'}"
    if verify and not verify.get("ok"):
        return "verify failed"
    return None


def review_failed(review: dict | None) -> bool:
    if not review or review.get("skipped"):
        return False
    return review.get("status") != "ok" or review.get("verdict") != "PASS"


def _reserve_aux_id(base: str, used: set[str]) -> str:
    """Return an auxiliary worker id that cannot collide with existing ones."""
    candidate = base
    suffix = 2
    while candidate in used:
        candidate = f"{base}-{suffix}"
        suffix += 1
    used.add(candidate)
    return candidate


# --------------------------------------------------------------------------- #
# opencode --format json parsing
# --------------------------------------------------------------------------- #
def _merge_texts(texts: list[str]) -> str:
    """Join text parts, collapsing cumulative streaming snapshots."""
    merged = ""
    for raw in texts:
        text = (raw or "").strip("\n")
        if not text:
            continue
        if not merged:
            merged = text
        elif text.startswith(merged):
            merged = text
        elif merged.startswith(text):
            continue
        else:
            merged = f"{merged}\n{text}"
    return merged.strip()


class WorkerEventAccumulator:
    """Parse an OpenCode JSONL stream once and keep digest-relevant state."""

    def __init__(self) -> None:
        self._parts: dict[str, dict] = {}
        self._step_finish: list[dict] = []
        self._session_id: str | None = None
        self._error_message: str | None = None
        self._steps = 0
        self._tokens = {
            "input": 0,
            "output": 0,
            "reasoning": 0,
            "cache_read": 0,
            "cache_write": 0,
        }
        self.last_activity: str | None = None
        self.last_event_monotonic: float | None = None

    def _add_usage(self, part: dict) -> None:
        usage = part.get("tokens") or {}
        for key in ("input", "output", "reasoning"):
            try:
                self._tokens[key] += int(usage.get(key) or 0)
            except (TypeError, ValueError):
                pass
        cache = usage.get("cache") or {}
        for key, out_key in (("read", "cache_read"), ("write", "cache_write")):
            try:
                self._tokens[out_key] += int(cache.get(key) or 0)
            except (TypeError, ValueError):
                pass

    def snapshot(self) -> dict:
        """Live counters so far (steps/tokens/session), without finishing."""
        return {
            "steps": self._steps,
            "tokens": dict(self._tokens),
            "session_id": self._session_id,
        }

    def feed_line(self, line: str) -> str | None:
        stripped = line.strip()
        if not stripped.startswith("{"):
            return None
        try:
            event = json.loads(stripped)
        except (json.JSONDecodeError, ValueError):
            return None
        if not isinstance(event, dict):
            return None
        self.last_event_monotonic = time.monotonic()
        self._session_id = self._session_id or event.get("sessionID")
        event_type = event.get("type")
        part = event.get("part") or {}
        if event_type == "step_finish":
            self._step_finish.append(part)
            self._steps += 1
            self._add_usage(part)
        elif event_type in ("text", "reasoning", "tool_use"):
            part_id = part.get("id")
            if part_id:
                # Later events replace earlier snapshots of the same part.
                self._parts[part_id] = part
        elif event_type == "error":
            err = event.get("error")
            message = err.get("message") if isinstance(err, dict) else _short_error(err)
            if message:
                self._error_message = str(message)[:400]
        activity = _activity_from_event(event)
        if activity:
            self.last_activity = activity
        return activity

    def result(self) -> dict:
        texts_by_message: dict[str, list[str]] = {}
        message_order: list[str] = []
        tool_failures: list[dict] = []

        for part in self._parts.values():
            part_type = part.get("type")
            if part_type == "text":
                message_id = part.get("messageID") or "__default__"
                if message_id not in texts_by_message:
                    texts_by_message[message_id] = []
                    message_order.append(message_id)
                texts_by_message[message_id].append(part.get("text") or "")
            elif part_type == "tool":
                state = part.get("state") or {}
                status = state.get("status")
                metadata = (state.get("metadata") or {}).get("metadata") or {}
                exit_code = metadata.get("exit")
                error = state.get("error")
                failed = (
                    status in ("error", "failed")
                    or bool(error)
                    or (isinstance(exit_code, int) and exit_code != 0)
                )
                if not failed:
                    continue
                tool_input = state.get("input") or {}
                command = ""
                if isinstance(tool_input, dict):
                    command = (
                        tool_input.get("command")
                        or tool_input.get("description")
                        or tool_input.get("filePath")
                        or ""
                    )
                tool_failures.append(
                    {
                        "tool": part.get("tool"),
                        "command": str(command)[:160],
                        "exit": exit_code,
                        "error": _short_error(error)
                        or (state.get("output") or "")[-200:].strip(),
                    }
                )

        tokens = dict(self._tokens)

        merged_by_message = {
            message_id: _merge_texts(texts)
            for message_id, texts in texts_by_message.items()
        }
        final_text = ""
        if message_order:
            chosen = message_order[-1]
            # Prefer the last message that actually contains the report contract.
            for message_id in reversed(message_order):
                if RESULT_RE.search(merged_by_message[message_id]):
                    chosen = message_id
                    break
            final_text = merged_by_message[chosen]

        summary, result_found = _extract_result(final_text)
        full_summary, _ = _extract_result(final_text, max_lines=0)
        last_reason = (
            self._step_finish[-1].get("reason") if self._step_finish else None
        )
        return {
            "summary": summary,
            "full_summary": full_summary,
            "result_found": result_found,
            "session_id": self._session_id,
            "steps": self._steps,
            "stopped_cleanly": (last_reason == "stop") if last_reason else None,
            "finish_reason": last_reason,
            "tokens": tokens,
            "tool_failures": tool_failures[-3:],
            "error_message": self._error_message,
        }


def parse_worker_events(stdout_text: str) -> dict:
    """Extract the final answer, token totals and tool failures from JSONL."""
    accumulator = WorkerEventAccumulator()
    for line in stdout_text.splitlines():
        accumulator.feed_line(line)
    return accumulator.result()


def _activity_from_event(event: dict) -> str | None:
    """One-line progress for the state file."""
    event_type = event.get("type")
    part = event.get("part") or {}
    if event_type == "tool_use":
        tool_input = (part.get("state") or {}).get("input") or {}
        command = ""
        if isinstance(tool_input, dict):
            command = (
                tool_input.get("command")
                or tool_input.get("description")
                or tool_input.get("filePath")
                or ""
            )
        tool_name = part.get("tool") or "tool"
        label = f"{tool_name}: {command}" if command else str(tool_name)
        return label[:100] or None
    if event_type == "text":
        text = (part.get("text") or "").strip()
        for line in text.splitlines():
            line = line.strip()
            if line and not RESULT_RE.match(line):
                return line[:100]
    return None


# --------------------------------------------------------------------------- #
# Git post-flight (scope check)
# --------------------------------------------------------------------------- #
def _git(root: str | None, *args: str) -> str | None:
    if not root:
        return None
    try:
        proc = subprocess.run(
            ["git", "-C", root, *args],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=20,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout


def _parse_porcelain_z(output: str) -> dict[str, str]:
    entries: dict[str, str] = {}
    fields = output.split("\0")
    index = 0
    while index < len(fields):
        field = fields[index]
        if not field:
            index += 1
            continue
        if len(field) < 4 or field[2] != " ":
            index += 1
            continue
        status, path = field[:2], field[3:]
        entries[path] = status
        if "R" in status or "C" in status:
            index += 1  # skip the original path of a rename/copy
        index += 1
    return entries


def _parse_numstat(output: str) -> dict[str, tuple[int | None, int | None]]:
    stats: dict[str, tuple[int | None, int | None]] = {}
    for line in output.splitlines():
        parts = line.split("\t")
        if len(parts) < 3:
            continue
        added, removed, path = parts[0], parts[1], "\t".join(parts[2:])
        if "=>" in path:
            continue  # rename notation, not a plain path
        stats[path] = (
            None if added == "-" else int(added),
            None if removed == "-" else int(removed),
        )
    return stats


def git_snapshot(root: str | None) -> dict | None:
    if not root:
        return None
    status_out = _git(root, "status", "--porcelain", "-z")
    if status_out is None:
        return None
    numstat_out = _git(root, "diff", "--numstat", "HEAD") or ""

    worktrees: dict[str, dict] = {}
    current: dict = {}
    for line in (_git(root, "worktree", "list", "--porcelain") or "").splitlines():
        if not line.strip():
            if current.get("worktree"):
                worktrees[current["worktree"]] = current
            current = {}
            continue
        key, _, value = line.partition(" ")
        current[key] = value or True
    if current.get("worktree"):
        worktrees[current["worktree"]] = current

    return {
        "status": _parse_porcelain_z(status_out),
        "numstat": _parse_numstat(numstat_out),
        "worktrees": worktrees,
    }


def changed_paths(before: dict | None, after: dict | None) -> list[str]:
    if not before or not after:
        return []
    status_paths = set(before["status"]) | set(after["status"])
    stat_paths = set(before["numstat"]) | set(after["numstat"])
    changed = set()
    for path in status_paths:
        if before["status"].get(path) != after["status"].get(path):
            changed.add(path)
    for path in stat_paths:
        if before["numstat"].get(path) != after["numstat"].get(path):
            changed.add(path)
    return sorted(changed)


def declared_files(tasks: list[dict], root: str | None) -> dict[str, list[str]]:
    """Map repo-relative path -> task ids that declared it."""
    mapping: dict[str, list[str]] = {}
    for task in tasks:
        cwd = task.get("cwd", ".")
        base = os.path.join(root, cwd) if root else cwd
        for raw in task_declared_paths(task):
            path = raw if os.path.isabs(raw) else os.path.join(base, raw)
            path = os.path.normpath(path)
            if root:
                try:
                    path = os.path.relpath(path, root)
                except ValueError:
                    pass
            owners = mapping.setdefault(path, [])
            if task["id"] not in owners:
                owners.append(task["id"])
    return mapping


def _owners_for(path: str, declared: dict[str, list[str]]) -> list[str]:
    """Owners of a changed path.

    Matches the exact path, any declared parent directory, and declared files
    inside a new untracked directory (which git reports as ``dir/``).
    """
    owners = list(declared.get(path, []))
    parts = _path_parts(os.path.normpath(path))
    for declared_path, ids in declared.items():
        parent = [] if declared_path == "." else _path_parts(declared_path)
        if parts[: len(parent)] != parent:
            continue
        for worker_id in ids:
            if worker_id not in owners:
                owners.append(worker_id)
    if not owners and path.endswith("/"):
        for declared_path, ids in declared.items():
            if not declared_path.startswith(path):
                continue
            for worker_id in ids:
                if worker_id not in owners:
                    owners.append(worker_id)
    return owners


def _file_line_counts(
    root: str,
    path: str,
    status: str | None,
    numstat: dict[str, tuple[int | None, int | None]] | None = None,
) -> tuple[int | None, int | None]:
    full = os.path.join(root, path)
    if status and "?" in status:
        try:
            data = Path(full).read_bytes()[:2_000_000]
        except OSError:
            return None, None
        if b"\0" in data:
            return None, None
        lines = 0 if not data else data.count(b"\n") + (0 if data.endswith(b"\n") else 1)
        return lines, 0
    if numstat is not None and path in numstat:
        return numstat[path]
    output = _git(root, "diff", "--numstat", "HEAD", "--", path)
    if not output:
        return None, None
    parts = output.splitlines()[0].split("\t")
    if len(parts) < 3:
        return None, None
    added, removed = parts[0], parts[1]
    return (
        None if added == "-" else int(added),
        None if removed == "-" else int(removed),
    )


# --------------------------------------------------------------------------- #
# State file for the live progress feed
# --------------------------------------------------------------------------- #
def _empty_tokens() -> dict:
    return {
        "input": 0,
        "output": 0,
        "reasoning": 0,
        "cache_read": 0,
        "cache_write": 0,
    }


def _worker_entry(
    task: dict,
    default_model: str,
    default_timeout: int,
    default_max_time: int = DEFAULT_MAX_TIME,
) -> dict:
    """One worker row for the state file (schema v2).

    Static fields describe the task as launched; ``steps``/``tokens``/
    ``session_id`` are live counters updated from the event stream.
    """
    timeout, max_time = _effective_limits(task, default_timeout, default_max_time)
    try:
        attempt = int(task.get("_attempt", 1) or 1)
    except (TypeError, ValueError):
        attempt = 1
    try:
        order = int(task.get("_order", 0) or 0)
    except (TypeError, ValueError):
        order = 0
    return {
        "id": task["id"],
        "model": task.get("model", default_model),
        "status": "queued",
        "started_at": None,
        "finished_at": None,
        "last_event_at": None,
        "last_line": "",
        "order": order,
        "attempt": attempt,
        "worktree": task.get("worktree") or False,
        "cwd": str(task.get("cwd") or "."),
        "agent": task.get("agent") or None,
        "files": task_declared_paths(task),
        "timeout": timeout,
        "max_time": max_time,
        "steps": 0,
        "tokens": _empty_tokens(),
        "session_id": None,
        "error": None,
    }


class StateTracker:
    """Writes the live progress state file (schema v2).

    Top level: ``schema_version``, ``run_id``, ``log_dir``, ``started_at``,
    ``finished_at``, ``model``, ``workers`` (id -> worker row, see
    :func:`_worker_entry`). Readers must tolerate missing fields so older
    state files (v1: id/model/status/times/last_line only) still parse.
    """

    def __init__(
        self,
        tasks: list[dict],
        default_model: str,
        state_file: str,
        run_id: str,
        log_dir: Path,
        flush_interval: float = STATE_FLUSH_INTERVAL,
        default_timeout: int = 300,
        default_max_time: int = DEFAULT_MAX_TIME,
        registry_file: str | Path | None = None,
    ):
        self._lock = threading.Lock()
        self._state_file = Path(state_file)
        self._registry_file = Path(registry_file) if registry_file else None
        self._flush_interval = flush_interval
        self._default_timeout = default_timeout
        self._default_max_time = default_max_time
        self._last_flush = 0.0
        self.state = {
            "schema_version": STATE_SCHEMA_VERSION,
            "run_id": run_id,
            "pid": os.getpid(),
            "state_file": str(self._state_file),
            "log_dir": str(log_dir),
            "started_at": time.time(),
            "finished_at": None,
            "model": default_model,
            "workers": {
                task["id"]: _worker_entry(
                    task, default_model, default_timeout, default_max_time
                )
                for task in tasks
            },
        }
        self._flush()

    def update(self, worker_id: str, **kwargs):
        with self._lock:
            worker = self.state["workers"][worker_id]
            status_changed = (
                "status" in kwargs and kwargs["status"] != worker.get("status")
            )
            worker.update(kwargs)
            now = time.monotonic()
            if status_changed or now - self._last_flush >= self._flush_interval:
                self._flush()

    def add_worker(
        self,
        task: dict,
        default_model: str,
        default_timeout: int = DEFAULT_TIMEOUT,
        default_max_time: int = DEFAULT_MAX_TIME,
    ):
        """Register a worker created after the run started (e.g. a repair)."""
        with self._lock:
            self.state["workers"][task["id"]] = _worker_entry(
                task, default_model, default_timeout, default_max_time
            )
            self._flush()

    def finish(self):
        with self._lock:
            self.state["finished_at"] = time.time()
            self._flush()

    def _flush(self):
        # The caller holds self._lock; record the timestamp before writing so a
        # failed write cannot turn into a write storm.
        self._last_flush = time.monotonic()
        payload = json.dumps(self.state)
        targets = [self._state_file]
        if self._registry_file is not None and self._registry_file != self._state_file:
            targets.append(self._registry_file)
        for target in targets:
            try:
                target.parent.mkdir(parents=True, exist_ok=True)
                tmp = target.with_suffix(".tmp")
                tmp.write_text(payload)
                os.replace(tmp, target)
            except OSError:
                pass  # state writes are best-effort; never fail the run


# --------------------------------------------------------------------------- #
# Worker execution
# --------------------------------------------------------------------------- #
def _notify_failure(worker_id: str, status: str, error: str | None) -> None:
    """Flushed stderr line the moment a worker fails.

    Stdout stays reserved for the final digest/JSON; stderr reaches a
    terminal or PTY orchestrator immediately instead of only at run end.
    """
    first = (str(error or status).splitlines() or [status])[0][:200]
    print(f"swarm: {worker_id} {status}: {first}", file=sys.stderr, flush=True)


def run_worker(
    task: dict,
    default_model: str,
    default_timeout: int,
    default_max_time: int,
    max_output_chars: int,
    log_dir: Path,
    tracker: StateTracker,
    use_json: bool,
    report_contract: bool,
    standalone: bool,
    stall_timeout: int = 0,
    log_name: str | None = None,
    title: str | None = None,
    kill_grace: float = KILL_GRACE_SECONDS,
) -> dict:
    worker_id = task["id"]
    worker_model = task.get("model", default_model)
    if "_max_output_chars" in task:
        max_output_chars = int(task["_max_output_chars"])
    worker_timeout, worker_max_time = _effective_limits(
        task, default_timeout, default_max_time
    )
    safe_id = re.sub(r"[^A-Za-z0-9._-]", "_", log_name or worker_id)
    log_path = log_dir / f"{safe_id}.log"
    live_path = log_dir / f"{safe_id}.live.log"
    started_at = time.time()

    result = {
        "id": worker_id,
        "order": task.get("_order", 0),
        "attempt": int(task.get("_attempt", 1)),
        "repair": bool(task.get("_repair")),
        "model": worker_model,
        "worktree": task.get("worktree") or False,
        "status": "error",
        "returncode": -1,
        "duration_seconds": 0.0,
        "timeout": worker_timeout,
        "max_time": worker_max_time,
        "last_activity": None,
        "idle_seconds": 0.0,
        "tokens": {
            "input": 0,
            "output": 0,
            "reasoning": 0,
            "cache_read": 0,
            "cache_write": 0,
        },
        "steps": 0,
        "stopped_cleanly": None,
        "finish_reason": None,
        "session_id": None,
        "summary": "",
        "result_found": None,
        "error": None,
        "tool_failures": [],
        "log_file": str(log_path),
        "live_log_file": str(live_path),
        "files_changed": [],
    }

    proc = None
    try:
        prompt = _compose_prompt(
            task,
            report_contract and not task.get("_no_contract"),
            worker_timeout,
            worker_max_time,
        )
        cwd = task.get("cwd", ".")

        cmd = ["opencode", "run", "--auto", "--archived"]
        if standalone:
            cmd.append("--standalone")
        cmd.extend(
            [
                "--title",
                title or f"swarm:{worker_id}",
                "--model",
                worker_model,
            ]
        )
        if use_json:
            cmd.extend(["--format", "json"])

        if task.get("agent"):
            cmd.extend(["--agent", task["agent"]])

        if task.get("worktree"):
            worktree = task["worktree"]
            cmd.append("--worktree" if worktree is True else f"--worktree={worktree}")

        for file_path in attachable_files(task, cwd):
            cmd.extend(["--file", file_path])

        cmd.extend(["--", prompt])

        tracker.update(
            worker_id,
            status="running",
            started_at=started_at,
            last_event_at=started_at,
            last_line="starting...",
            # A retry reuses this worker id: clear the previous attempt's
            # counters and refresh the static fields for this launch.
            steps=0,
            tokens=_empty_tokens(),
            session_id=None,
            error=None,
            attempt=int(task.get("_attempt", 1) or 1),
            timeout=worker_timeout,
        )

        proc = subprocess.Popen(
            cmd,
            cwd=cwd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
            start_new_session=True,
        )
        _register_proc(proc)

        stdout_lines: list[str] = []
        stderr_lines: list[str] = []
        last_activity = [""]
        last_output_at = [time.monotonic()]
        last_event_at = [time.monotonic()]
        accumulator = WorkerEventAccumulator() if use_json else None

        last_snapshot = [{"steps": 0, "tokens": _empty_tokens(), "session_id": None}]

        def read_stdout():
            assert proc.stdout is not None
            live = None
            try:
                live = open(live_path, "w", encoding="utf-8", errors="replace")
            except OSError:
                live = None
            try:
                for line in proc.stdout:
                    last_output_at[0] = time.monotonic()
                    stdout_lines.append(line)
                    if live is not None:
                        live.write(line)
                        live.flush()
                    if accumulator is None:
                        if line.strip():
                            last_event_at[0] = time.monotonic()
                        continue
                    activity = accumulator.feed_line(line)
                    if accumulator.last_event_monotonic is not None:
                        last_event_at[0] = accumulator.last_event_monotonic
                    snap = accumulator.snapshot()
                    if snap != last_snapshot[0]:
                        last_snapshot[0] = snap
                        tracker.update(
                            worker_id,
                            steps=snap["steps"],
                            tokens=snap["tokens"],
                            session_id=snap["session_id"],
                            last_event_at=time.time(),
                        )
                    if activity and activity != last_activity[0]:
                        last_activity[0] = activity
                        tracker.update(
                            worker_id,
                            last_line=activity[:100],
                            last_event_at=time.time(),
                        )
            finally:
                if live is not None:
                    live.close()

        def read_stderr():
            assert proc.stderr is not None
            for line in proc.stderr:
                last_output_at[0] = time.monotonic()
                stderr_lines.append(line)
                if use_json:
                    continue  # provider logs are noise; stdout events are better
                if line.strip():
                    last_event_at[0] = time.monotonic()
                clean = ANSI_RE.sub("", line).strip()
                if clean and clean != last_activity[0]:
                    last_activity[0] = clean
                    tracker.update(worker_id, last_line=clean[:100])

        out_thread = threading.Thread(target=read_stdout, daemon=True)
        err_thread = threading.Thread(target=read_stderr, daemon=True)
        out_thread.start()
        err_thread.start()

        timed_out = False
        stalled = False
        limit_kind = "idle"
        started_mono = time.monotonic()
        hard_deadline = (
            started_mono + worker_max_time if worker_max_time > 0 else None
        )
        while True:
            now = time.monotonic()
            if hard_deadline is not None and now >= hard_deadline:
                timed_out = True
                limit_kind = "max"
                _terminate_process_group(proc, kill_grace)
                break
            if worker_timeout > 0 and (now - last_event_at[0]) >= worker_timeout:
                timed_out = True
                limit_kind = "idle"
                _terminate_process_group(proc, kill_grace)
                break
            if _stall_expired(last_output_at[0], now, stall_timeout):
                stalled = True
                _terminate_process_group(proc, kill_grace)
                break
            next_check = now + 0.25
            if hard_deadline is not None:
                next_check = min(next_check, hard_deadline)
            if worker_timeout > 0:
                next_check = min(next_check, last_event_at[0] + worker_timeout)
            try:
                proc.wait(timeout=max(0.01, next_check - now))
                break
            except subprocess.TimeoutExpired:
                continue
        if timed_out or stalled:
            proc.wait()
        _unregister_proc(proc)

        out_thread.join(timeout=2)
        err_thread.join(timeout=2)
        for stream in (proc.stdout, proc.stderr):
            try:
                if stream is not None:
                    stream.close()
            except OSError:
                pass

        stdout_text = "".join(stdout_lines).strip()
        stderr_text = "".join(stderr_lines).strip()
        _write_log(log_path, stdout_text, stderr_text)

        parsed = accumulator.result() if accumulator is not None else {}
        result.update(
            duration_seconds=round(time.time() - started_at, 1),
            tokens=parsed.get("tokens") or result["tokens"],
            steps=int(parsed.get("steps") or 0),
            stopped_cleanly=parsed.get("stopped_cleanly"),
            finish_reason=parsed.get("finish_reason"),
            session_id=parsed.get("session_id"),
            result_found=parsed.get("result_found"),
            tool_failures=parsed.get("tool_failures") or [],
        )

        if stalled:
            idle_for = max(0.0, time.monotonic() - last_output_at[0])
            message = f"Worker stalled: no output for {stall_timeout}s."
            if last_activity[0]:
                message = f"{message}\nLast activity: {last_activity[0]}"
            partial = (
                (parsed.get("summary") or "")
                if use_json
                else ANSI_RE.sub("", stdout_text).strip()
            )
            result.update(
                status="stalled",
                returncode=-1,
                error=message,
                summary=_truncate_tail(
                    _salvage_text(partial), max_output_chars, log_path
                ),
                last_activity=last_activity[0] or None,
                idle_seconds=round(idle_for, 1),
            )
            tracker.update(
                worker_id,
                status="stalled",
                finished_at=time.time(),
                error=message,
                last_line=message[:100],
                steps=int(parsed.get("steps") or 0),
                tokens=parsed.get("tokens") or _empty_tokens(),
                session_id=parsed.get("session_id"),
            )
            _notify_failure(worker_id, "stalled", message)
            return result

        if timed_out:
            idle_for = max(0.0, time.monotonic() - last_event_at[0])
            if limit_kind == "max":
                message = f"Worker exceeded max time {worker_max_time}s."
            else:
                message = (
                    f"Worker timed out after {worker_timeout}s idle "
                    "(no new events)."
                )
            if last_activity[0]:
                message = (
                    f"{message}\nLast activity: {last_activity[0]} "
                    f"({idle_for:.0f}s ago)"
                )
            partial = (
                (parsed.get("summary") or "")
                if use_json
                else ANSI_RE.sub("", stdout_text).strip()
            )
            result.update(
                status="timeout",
                returncode=-1,
                error=message,
                summary=_truncate_tail(
                    _salvage_text(partial), max_output_chars, log_path
                ),
                last_activity=last_activity[0] or None,
                idle_seconds=round(idle_for, 1),
            )
            tracker.update(
                worker_id,
                status="timeout",
                finished_at=time.time(),
                error=message,
                last_line=message[:100],
                steps=int(parsed.get("steps") or 0),
                tokens=parsed.get("tokens") or _empty_tokens(),
                session_id=parsed.get("session_id"),
            )
            _notify_failure(worker_id, "timeout", message)
            return result

        if use_json:
            # Reviews keep their whole Result block: the verdict parser needs
            # every checklist line, not the 8-line worker report cap.
            key = "full_summary" if task.get("_review") else "summary"
            final_text = parsed.get(key) or parsed.get("summary") or ""
        else:
            final_text = ANSI_RE.sub("", stdout_text).strip()
        result["summary"] = _truncate_tail(final_text, max_output_chars, log_path)
        result["returncode"] = proc.returncode

        if proc.returncode == 0:
            if use_json and parsed.get("stopped_cleanly") is False:
                result["status"] = "warning"
                result["error"] = (
                    f"Worker stopped without a clean finish "
                    f"(reason={parsed.get('finish_reason') or 'unknown'})."
                )
            elif use_json and not final_text:
                result["status"] = "warning"
                result["error"] = "Worker produced no final assistant message."
            else:
                result["status"] = "ok"
        else:
            result["status"] = "error"
            failures = parsed.get("tool_failures") or []
            detail = ""
            if failures:
                last = failures[-1]
                detail = (
                    f"{last.get('tool')} (exit {last.get('exit')}): "
                    f"{last.get('error') or last.get('command')}"
                )
            if not detail:
                detail = parsed.get("error_message") or ""
            if not detail:
                detail = ANSI_RE.sub("", stderr_text)[-1000:].strip()
            result["error"] = _truncate_tail(
                f"exit {proc.returncode}: {detail}".strip(), 600, log_path
            )

        extra: dict = {"error": result.get("error")}
        if result["status"] == "error":
            first_line = (str(result.get("error") or "").splitlines() or [""])[0][:100]
            if first_line:
                extra["last_line"] = first_line
        tracker.update(
            worker_id,
            status=result["status"],
            finished_at=time.time(),
            steps=int(parsed.get("steps") or 0),
            tokens=parsed.get("tokens") or _empty_tokens(),
            session_id=parsed.get("session_id"),
            **extra,
        )
        if result["status"] != "ok":
            _notify_failure(worker_id, result["status"], result.get("error"))
        return result

    except Exception as exc:  # noqa: BLE001 - surface any worker failure as data
        message = f"{type(exc).__name__}: {exc}"
        live: dict = {}
        acc = locals().get("accumulator")
        if acc is not None:
            try:
                live = acc.snapshot()
            except Exception:  # noqa: BLE001 - best-effort counters only
                live = {}
        tracker.update(
            worker_id,
            status="error",
            finished_at=time.time(),
            error=message,
            last_line=message[:100],
            steps=int(live.get("steps") or 0),
            tokens=live.get("tokens") or _empty_tokens(),
            session_id=live.get("session_id"),
        )
        _notify_failure(worker_id, "error", message)
        result["error"] = message
        result["duration_seconds"] = round(time.time() - started_at, 1)
        if proc is not None:
            if proc.poll() is None:
                _terminate_process_group(proc, kill_grace)
            _unregister_proc(proc)
        return result


def _write_log(log_path: Path, stdout_text: str, stderr_text: str) -> None:
    log_path.parent.mkdir(parents=True, exist_ok=True)
    log_path.write_text(
        f"=== STDOUT ===\n{stdout_text}\n\n=== STDERR ===\n{stderr_text}\n"
    )


# --------------------------------------------------------------------------- #
# Optional post-run verification command
# --------------------------------------------------------------------------- #
def run_verify(cwd: str, command: str, timeout: int, max_time: int = 0) -> dict:
    """Run the verification command with the worker idle/cap timeout model."""
    started_at = time.time()
    try:
        proc = subprocess.Popen(
            command,
            shell=True,
            cwd=cwd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
            start_new_session=True,
        )
    except OSError as exc:
        return {
            "command": command,
            "ok": False,
            "returncode": -1,
            "duration_seconds": round(time.time() - started_at, 1),
            "output_tail": f"{type(exc).__name__}: {exc}",
            "timed_out": False,
        }

    _register_proc(proc)
    output: list[str] = []
    last_output_at = [time.monotonic()]
    lock = threading.Lock()

    def _reader(stream):
        for line in stream:
            last_output_at[0] = time.monotonic()
            with lock:
                output.append(line)

    readers = [
        threading.Thread(target=_reader, args=(proc.stdout,), daemon=True),
        threading.Thread(target=_reader, args=(proc.stderr,), daemon=True),
    ]
    for thread in readers:
        thread.start()

    timed_out = False
    limit_kind = "idle"
    started_mono = time.monotonic()
    hard_deadline = started_mono + max_time if max_time > 0 else None
    while True:
        now = time.monotonic()
        if hard_deadline is not None and now >= hard_deadline:
            timed_out = True
            limit_kind = "max"
            _kill_process_group(proc)
            break
        if timeout > 0 and (now - last_output_at[0]) >= timeout:
            timed_out = True
            limit_kind = "idle"
            _kill_process_group(proc)
            break
        next_check = now + 0.25
        if hard_deadline is not None:
            next_check = min(next_check, hard_deadline)
        if timeout > 0:
            next_check = min(next_check, last_output_at[0] + timeout)
        try:
            proc.wait(timeout=max(0.01, next_check - now))
            break
        except subprocess.TimeoutExpired:
            continue
    if timed_out:
        proc.wait()
    for thread in readers:
        thread.join(timeout=2)
    for stream in (proc.stdout, proc.stderr):
        try:
            if stream is not None:
                stream.close()
        except OSError:
            pass
    _unregister_proc(proc)

    text = ANSI_RE.sub("", "".join(output)).strip()
    duration = round(time.time() - started_at, 1)
    if timed_out:
        reason = (
            f"Exceeded max time {max_time}s"
            if limit_kind == "max"
            else f"Timed out after {timeout}s idle"
        )
        return {
            "command": command,
            "ok": False,
            "returncode": -1,
            "duration_seconds": duration,
            "output_tail": f"{reason}\n{text[-1200:]}",
            "timed_out": True,
        }
    return {
        "command": command,
        "ok": proc.returncode == 0,
        "returncode": proc.returncode,
        "duration_seconds": duration,
        "output_tail": text[-1500:],
        "timed_out": False,
    }


# --------------------------------------------------------------------------- #
# Digest
# --------------------------------------------------------------------------- #
def _format_file(entry: dict) -> str:
    added = "-" if entry.get("added") is None else f"+{entry['added']}"
    removed = "-" if entry.get("removed") is None else f"-{entry['removed']}"
    return f"{entry['path']} ({added}/{removed})"


def _format_files(entries: list[dict], limit: int = MAX_FILES_PER_WORKER) -> str:
    parts = [_format_file(entry) for entry in entries[:limit]]
    if len(entries) > limit:
        parts.append(f"+{len(entries) - limit} more")
    return ", ".join(parts)


def _summary_text_lines(worker: dict) -> tuple[list[str], bool]:
    """Return compact digest lines for a worker's final answer.

    Read-only workers keep up to six lines because their answer is the
    deliverable. Editing workers keep one line: status plus changed files is
    normally enough, and the full text is still in results.json.
    """
    text = (worker.get("summary") or "").strip()
    if not text:
        return [], False
    text = re.sub(
        r"^\s*##\s+Result\b[ \t]*\n?", "", text, count=1, flags=re.IGNORECASE
    ).strip()
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    if not lines:
        return [], False
    if len(lines) > 1:
        filtered = [
            line
            for line in lines
            if not line.lower().startswith(("files changed:", "files:"))
        ]
        if filtered:
            lines = filtered

    read_only = not worker.get("files_changed")
    if read_only:
        truncated = len(lines) > 6
        lines = lines[:6]
        if truncated:
            lines[-1] = lines[-1][:199].rstrip() + "…"
        return [line[:200] for line in lines], True

    first = lines[0]
    if len(first) > 220:
        first = first[:219].rstrip() + "…"
    return [first], False


def print_summary(meta: dict, max_digest_chars: int = DEFAULT_MAX_DIGEST_CHARS) -> None:
    workers = meta["workers"]
    counts = Counter(worker["status"] for worker in workers)
    label = "worker" if len(workers) == 1 else "workers"
    parts = [f"{len(workers)} {label}"]
    for status in ("ok", "warning", "skipped", "error", "timeout", "stalled"):
        if counts[status]:
            parts.append(f"{counts[status]} {status}")

    entries: list[tuple[str, str]] = []

    def add(kind: str, line: str = "") -> None:
        entries.append((kind, line))

    add("base", f"swarm {meta['run_id']}  {'  '.join(parts)}  {meta['duration_seconds']}s")
    plan = meta.get("plan")
    if plan:
        plan_summary = " ".join(str(plan.get("summary") or "").split())
        if not plan_summary:
            plan_summary = f"{len(plan.get('tasks') or [])} planned tasks"
        add("base", f"plan: {plan_summary[:200]}")
    add("base", "")

    for worker in workers:
        changed = _format_files(worker["files_changed"])
        if not changed:
            if worker["worktree"]:
                changed = "worktree"
            elif worker["status"] == "ok":
                changed = "report"
            else:
                changed = "-"
        add(
            "base",
            f"{worker['id']:<20} {worker['status']:<8} "
            f"{_short_model(worker['model']):<22} "
            f"{worker['duration_seconds']:6.1f}s  {changed}",
        )
        if worker["status"] in ("error", "timeout", "stalled", "warning", "skipped") and worker.get("error"):
            for line in worker["error"].splitlines()[:4]:
                add("base", f"  ! {line[:180]}")
        elif worker["status"] == "ok":
            summary_lines, _ = _summary_text_lines(worker)
            for line in summary_lines:
                add("summary", f"  {line}")
        if (
            worker["status"] in ("warning", "timeout", "stalled")
            and worker.get("summary")
        ):
            stripped = _strip_result_header(worker.get("summary") or "")
            partial_lines = [
                line.strip() for line in stripped.splitlines() if line.strip()
            ]
            if partial_lines:
                first = partial_lines[0]
                add("base", f"  ! Partial: {first[:140]}")
        failure = (worker.get("tool_failures") or [None])[-1]
        if failure and worker["status"] in ("error", "timeout") and not worker.get(
            "error"
        ):
            add(
                "base",
                f"  ! {failure.get('tool')} exit {failure.get('exit')}: "
                f"{(failure.get('error') or '')[:140]}",
            )

    git = meta.get("git") or {}
    if not git.get("available"):
        add("base", "\ngit: not a repository (scope check skipped)")
    elif git.get("out_of_scope"):
        out_of_scope = git["out_of_scope"]
        add("base", "\nout-of-scope changes:")
        for entry in out_of_scope[:MAX_SCOPE_ENTRIES]:
            add("base", f"  {_format_file(entry)}")
        if len(out_of_scope) > MAX_SCOPE_ENTRIES:
            add("base", f"  … and {len(out_of_scope) - MAX_SCOPE_ENTRIES} more")
    if git.get("unattributed_changes"):
        unattributed = git["unattributed_changes"]
        add("base", "\nchanged files (no task declared a scope):")
        for entry in unattributed[:MAX_SCOPE_ENTRIES]:
            add("base", f"  {_format_file(entry)}")
        if len(unattributed) > MAX_SCOPE_ENTRIES:
            add("base", f"  … and {len(unattributed) - MAX_SCOPE_ENTRIES} more")
    auto_worktree = meta.get("auto_worktree") or []
    if auto_worktree:
        add("base", f"\nauto-worktree: {', '.join(auto_worktree)} (overlapping scopes)")
    new_worktrees = git.get("new_worktrees") or []
    for worktree in new_worktrees[:MAX_WORKTREE_ENTRIES]:
        branch = f" branch={worktree['branch']}" if worktree.get("branch") else ""
        add("base", f"\nnew worktree: {worktree['path']}{branch}")
    if len(new_worktrees) > MAX_WORKTREE_ENTRIES:
        add("base", f"\n… and {len(new_worktrees) - MAX_WORKTREE_ENTRIES} more worktrees")

    verify = meta.get("verify")
    if verify:
        if verify.get("skipped"):
            add("base", f"\nverify: skipped ({verify.get('reason') or 'worker failed'})")
        else:
            state = "ok" if verify["ok"] else "FAILED"
            add(
                "base",
                f"\nverify: {state} (exit {verify['returncode']}, "
                f"{verify['duration_seconds']}s) `{verify['command']}`",
            )
            if not verify["ok"] and verify.get("output_tail"):
                for line in verify["output_tail"].splitlines()[-5:]:
                    add("base", f"  ! {line[:180]}")

    holdout = meta.get("holdout_verify")
    if holdout:
        if holdout.get("skipped"):
            add("base", f"\nholdout: skipped ({holdout.get('reason') or 'verify failed'})")
        else:
            state = "ok" if holdout["ok"] else "FAILED"
            add(
                "base",
                f"\nholdout: {state} (exit {holdout['returncode']}, "
                f"{holdout['duration_seconds']}s) `{holdout['command']}`",
            )
            if not holdout["ok"] and holdout.get("output_tail"):
                for line in holdout["output_tail"].splitlines()[-5:]:
                    add("base", f"  ! {line[:180]}")

    merges = meta.get("merges") or []
    for merge in merges[:MAX_WORKTREE_ENTRIES]:
        label = merge.get("branch") or merge.get("path") or "worktree"
        if merge.get("ok"):
            suffix = " (conflict resolved)" if merge.get("resolved") else ""
            add("base", f"merge: ok {label}{suffix}")
        else:
            add("base", f"merge: FAILED {label} — {str(merge.get('error') or '')[:140]}")

    policy = meta.get("policy") or {}
    imm_violations = policy.get("immutable_violations") or []
    if imm_violations:
        add("base", "\nIMMUTABLE VIOLATION:")
        for path in imm_violations[:MAX_SCOPE_ENTRIES]:
            add("base", f"  ! {path}")
    guarded_blocked = policy.get("guarded_blocked") or []
    guarded_touched = policy.get("guarded_touched") or []
    if guarded_blocked:
        add("base", "\nGUARDED PATHS BLOCKED (requires Head of Factory approval):")
        for path in guarded_blocked[:MAX_SCOPE_ENTRIES]:
            add("base", f"  ! {path}")
    elif guarded_touched:
        add("base", "\nGUARDED PATHS (requires Head of Factory review):")
        for path in guarded_touched[:MAX_SCOPE_ENTRIES]:
            add("base", f"  * {path}")

    budget = meta.get("budget_exceeded")
    if budget:
        add(
            "base",
            f"\nbudget: EXCEEDED ({budget.get('kind')}: "
            f"{budget.get('actual')} > {budget.get('limit')})",
        )

    review = meta.get("review")
    if review:
        if review.get("skipped"):
            add("base", f"\nreview: skipped ({review.get('reason') or 'worker failed'})")
        elif review.get("status") != "ok":
            add("base", f"\nreview: FAILED ({review.get('status')})")
            for line in str(review.get("error") or "").splitlines()[:3]:
                add("base", f"  ! {line[:180]}")
        else:
            verdict = review.get("verdict") or "UNKNOWN"
            add(
                "base",
                f"\nreview: {verdict} ({review.get('duration_seconds')}s)",
            )
            if verdict != "PASS":
                issues = [
                    line
                    for line in _summary_lines(review)
                    if not re.match(
                        r"^\s*(?:VERDICT\s*:\s*)?(PASS|FAIL)\b",
                        line,
                        re.IGNORECASE,
                    )
                ]
                for line in issues[:5]:
                    add("base", f"  ! {line[:180]}")

    triage = meta.get("triage")
    if triage:
        diagnosis = triage.get("diagnosis") or {}
        diag_lines = _summary_lines(diagnosis)
        if diagnosis and diagnosis.get("status") not in ("ok", "warning"):
            add("base", f"\ntriage: FAILED ({diagnosis.get('status')})")
            for line in str(diagnosis.get("error") or "").splitlines()[:3]:
                add("base", f"  ! {line[:180]}")
        elif diag_lines:
            add("base", f"\ntriage: {diag_lines[0][:200]}")
        fix = triage.get("fix")
        if fix:
            suffix = " recovered" if triage.get("recovered") else ""
            add(
                "base",
                f"triage-fix: {fix.get('status')} "
                f"({fix.get('duration_seconds')}s){suffix}",
            )
            if fix.get("status") != "ok" and fix.get("error"):
                for line in str(fix["error"]).splitlines()[:3]:
                    add("base", f"  ! {line[:180]}")
        if not triage.get("recovered"):
            for line in diag_lines[1:5]:
                add("base", f"  ! {line[:180]}")

    repairs = meta.get("repairs") or []
    for repair in repairs[:4]:
        bits = []
        if repair.get("retried"):
            bits.append("retried " + ", ".join(repair["retried"]))
        if repair.get("repair_worker"):
            bits.append(str(repair["repair_worker"]))
        if repair.get("verify_ok") is not None:
            bits.append("verify " + ("ok" if repair["verify_ok"] else "FAILED"))
        if bits:
            add("base", f"repair {repair['round']}: " + "; ".join(bits))
        for budget in repair.get("budgets") or []:
            add("base", f"  timeout: {budget}")

    verify_history = meta.get("verify_history") or []
    if len(verify_history) > 1:
        states = []
        for attempt in verify_history:
            if attempt.get("skipped"):
                states.append("skipped")
            else:
                states.append("ok" if attempt.get("ok") else "FAILED")
        add("base", f"verify attempts: {' → '.join(states)}")

    add("base", f"\nresults: {meta['results_file']}")
    add("base", f"logs:    {meta['log_dir']}")

    def length() -> int:
        return sum(len(line) + 1 for _, line in entries)

    if max_digest_chars > 0 and length() > max_digest_chars:
        trimmed = False
        for index in range(len(entries) - 1, -1, -1):
            if entries[index][0] != "summary":
                continue
            entries.pop(index)
            trimmed = True
            if length() <= max_digest_chars:
                break
        note = "  … summaries trimmed to fit the digest limit"
        if trimmed and length() + len(note) + 1 <= max_digest_chars:
            entries.append(("base", note))
        if length() > max_digest_chars:
            text = "\n".join(line for _, line in entries)
            text = text[:max_digest_chars].rstrip()
            text += "\n… [digest truncated; see results.json]"
            print(text)
            return

    print("\n".join(line for _, line in entries))


# --------------------------------------------------------------------------- #
# Main
# --------------------------------------------------------------------------- #
def _detect_root() -> str | None:
    output = _git(os.getcwd(), "rev-parse", "--show-toplevel")
    return output.strip() if output else None


def _opencode_service_running() -> bool:
    """True when the background OpenCode service can serve worker sessions."""
    try:
        proc = subprocess.run(
            ["opencode", "service", "status"],
            capture_output=True,
            text=True,
            errors="replace",
            timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired):
        return False
    return proc.returncode == 0 and bool(proc.stdout.strip())


def _read_tasks_text(path: str) -> str:
    if path != "-":
        return Path(path).read_text()
    if sys.stdin is None or sys.stdin.isatty():
        raise OSError("stdin is a terminal; pipe or redirect the tasks JSON")
    return sys.stdin.read()


def _verify_skip_reason(results: list[dict], verify_always: bool) -> str | None:
    if verify_always:
        return None
    failed = [
        worker["id"]
        for worker in results
        if worker.get("status") in FAILED_STATUSES
    ]
    if not failed:
        return None
    return f"worker(s) failed: {', '.join(failed)}"


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Run parallel OpenCode swarm workers and print a compact digest."
    )
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument(
        "--tasks-file",
        help="Path to a JSON array of tasks, or - to read the array from stdin",
    )
    source.add_argument(
        "--plan",
        metavar="TEXT",
        help="Requirement text; a read-only planner worker generates tasks and a verify command",
    )
    source.add_argument(
        "--plan-file",
        metavar="PATH",
        help="Path to a requirement text file for --plan, or - to read it from stdin",
    )
    parser.add_argument(
        "--planner-model",
        default=DEFAULT_PLANNER_MODEL,
        help="Model for the requirement-driven planner worker",
    )
    parser.add_argument(
        "--planner-timeout",
        type=int,
        default=DEFAULT_PLANNER_TIMEOUT,
        help="Idle timeout in seconds for the planner worker",
    )
    parser.add_argument(
        "--model",
        default=DEFAULT_MODEL,
        help="Default OpenCode model ID (provider/model#variant)",
    )
    parser.add_argument(
        "--max-workers",
        type=int,
        default=0,
        help="Max concurrent workers (0 = one per task)",
    )
    parser.add_argument(
        "--timeout",
        type=int,
        default=DEFAULT_TIMEOUT,
        help="Per-worker idle timeout in seconds; killed after N seconds without a new event (0 disables)",
    )
    parser.add_argument(
        "--max-time",
        type=int,
        default=DEFAULT_MAX_TIME,
        help="Absolute per-worker time cap in seconds (0 disables)",
    )
    parser.add_argument(
        "--retry-timeout-factor",
        type=float,
        default=DEFAULT_RETRY_TIMEOUT_FACTOR,
        help="Multiply a failed worker's timeout and max time per retry attempt",
    )
    parser.add_argument(
        "--max-output-chars",
        type=int,
        default=1200,
        help="Max chars of each worker's final answer in results (0 = unlimited)",
    )
    parser.add_argument(
        "--max-digest-chars",
        type=int,
        default=DEFAULT_MAX_DIGEST_CHARS,
        help="Cap the printed digest (0 = unlimited)",
    )
    parser.add_argument(
        "--log-dir", default=DEFAULT_LOG_DIR, help="Base directory for per-run logs"
    )
    parser.add_argument(
        "--state-file",
        default=os.environ.get("SWARM_STATE_FILE", DEFAULT_STATE_FILE),
        help="Live progress state file",
    )
    parser.add_argument(
        "--output",
        choices=("summary", "json"),
        default="summary",
        help="stdout format: compact digest (default) or compact results JSON",
    )
    parser.add_argument(
        "--no-report-contract",
        dest="report_contract",
        action="store_false",
        help="Do not append the compact '## Result' instruction to worker prompts",
    )
    parser.add_argument(
        "--standalone",
        action="store_true",
        help="Give every worker its own private OpenCode server (isolation; slower boot)",
    )
    parser.add_argument(
        "--shared-server",
        action="store_true",
        help="Force reuse of the background OpenCode service instead of auto-detecting it",
    )
    parser.add_argument(
        "--stream",
        action="store_true",
        help="Use plain streamed output instead of --format json",
    )
    parser.add_argument(
        "--verify",
        metavar="COMMAND",
        help="Run one integration command after all workers and fold it into the digest",
    )
    parser.add_argument(
        "--verify-timeout",
        type=int,
        default=600,
        help="Verification idle timeout in seconds; killed after N seconds without output (0 disables)",
    )
    parser.add_argument(
        "--verify-max-time",
        type=int,
        default=0,
        help="Absolute cap for the verification command in seconds (0 disables)",
    )
    parser.add_argument(
        "--verify-always",
        action="store_true",
        help="Run --verify even when a worker errored or timed out",
    )
    parser.add_argument(
        "--repair-rounds",
        type=int,
        default=1,
        help="Retry failed workers and repair a failed --verify (0 disables)",
    )
    parser.add_argument(
        "--repair-model",
        default=DEFAULT_REPAIR_MODEL,
        help="Model for the worker that repairs a failed --verify",
    )
    parser.add_argument(
        "--repair-timeout",
        type=int,
        default=DEFAULT_REPAIR_TIMEOUT,
        help="Timeout in seconds for a --verify repair worker",
    )
    parser.add_argument(
        "--review",
        action="store_true",
        help="Run one read-only reviewer worker on the final diff against --review-brief",
    )
    parser.add_argument(
        "--review-brief",
        help="Original request / acceptance criteria checked by the reviewer",
    )
    parser.add_argument(
        "--review-brief-file",
        help="Path to a file containing the reviewer brief",
    )
    parser.add_argument(
        "--review-model",
        default=DEFAULT_REVIEW_MODEL,
        help="Model for the read-only review worker",
    )
    parser.add_argument(
        "--review-timeout",
        type=int,
        default=DEFAULT_REVIEW_TIMEOUT,
        help="Idle timeout in seconds for the review worker",
    )
    triage_group = parser.add_mutually_exclusive_group()
    triage_group.add_argument(
        "--triage",
        dest="triage",
        action="store_true",
        default=True,
        help="After retries/review, run one read-only triage + bounded fix worker (default)",
    )
    triage_group.add_argument(
        "--no-triage",
        dest="triage",
        action="store_false",
        help="Disable the automatic triage + fix recovery round",
    )
    parser.add_argument(
        "--triage-model",
        default=DEFAULT_TRIAGE_MODEL,
        help="Model for the read-only triage worker",
    )
    parser.add_argument(
        "--triage-timeout",
        type=int,
        default=DEFAULT_TRIAGE_TIMEOUT,
        help="Idle timeout in seconds for the triage worker",
    )
    parser.add_argument(
        "--stall-timeout",
        type=int,
        default=0,
        help="Kill a worker after N seconds without output (0 disables)",
    )
    parser.add_argument(
        "--worktree-on-overlap",
        action="store_true",
        help="Give overlapping write scopes their own git worktree",
    )
    parser.add_argument(
        "--no-sibling-briefs",
        dest="sibling_briefs",
        action="store_false",
        help="Do not inject the sibling ownership block into worker prompts",
    )
    parser.add_argument("--repo", help="Repository root for the scope check")
    parser.add_argument(
        "--no-git", action="store_true", help="Skip the pre/post git scope check"
    )
    parser.add_argument(
        "--profile",
        metavar="PATH",
        help="Path to a repo-local factory profile JSON (invariants, policies, budgets, checklist)",
    )
    parser.add_argument(
        "--pre-verify",
        metavar="COMMAND",
        help="Command run immediately before --verify (for example auto-formatting)",
    )
    parser.add_argument(
        "--holdout-verify",
        metavar="COMMAND",
        help="Black-box holdout verification command run after --verify passes",
    )
    parser.add_argument(
        "--holdout-patch",
        metavar="PATH",
        help="Optional patch applied only while running --holdout-verify and always reverted",
    )
    parser.add_argument(
        "--auto-merge",
        action="store_true",
        help="Commit and merge newly created wave worktrees back into the repo before the next wave",
    )
    parser.add_argument(
        "--immutable-path",
        action="append",
        default=[],
        help="Repo-relative path workers must never modify (repeatable)",
    )
    parser.add_argument(
        "--guarded-path",
        action="append",
        default=[],
        help="Repo-relative path requiring Head of Factory review/approval (repeatable)",
    )
    parser.add_argument(
        "--allow-guarded",
        action="store_true",
        help="Allow changes to guarded paths (still flagged requires_head_review)",
    )
    parser.add_argument(
        "--review-checklist-file",
        metavar="PATH",
        help="Path to a newline-delimited checklist injected into the review prompt",
    )
    parser.add_argument(
        "--max-total-tokens",
        type=int,
        default=None,
        help="Stop launching further workers/rounds once cumulative tokens exceed N (0 = unlimited)",
    )
    parser.add_argument(
        "--max-run-seconds",
        type=int,
        default=None,
        help="Stop launching further workers/rounds once wall time exceeds N seconds (0 = unlimited)",
    )
    args = parser.parse_args()

    # Load optional factory profile and merge defaults (CLI flags win).
    profile: dict = {}
    if args.profile:
        try:
            profile = load_profile(args.profile)
        except (OSError, json.JSONDecodeError, ValueError) as exc:
            print(f"Error: cannot load profile '{args.profile}': {exc}", file=sys.stderr)
            sys.exit(2)

    budgets = profile.get("budgets") if isinstance(profile.get("budgets"), dict) else {}
    invariants: list[str] = [
        str(item) for item in (profile.get("invariants") or []) if str(item).strip()
    ]
    immutable_paths: list[str] = list(profile.get("immutable_paths") or []) + list(
        args.immutable_path or []
    )
    guarded_paths: list[str] = list(profile.get("guarded_paths") or []) + list(
        args.guarded_path or []
    )
    review_checklist: list[str] = [
        str(item) for item in (profile.get("review_checklist") or []) if str(item).strip()
    ]
    if args.review_checklist_file:
        try:
            lines = Path(args.review_checklist_file).read_text().splitlines()
        except OSError as exc:
            print(
                f"Error: cannot read review checklist file: {exc}", file=sys.stderr
            )
            sys.exit(2)
        review_checklist.extend(
            line.lstrip("-* ").strip()
            for line in lines
            if line.strip() and not line.strip().startswith("#")
        )

    review_strict = bool(profile.get("review_strict"))

    def _cli_flag_set(flag: str) -> bool:
        return any(arg == flag or arg.startswith(f"{flag}=") for arg in sys.argv[1:])

    if not _cli_flag_set("--model") and profile.get("default_model"):
        args.model = str(profile["default_model"])
    if not _cli_flag_set("--max-workers") and budgets.get("max_workers") is not None:
        args.max_workers = _as_int(budgets.get("max_workers"), args.max_workers)
    if not _cli_flag_set("--timeout") and budgets.get("worker_timeout") is not None:
        args.timeout = _as_int(budgets.get("worker_timeout"), args.timeout)
    if not _cli_flag_set("--max-time") and budgets.get("worker_max_time") is not None:
        args.max_time = _as_int(budgets.get("worker_max_time"), args.max_time)
    if (
        not _cli_flag_set("--verify-timeout")
        and budgets.get("verify_timeout") is not None
    ):
        args.verify_timeout = _as_int(
            budgets.get("verify_timeout"), args.verify_timeout
        )
    if not _cli_flag_set("--repair-rounds") and budgets.get("repair_rounds") is not None:
        args.repair_rounds = _as_int(budgets.get("repair_rounds"), args.repair_rounds)

    pre_verify_cmd = args.pre_verify or (
        str(profile["pre_verify"]).strip() if profile.get("pre_verify") else None
    )
    max_total_tokens = (
        max(0, args.max_total_tokens)
        if args.max_total_tokens is not None
        else max(0, _as_int(budgets.get("max_total_tokens"), 0))
    )
    max_run_seconds = (
        max(0, args.max_run_seconds)
        if args.max_run_seconds is not None
        else max(0, _as_int(budgets.get("max_run_seconds"), 0))
    )

    requirement = None
    if args.plan is not None:
        requirement = args.plan
    elif args.plan_file is not None:
        try:
            if args.plan_file == "-":
                if sys.stdin is None or sys.stdin.isatty():
                    raise OSError(
                        "stdin is a terminal; pipe or redirect the requirement text"
                    )
                requirement = sys.stdin.read()
            else:
                requirement = Path(args.plan_file).read_text()
        except OSError as exc:
            print(f"Error: cannot read plan file: {exc}", file=sys.stderr)
            sys.exit(2)
    if requirement is not None and not requirement.strip():
        print("Error: plan requirement is empty.", file=sys.stderr)
        sys.exit(2)

    review_brief = None
    if args.review:
        if args.review_brief and args.review_brief_file:
            print(
                "Error: use only one of --review-brief and --review-brief-file.",
                file=sys.stderr,
            )
            sys.exit(2)
        if args.review_brief_file:
            try:
                review_brief = Path(args.review_brief_file).read_text()
            except OSError as exc:
                print(f"Error: cannot read review brief file: {exc}", file=sys.stderr)
                sys.exit(2)
        elif args.review_brief:
            review_brief = args.review_brief
        elif requirement is not None:
            review_brief = requirement
        else:
            print(
                "Error: --review requires --review-brief, --review-brief-file, or --plan.",
                file=sys.stderr,
            )
            sys.exit(2)
        review_brief = (review_brief or "").strip()
        if not review_brief:
            print("Error: review brief is empty.", file=sys.stderr)
            sys.exit(2)

    repo = args.repo or _detect_root()
    run_id = f"{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}"
    log_dir = Path(args.log_dir) / run_id
    log_dir.mkdir(parents=True, exist_ok=True)

    if args.standalone:
        standalone = True
    elif args.shared_server:
        standalone = False
    else:
        standalone = not _opencode_service_running()
    server_mode = "standalone" if standalone else "shared"
    use_json = not args.stream
    started_at = time.time()
    before = None if args.no_git else git_snapshot(repo)
    tracker = None
    plan_meta = None
    token_records: list[dict] = []
    budget_exceeded: dict | None = None

    def current_budget_breach() -> dict | None:
        nonlocal budget_exceeded
        if budget_exceeded is None:
            budget_exceeded = check_budget(
                sum_tokens(token_records), started_at, max_total_tokens, max_run_seconds
            )
        return budget_exceeded

    if requirement is not None:
        plan_path = log_dir / "planned_tasks.json"
        plan_task = build_planner_task(
            requirement,
            plan_path,
            repo,
            args.planner_model,
            args.planner_timeout,
            _aux_max_time(args.planner_timeout, args.max_time),
            invariants=invariants,
        )
        tracker = StateTracker(
            [plan_task], args.model, args.state_file, run_id, log_dir,
            default_timeout=args.timeout,
            default_max_time=args.max_time,
            registry_file=registry_state_file(run_id),
        )
        plan_result = run_worker(
            plan_task,
            args.model,
            args.timeout,
            args.max_time,
            args.max_output_chars,
            log_dir,
            tracker,
            use_json,
            args.report_contract,
            standalone,
            args.stall_timeout,
            "plan",
            "swarm:plan",
        )
        token_records.append(plan_result)
        if plan_result.get("status") != "ok":
            print(
                f"Error: planner failed ({plan_result.get('status')}): "
                f"{plan_result.get('error') or ''} log={plan_result.get('log_file')}",
                file=sys.stderr,
            )
            tracker.finish()
            sys.exit(2)
        try:
            plan = load_plan_file(plan_path)
        except ValueError as exc:
            print(
                f"Error: {exc} (planner log: {plan_result.get('log_file')})",
                file=sys.stderr,
            )
            tracker.finish()
            sys.exit(2)
        if not args.verify and plan.get("verify"):
            args.verify = plan["verify"]
        plan_meta = {
            "summary": plan.get("summary") or "",
            "verify": plan.get("verify"),
            "tasks": len(plan["tasks"]),
            "model": plan_task["model"],
            "status": plan_result.get("status"),
            "duration_seconds": plan_result.get("duration_seconds"),
            "log_file": plan_result.get("log_file"),
        }
        raw_tasks = plan["tasks"]
        task_label = "plan tasks"
    else:
        try:
            raw_tasks = json.loads(_read_tasks_text(args.tasks_file))
        except (OSError, json.JSONDecodeError) as exc:
            print(f"Error: cannot read tasks file: {exc}", file=sys.stderr)
            sys.exit(2)
        task_label = "tasks file"

    try:
        tasks = validate_tasks(raw_tasks, label=task_label)
        waves = compute_waves(tasks)
    except ValueError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        if tracker is not None:
            tracker.finish()
        sys.exit(2)

    auto_worktree: list[str] = []
    if args.worktree_on_overlap:
        for wave in waves:
            conflicts = overlapping_tasks(wave, repo)
            for task in wave:
                if task["id"] in conflicts and not task.get("worktree"):
                    task["worktree"] = True
                    auto_worktree.append(task["id"])

    if plan_meta is not None:
        # The planner itself is recorded as worker id "plan"; keep generated
        # task ids from colliding with that row and log file.
        taken = {task["id"] for task in tasks}
        for task in tasks:
            if task["id"] == "plan":
                new_id = "planned-task"
                suffix = 2
                while new_id in taken:
                    new_id = f"planned-task-{suffix}"
                    suffix += 1
                task["id"] = new_id
                taken.add(new_id)

    if invariants:
        for task in tasks:
            task["_invariants"] = list(invariants)

    if args.sibling_briefs:
        for task in tasks:
            task["_brief"] = build_sibling_brief(tasks, task["id"])

    if tracker is None:
        tracker = StateTracker(
            tasks, args.model, args.state_file, run_id, log_dir,
            default_timeout=args.timeout,
            default_max_time=args.max_time,
            registry_file=registry_state_file(run_id),
        )
    else:
        for task in tasks:
            tracker.add_worker(task, args.model, args.timeout, args.max_time)

    max_workers = args.max_workers if args.max_workers > 0 else len(tasks)

    def run_batch(batch: list[dict]) -> list[dict]:
        if not batch:
            return []
        limit = args.max_workers if args.max_workers > 0 else len(batch)
        with concurrent.futures.ThreadPoolExecutor(max_workers=limit) as pool:
            futures = [
                pool.submit(
                    run_worker,
                    task,
                    args.model,
                    args.timeout,
                    args.max_time,
                    args.max_output_chars,
                    log_dir,
                    tracker,
                    use_json,
                    args.report_contract,
                    standalone,
                    args.stall_timeout,
                    task.get("_log_name"),
                    task.get("_title"),
                )
                for task in batch
            ]
            batch_results = [future.result() for future in futures]
        token_records.extend(batch_results)
        return batch_results

    pre_verify_result: dict | None = None

    def run_verify_now(current_results: list[dict]) -> dict | None:
        nonlocal pre_verify_result
        if not args.verify:
            return None
        skip_reason = _verify_skip_reason(current_results, args.verify_always)
        if skip_reason:
            return {
                "command": args.verify,
                "ok": False,
                "returncode": None,
                "duration_seconds": 0.0,
                "output_tail": "",
                "skipped": True,
                "reason": skip_reason,
            }
        if pre_verify_cmd:
            pre_verify_result = run_verify(
                repo or os.getcwd(), pre_verify_cmd, 180, 0
            )
        return run_verify(
            repo or os.getcwd(), args.verify, args.verify_timeout, args.verify_max_time
        )

    def run_holdout_now(
        current_results: list[dict], verify_result: dict | None
    ) -> dict | None:
        if not args.holdout_verify:
            return None
        if verify_result and verify_result.get("skipped"):
            return {
                "command": args.holdout_verify,
                "ok": False,
                "returncode": None,
                "duration_seconds": 0.0,
                "output_tail": "",
                "skipped": True,
                "reason": verify_result.get("reason") or "verify skipped",
                "holdout": True,
            }
        if verify_result and not verify_result.get("ok"):
            return {
                "command": args.holdout_verify,
                "ok": False,
                "returncode": None,
                "duration_seconds": 0.0,
                "output_tail": "",
                "skipped": True,
                "reason": "verify failed",
                "holdout": True,
            }
        skip_reason = _verify_skip_reason(current_results, False)
        if skip_reason:
            return {
                "command": args.holdout_verify,
                "ok": False,
                "returncode": None,
                "duration_seconds": 0.0,
                "output_tail": "",
                "skipped": True,
                "reason": skip_reason,
                "holdout": True,
            }
        return run_holdout_check(
            repo or os.getcwd(),
            args.holdout_verify,
            args.holdout_patch,
            args.verify_timeout,
            args.verify_max_time,
        )

    def _skipped_worker_result(task: dict, reason: str) -> dict:
        tracker.update(
            task["id"],
            status="skipped",
            finished_at=time.time(),
            error=reason,
            last_line=reason[:100],
        )
        return {
            "id": task["id"],
            "order": task.get("_order", 0),
            "attempt": 0,
            "repair": False,
            "model": task.get("model", args.model),
            "worktree": task.get("worktree") or False,
            "status": "skipped",
            "returncode": None,
            "duration_seconds": 0.0,
            "timeout": 0,
            "max_time": 0,
            "last_activity": None,
            "idle_seconds": 0.0,
            "tokens": _empty_tokens(),
            "steps": 0,
            "stopped_cleanly": None,
            "finish_reason": None,
            "session_id": None,
            "summary": "",
            "result_found": None,
            "error": reason,
            "tool_failures": [],
            "log_file": None,
            "live_log_file": None,
            "files_changed": [],
        }

    def _locate_worktree_for_task(
        task: dict, before_wt: dict[str, dict], after_wt: dict[str, dict]
    ) -> str | None:
        wt_setting = task.get("worktree")
        if not wt_setting:
            return None
        new_wts = sorted(
            path
            for path in set(after_wt) - set(before_wt)
            if not _is_ticket_worktree(after_wt.get(path))
        )
        if isinstance(wt_setting, str):
            for path in new_wts:
                branch = str((after_wt.get(path) or {}).get("branch") or "")
                if wt_setting in path or wt_setting in branch:
                    return path
        if len(new_wts) == 1:
            return new_wts[0]
        return None

    results: list[dict] = []
    completed_by_id: dict[str, dict] = {}
    merges: list[dict] = []
    merge_tasks: list[dict] = []
    merged_task_ids: set[str] = set()

    def _spawn_merge_resolver(resolve_task: dict) -> dict:
        merge_tasks.append(resolve_task)
        tracker.add_worker(resolve_task, args.model, args.timeout, args.max_time)
        return run_batch([resolve_task])[0]

    for wave in waves:
        breach = current_budget_breach()
        if breach:
            reason = f"budget exceeded ({breach['kind']}: {breach['actual']} > {breach['limit']})"
            for task in wave:
                res = _skipped_worker_result(task, reason)
                results.append(res)
                completed_by_id[task["id"]] = res
            continue

        ready_batch: list[dict] = []
        for task in wave:
            raw_deps = [str(d).strip() for d in (task.get("depends_on") or []) if str(d).strip()]
            failed_deps = [
                dep
                for dep in raw_deps
                if (completed_by_id.get(dep) or {}).get("status")
                in (*FAILED_STATUSES, "skipped")
            ]
            if failed_deps:
                res = _skipped_worker_result(
                    task, f"upstream dependency failed: {', '.join(failed_deps)}"
                )
                results.append(res)
                completed_by_id[task["id"]] = res
                continue
            upstream_text = build_upstream_context(task, completed_by_id)
            if upstream_text:
                task["_upstream"] = upstream_text
            ready_batch.append(task)

        if not ready_batch:
            continue

        wave_before_snap = (
            git_snapshot(repo)
            if (args.auto_merge or any(t.get("verify") and t.get("worktree") for t in ready_batch))
            and not args.no_git
            else None
        )
        wave_results = run_batch(ready_batch)
        wave_after_snap = (
            git_snapshot(repo) if wave_before_snap is not None else None
        )

        # Per-task verify runs before merging the wave worktrees so broken code
        # stays out of downstream waves.
        for task, res in zip(ready_batch, wave_results):
            tv_cmd = str(task.get("verify") or "").strip()
            if res.get("status") == "ok" and tv_cmd:
                tv_cwd = task.get("cwd") or repo or os.getcwd()
                if wave_before_snap is not None and wave_after_snap is not None:
                    wt_path = _locate_worktree_for_task(
                        task,
                        wave_before_snap["worktrees"],
                        wave_after_snap["worktrees"],
                    )
                    if wt_path:
                        tv_cwd = wt_path
                tv = run_verify(
                    tv_cwd, tv_cmd, args.verify_timeout, args.verify_max_time
                )
                res["task_verify"] = tv
                if not tv["ok"]:
                    tail = (tv.get("output_tail") or "").splitlines()[-1:] or [""]
                    msg = f"task verify failed (exit {tv['returncode']}): {tail[0][:200]}"
                    res["status"] = "error"
                    res["error"] = msg
                    tracker.update(
                        res["id"], status="error", error=msg, last_line=msg[:100]
                    )
                    _notify_failure(res["id"], "error", msg)
            results.append(res)
            completed_by_id[res["id"]] = res

        if (
            args.auto_merge
            and not args.no_git
            and repo
            and wave_before_snap is not None
            and wave_after_snap is not None
        ):
            # The worktree list is repo-wide: with parallel factory tickets a
            # sibling ticket's worktree can appear mid-wave. Only merge worker
            # worktrees this wave asked for, never another ticket's.
            wave_uses_worktrees = any(task.get("worktree") for task in ready_batch)
            own_after = {
                path: info
                for path, info in wave_after_snap["worktrees"].items()
                if not _is_ticket_worktree(info)
            }
            new_wt = set(own_after) - set(wave_before_snap["worktrees"])
            if new_wt and wave_uses_worktrees:
                wave_merges = merge_wave_worktrees(
                    repo,
                    wave_before_snap["worktrees"],
                    own_after,
                    spawn_resolver=_spawn_merge_resolver,
                    resolve_model=args.repair_model,
                    resolve_timeout=args.repair_timeout,
                    resolve_max_time=_aux_max_time(args.repair_timeout, args.max_time),
                    invariants=invariants,
                )
                merges.extend(wave_merges)
                if all(m.get("ok") for m in wave_merges):
                    for task in ready_batch:
                        if task.get("worktree"):
                            merged_task_ids.add(task["id"])

    results.sort(key=lambda item: item["order"])

    by_task_id = {task["id"]: task for task in tasks}
    repair_tasks: list[dict] = []
    declared_before_repair = declared_files(tasks, repo)

    def repair_scope() -> list[str]:
        if args.no_git:
            return sorted(declared_before_repair)
        current = git_snapshot(repo)
        return changed_paths(before, current) or sorted(declared_before_repair)

    verify = run_verify_now(results)
    verify_history = [verify] if verify is not None else []
    holdout_verify = run_holdout_now(results, verify)
    repairs: list[dict] = []

    for round_number in range(1, max(0, args.repair_rounds) + 1):
        if current_budget_breach():
            break
        failed = [item for item in results if item.get("status") in FAILED_STATUSES]
        verify_failed = bool(
            verify and not verify.get("skipped") and not verify.get("ok")
        )
        holdout_failed = bool(
            holdout_verify
            and not holdout_verify.get("skipped")
            and not holdout_verify.get("ok")
        )
        if not failed and not verify_failed and not holdout_failed:
            break

        info = {
            "round": round_number,
            "retried": [],
            "repair_worker": None,
            "verify_ok": None,
            "budgets": [],
        }

        for previous in failed:
            if current_budget_breach():
                break
            original = by_task_id.get(previous["id"])
            if original is None:
                continue  # a repair worker failed; the next round handles it
            retry = dict(original)
            if previous["id"] in merged_task_ids:
                retry["worktree"] = False
            attempt = int(previous.get("attempt") or 1) + 1
            base_timeout, base_max_time = _effective_limits(
                original, args.timeout, args.max_time
            )
            retry["timeout"] = _escalated_timeout(
                base_timeout, args.retry_timeout_factor, attempt
            )
            retry["max_time"] = _escalated_timeout(
                base_max_time, args.retry_timeout_factor, attempt
            )
            budget = f"{retry['id']} {base_timeout}s→{retry['timeout']}s"
            if base_max_time > 0:
                budget += f" (cap {base_max_time}s→{retry['max_time']}s)"
            info["budgets"].append(budget)
            retry["prompt"] = _repair_prompt(original, previous)
            retry["_attempt"] = attempt
            retry["_log_name"] = f"{retry['id']}.retry{round_number}"
            retry["_title"] = f"swarm:{retry['id']}#retry{round_number}"
            retried = run_batch([retry])[0]
            tv_cmd = str(original.get("verify") or "").strip()
            if retried.get("status") == "ok" and tv_cmd:
                tv = run_verify(
                    original.get("cwd") or repo or os.getcwd(),
                    tv_cmd,
                    args.verify_timeout,
                    args.verify_max_time,
                )
                retried["task_verify"] = tv
                if not tv["ok"]:
                    tail = (tv.get("output_tail") or "").splitlines()[-1:] or [""]
                    msg = f"task verify failed (exit {tv['returncode']}): {tail[0][:200]}"
                    retried["status"] = "error"
                    retried["error"] = msg
                    tracker.update(
                        retried["id"], status="error", error=msg, last_line=msg[:100]
                    )
                    _notify_failure(retried["id"], "error", msg)
            # Keep the original slot and order so the digest stays stable.
            results[results.index(previous)] = retried
            info["retried"].append(retry["id"])

        if info["retried"] and not current_budget_breach():
            verify = run_verify_now(results)
            if verify is not None:
                verify_history.append(verify)
            holdout_verify = run_holdout_now(results, verify)
            verify_failed = bool(
                verify and not verify.get("skipped") and not verify.get("ok")
            )
            holdout_failed = bool(
                holdout_verify
                and not holdout_verify.get("skipped")
                and not holdout_verify.get("ok")
            )

        failing_gate = None
        if verify_failed:
            failing_gate = verify
        elif holdout_failed:
            failing_gate = holdout_verify

        if failing_gate is not None and not current_budget_breach():
            repair_max_time = (
                0 if args.max_time <= 0 else max(args.repair_timeout, args.max_time)
            )
            repair_task = build_repair_task(
                round_number,
                failing_gate,
                results,
                repair_scope(),
                repo,
                args.repair_model,
                args.repair_timeout,
                repair_max_time,
                invariants=invariants,
            )
            repair_tasks.append(repair_task)
            tracker.add_worker(repair_task, args.model, args.timeout, args.max_time)
            pre_repair = None if args.no_git else git_snapshot(repo)
            repaired = run_batch([repair_task])[0]
            if pre_repair is not None and not args.no_git:
                # New files the repair worker created are in scope by definition.
                touched = changed_paths(pre_repair, git_snapshot(repo))
                if touched:
                    repair_task["scope"] = sorted(
                        set(repair_task.get("scope") or []) | set(touched)
                    )
            results.append(repaired)
            info["repair_worker"] = repair_task["id"]
            verify = run_verify_now(results)
            if verify is not None:
                verify_history.append(verify)
            holdout_verify = run_holdout_now(results, verify)

        if verify is not None and not verify.get("skipped"):
            info["verify_ok"] = bool(verify.get("ok"))
        repairs.append(info)

    review: dict | None = None
    review_count = 0
    triage: dict | None = None
    triage_tasks: list[dict] = []
    used_worker_ids = {task["id"] for task in tasks} | {
        worker["id"] for worker in results
    }
    if plan_meta is not None:
        used_worker_ids.add("plan")

    def snapshot_now():
        return None if args.no_git else git_snapshot(repo)

    def changed_now() -> list[str]:
        if before is None:
            return []
        return changed_paths(before, snapshot_now())

    def effective_results() -> list[dict]:
        fix = (triage or {}).get("fix")
        if fix and fix.get("status") == "ok":
            return [
                worker
                for worker in results
                if worker.get("status") not in (*FAILED_STATUSES, "skipped")
            ] + [fix]
        return results

    def run_review_once() -> dict | None:
        nonlocal review_count
        if not args.review:
            return None
        if current_budget_breach():
            return {"skipped": True, "reason": "budget exceeded"}
        review_count += 1
        review_base = "review" if review_count == 1 else f"review-{review_count}"
        review_id = _reserve_aux_id(review_base, used_worker_ids)
        effective = effective_results()
        skip_reason = review_skip_reason(effective, verify)
        if skip_reason:
            return {"skipped": True, "reason": skip_reason}
        if holdout_verify and not holdout_verify.get("skipped") and not holdout_verify.get("ok"):
            return {"skipped": True, "reason": "holdout verify failed"}
        review_task = build_review_task(
            review_id,
            review_brief or "",
            effective,
            changed_now(),
            verify,
            repo,
            args.review_model,
            args.review_timeout,
            _aux_max_time(args.review_timeout, args.max_time),
            review_checklist=review_checklist,
        )
        tracker.add_worker(review_task, args.model, args.timeout, args.max_time)
        reviewed = run_batch([review_task])[0]
        out = dict(reviewed)
        out["verdict"] = None
        if out.get("status") == "ok":
            verdict, items, missing = resolve_review_verdict(
                out.get("summary") or "", review_checklist, strict=review_strict
            )
            out["verdict"] = verdict
            out["review_items"] = items
            if missing:
                out["review_missing_items"] = missing
        return out

    review = run_review_once()

    def has_failures() -> bool:
        return bool(
            any(
                worker.get("status") in (*FAILED_STATUSES, "skipped")
                for worker in effective_results()
            )
            or (verify and not verify.get("skipped") and not verify.get("ok"))
            or (
                holdout_verify
                and not holdout_verify.get("skipped")
                and not holdout_verify.get("ok")
            )
            or any(not m.get("ok") for m in merges)
            or review_failed(review)
        )

    if args.triage and has_failures() and not current_budget_breach():
        triage_brief = review_brief or requirement or ""
        triage_id = _reserve_aux_id("triage", used_worker_ids)
        diag_verify = verify
        if (
            holdout_verify
            and not holdout_verify.get("skipped")
            and not holdout_verify.get("ok")
        ):
            diag_verify = holdout_verify
        diag_task = build_triage_task(
            triage_id,
            triage_brief,
            tasks,
            results,
            diag_verify,
            review,
            changed_now(),
            repo,
            args.triage_model,
            args.triage_timeout,
            _aux_max_time(args.triage_timeout, args.max_time),
        )
        tracker.add_worker(diag_task, args.model, args.timeout, args.max_time)
        diagnosis = run_batch([diag_task])[0]
        triage = {
            "diagnosis": diagnosis,
            "fix": None,
            "verify_ok": None,
            "recovered": False,
        }
        if (
            not current_budget_breach()
            and diagnosis.get("status") in ("ok", "warning")
            and _strip_result_header(diagnosis.get("summary") or "").strip()
        ):
            scope_before = repair_scope()
            changed_before_fix = changed_now() if not args.no_git else scope_before
            fix_id = _reserve_aux_id("triage-fix", used_worker_ids)
            fix_task = build_triage_fix_task(
                fix_id,
                triage_brief,
                tasks,
                results,
                diag_verify,
                review,
                diagnosis.get("summary") or "",
                changed_before_fix,
                scope_before,
                repo,
                args.repair_model,
                args.repair_timeout,
                _aux_max_time(args.repair_timeout, args.max_time),
                invariants=invariants,
            )
            tracker.add_worker(fix_task, args.model, args.timeout, args.max_time)
            pre_fix = snapshot_now()
            fix_result = run_batch([fix_task])[0]
            if pre_fix is not None and not args.no_git:
                touched = changed_paths(pre_fix, snapshot_now())
                if touched:
                    fix_task["scope"] = sorted(
                        set(fix_task.get("scope") or []) | set(touched)
                    )
            triage_tasks.append(fix_task)
            triage["fix"] = fix_result
            if args.verify:
                if pre_verify_cmd:
                    pre_verify_result = run_verify(
                        repo or os.getcwd(), pre_verify_cmd, 180, 0
                    )
                verify = run_verify(
                    repo or os.getcwd(),
                    args.verify,
                    args.verify_timeout,
                    args.verify_max_time,
                )
                verify_history.append(verify)
            holdout_verify = run_holdout_now([fix_result], verify)
            triage["verify_ok"] = (
                None
                if verify is None
                else bool(verify.get("ok") and not verify.get("skipped"))
            )
            if args.review and fix_result.get("status") == "ok" and not current_budget_breach():
                review = run_review_once()
            verify_ok_now = not (
                verify and not verify.get("skipped") and not verify.get("ok")
            )
            holdout_ok_now = not (
                holdout_verify
                and not holdout_verify.get("skipped")
                and not holdout_verify.get("ok")
            )
            triage["recovered"] = bool(
                fix_result.get("status") == "ok"
                and verify_ok_now
                and holdout_ok_now
                and not review_failed(review)
                and not any(not m.get("ok") for m in merges)
            )

    results.sort(key=lambda item: item["order"])
    all_tasks = tasks + repair_tasks + triage_tasks + merge_tasks
    after = None if args.no_git else git_snapshot(repo)
    changed = changed_paths(before, after)
    declared = declared_files(all_tasks, repo)
    scope_checked = bool(declared) and before is not None and after is not None

    out_of_scope: list[dict] = []
    unattributed: list[dict] = []
    by_id = {worker["id"]: worker for worker in results}
    after_status = (after or {}).get("status", {})
    after_numstat = (after or {}).get("numstat", {})
    for path in changed:
        counts = _file_line_counts(
            repo, path, after_status.get(path), after_numstat
        )
        owners = _owners_for(path, declared)
        entry = {
            "path": path,
            "added": counts[0],
            "removed": counts[1],
            "declared_by": owners,
        }
        if owners:
            for worker_id in owners:
                if worker_id in by_id:
                    by_id[worker_id]["files_changed"].append(entry)
        elif scope_checked:
            out_of_scope.append(entry)
        else:
            unattributed.append(entry)

    new_worktrees = []
    if before and after:
        for path in sorted(set(after["worktrees"]) - set(before["worktrees"])):
            info = after["worktrees"][path]
            new_worktrees.append(
                {"path": path, "branch": info.get("branch") if isinstance(info, dict) else None}
            )

    policy = check_path_policies(
        changed, immutable_paths, guarded_paths, allow_guarded=args.allow_guarded
    )
    total_tokens = sum_tokens(token_records)
    if budget_exceeded is None:
        budget_exceeded = check_budget(
            total_tokens, started_at, max_total_tokens, max_run_seconds
        )

    results_file = log_dir / "results.json"
    meta = {
        "run_id": run_id,
        "started_at": started_at,
        "duration_seconds": round(time.time() - started_at, 1),
        "model": args.model,
        "max_workers": max_workers,
        "server_mode": server_mode,
        "sibling_briefs": args.sibling_briefs,
        "stall_timeout": args.stall_timeout,
        "auto_worktree": auto_worktree,
        "merges": merges,
        "waves": [[task["id"] for task in wave] for wave in waves],
        "repairs": repairs,
        "pre_verify": pre_verify_result,
        "verify_history": verify_history,
        "holdout_verify": holdout_verify,
        "policy": policy,
        "total_tokens": total_tokens,
        "budget_exceeded": budget_exceeded,
        "plan": plan_meta,
        "review": review,
        "triage": triage,
        "repo": repo,
        "log_dir": str(log_dir),
        "results_file": str(results_file),
        "workers": results,
        "git": {
            "available": before is not None and after is not None,
            "scope_checked": scope_checked,
            "declared_files": sorted(declared),
            "changed_files": changed,
            "out_of_scope": out_of_scope,
            "unattributed_changes": unattributed,
            "new_worktrees": new_worktrees,
        },
        "verify": verify,
    }
    results_file.write_text(json.dumps(meta, indent=2))
    tracker.finish()

    if args.output == "json":
        print(json.dumps(meta, separators=(",", ":")))
    else:
        print_summary(meta, args.max_digest_chars)

    # Digest/results are already emitted above; a nonzero exit is how a
    # background or scripted orchestrator gets told a worker failed.
    verify_failed = bool(
        verify is not None and not verify.get("skipped") and not verify.get("ok")
    )
    holdout_failed = bool(
        holdout_verify is not None
        and not holdout_verify.get("skipped")
        and not holdout_verify.get("ok")
    )
    merge_failed = any(not m.get("ok") for m in merges)
    policy_failed = bool(
        policy.get("immutable_violations") or policy.get("guarded_blocked")
    )
    recovered = bool(triage and triage.get("recovered"))
    unresolved_failures = (
        []
        if recovered
        else [w for w in results if w["status"] in (*FAILED_STATUSES, "skipped")]
    )
    if (
        verify_failed
        or holdout_failed
        or merge_failed
        or policy_failed
        or budget_exceeded is not None
        or review_failed(review)
        or unresolved_failures
    ):
        sys.exit(1)


if __name__ == "__main__":
    _install_signal_handlers()
    main()
