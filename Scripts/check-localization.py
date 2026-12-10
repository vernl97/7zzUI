#!/usr/bin/env python3
"""Gate requiring every user-facing string in every shipped language.
Brand/format-only names opt out with Xcode's own "shouldTranslate" : false.
Without this, a new key can silently ship untranslated in some locales."""

import json
import re
import subprocess
import sys
from pathlib import Path


def required_locales(root):
    pbxproj = (root / "7zzUI.xcodeproj" / "project.pbxproj").read_text(encoding="utf-8")
    match = re.search(r"knownRegions\s*=\s*\((.*?)\);", pbxproj, re.DOTALL)
    if not match:
        raise SystemExit("knownRegions not found in project.pbxproj")
    locales = []
    for entry in match.group(1).split(","):
        entry = entry.strip().strip('"')
        if entry and entry not in ("en", "Base"):
            locales.append(entry)
    return locales


def main():
    root = Path(__file__).resolve().parent.parent
    required = required_locales(root)
    required_set = set(required)

    catalogs = subprocess.run(
        ["git", "ls-files", "*.xcstrings"],
        cwd=root,
        check=True,
        capture_output=True,
        text=True,
    ).stdout.splitlines()

    problems = []
    total_keys = 0
    for catalog in catalogs:
        data = json.loads((root / catalog).read_text(encoding="utf-8"))
        for key, entry in data.get("strings", {}).items():
            if entry.get("shouldTranslate") is False:
                continue
            if entry.get("extractionState") == "stale":
                continue
            total_keys += 1
            localizations = entry.get("localizations", {})
            for loc in required:
                loc_entry = localizations.get(loc)
                string_unit = loc_entry.get("stringUnit", {}) if loc_entry else {}
                value = string_unit.get("value") if isinstance(string_unit, dict) else None
                has_value = bool(value)
                has_variations = bool(loc_entry.get("variations")) if loc_entry else False
                if loc_entry is None or (not has_value and not has_variations):
                    problems.append(f'{catalog}: "{key[:50]}": missing {loc}')
                elif isinstance(string_unit, dict) and string_unit.get("state") == "new":
                    problems.append(f'{catalog}: "{key[:50]}": untranslated {loc}')
            for loc in localizations:
                if loc != "en" and loc not in required_set:
                    problems.append(f'{catalog}: "{key[:50]}": unknown locale {loc}')

    if problems:
        for line in problems[:30]:
            print(line)
        if len(problems) > 30:
            print(f"… ({len(problems) - 30} more)")
        print(f"✗ localization: {len(problems)} problems")
        return 1

    print(f"✓ localization ({total_keys} keys × {len(required)} languages)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
