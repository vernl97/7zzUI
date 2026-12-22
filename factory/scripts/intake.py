#!/usr/bin/env python3
"""Turn open GitHub issues into factory work orders (``factory.py import-issues``).

Each issue becomes ``factory/queue/gh-<n>-<slug>.json`` with the same brief
shape the hand-written tickets use: a header, the issue body, and the standard
constraints from ``factory/templates/brief-constraints.md``. Issues that already
have a ``gh-<n>-*`` ticket in any lane are skipped. Stdlib only.
"""
from __future__ import annotations

import json
import re
from pathlib import Path
from typing import Callable

import factory

GhRunner = Callable[[list[str], Path], tuple[int, str, str]]

SEVERITY_PRIORITY_BASE = {"critical": 0, "high": 10, "medium": 30, "low": 100}
DEFAULT_PRIORITY_BASE = 100
SLUG_MAX_CHARS = 36
SEVERITY_RE = re.compile(r"\*\*Severity:?\*\*:?\s*([A-Za-z]+)", re.IGNORECASE)
UI_PREFIXES = ("Loadout/", "LoadoutWidgets/")


def slugify(title: str, max_chars: int = SLUG_MAX_CHARS) -> str:
    """Lowercase word slug, cut at a word boundary to ``max_chars``."""
    words = [w for w in re.split(r"[^a-z0-9]+", title.lower()) if w]
    slug = ""
    for word in words:
        candidate = f"{slug}-{word}" if slug else word
        if len(candidate) > max_chars:
            break
        slug = candidate
    return slug or (words[0][:max_chars] if words else "issue")


def ticket_id_for(number: int, title: str) -> str:
    return f"gh-{number:02d}-{slugify(title)}"


def priority_for(number: int, body: str) -> int:
    match = SEVERITY_RE.search(body or "")
    base = SEVERITY_PRIORITY_BASE.get(match.group(1).lower(), DEFAULT_PRIORITY_BASE) if match else DEFAULT_PRIORITY_BASE
    return base + number


def t4_checks_for(number: int, brief: str) -> list[str]:
    checks = [
        "Run full `swift test` in Packages/TrainingCore and Packages/LoadoutPersistence",
        "Run `scripts/check-unused.sh` (Periphery) and verify no new dead code",
        f"Confirm diff strictly fixes GitHub issue #{number} with no edits to Loadout.xcodeproj/project.pbxproj",
    ]
    if any(loc.startswith(UI_PREFIXES) for loc in factory.brief_locations(brief)):
        checks.append("Inspect touched SwiftUI views with Xcode MCP RenderPreview (light/dark mode)")
    return checks


def build_work_order(issue: dict, constraints: str) -> dict:
    number = int(issue["number"])
    title = str(issue.get("title") or "").strip()
    labels = ", ".join(str(label.get("name")) for label in issue.get("labels") or [] if label.get("name"))
    body = str(issue.get("body") or "").strip()
    brief = (
        f"Fix GitHub Issue #{number}: {title}\n"
        f"URL: {issue.get('url') or ''}\n"
        f"Labels: {labels}\n\n"
        f"{body}\n\n"
        f"{constraints.strip()}"
    )
    return {
        "id": ticket_id_for(number, title),
        "title": f"GH #{number}: {title}",
        "priority": priority_for(number, body),
        "gate": "fast",
        "plan": factory.PLAN_AUTO,
        "allow_guarded": False,
        "t4_checks": t4_checks_for(number, brief),
        "brief": brief,
    }


def existing_issue_numbers(paths: factory.FactoryPaths) -> set[int]:
    numbers: set[int] = set()
    for lane in (paths.queue_dir, paths.in_progress_dir, paths.ready_dir, paths.blocked_dir, paths.done_dir):
        if not lane.is_dir():
            continue
        for path in lane.glob("gh-*.json"):
            number = factory.issue_number_for(path.name)
            if number is not None:
                numbers.add(number)
    return numbers


def fetch_issues(label: str, limit: int, cwd: Path, gh_runner: GhRunner) -> list[dict]:
    rc, out, err = gh_runner(
        [
            "issue",
            "list",
            "--state",
            "open",
            "--label",
            label,
            "--limit",
            str(limit),
            "--json",
            "number,title,body,labels,url",
        ],
        cwd,
    )
    if rc != 0:
        raise RuntimeError(f"gh issue list failed: {err.strip()[:300]}")
    try:
        data = json.loads(out or "[]")
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"gh issue list returned invalid JSON: {exc}") from exc
    return sorted((i for i in data if isinstance(i, dict) and "number" in i), key=lambda i: int(i["number"]))


def import_issues(
    paths: factory.FactoryPaths,
    config: dict,
    label: str = "bug",
    limit: int = 20,
    dry_run: bool = False,
    gh_runner: GhRunner = factory.default_gh_runner,
) -> list[dict]:
    """Queue a work order per new open issue. Returns one record per issue seen."""
    constraints_file = paths.factory_dir / "templates" / "brief-constraints.md"
    constraints = constraints_file.read_text() if constraints_file.is_file() else ""
    known = existing_issue_numbers(paths)
    results: list[dict] = []
    for issue in fetch_issues(label, limit, paths.repo_root, gh_runner):
        number = int(issue["number"])
        if number in known:
            results.append({"number": number, "ticket_id": None, "action": "skipped"})
            continue
        work_order = build_work_order(issue, constraints)
        errors = factory.validate_work_order(work_order, config, paths.repo_root)
        if errors:
            results.append({"number": number, "ticket_id": work_order["id"], "action": "invalid", "errors": errors})
            continue
        if not dry_run:
            dest = paths.queue_dir / f"{work_order['id']}.json"
            dest.write_text(json.dumps(work_order, indent=2) + "\n")
        results.append(
            {"number": number, "ticket_id": work_order["id"], "action": "would-add" if dry_run else "queued"}
        )
    return results
