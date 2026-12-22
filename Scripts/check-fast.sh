#!/bin/bash
# Terse build + test check for agents: a passing run prints a few lines,
# a failing run prints only compiler/XCTest error lines, repo-relative.
# For the full log, run the xcodebuild command below directly.
#
# Default (no args): lint the changed Swift files and run only the tests
# mirrored to the working-tree changes (full suite if engine/project/
# fixtures changed; build-for-testing for untested Swift changes;
# skipped entirely if no code changes are affected).
# --all: lint everything, run package tests, full suite, and Periphery.
# --diff-base <ref>: diff against <ref>...HEAD plus working tree (safe for committed worktrees).
# Class[/method]...: lint changed files and run exactly those tests.
# SEVENZZUI_ADHOC=1 forces ad-hoc signing (automatic without an Apple Development identity).
# DERIVED_DATA_PATH=<path> or USE_LOCAL_DERIVED_DATA=1 isolates DerivedData for parallel worktrees.
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT=$(pwd -P)
DEST="platform=macOS,arch=$(uname -m)"

# Xcode 26's actool crashes on the Icon Composer app icon, so nothing builds before 27.
XCODE_MAJOR=$(xcodebuild -version 2>/dev/null | awk 'NR==1 {split($2, v, "."); print v[1]}')
if [ -z "$XCODE_MAJOR" ] || [ "$XCODE_MAJOR" -lt 27 ]; then
    printf '✗ Xcode 27 or later required (found %s): Xcode 26 cannot compile 7zzUI/7zzUI-icon.icon\n' "${XCODE_MAJOR:-none}"
    exit 1
fi

DD_PATH=""
if [ -n "${DERIVED_DATA_PATH:-}" ]; then
    DD_PATH="$DERIVED_DATA_PATH"
elif [ "${USE_LOCAL_DERIVED_DATA:-0}" = "1" ]; then
    DD_PATH="$REPO_ROOT/build/DerivedData-local"
fi

# The project carries the maintainer's DEVELOPMENT_TEAM. Without an Apple Development
# identity, sign ad hoc as CI does; app-group and keychain tests then skip themselves.
SIGN_ARGS=()
if [ "${SEVENZZUI_ADHOC:-}" = 1 ] || ! security find-identity -v -p codesigning 2>/dev/null | grep -q 'Apple Development'; then
    # Own DerivedData: switching signing in a shared one leaves the extensions
    # team-signed and validation fails ("not signed with the same certificate").
    if [ -z "$DD_PATH" ]; then
        DD_PATH="$REPO_ROOT/build/DerivedData-adhoc"
    fi
    SIGN_ARGS=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER=
        -derivedDataPath "$DD_PATH")
    printf '· ad-hoc signing; app-group tests skip\n'
elif [ -n "$DD_PATH" ]; then
    SIGN_ARGS=(-derivedDataPath "$DD_PATH")
fi

START=$(date +%s)
LOG=$(mktemp)
trap 'rm -f "$LOG"' EXIT

ALL=0
DIFF_BASE=""
EXPLICIT_ARGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --all)
            ALL=1
            shift
            ;;
        --diff-base)
            if [ $# -lt 2 ]; then
                printf '✗ --diff-base requires a git ref\n'
                exit 1
            fi
            DIFF_BASE="$2"
            shift 2
            ;;
        *)
            EXPLICIT_ARGS+=("$1")
            shift
            ;;
    esac
done

# Union of tracked changes (vs DIFF_BASE...HEAD or HEAD) and untracked files,
# de-duplicated in first-seen order; paths are repo-relative.
CHANGED=$({
    if [ -n "$DIFF_BASE" ]; then
        git diff --name-only "$DIFF_BASE"...HEAD
        git diff --name-only HEAD
    else
        git diff --name-only HEAD
    fi
    git ls-files --others --exclude-standard
} 2>/dev/null | awk '!seen[$0]++' || true)

# --- Lint -----------------------------------------------------------------
LINT_FILES=()
if [ "$ALL" -eq 0 ] && [ -n "$CHANGED" ]; then
    while IFS= read -r FILE; do
        [ -n "$FILE" ] || continue
        case "$FILE" in
            *.swift) ;;
            *) continue ;;
        esac
        case "$FILE" in
            7zzUI/*|7zzUIFinder/*|7zzUIPreview/*|7zzUIThumbnail/*|7zzUITests/*|Packages/SevenZipCore/*) ;;
            *) continue ;;
        esac
        # Deleted paths no longer exist on disk and cannot be linted.
        [ -f "$FILE" ] || continue
        LINT_FILES+=("$FILE")
    done <<< "$CHANGED"
fi

if [ -f .swift-format ]; then
    if [ "$ALL" -eq 1 ]; then
        if ! LINT_OUTPUT=$(xcrun swift-format lint --strict --recursive --parallel --configuration .swift-format 7zzUI 7zzUIFinder 7zzUIPreview 7zzUIThumbnail 7zzUITests Packages/SevenZipCore 2>&1); then
            if [ -n "$LINT_OUTPUT" ]; then
                printf '%s\n' "$LINT_OUTPUT"
            fi
            exit 1
        fi
        printf '✓ lint (all)\n'
    elif [ "${#LINT_FILES[@]}" -gt 0 ]; then
        if ! LINT_OUTPUT=$(xcrun swift-format lint --strict --parallel --configuration .swift-format "${LINT_FILES[@]}" 2>&1); then
            if [ -n "$LINT_OUTPUT" ]; then
                printf '%s\n' "$LINT_OUTPUT"
            fi
            exit 1
        fi
        printf '✓ lint (%s files)\n' "${#LINT_FILES[@]}"
    fi
fi

Scripts/check-architecture.sh || exit 1
python3 Scripts/check-localization.py || exit 1

# --- Decide which tests run (default mode only) ---------------------------
FULL=0
RUN_PKG_TESTS=0
TEST_FILES=()
TEST_CLASSES=()
UNTESTED=()

add_test_file() {
    local candidate=$1 existing already=0
    for existing in ${TEST_FILES[@]+"${TEST_FILES[@]}"}; do
        if [ "$existing" = "$candidate" ]; then
            already=1
            break
        fi
    done
    if [ "$already" -eq 0 ]; then
        TEST_FILES+=("$candidate")
    fi
}

add_test_class() {
    local candidate=$1 existing already=0
    for existing in ${TEST_CLASSES[@]+"${TEST_CLASSES[@]}"}; do
        if [ "$existing" = "$candidate" ]; then
            already=1
            break
        fi
    done
    if [ "$already" -eq 0 ]; then
        TEST_CLASSES+=("$candidate")
    fi
}

if [ "$ALL" -eq 0 ] && [ "${#EXPLICIT_ARGS[@]}" -eq 0 ] && [ -n "$CHANGED" ]; then
    # Full-suite triggers first: if any match, collection below is skipped.
    while IFS= read -r FILE; do
        [ -n "$FILE" ] || continue
        case "$FILE" in
            SevenZipKit/*|Scripts/engine/*|Scripts/build-7zip-engine.sh|Scripts/upstream-pin.sh|Vendor/*|7zzUI.xcodeproj/*|7zzUITests/Fixtures.swift|*.xcstrings|*.entitlements|*/Info.plist)
                FULL=1
                ;;
            Packages/SevenZipCore/*)
                RUN_PKG_TESTS=1
                FULL=1
                ;;
        esac
    done <<< "$CHANGED"

    if [ "$FULL" -eq 0 ]; then
        while IFS= read -r FILE; do
            [ -n "$FILE" ] || continue
            case "$FILE" in
                7zzUITests/*Tests.swift)
                    [ -f "$FILE" ] || continue
                    add_test_file "$FILE"
                    continue
                    ;;
            esac

            TEST_ROOT=""
            case "$FILE" in
                7zzUI/*.swift)
                    TEST_ROOT="7zzUITests"
                    ;;
                7zzUIFinder/*.swift|7zzUIPreview/*.swift|7zzUIThumbnail/*.swift)
                    TARGET=${FILE%%/*}
                    TEST_ROOT="7zzUITests/$TARGET"
                    ;;
                *)
                    continue
                    ;;
            esac

            REST=${FILE#*/}
            case "$REST" in
                */*) REL_DIR=${REST%/*} ;;
                *) REL_DIR="" ;;
            esac
            FILE_NAME=${REST##*/}
            BASE=${FILE_NAME%.swift}
            NAME=${BASE%%+*}
            if [ -n "$REL_DIR" ]; then
                TEST_DIR="$TEST_ROOT/$REL_DIR"
            else
                TEST_DIR="$TEST_ROOT"
            fi

            FOUND=0
            CANDIDATE="$TEST_DIR/${NAME}Tests.swift"
            if [ -f "$CANDIDATE" ]; then
                FOUND=1
                add_test_file "$CANDIDATE"
            fi
            for TF in "$TEST_DIR/${NAME}+"*Tests.swift; do
                [ -f "$TF" ] || continue
                FOUND=1
                add_test_file "$TF"
            done
            if [ "$FOUND" -eq 0 ]; then
                UNTESTED+=("$FILE")
            fi
        done <<< "$CHANGED"

        # A test file may declare several classes; de-duplicate them.
        for TF in ${TEST_FILES[@]+"${TEST_FILES[@]}"}; do
            CLASSES=$(grep -oE 'class [A-Za-z0-9_]+: XCTestCase' "$TF" | awk '{print $2}' | tr -d ':' || true)
            for CLS in $CLASSES; do
                add_test_class "$CLS"
            done
        done
    fi
fi

# --- SevenZipCore SPM tests -----------------------------------------------
if [ -d Packages/SevenZipCore ] && { [ "$ALL" -eq 1 ] || [ "$FULL" -eq 1 ] || [ "$RUN_PKG_TESTS" -eq 1 ]; }; then
    PKG_LOG=$(mktemp)
    if ! swift test --package-path Packages/SevenZipCore --quiet >"$PKG_LOG" 2>&1; then
        cat "$PKG_LOG"
        rm -f "$PKG_LOG"
        printf '✗ SevenZipCore tests failed\n'
        exit 1
    fi
    if grep -E '\.swift:[0-9]+:[0-9]+: warning: ' "$PKG_LOG" | grep -F "$REPO_ROOT/Packages/SevenZipCore/"; then
        rm -f "$PKG_LOG"
        printf '✗ Swift warnings in Packages/SevenZipCore\n'
        exit 1
    fi
    rm -f "$PKG_LOG"
    printf '✓ SevenZipCore tests\n'
fi

# --- Build / test ---------------------------------------------------------
# The -skip*/-onlyUsePackageVersionsFromResolvedFile flags skip package
# re-resolution on every run (~4s vs ~7s for a no-op build).
COMMON_ARGS=(-project 7zzUI.xcodeproj -scheme 7zzUI -destination "$DEST" -skipPackagePluginValidation -skipMacroValidation -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile)
ONLY_TESTING=()
ACTION=test
KIND=none
SKIP_BUILD=0
if [ "$ALL" -eq 1 ] || [ "$FULL" -eq 1 ]; then
    KIND=full
elif [ "${#EXPLICIT_ARGS[@]}" -gt 0 ]; then
    KIND=explicit
    for ARG in "${EXPLICIT_ARGS[@]}"; do
        ONLY_TESTING+=("-only-testing:7zzUITests/$ARG")
    done
elif [ "${#TEST_CLASSES[@]}" -gt 0 ]; then
    KIND=classes
    for CLS in "${TEST_CLASSES[@]}"; do
        ONLY_TESTING+=("-only-testing:7zzUITests/$CLS")
    done
elif [ "$ALL" -eq 0 ] && [ "$FULL" -eq 0 ] && [ "${#EXPLICIT_ARGS[@]}" -eq 0 ] && [ "${#TEST_CLASSES[@]}" -eq 0 ] && [ "${#LINT_FILES[@]}" -eq 0 ] && [ "${#UNTESTED[@]}" -eq 0 ]; then
    # No Swift, engine, project, or resource files changed: a build could
    # only compile the unchanged tree. Swift changes without a mirrored
    # test (LINT_FILES or UNTESTED non-empty) fall through to the build.
    SKIP_BUILD=1
else
    ACTION=build-for-testing
fi

STATUS=0
if [ "$SKIP_BUILD" -eq 1 ]; then
    SECS=$(( $(date +%s) - START ))
    printf '✓ build (skipped, no code changes)\n'
    printf '✓ tests (none affected) · %ss\n' "$SECS"
    # --- Periphery (matches CI gate) ----------------------------------------
    if command -v periphery >/dev/null 2>&1; then
        INDEX_STORE=""
        if [ -n "$DD_PATH" ] && [ -d "$DD_PATH/Index.noindex/DataStore" ]; then
            INDEX_STORE="$DD_PATH/Index.noindex/DataStore"
        else
            INDEX_STORE=$(ls -td ~/Library/Developer/Xcode/DerivedData/7zzUI-*/Index.noindex/DataStore 2>/dev/null | head -n 1 || true)
        fi
        if [ -n "$INDEX_STORE" ] && [ -d "$INDEX_STORE" ]; then
            if ! PERIPH_OUT=$(periphery scan --strict --skip-build --index-store-path "$INDEX_STORE" 2>&1); then
                printf '%s\n' "$PERIPH_OUT"
                printf '✗ periphery (unused code)\n'
                exit 1
            fi
            printf '✓ periphery\n'
        fi
    fi
    exit 0
elif [ "${#ONLY_TESTING[@]}" -gt 0 ]; then
    xcodebuild "${COMMON_ARGS[@]}" "$ACTION" "${ONLY_TESTING[@]}" ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} >"$LOG" 2>&1 || STATUS=$?
else
    xcodebuild "${COMMON_ARGS[@]}" "$ACTION" ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} >"$LOG" 2>&1 || STATUS=$?
fi

SECS=$(( $(date +%s) - START ))

# -warnings-as-errors does not promote warnings that reach us through a
# @preconcurrency import (XCTest's nonisolated setUp/tearDown in a @MainActor
# test class was 131 of them), so any Swift warning in our sources fails here.
SWIFT_WARNINGS=$(grep -E '\.swift:[0-9]+:[0-9]+: warning: ' "$LOG" | grep -F "$REPO_ROOT/" || true)
if [ "$STATUS" -eq 0 ] && [ -n "$SWIFT_WARNINGS" ]; then
    STATUS=1
fi

if [ "$STATUS" -eq 0 ]; then
    printf '✓ build\n'
    EXECUTED=$(grep -oE 'Executed [0-9]+ tests?' "$LOG" | tail -n 1 || true)
    N=""
    if [ -n "$EXECUTED" ]; then
        N=$(printf '%s\n' "$EXECUTED" | awk '{print $2}')
    fi
    if [ "$KIND" = "full" ]; then
        if [ -n "$N" ]; then
            printf '✓ tests: %s passed, full suite (%ss)\n' "$N" "$SECS"
        else
            printf '✓ tests: full suite (%ss)\n' "$SECS"
        fi
    elif [ "$KIND" = "explicit" ]; then
        if [ -n "$N" ]; then
            printf '✓ tests: %s passed (%ss)\n' "$N" "$SECS"
        else
            printf '✓ tests passed (%ss)\n' "$SECS"
        fi
    elif [ "$KIND" = "classes" ]; then
        CLASS_DISPLAY=""
        IDX=0
        for CLS in "${TEST_CLASSES[@]}"; do
            IDX=$((IDX + 1))
            if [ "$IDX" -gt 3 ]; then
                break
            fi
            if [ -n "$CLASS_DISPLAY" ]; then
                CLASS_DISPLAY="$CLASS_DISPLAY, $CLS"
            else
                CLASS_DISPLAY="$CLS"
            fi
        done
        if [ "${#TEST_CLASSES[@]}" -gt 3 ]; then
            CLASS_DISPLAY="$CLASS_DISPLAY, …"
        fi
        if [ -n "$N" ]; then
            printf '✓ tests: %s passed in %s (%ss)\n' "$N" "$CLASS_DISPLAY" "$SECS"
        else
            printf '✓ tests passed in %s (%ss)\n' "$CLASS_DISPLAY" "$SECS"
        fi
    else
        printf '✓ tests: none affected (%ss)\n' "$SECS"
    fi
    if [ "${#UNTESTED[@]}" -gt 0 ]; then
        UNTESTED_DISPLAY=""
        IDX=0
        for FILE in "${UNTESTED[@]}"; do
            IDX=$((IDX + 1))
            if [ "$IDX" -gt 3 ]; then
                break
            fi
            if [ -n "$UNTESTED_DISPLAY" ]; then
                UNTESTED_DISPLAY="$UNTESTED_DISPLAY, $FILE"
            else
                UNTESTED_DISPLAY="$FILE"
            fi
        done
        if [ "${#UNTESTED[@]}" -gt 3 ]; then
            UNTESTED_DISPLAY="$UNTESTED_DISPLAY, …"
        fi
        printf '· untested changes: %s\n' "$UNTESTED_DISPLAY"
    fi
    # --- Periphery (matches CI gate) ----------------------------------------
    if command -v periphery >/dev/null 2>&1; then
        INDEX_STORE=""
        if [ -n "$DD_PATH" ] && [ -d "$DD_PATH/Index.noindex/DataStore" ]; then
            INDEX_STORE="$DD_PATH/Index.noindex/DataStore"
        else
            INDEX_STORE=$(ls -td ~/Library/Developer/Xcode/DerivedData/7zzUI-*/Index.noindex/DataStore 2>/dev/null | head -n 1 || true)
        fi
        if [ -n "$INDEX_STORE" ] && [ -d "$INDEX_STORE" ]; then
            if ! PERIPH_OUT=$(periphery scan --strict --skip-build --index-store-path "$INDEX_STORE" 2>&1); then
                printf '%s\n' "$PERIPH_OUT"
                printf '✗ periphery (unused code)\n'
                exit 1
            fi
            printf '✓ periphery\n'
        fi
    fi
    exit 0
fi

# Failing: only error/failure lines, de-duplicated, repo-relative.
# Not -quiet: it drops XCTest's assertion lines; the log is filtered here anyway.
MATCHED=$(grep -E '^[^ ]+:[0-9]+(:[0-9]+)?: (fatal )?error: |^[^ ]+\.swift:[0-9]+:[0-9]+: warning: |^ld: |^Undefined symbols|Test Case .* crashed|Restarting after unexpected exit' "$LOG" | awk -v root="$REPO_ROOT/" '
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
