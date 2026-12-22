#!/usr/bin/env python3
"""Measure the factory reviewer against known-good and seeded-bad diffs.

``factory.py review-eval`` applies each fixture in
``factory/tests/review_fixtures/<name>/`` (``fixture.json`` + ``change.patch``)
to a detached worktree at the fixture's base commit, runs the same read-only
reviewer the factory uses, and reports whether it reached the expected verdict.
This makes real model calls, so it is a manual command, not a unit test.
"""
from __future__ import annotations

import json
import secrets
import time
from pathlib import Path

import factory
import swarm

PASSED_VERIFY = {"command": "scripts/check-fast.sh", "ok": True, "returncode": 0}


def load_fixtures(fixtures_dir: Path, only: list[str] | None = None) -> list[dict]:
    fixtures: list[dict] = []
    for directory in sorted(p for p in fixtures_dir.iterdir() if p.is_dir()) if fixtures_dir.is_dir() else []:
        if only and directory.name not in only:
            continue
        meta_path = directory / "fixture.json"
        patch_path = directory / "change.patch"
        if not meta_path.is_file() or not patch_path.is_file():
            continue
        meta = json.loads(meta_path.read_text())
        meta["name"] = directory.name
        meta["patch"] = patch_path
        fixtures.append(meta)
    return fixtures


def _apply_fixture(paths: factory.FactoryPaths, fixture: dict) -> tuple[Path, list[str]]:
    worktree = paths.worktrees_dir / f"review-eval-{fixture['name']}"
    factory._remove_worktree(paths.repo_root, worktree)
    added = factory._git(paths.repo_root, "worktree", "add", "--detach", str(worktree), fixture["base"])
    if added.returncode != 0:
        raise RuntimeError(f"worktree add failed: {added.stderr.strip()[:300]}")
    applied = factory._git(worktree, "apply", "--whitespace=nowarn", str(fixture["patch"]))
    if applied.returncode != 0:
        factory._remove_worktree(paths.repo_root, worktree)
        raise RuntimeError(f"patch did not apply: {applied.stderr.strip()[:300]}")
    # Intent-to-add so new files show up in the reviewer's `git diff`.
    factory._git(worktree, "add", "-A", "-N")
    changed = factory._git(worktree, "diff", "--name-only").stdout.split()
    return worktree, changed


def run_reviewer(worktree: Path, brief: str, changed: list[str], config: dict, log_dir: Path) -> dict:
    model = str(config.get("default_model") or swarm.DEFAULT_MODEL)
    budgets = config.get("budgets") if isinstance(config.get("budgets"), dict) else {}
    timeout = int(budgets.get("worker_timeout") or 300)
    max_time = int(budgets.get("worker_max_time") or 1200)
    checklist = [str(c) for c in config.get("review_checklist") or [] if str(c).strip()]
    task = swarm.build_review_task(
        "review", brief, [], changed, PASSED_VERIFY, str(worktree), model, timeout, max_time,
        review_checklist=checklist,
    )
    log_dir.mkdir(parents=True, exist_ok=True)
    run_id = f"review-eval-{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(2)}"
    tracker = swarm.StateTracker(
        [task], model, str(log_dir / "state.json"), run_id, log_dir,
        default_timeout=timeout, default_max_time=max_time,
    )
    try:
        result = swarm.run_worker(
            task, model, timeout, max_time, 4000, log_dir, tracker,
            True, False, not swarm._opencode_service_running(), 0, "review", "swarm:review",
        )
    finally:
        tracker.finish()
    summary = result.get("summary") or ""
    lenient, items, missing = swarm.resolve_review_verdict(summary, checklist, strict=False)
    strict, _, _ = swarm.resolve_review_verdict(summary, checklist, strict=True)
    return {
        "status": result.get("status"),
        "verdict": lenient if result.get("status") == "ok" else None,
        "strict_verdict": strict if result.get("status") == "ok" else None,
        "items": items,
        "missing": missing,
        "tokens": swarm.sum_tokens([result]),
        "duration_seconds": result.get("duration_seconds"),
        "log_file": result.get("log_file"),
    }


def format_report(rows: list[dict]) -> str:
    def rate(expect: str, key: str) -> str:
        subset = [r for r in rows if r["expect"] == expect]
        if not subset:
            return "n/a"
        hits = sum(1 for r in subset if r.get(key) == expect)
        return f"{hits}/{len(subset)} ({round(100 * hits / len(subset))}%)"

    lines = [
        "# Reviewer evaluation",
        "",
        f"- Bad diffs caught: {rate('FAIL', 'verdict')} (strict mode: {rate('FAIL', 'strict_verdict')})",
        f"- Good diffs passed: {rate('PASS', 'verdict')} (strict mode: {rate('PASS', 'strict_verdict')})",
        "",
        "| Fixture | Expect | Verdict | Strict | Items | Tokens | Seconds |",
        "| --- | --- | --- | --- | --- | --- | --- |",
    ]
    for r in rows:
        items = "".join("✓" if i["status"] == "PASS" else "✗" for i in r.get("items") or []) or "—"
        lines.append(
            f"| {r['name']} | {r['expect']} | {r.get('verdict') or r.get('error') or '—'} | "
            f"{r.get('strict_verdict') or '—'} | {items} | {r.get('tokens') or 0:,} | "
            f"{float(r.get('duration_seconds') or 0):.0f} |"
        )
    lines.append("")
    for r in rows:
        lines.append(f"- `{r['name']}`: {r.get('defect', '')}")
    return "\n".join(lines) + "\n"


def main(
    paths: factory.FactoryPaths,
    config: dict,
    fixtures_dir: Path,
    only: list[str] | None = None,
) -> int:
    fixtures = load_fixtures(fixtures_dir, only)
    if not fixtures:
        print(f"review-eval: no fixtures in {fixtures_dir}")
        return 1
    stamp = time.strftime("%Y%m%d-%H%M%S")
    out_dir = paths.runs_dir / f"review-eval-{stamp}"
    rows: list[dict] = []
    for fixture in fixtures:
        row = {"name": fixture["name"], "expect": fixture.get("expect", "FAIL"), "defect": fixture.get("defect", "")}
        print(f"review-eval: {fixture['name']} (expect {row['expect']}) ...", flush=True)
        worktree = None
        try:
            worktree, changed = _apply_fixture(paths, fixture)
            row.update(run_reviewer(worktree, fixture.get("brief", ""), changed, config, out_dir / fixture["name"]))
        except Exception as exc:  # noqa: BLE001 - record and continue with the next fixture
            row["error"] = f"{type(exc).__name__}: {exc}"
        finally:
            if worktree is not None:
                factory._remove_worktree(paths.repo_root, worktree)
        print(f"  -> {row.get('verdict') or row.get('error')} (strict {row.get('strict_verdict')})", flush=True)
        rows.append(row)
    report = format_report(rows)
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "report.md").write_text(report)
    (out_dir / "results.json").write_text(json.dumps(rows, indent=2, default=str) + "\n")
    print(report)
    print(f"review-eval: report written to {out_dir / 'report.md'}")
    return 0
