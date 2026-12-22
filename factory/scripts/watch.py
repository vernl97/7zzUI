#!/usr/bin/env python3
"""Live monitor for a running swarm. Run this yourself; the orchestrator must not.

Passive TUI: no keyboard input (Ctrl+C exits). Stdlib only.

Renders the JSON state written by swarm.py's StateTracker
(run_id / model / started_at / finished_at / log_dir / workers{...}).
"""
import argparse
import json
import os
import re
import shutil
import signal
import sys
import tempfile
import time
import unicodedata
from collections import Counter
from dataclasses import dataclass
from pathlib import Path

DEFAULT_STATE_FILE = "/tmp/swarm_status.json"
SPINNER = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"
ASCII_SPINNER = "|/-\\"
COLORS = {
    "queued": "\x1b[90m",   # gray
    "running": "\x1b[36m",  # cyan
    "ok": "\x1b[32m",       # green
    "warning": "\x1b[33m",  # yellow
    "error": "\x1b[31m",    # red
    "timeout": "\x1b[33m",  # yellow
    "stalled": "\x1b[31m",  # red
}
RESET = "\x1b[0m"
BOLD = "\x1b[1m"
DIM = "\x1b[2m"
HIDE_CURSOR = "\x1b[?25l"
SHOW_CURSOR = "\x1b[?25h"
ALT_SCREEN_ON = "\x1b[?1049h"
ALT_SCREEN_OFF = "\x1b[?1049l"
DISABLE_AUTOWRAP = "\x1b[?7l"
ENABLE_AUTOWRAP = "\x1b[?7h"
SYNC_ON = "\x1b[?2026h"
SYNC_OFF = "\x1b[?2026l"
EL = "\x1b[K"
DONE_STATUSES = ("ok", "warning", "error", "timeout", "stalled")
# Running first, then everything else in original task order.
STATUS_ORDER = {"running": 0}
STALE_THRESHOLD = 10.0  # seconds without a state-file update before flagging
DISCOVER_INTERVAL = 2.0  # seconds between live-run rescans in auto-detect mode
STATE_GLOB = "swarm*status*.json"  # matches swarm_status.json and swarm_*_status.json

ANSI_RE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")

ICONS = {
    "ok": "✓",
    "warning": "!",
    "error": "✗",
    "timeout": "✗",
    "stalled": "✗",
    "queued": "·",
}
ASCII_ICONS = {
    "ok": "+",
    "warning": "!",
    "error": "x",
    "timeout": "x",
    "stalled": "x",
    "queued": ".",
}
SUMMARY_ORDER = ("ok", "running", "warning", "error", "timeout", "stalled", "queued")


def strip_ansi(text: str) -> str:
    return ANSI_RE.sub("", text)


def _clean(text: object) -> str:
    """One-line printable text: ANSI stripped, controls/tabs flattened."""
    s = strip_ansi(str(text))
    return "".join(" " if (ch == "\t" or ord(ch) < 32) else ch for ch in s)


def display_width(text: str) -> int:
    """Terminal cell width of *text* (ANSI ignored, wide chars count 2)."""
    width = 0
    for ch in strip_ansi(text):
        if unicodedata.combining(ch):
            continue
        if ord(ch) < 32:
            continue
        width += 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1
    return width


def truncate(text: str, width: int) -> str:
    """Truncate to a display width, eliding with '…' (ANSI stripped)."""
    if width <= 0:
        return ""
    text = _clean(text)
    if display_width(text) <= width:
        return text
    if width == 1:
        return "…"
    budget = width - 1
    out: list[str] = []
    used = 0
    for ch in text:
        w = 0 if unicodedata.combining(ch) else (2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1)
        if used + w > budget:
            break
        out.append(ch)
        used += w
    return "".join(out).rstrip() + "…"


def fit(text: str, width: int, *, align: str = "left") -> str:
    """Truncate and pad *text* to exactly *width* display cells."""
    clipped = truncate(text, width)
    pad = max(0, width - display_width(clipped))
    return clipped + " " * pad if align == "left" else " " * pad + clipped


def short_model(model: str) -> str:
    model = str(model or "")
    return model.split("/", 1)[-1] if "/" in model else model


def fmt_duration(seconds: float) -> str:
    seconds = max(0.0, float(seconds or 0.0))
    if seconds >= 3600:
        hours, rem = divmod(seconds, 3600)
        mins, secs = divmod(rem, 60)
        return f"{int(hours)}h{int(mins):02d}m{secs:04.1f}s"
    if seconds >= 60:
        mins, secs = divmod(seconds, 60)
        return f"{int(mins)}m{secs:04.1f}s"
    return f"{seconds:.1f}s"


def fmt_compact_duration(seconds: float) -> str:
    """Short duration for elapsed/limit cells: 42.0s, 1m24s, 5m, 1h02m."""
    seconds = max(0.0, float(seconds or 0.0))
    if seconds >= 3600:
        hours, rem = divmod(seconds, 3600)
        mins, _secs = divmod(rem, 60)
        return f"{int(hours)}h{int(mins):02d}m"
    if seconds >= 60:
        mins, secs = divmod(seconds, 60)
        if float(secs).is_integer():
            return f"{int(mins)}m"
        return f"{int(mins)}m{int(secs)}s"
    return f"{seconds:.1f}s"


def fmt_token_count(n: int) -> str:
    n = max(0, int(n or 0))
    if n < 1000:
        return str(n)
    if n < 1_000_000:
        text = f"{n / 1000:.1f}"
        return (text[:-2] if text.endswith(".0") else text) + "k"
    text = f"{n / 1_000_000:.1f}"
    return (text[:-2] if text.endswith(".0") else text) + "M"


def elapsed_seconds(worker: dict, now: float) -> float | None:
    if not worker.get("started_at"):
        return None
    end = worker.get("finished_at") or now
    return max(0.0, float(end) - float(worker["started_at"]))


def time_cell(worker: dict, now: float) -> tuple[str, float | None]:
    """TIME cell text plus timeout fraction for a running worker.

    Running with ``last_event_at`` shows ``elapsed idle idle_span`` (e.g.
    ``42.0s idle 12.0s``) with the idle timeout as the fraction; legacy
    state without it shows ``elapsed/limit`` (e.g. ``42.0s/5m``). Everyone
    else shows plain elapsed and no fraction.
    """
    elapsed = elapsed_seconds(worker, now)
    if elapsed is None:
        return "-", None
    if str(worker.get("status") or "queued") == "running":
        try:
            timeout = float(worker.get("timeout") or 0)
        except (TypeError, ValueError):
            timeout = 0.0
        last_event_at = worker.get("last_event_at")
        if last_event_at is not None:
            try:
                if isinstance(last_event_at, bool) or not isinstance(
                    last_event_at, (int, float)
                ):
                    raise TypeError("last_event_at is not a number")
                idle = max(0.0, now - float(last_event_at))
            except (TypeError, ValueError, OverflowError):
                pass  # malformed value: fall back to the legacy path below
            else:
                if timeout > 0:
                    return (
                        f"{fmt_compact_duration(elapsed)} idle "
                        f"{fmt_compact_duration(idle)}",
                        idle / timeout,
                    )
                return fmt_duration(elapsed), None
        if timeout > 0:
            return (
                f"{fmt_compact_duration(elapsed)}/{fmt_compact_duration(timeout)}",
                elapsed / timeout,
            )
    return fmt_duration(elapsed), None


def token_totals(workers: list[dict]) -> tuple[int, int, bool]:
    """(tokens, steps, has_fields) summed over workers that carry v2 fields."""
    total_tokens = 0
    total_steps = 0
    has_fields = False
    for w in workers:
        if "tokens" in w or "steps" in w:
            has_fields = True
        tokens = w.get("tokens") or {}
        if isinstance(tokens, dict):
            for key in ("input", "output", "reasoning"):
                try:
                    total_tokens += int(tokens.get(key) or 0)
                except (TypeError, ValueError):
                    pass
        try:
            total_steps += int(w.get("steps") or 0)
        except (TypeError, ValueError):
            pass
    return total_tokens, total_steps, has_fields


def worker_display_id(worker: dict, *, ascii_only: bool = False) -> str:
    """Worker id with worktree badge (``⎇ ``/``@ ``) and ``#n`` attempt suffix."""
    wid = str(worker.get("id", ""))
    if worker.get("worktree"):
        wid = ("@ " if ascii_only else "⎇ ") + wid
    try:
        attempt = int(worker.get("attempt") or 1)
    except (TypeError, ValueError):
        attempt = 1
    if attempt > 1:
        wid += f"#{attempt}"
    return wid


def fmt_elapsed(worker: dict, now: float) -> str:
    if not worker.get("started_at"):
        return "-"
    end = worker.get("finished_at") or now
    return fmt_duration(max(0.0, end - float(worker["started_at"])))


def fmt_total_elapsed(state: dict, workers: list[dict], done: int, now: float) -> str:
    started_at = state.get("started_at")
    if not started_at:
        return "-"
    if workers and done == len(workers):
        end = state.get("finished_at") or max(
            (float(worker.get("finished_at") or 0) or 0) for worker in workers
        )
        end = end or now
    else:
        end = now
    return fmt_duration(max(0.0, end - float(started_at)))


def normalize_workers(state: dict) -> list[dict]:
    """Workers as a list, whether the state stores a dict or a list."""
    raw = state.get("workers", []) if isinstance(state, dict) else []
    if isinstance(raw, dict):
        items = list(raw.values())
    elif isinstance(raw, list):
        items = raw
    else:
        items = []
    return [w for w in items if isinstance(w, dict)]


def is_finished(state: dict, workers: list[dict]) -> bool:
    if state.get("finished_at"):
        return True
    return bool(workers) and all(w.get("status") in DONE_STATUSES for w in workers)


def status_counts(workers: list[dict]) -> Counter:
    return Counter(str(w.get("status") or "queued") for w in workers)


def icon_for(status: str, tick: int, *, ascii_only: bool = False, frozen: bool = False) -> str:
    if status == "running":
        if frozen:
            return "*" if ascii_only else "●"
        frames = ASCII_SPINNER if ascii_only else SPINNER
        return frames[tick % len(frames)]
    table = ASCII_ICONS if ascii_only else ICONS
    return table.get(status, "?" if ascii_only else "·")


def status_summary(workers_or_counts, *, ascii_only: bool = False, tick: int = 0) -> str:
    """Plain-text per-status counts, e.g. '✓ 2 ok  ⠹ 1 running  · 1 queued'."""
    if isinstance(workers_or_counts, Counter):
        counts = workers_or_counts
    elif isinstance(workers_or_counts, dict):
        counts = Counter(workers_or_counts)
    else:
        counts = status_counts(list(workers_or_counts))
    if not counts:
        return "no workers"
    parts = []
    for status in SUMMARY_ORDER:
        n = counts.get(status, 0)
        if not n:
            continue
        parts.append(f"{icon_for(status, tick, ascii_only=ascii_only)} {n} {status}")
    for status in sorted(set(counts) - set(SUMMARY_ORDER)):
        parts.append(f"{icon_for(status, tick, ascii_only=ascii_only)} {counts[status]} {status}")
    sep = "  " if ascii_only else "   "
    return sep.join(parts)


def progress_bar(done: int, total: int, width: int, *, ascii_only: bool = False) -> str:
    if width <= 0:
        return ""
    if total <= 0:
        return ("-" if ascii_only else "░") * width
    filled = int(round(width * done / total)) if total else 0
    filled = max(0, min(width, filled))
    full, empty = ("#", "-") if ascii_only else ("█", "░")
    return full * filled + empty * (width - filled)


@dataclass(frozen=True)
class Layout:
    worker_w: int
    model_w: int  # 0 = column dropped
    status_w: int
    time_w: int   # 0 = column dropped
    activity_w: int

    @property
    def show_model(self) -> bool:
        return self.model_w > 0

    @property
    def show_time(self) -> bool:
        return self.time_w > 0


def layout_for(width: int) -> Layout:
    """Column layout for an inner width (terminal cols minus 1 margin).

    >=100: worker+model+status+time+activity
    70-99: drop model
    <70:   drop model and time
    Very narrow: shrink worker so activity keeps >=5 cells.
    """
    width = max(0, int(width))
    status_w = 12  # icon + space + 10-cell status
    if width >= 100:
        worker_w, model_w, time_w = 18, 22, 10
    elif width >= 70:
        worker_w, model_w, time_w = 18, 0, 10
    else:
        worker_w, model_w, time_w = 18, 0, 0
    fixed = worker_w + model_w + status_w + time_w
    seps = (1 if model_w else 0) + (1 if time_w else 0) + 2  # gaps actually rendered
    activity_w = width - fixed - seps
    if activity_w < 5:
        # Sacrifice worker width first, then drop time/model, to keep activity.
        shrink = min(worker_w - 8, 5 - activity_w) if worker_w > 8 else 0
        worker_w -= max(0, shrink)
        activity_w = width - (worker_w + model_w + status_w + time_w) - seps
    if activity_w < 5 and time_w:
        time_w = 0
        seps -= 1
        activity_w = width - (worker_w + model_w + status_w) - seps
    if activity_w < 5 and model_w:
        model_w = 0
        seps -= 1
        activity_w = width - (worker_w + status_w) - seps
    return Layout(worker_w, model_w, status_w, time_w, max(0, activity_w))


def ordered_workers(workers: list[dict]) -> list[dict]:
    """Running workers first (stable), then the rest in task order."""
    return sorted(workers, key=lambda w: STATUS_ORDER.get(str(w.get("status") or "queued"), 1))


def visible_workers(workers: list[dict], max_rows: int) -> tuple[list[dict], int]:
    ordered = ordered_workers(workers)
    if max_rows < 0:
        max_rows = 0
    if len(ordered) <= max_rows:
        return ordered, 0
    return ordered[:max_rows], len(ordered) - max_rows


def _colorize_header(plain: str, title: str, use_color: bool) -> str:
    if use_color and plain.startswith(title):
        return BOLD + title + RESET + plain[len(title):]
    return plain


def _worker_row(worker: dict, layout: Layout, tick: int, *, default_model: str,
                now: float, frozen: bool, use_color: bool, ascii_only: bool) -> str:
    status = str(worker.get("status") or "queued")
    icon = icon_for(status, tick, ascii_only=ascii_only, frozen=frozen)
    status_text = fit(status, 10)
    status_cell = f"{icon} {status_text}"
    if use_color:
        status_cell = f"{COLORS.get(status, '')}{icon} {status_text}{RESET}"
    parts = [fit(worker_display_id(worker, ascii_only=ascii_only), layout.worker_w)]
    if layout.show_model:
        parts.append(fit(short_model(str(worker.get("model") or default_model)), layout.model_w))
    parts.append(status_cell)
    if layout.show_time:
        cell_text, frac = time_cell(worker, now)
        cell = fit(cell_text, layout.time_w, align="right")
        if use_color and frac is not None:
            if frac >= 0.95:
                cell = f"{COLORS['error']}{cell}{RESET}"
            elif frac >= 0.80:
                cell = f"{COLORS['warning']}{cell}{RESET}"
        parts.append(cell)
    activity = fit(str(worker.get("last_line", "")), layout.activity_w)
    if use_color and status == "queued":
        activity = DIM + activity + RESET
        parts[0] = DIM + parts[0] + RESET
    parts.append(activity)
    return " ".join(parts)


def _columns_header(layout: Layout) -> str:
    parts = [fit("WORKER", layout.worker_w)]
    if layout.show_model:
        parts.append(fit("MODEL", layout.model_w))
    parts.append(fit("STATUS", layout.status_w))
    if layout.show_time:
        parts.append(fit("TIME", layout.time_w, align="right"))
    parts.append("ACTIVITY")
    return " ".join(parts)


def build_waiting_frame(tick: int, cols: int, rows: int, *, use_color: bool = True,
                        ascii_only: bool = False, state_file: str = "") -> list[str]:
    cols = max(1, int(cols))
    rows = max(1, int(rows))
    inner = max(1, cols - 1)
    divider = ("-" if ascii_only else "─") * cols
    title = "OpenCode Swarm Monitor"
    spinner = (ASCII_SPINNER if ascii_only else SPINNER)[tick % (len(ASCII_SPINNER) if ascii_only else len(SPINNER))]
    dots = "." * (tick % 4) if ascii_only else "…" * (tick % 4)
    header = _colorize_header(truncate(title, inner), title, use_color)
    lines = [
        " " + header,
        divider,
        " " + fit(f"{spinner} waiting for swarm run{dots}", inner),
    ]
    if rows >= 4:
        foot = f"state: {state_file}  ·  Ctrl+C to exit" if state_file else "Ctrl+C to exit"
        lines.append(" " + truncate(foot, inner))
    return lines[:rows]


def build_frame(state: dict | None, tick: int = 0, cols: int = 120, rows: int = 24, *,
                use_color: bool = True, ascii_only: bool = False,
                stale_seconds: float | None = None, now: float | None = None,
                state_file: str = "") -> list[str]:
    """Pure frame builder: returns clean lines, each <= cols, count <= rows."""
    cols = max(1, int(cols))
    rows = max(1, int(rows))
    if state is None:
        return build_waiting_frame(tick, cols, rows, use_color=use_color,
                                   ascii_only=ascii_only, state_file=state_file)
    now = time.time() if now is None else float(now)
    inner = max(1, cols - 1)
    layout = layout_for(inner)
    divider = ("-" if ascii_only else "─") * cols

    workers = normalize_workers(state)
    done = sum(1 for w in workers if w.get("status") in DONE_STATUSES)
    total = len(workers)
    finished = is_finished(state, workers)
    default_model = str(state.get("model") or "")
    run_id = str(state.get("run_id") or "-")
    total_elapsed = fmt_total_elapsed(state, workers, done, now)
    title = "OpenCode Swarm Monitor"

    run_disp = truncate(run_id, max(8, inner // 4))
    model_disp = truncate(short_model(default_model) or "-", max(8, inner // 4))
    header_plain = truncate(
        f"{title}  |  {run_disp}  |  Default: {model_disp}  |  {done}/{total} done  |  Elapsed: {total_elapsed}",
        inner,
    )
    header = " " + _colorize_header(header_plain, title, use_color)

    counts = status_counts(workers)
    bar_w = min(28, max(10, inner // 4)) if inner >= 40 else max(0, inner // 5)
    pct = int(round(100 * done / total)) if total else 0
    summary_text = (
        f"{status_summary(counts, ascii_only=ascii_only, tick=tick)}   "
        f"{progress_bar(done, total, bar_w, ascii_only=ascii_only)} {done}/{total} ({pct}%)"
    )
    tok_total, step_total, has_live = token_totals(workers)
    if has_live:
        sep = "|" if ascii_only else "·"
        summary_text += f"   {sep} {fmt_token_count(tok_total)} tok {sep} {fmt_token_count(step_total)} steps"
    if stale_seconds is not None and not finished:
        summary_text += f"   stale {fmt_duration(stale_seconds)}"
    summary_plain = truncate(summary_text, inner)
    summary = " " + summary_plain
    if use_color and stale_seconds is not None and not finished:
        badge = f"stale {fmt_duration(stale_seconds)}"
        if badge in summary:
            summary = summary.replace(badge, f"{COLORS['warning']}{badge}{RESET}", 1)

    log_dir = str(state.get("log_dir") or "")
    if finished:
        foot_plain = f"● finished in {total_elapsed}" if not ascii_only else f"* finished in {total_elapsed}"
        if log_dir:
            foot_plain += f"  ·  logs: {log_dir}"
    elif stale_seconds is not None:
        foot_plain = f"stale {fmt_duration(stale_seconds)} — no updates"
        if log_dir:
            foot_plain += f"  ·  logs: {log_dir}"
    else:
        foot_plain = f"logs: {log_dir}" if log_dir else ""
    if state_file:
        foot_plain += f"  ·  state: {state_file}" if foot_plain else f"state: {state_file}"
    foot_plain += "  ·  Ctrl+C to exit" if foot_plain else "Ctrl+C to exit"
    footer = " " + truncate(foot_plain, inner)
    if use_color and stale_seconds is not None and not finished and "stale" in footer:
        footer = footer.replace("stale", f"{COLORS['warning']}stale{RESET}", 1)

    # Compact frames for very short terminals: header, summary, footer.
    if rows < 8:
        compact = [header, summary, footer]
        return compact[:rows]

    # Overhead: header, summary, divider, col-header, divider, [workers], divider, footer.
    overhead = 7
    avail = max(0, rows - overhead)
    hidden = 0
    shown = ordered_workers(workers)
    if total > avail:
        # Reserve one row for the "+N more" line.
        shown_count = max(0, avail - 1)
        shown = shown[:shown_count]
        hidden = total - shown_count

    lines = [header, summary, divider, " " + _columns_header(layout), divider]
    for worker in shown:
        lines.append(" " + _worker_row(
            worker, layout, tick, default_model=default_model, now=now,
            frozen=finished, use_color=use_color, ascii_only=ascii_only,
        ))
    if hidden:
        lines.append(" " + truncate(f"… +{hidden} more", inner))
    lines.append(divider)
    lines.append(footer)

    # Final safety: no line wider than the terminal, no taller than the screen.
    safe = []
    for line in lines[:rows]:
        if display_width(line) > cols:
            line = truncate(strip_ansi(line), cols)
        safe.append(line)
    return safe


def build_multi_frame(runs: list[dict], tick: int = 0, cols: int = 120,
                      rows: int = 24, *, use_color: bool = True,
                      ascii_only: bool = False, now: float | None = None) -> list[str]:
    """Combined frame for several concurrent runs.

    Each item in *runs* is ``{"state": dict, "state_file": str,
    "stale_seconds": float | None}``. A single run delegates to
    :func:`build_frame` so its rendering stays unchanged.
    """
    cols = max(1, int(cols))
    rows = max(1, int(rows))
    now = time.time() if now is None else float(now)
    runs = [
        r for r in runs
        if isinstance(r, dict) and isinstance(r.get("state"), dict)
    ]
    if not runs:
        return build_waiting_frame(tick, cols, rows, use_color=use_color,
                                   ascii_only=ascii_only)
    if len(runs) == 1:
        run = runs[0]
        return build_frame(
            run["state"], tick, cols, rows, use_color=use_color,
            ascii_only=ascii_only, stale_seconds=run.get("stale_seconds"),
            now=now, state_file=str(run.get("state_file") or ""),
        )

    inner = max(1, cols - 1)
    layout = layout_for(inner)
    divider = ("-" if ascii_only else "─") * cols
    ell = "..." if ascii_only else "…"
    sep = "|" if ascii_only else "·"
    title = "OpenCode Swarm Monitor"

    all_workers: list[dict] = []
    total_done = 0
    for run in runs:
        workers = normalize_workers(run["state"])
        all_workers.extend(workers)
        total_done += sum(1 for w in workers if w.get("status") in DONE_STATUSES)
    total_workers = len(all_workers)
    counts = status_counts(all_workers)
    header_plain = truncate(
        f"{title}  |  {len(runs)} runs  |  {total_done}/{total_workers} done  |  "
        f"{status_summary(counts, ascii_only=ascii_only, tick=tick)}",
        inner,
    )
    header = " " + _colorize_header(header_plain, title, use_color)
    footer = " " + truncate("Ctrl+C to exit", inner)
    arrow = ">" if ascii_only else "▸"

    infos: list[dict] = []
    for run in runs:
        state = run["state"]
        state_file = str(run.get("state_file") or "")
        stale_seconds = run.get("stale_seconds")
        workers = normalize_workers(state)
        ordered = ordered_workers(workers)
        done = sum(1 for w in workers if w.get("status") in DONE_STATUSES)
        total = len(workers)
        finished = is_finished(state, workers)
        default_model = str(state.get("model") or "")
        run_id = str(state.get("run_id") or "-")
        total_elapsed = fmt_total_elapsed(state, workers, done, now)

        run_disp = truncate(run_id, max(8, inner // 4))
        model_disp = truncate(short_model(default_model) or "-", max(8, inner // 4))
        elapsed_text = (
            f"finished in {total_elapsed}" if finished
            else f"Elapsed: {total_elapsed}"
        )
        header_parts = [
            f"{arrow} {run_disp}",
            f"Default: {model_disp}",
            f"{done}/{total} done",
            elapsed_text,
        ]
        if stale_seconds is not None and not finished:
            header_parts.append(f"stale {fmt_duration(stale_seconds)}")
        run_header_plain = truncate("  |  ".join(header_parts), inner)
        run_header = " " + run_header_plain
        if use_color:
            run_header = " " + BOLD + run_header_plain + RESET

        run_counts = status_counts(workers)
        bar_w = min(28, max(10, inner // 4)) if inner >= 40 else max(0, inner // 5)
        pct = int(round(100 * done / total)) if total else 0
        summary_text = (
            f"{status_summary(run_counts, ascii_only=ascii_only, tick=tick)}   "
            f"{progress_bar(done, total, bar_w, ascii_only=ascii_only)} "
            f"{done}/{total} ({pct}%)"
        )
        tok_total, step_total, has_live = token_totals(workers)
        if has_live:
            summary_text += (
                f"   {sep} {fmt_token_count(tok_total)} tok "
                f"{sep} {fmt_token_count(step_total)} steps"
            )
        if stale_seconds is not None and not finished:
            summary_text += f"   stale {fmt_duration(stale_seconds)}"
        summary_plain = truncate(summary_text, max(0, cols - 3))
        summary_line = "  " + summary_plain
        if use_color and stale_seconds is not None and not finished:
            badge = f"stale {fmt_duration(stale_seconds)}"
            if badge in summary_line:
                summary_line = summary_line.replace(
                    badge, f"{COLORS['warning']}{badge}{RESET}", 1
                )

        log_dir = str(state.get("log_dir") or "")
        log_foot = ""
        if log_dir:
            log_foot = f"logs: {log_dir}"
        if state_file:
            log_foot += f"  {sep}  state: {state_file}" if log_foot else f"state: {state_file}"
        run_footer = " " + truncate(log_foot, inner)

        infos.append({
            "run_header": run_header,
            "summary_line": summary_line,
            "workers": ordered,
            "default_model": default_model,
            "finished": finished,
            "run_footer": run_footer,
        })

    # Very short terminals: one line per run (header only).
    if rows < 6:
        out = [header]
        for info in infos:
            out.append(info["run_header"])
        return out[:rows]

    n = len(infos)
    show_cols = rows >= 5 + 2 * n
    top: list[str] = [header, divider]
    if show_cols:
        top.extend([" " + _columns_header(layout), divider])
    chrome = len(top) + 1  # + global footer
    avail = max(0, rows - chrome)

    visible_n = n
    hidden_runs = 0
    if avail < 2 * n:
        visible_n = 0
        for k in range(n, -1, -1):
            need = 2 * k + (1 if k < n else 0)
            if need <= avail:
                visible_n = k
                break
        hidden_runs = n - visible_n

    if visible_n == 0:
        out = list(top)
        if hidden_runs and len(out) < rows - 1:
            out.append(" " + truncate(f"{ell} +{hidden_runs} more runs", inner))
        out.append(footer)
        safe = []
        for line in out[:rows]:
            if display_width(line) > cols:
                line = truncate(strip_ansi(line), cols)
            safe.append(line)
        return safe

    visible = infos[:visible_n]
    blocks_avail = max(0, avail - (1 if hidden_runs else 0))
    remaining = max(0, blocks_avail - 2 * visible_n)
    footers = [False] * visible_n
    if remaining >= visible_n:
        footers = [True] * visible_n
        remaining -= visible_n
    worker_budgets = [0] * visible_n
    while remaining > 0:
        progressed = False
        for i, info in enumerate(visible):
            if remaining <= 0:
                break
            nworkers = len(info["workers"])
            useful = nworkers + 1 if nworkers else 0
            if worker_budgets[i] < useful:
                worker_budgets[i] += 1
                remaining -= 1
                progressed = True
        if not progressed:
            break

    out = list(top)
    for i, info in enumerate(visible):
        out.append(info["run_header"])
        out.append(info["summary_line"])
        wb = worker_budgets[i]
        workers = info["workers"]
        totalw = len(workers)
        if wb > 0 and totalw:
            if totalw <= wb:
                shown_workers = workers
                hidden_workers = 0
            else:
                count = max(0, wb - 1)
                shown_workers = workers[:count]
                hidden_workers = totalw - count
            for worker in shown_workers:
                out.append(" " + _worker_row(
                    worker, layout, tick, default_model=info["default_model"],
                    now=now, frozen=info["finished"], use_color=use_color,
                    ascii_only=ascii_only,
                ))
            if hidden_workers:
                out.append("   " + truncate(
                    f"{ell} +{hidden_workers} more", max(0, cols - 3)
                ))
        if footers[i] and info["run_footer"].strip():
            out.append(info["run_footer"])
    if hidden_runs:
        out.append(" " + truncate(f"{ell} +{hidden_runs} more runs", inner))
    out.append(footer)

    safe = []
    for line in out[:rows]:
        if display_width(line) > cols:
            line = truncate(strip_ansi(line), cols)
        safe.append(line)
    return safe


# Backwards-compatible helper: order + window, then render rows.
def worker_rows(workers: list[dict], max_rows: int, layout: Layout, tick: int, *,
                default_model: str = "", now: float | None = None,
                frozen: bool = False, use_color: bool = True,
                ascii_only: bool = False) -> tuple[list[str], int]:
    now = time.time() if now is None else now
    shown, hidden = visible_workers(workers, max_rows)
    rows_out = [
        _worker_row(w, layout, tick, default_model=default_model, now=now,
                    frozen=frozen, use_color=use_color, ascii_only=ascii_only)
        for w in shown
    ]
    return rows_out, hidden


class Renderer:
    """Diff-based terminal writer: alternate screen, sync updates, cleanup."""

    def __init__(self, *, use_alt_screen: bool = True, out=None):
        self._out = out if out is not None else sys.stdout
        self._use_alt_screen = use_alt_screen
        self._prev: list[str] = []
        self.force_repaint = True
        self._started = False

    def start(self) -> None:
        seq = HIDE_CURSOR + DISABLE_AUTOWRAP
        if self._use_alt_screen:
            seq += ALT_SCREEN_ON
        seq += "\x1b[2J\x1b[H"
        self._out.write(seq)
        self._out.flush()
        self._started = True
        self._prev = []
        self.force_repaint = True

    def draw(self, lines: list[str]) -> None:
        if not self._started:
            self.start()
        out = [SYNC_ON]
        if self.force_repaint:
            out.append("\x1b[2J")
            self._prev = []
            self.force_repaint = False
        prev = self._prev
        for i, line in enumerate(lines):
            if i >= len(prev) or prev[i] != line:
                out.append(f"\x1b[{i + 1};1H{line}{EL}")
        for i in range(len(lines), len(prev)):
            out.append(f"\x1b[{i + 1};1H{EL}")
        out.append("\x1b[H")
        out.append(SYNC_OFF)
        self._out.write("".join(out))
        self._out.flush()
        self._prev = list(lines)

    def close(self) -> None:
        if not self._started:
            return
        seq = ENABLE_AUTOWRAP + SHOW_CURSOR
        if self._use_alt_screen:
            seq += ALT_SCREEN_OFF
        self._out.write(seq)
        self._out.flush()
        self._started = False
        self._prev = []


def _load_state(state_file: Path):
    """Return (state_or_None, mtime_or_None). Parse errors keep last good state."""
    try:
        mtime = state_file.stat().st_mtime
    except OSError:
        return None, None
    try:
        data = json.loads(state_file.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError, UnicodeDecodeError):
        return None, mtime
    return (data if isinstance(data, dict) else None), mtime


def _started_at(state: dict) -> float:
    try:
        return float(state.get("started_at") or 0)
    except (TypeError, ValueError):
        return 0.0


def registry_runs_dir() -> Path:
    """Per-run state mirrors written by swarm.py's registry."""
    override = os.environ.get("SWARM_REGISTRY_DIR")
    if override:
        return Path(override) / "runs"
    uid = os.getuid() if hasattr(os, "getuid") else "user"
    return Path("/tmp") / f"deepseek-swarm-{uid}" / "runs"


def state_search_dirs(default: Path) -> list[Path]:
    """Directories scanned for live state files.

    ``default``'s directory is always included. For the built-in default
    (``/tmp/swarm_status.json``), also scan ``$TMPDIR`` and ``$TMPDIR/opencode``
    as a compatibility fallback for runs without a registry mirror.
    """
    dirs = [default.parent]
    if default.parent != Path(DEFAULT_STATE_FILE).parent:
        return dirs
    seen = set()
    try:
        seen.add(default.parent.resolve())
    except OSError:
        seen.add(default.parent)

    temp_roots: list[Path] = []
    if os.environ.get("TMPDIR"):
        temp_roots.append(Path(os.environ["TMPDIR"]))
    temp_roots.append(Path(tempfile.gettempdir()))
    for root in temp_roots:
        for cand in (root / "opencode", root):
            try:
                key = cand.resolve()
            except OSError:
                key = cand
            if key in seen or not cand.is_dir():
                continue
            seen.add(key)
            dirs.append(cand)
    return dirs


def live_state_candidates(
    default: Path,
    search_dirs: list[Path] | None = None,
    registry_dirs: list[Path] | None = None,
) -> list[Path]:
    """All unfinished runs in legacy state dirs and the registry, newest first.

    Legacy dirs use the wider ``swarm*status*.json`` glob covering both naming
    conventions in use: ``swarm_m3_status.json`` and ``swarm_status_review.json``.
    Registry files hold one state per run_id, so concurrent sessions cannot
    overwrite each other. Sorted by latest ``started_at`` (ties broken by mtime).
    """
    found: list[tuple[tuple[float, float], Path]] = []
    seen_paths: set[Path] = set()
    seen_runs: set[str] = set()
    dirs = search_dirs if search_dirs is not None else state_search_dirs(default)
    if registry_dirs is None:
        if default.parent == Path(DEFAULT_STATE_FILE).parent:
            registry_dirs = [registry_runs_dir()]
        else:
            registry_dirs = []
    scans = [(directory, STATE_GLOB, False) for directory in dirs]
    scans.extend((directory, "*.json", True) for directory in registry_dirs)
    for directory, pattern, is_registry in scans:
        try:
            candidates = sorted(directory.glob(pattern))
        except OSError:
            continue
        for cand in candidates:
            try:
                key = cand.resolve()
            except OSError:
                key = cand
            if key in seen_paths:
                continue
            seen_paths.add(key)
            state, mtime = _load_state(cand)
            if state is None or is_finished(state, normalize_workers(state)):
                continue
            run_id = str(state.get("run_id") or "")
            # Prefer a legacy state path when the registry mirrors the same run,
            # but skip duplicate registry entries for an already-seen run.
            if run_id and is_registry and run_id in seen_runs:
                continue
            if run_id:
                seen_runs.add(run_id)
            found.append(((_started_at(state), mtime or 0.0), cand))
    found.sort(key=lambda item: item[0], reverse=True)
    return [cand for _key, cand in found]


def live_state_candidate(default: Path) -> Path | None:
    """Newest unfinished run state from the registry/legacy dirs, or None."""
    candidates = live_state_candidates(default)
    return candidates[0] if candidates else None


def discover_state_file(default: Path) -> Path:
    """Newest live run state, else ``default``.

    Pass ``--state-file`` explicitly to monitor a specific concurrent run.
    """
    return live_state_candidate(default) or default


def should_switch_run(current: dict | None, candidate: dict | None) -> bool:
    """True when *candidate* is a live run worth switching to from *current*.

    A missing/finished current run is always replaced by a live one. When
    both are live, only a genuinely newer session (later ``started_at``)
    takes over, so two concurrent runs cannot make watch flap.
    """
    if not isinstance(candidate, dict) or is_finished(candidate, normalize_workers(candidate)):
        return False
    if not isinstance(current, dict) or is_finished(current, normalize_workers(current)):
        return True
    return _started_at(candidate) > _started_at(current)


def _use_color(args, is_tty: bool) -> bool:
    if args.no_color or "NO_COLOR" in os.environ or os.environ.get("TERM") == "dumb":
        return False
    return is_tty


def render(state_file: Path, tick: int) -> None:
    """Legacy single-frame write (kept for compatibility)."""
    cols, rows = shutil.get_terminal_size((120, 24))
    state, _ = _load_state(state_file)
    lines = build_frame(state, tick, cols.columns, cols.lines,
                        use_color=sys.stdout.isatty(), state_file=str(state_file))
    sys.stdout.write("\x1b[H" + "\n".join(f"{line}\x1b[K" for line in lines) + "\n\x1b[J")
    sys.stdout.flush()


def main() -> None:
    parser = argparse.ArgumentParser(description="Live swarm monitor.")
    parser.add_argument(
        "--state-file",
        default=None,
        help="State file written by swarm.py (default: $SWARM_STATE_FILE, else "
             "auto-detect live runs from the shared registry and temp state files)",
    )
    parser.add_argument("--interval", type=float, default=0.2,
                        help="Redraw interval in seconds (default 0.2)")
    parser.add_argument("--once", action="store_true",
                        help="Print one frame and exit (plain text when not a TTY)")
    parser.add_argument("--exit-when-done", action="store_true",
                        help="Exit after the run finishes")
    parser.add_argument("--no-color", action="store_true", help="Disable ANSI colors")
    parser.add_argument("--ascii", action="store_true", dest="ascii_only",
                        help="ASCII icons, spinner, and borders")
    parser.add_argument("--no-alt-screen", action="store_true",
                        help="Do not use the alternate screen buffer")
    args = parser.parse_args()
    if args.interval <= 0:
        parser.error("--interval must be positive")

    auto_discover = not args.state_file and not os.environ.get("SWARM_STATE_FILE")
    discover_default = Path(DEFAULT_STATE_FILE)
    pinned_file: Path | None = None
    if args.state_file:
        pinned_file = Path(args.state_file)
    elif os.environ.get("SWARM_STATE_FILE"):
        pinned_file = Path(os.environ["SWARM_STATE_FILE"])

    if pinned_file is not None:
        state, mtime = _load_state(pinned_file)
        initial_entries: list[tuple[Path, dict | None, float | None]] = [
            (pinned_file, state, mtime)
        ]
        already_finished = (
            state is not None
            and is_finished(state, normalize_workers(state))
        )
    else:
        live_paths = live_state_candidates(discover_default)
        if live_paths:
            initial_entries = []
            for path in live_paths:
                state, mtime = _load_state(path)
                if state is not None:
                    initial_entries.append((path, state, mtime))
            already_finished = False
        else:
            # No live run yet: show the fallback frame if present, but keep
            # the TUI alive so a swarm starting in another session replaces it.
            fallback = discover_default
            state, mtime = _load_state(fallback)
            initial_entries = [(fallback, state, mtime)]
            already_finished = False

    is_tty = sys.stdout.isatty()
    use_color = _use_color(args, is_tty)
    ascii_only = bool(args.ascii_only)

    # Non-TTY, --once, or attaching to a run that already finished: one
    # frame and exit. Sitting on a finished frame forever looks hung.
    # (A run that finishes while watching stays in the TUI below.)
    if args.once or not is_tty or already_finished:
        size = shutil.get_terminal_size((120, 24))
        runs = [
            {"state": st, "state_file": str(path), "stale_seconds": None}
            for path, st, _mtime in initial_entries
            if st is not None
        ]
        if not runs:
            wait_file = str(initial_entries[0][0]) if initial_entries else ""
            frame = build_frame(None, 0, size.columns, size.lines,
                                use_color=use_color, ascii_only=ascii_only,
                                state_file=wait_file)
        elif len(runs) == 1:
            frame = build_frame(
                runs[0]["state"], 0, size.columns, size.lines,
                use_color=use_color, ascii_only=ascii_only,
                state_file=runs[0]["state_file"],
            )
        else:
            frame = build_multi_frame(runs, 0, size.columns, size.lines,
                                      use_color=use_color,
                                      ascii_only=ascii_only)
        if already_finished and not args.once and is_tty and not args.no_alt_screen:
            # Attaching late in a TTY: clear the dirty screen and pad to
            # full height so the final frame fills it cleanly, instead of
            # leaving old scrollback showing around/under a short frame.
            frame += [""] * max(0, size.lines - len(frame))
            sys.stdout.write("\x1b[2J\x1b[H" + "\n".join(f"{line}{EL}" for line in frame) + "\n")
        else:
            sys.stdout.write("\n".join(frame) + "\n")
        sys.stdout.flush()
        return

    renderer = Renderer(use_alt_screen=not args.no_alt_screen)

    def _on_winch(signum, frame):  # noqa: ARG001
        renderer.force_repaint = True

    def _on_term(signum, frame):  # noqa: ARG001
        raise KeyboardInterrupt

    old_winch = signal.getsignal(signal.SIGWINCH)
    old_term = signal.getsignal(signal.SIGTERM)
    old_hup = signal.getsignal(signal.SIGHUP) if hasattr(signal, "SIGHUP") else None
    signal.signal(signal.SIGWINCH, _on_winch)
    signal.signal(signal.SIGTERM, _on_term)
    if old_hup is not None:
        signal.signal(signal.SIGHUP, _on_term)

    tick = 0
    last_discover = time.monotonic()
    tracked: dict[Path, dict] = {}
    for path, state, mtime in initial_entries:
        if pinned_file is not None or state is not None:
            tracked[path] = {
                "state": state,
                "mtime": mtime,
                "last_change": time.monotonic(),
            }
    try:
        renderer.start()
        while True:
            # Auto-detect mode: keep rescanning so swarms that start after
            # watch.py launched (or replace finished ones) are picked up.
            # An explicit --state-file / $SWARM_STATE_FILE stays pinned.
            if auto_discover and time.monotonic() - last_discover >= DISCOVER_INTERVAL:
                last_discover = time.monotonic()
                candidates = live_state_candidates(discover_default)
                for path in list(tracked):
                    if not path.exists():
                        del tracked[path]
                        renderer.force_repaint = True
                new_candidates = [c for c in candidates if c not in tracked]
                if new_candidates and tracked:
                    have_states = all(
                        entry["state"] is not None for entry in tracked.values()
                    )
                    all_done = have_states and all(
                        is_finished(entry["state"], normalize_workers(entry["state"]))
                        for entry in tracked.values()
                    )
                    if all_done:
                        tracked.clear()
                        renderer.force_repaint = True
                for cand in new_candidates:
                    state, mtime = _load_state(cand)
                    if state is not None:
                        tracked[cand] = {
                            "state": state,
                            "mtime": mtime,
                            "last_change": time.monotonic(),
                        }
                        renderer.force_repaint = True

            now_mono = time.monotonic()
            for path in list(tracked):
                entry = tracked[path]
                state, mtime = _load_state(path)
                if state is not None:
                    if mtime != entry["mtime"]:
                        entry["last_change"] = now_mono
                    entry["state"] = state
                    entry["mtime"] = mtime
                elif mtime is None:
                    if pinned_file is not None:
                        if entry["state"] is not None:
                            renderer.force_repaint = True
                        entry["state"] = None
                        entry["mtime"] = None
                        entry["last_change"] = now_mono
                    else:
                        del tracked[path]
                        renderer.force_repaint = True
                # else: present but unreadable/corrupt -> keep last good state

            runs: list[dict] = []
            for path, entry in tracked.items():
                state = entry["state"]
                if state is None:
                    continue
                workers = normalize_workers(state)
                stale = None
                if not is_finished(state, workers):
                    age = now_mono - entry["last_change"]
                    if age > STALE_THRESHOLD:
                        stale = age
                runs.append({
                    "state": state,
                    "state_file": str(path),
                    "stale_seconds": stale,
                })
            # Active runs first (newest first), then finished runs.
            runs.sort(key=lambda r: (
                is_finished(r["state"], normalize_workers(r["state"])),
                -_started_at(r["state"]),
            ))

            size = shutil.get_terminal_size((120, 24))
            if not runs:
                wait_file = (
                    str(pinned_file) if pinned_file is not None
                    else str(discover_default)
                )
                frame = build_frame(None, tick, size.columns, size.lines,
                                    use_color=use_color, ascii_only=ascii_only,
                                    state_file=wait_file)
            elif len(runs) == 1:
                frame = build_frame(
                    runs[0]["state"], tick, size.columns, size.lines,
                    use_color=use_color, ascii_only=ascii_only,
                    stale_seconds=runs[0]["stale_seconds"],
                    state_file=runs[0]["state_file"],
                )
            else:
                frame = build_multi_frame(runs, tick, size.columns, size.lines,
                                          use_color=use_color,
                                          ascii_only=ascii_only)
            renderer.draw(frame)
            tick += 1

            if args.exit_when_done and runs and all(
                is_finished(r["state"], normalize_workers(r["state"]))
                for r in runs
            ):
                break
            time.sleep(args.interval)
    except KeyboardInterrupt:
        pass
    finally:
        try:
            signal.signal(signal.SIGWINCH, old_winch)
            signal.signal(signal.SIGTERM, old_term)
            if old_hup is not None:
                signal.signal(signal.SIGHUP, old_hup)
        except (ValueError, OSError):
            pass
        renderer.close()


if __name__ == "__main__":
    main()
