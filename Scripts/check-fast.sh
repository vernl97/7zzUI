#!/bin/bash
# Terse build + test check for agents: a passing run prints a few lines,
# a failing run prints only compiler/XCTest error lines, repo-relative.
# For the full log, run the xcodebuild command below directly.
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT=$(pwd -P)
DEST="platform=macOS,arch=$(uname -m)"
START=$(date +%s)
LOG=$(mktemp)
trap 'rm -f "$LOG"' EXIT

if [ -f .swift-format ]; then
    if ! LINT_OUTPUT=$(xcrun swift-format lint --strict --recursive --parallel --configuration .swift-format 7zzUI 7zzUIFinder 7zzUIPreview 7zzUIThumbnail 7zzUITests 2>&1); then
        if [ -n "$LINT_OUTPUT" ]; then
            printf '%s\n' "$LINT_OUTPUT"
        fi
        exit 1
    fi
    printf '✓ lint\n'
fi

Scripts/check-architecture.sh || exit 1

ONLY_TESTING=()
for ARG in "$@"; do
    ONLY_TESTING+=("-only-testing:7zzUITests/$ARG")
done

STATUS=0
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI -destination "$DEST" test ${ONLY_TESTING[@]+"${ONLY_TESTING[@]}"} >"$LOG" 2>&1 || STATUS=$?

SECS=$(( $(date +%s) - START ))

if [ "$STATUS" -eq 0 ]; then
    printf '✓ build\n'
    EXECUTED=$(grep -oE 'Executed [0-9]+ tests?' "$LOG" | tail -n 1 || true)
    if [ -n "$EXECUTED" ]; then
        N=$(printf '%s\n' "$EXECUTED" | awk '{print $2}')
        printf '✓ tests: %s passed (%ss)\n' "$N" "$SECS"
    else
        printf '✓ tests passed (%ss)\n' "$SECS"
    fi
    exit 0
fi

# Failing: only error/failure lines, de-duplicated, repo-relative.
# Not -quiet: it drops XCTest's assertion lines; the log is filtered here anyway.
MATCHED=$(grep -E '^[^ ]+:[0-9]+(:[0-9]+)?: (fatal )?error: |^ld: |^Undefined symbols|Test Case .* crashed|Restarting after unexpected exit' "$LOG" | awk -v root="$REPO_ROOT/" '
    {
        i = index($0, root)
        if (i > 0) $0 = substr($0, 1, i - 1) substr($0, i + length(root))
    }
    !seen[$0]++
' || true)
if [ -n "$MATCHED" ]; then
    COUNT=$(printf '%s\n' "$MATCHED" | wc -l | tr -d ' ')
    printf '%s\n' "$MATCHED" | awk 'NR <= 40'
    if [ "$COUNT" -gt 40 ]; then
        printf '… (%s more)\n' "$((COUNT - 40))"
    fi
else
    tail -n 20 "$LOG"
fi
printf '✗ check failed (%ss)\n' "$SECS"
exit 1
