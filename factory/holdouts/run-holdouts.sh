#!/usr/bin/env bash
# Run permanent black-box holdout checks for 7zzUI.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

echo "==> Contracts holdout (entitlements, LGPL/engine pin, localization)"
python3 factory/holdouts/check_contracts.py

echo "==> Swift Testing holdout suite (SevenZipHoldouts)"
swift test --package-path factory/holdouts --quiet

echo "holdouts: PASS"
