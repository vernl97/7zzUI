#!/usr/bin/env python3
"""Static black-box contract checks for 7zzUI.

Checks:
1. Minimal entitlements match factory/holdouts/entitlements_golden.json.
2. SevenZipKit stays a dynamic framework with -force_load and no -DZ7_EXTERNAL_CODECS.
3. Vendor/7zip tarball SHA-256 matches Scripts/upstream-pin.sh.
4. Localization catalogs pass Scripts/check-localization.py.
"""
from __future__ import annotations

import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GOLDEN_PATH = Path(__file__).resolve().parent / "entitlements_golden.json"
ENTITLEMENTS = [
    "7zzUI/7zzUI.entitlements",
    "7zzUIFinder/7zzUIFinder.entitlements",
    "7zzUIPreview/7zzUIPreview.entitlements",
    "7zzUIThumbnail/7zzUIThumbnail.entitlements",
]


def load_entitlements() -> dict[str, dict]:
    result: dict[str, dict] = {}
    for rel in ENTITLEMENTS:
        proc = subprocess.run(
            ["plutil", "-convert", "json", "-o", "-", str(ROOT / rel)],
            check=True,
            capture_output=True,
            text=True,
        )
        result[rel] = json.loads(proc.stdout)
    return result


def check_entitlements(update: bool) -> list[str]:
    current = load_entitlements()
    if update:
        GOLDEN_PATH.write_text(json.dumps(current, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(f"check_contracts: updated {GOLDEN_PATH.relative_to(ROOT)}")
        return []
    if not GOLDEN_PATH.is_file():
        return [f"missing golden entitlements snapshot: {GOLDEN_PATH}"]
    golden = json.loads(GOLDEN_PATH.read_text(encoding="utf-8"))
    if current != golden:
        return ["entitlements drifted from factory/holdouts/entitlements_golden.json"]
    return []


def check_lgpl_and_engine_pin() -> list[str]:
    errors: list[str] = []
    pbx = (ROOT / "7zzUI.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
    if 'productType = "com.apple.product-type.framework";' not in pbx:
        errors.append("SevenZipKit must remain a dynamic framework")
    if "-force_load,$(SEVENZIP_ENGINE_DIR)/lib/lib7zip.a" not in pbx:
        errors.append("missing -force_load for lib7zip.a")
    if "-DZ7_EXTERNAL_CODECS" in pbx:
        errors.append("forbidden -DZ7_EXTERNAL_CODECS flag in project.pbxproj")

    pin_text = (ROOT / "Scripts/upstream-pin.sh").read_text(encoding="utf-8")
    tar_m = re.search(r'SEVENZIP_TARBALL="([^"]+)"', pin_text)
    sha_m = re.search(r'SEVENZIP_SHA256="([0-9a-f]{64})"', pin_text)
    if not tar_m or not sha_m:
        errors.append("could not parse SEVENZIP_TARBALL/SEVENZIP_SHA256 from Scripts/upstream-pin.sh")
    else:
        tar_path = ROOT / "Vendor/7zip" / tar_m.group(1)
        if not tar_path.is_file():
            errors.append(f"missing pinned upstream tarball: {tar_path.relative_to(ROOT)}")
        else:
            digest = hashlib.sha256(tar_path.read_bytes()).hexdigest()
            if digest != sha_m.group(1):
                errors.append(f"upstream tarball SHA-256 mismatch ({digest} != {sha_m.group(1)})")
    return errors


def check_localization() -> list[str]:
    proc = subprocess.run(
        [sys.executable, str(ROOT / "Scripts/check-localization.py")],
        cwd=ROOT,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        return [f"localization check failed: {(proc.stdout + proc.stderr).strip()}"]
    return []


def main() -> int:
    update = "--update" in sys.argv
    errors = []
    errors.extend(check_entitlements(update=update))
    if not update:
        errors.extend(check_lgpl_and_engine_pin())
        errors.extend(check_localization())
    if errors:
        print("check_contracts: FAIL", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1
    if not update:
        print("check_contracts: PASS (entitlements, LGPL/engine pin, localization)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
