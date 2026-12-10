#!/bin/bash
# Architecture boundaries the compiler cannot enforce: layering and licensing rules.
# Each violation message below states why its rule exists.
set -euo pipefail

cd "$(dirname "$0")/.."

FAILURES=0
violation() {
    if [ -n "$2" ]; then
        FAILURES=$((FAILURES + 1))
        printf '✗ %s\n' "$1"
        printf '%s\n' "$2" | awk 'NR <= 10 { print "  " $0 }'
    fi
}

# 1. 7-Zip headers only in SevenZipKit/Internal.
KIT_MATCHES=$(grep -rnE --include='*.h' --include='*.m' --include='*.mm' '#include "(Common|Windows|7zip|C)/' SevenZipKit 2>/dev/null | grep -v '^SevenZipKit/Internal/' || true)
APP_MATCHES=$(grep -rnE '#include "(Common|Windows|7zip|C)/' 7zzUI 7zzUIFinder 7zzUIPreview 7zzUIThumbnail 7zzUITests 2>/dev/null || true)
MATCHES="$KIT_MATCHES"
if [ -n "$APP_MATCHES" ]; then
    if [ -n "$MATCHES" ]; then
        MATCHES=$(printf '%s\n%s' "$MATCHES" "$APP_MATCHES")
    else
        MATCHES="$APP_MATCHES"
    fi
fi
violation "7-Zip headers only in SevenZipKit/Internal (its BOOL clashes with Objective-C's)" "$MATCHES"

# 2. No Swift in the framework.
MATCHES=$(find SevenZipKit -name '*.swift' -print 2>/dev/null || true)
violation "no Swift in SevenZipKit (the Swift façade is MIT and lives in 7zzUI/SevenZip)" "$MATCHES"

# 3. Never spawn processes. The [^... .] before system excludes SwiftUI .system(...) fonts.
KIT_MATCHES=$(grep -rnE --include='*.h' --include='*.m' --include='*.mm' --include='*.cpp' --include='*.hpp' 'Process\(\)|NSTask|posix_spawn|(^|[^_a-zA-Z.])system\(|popen\(' SevenZipKit 2>/dev/null || true)
APP_MATCHES=$(grep -rnE --include='*.swift' 'Process\(\)|NSTask|posix_spawn|(^|[^_a-zA-Z.])system\(|popen\(' 7zzUI 7zzUIFinder 7zzUIPreview 7zzUIThumbnail 7zzUITests 2>/dev/null || true)
MATCHES="$KIT_MATCHES"
if [ -n "$APP_MATCHES" ]; then
    if [ -n "$MATCHES" ]; then
        MATCHES=$(printf '%s\n%s' "$MATCHES" "$APP_MATCHES")
    else
        MATCHES="$APP_MATCHES"
    fi
fi
violation "the app embeds the engine; never spawn 7zz or other processes" "$MATCHES"

# 4. Only the app, Quick Look preview and tests link the engine.
MATCHES=$(grep -rnE --include='*.swift' '^import SevenZipKit' 7zzUIFinder 7zzUIThumbnail 2>/dev/null || true)
violation "7zzUIFinder/7zzUIThumbnail must not import SevenZipKit (Finder hands off to the app)" "$MATCHES"

# 5. GUIDs defined once (in Scripts/engine/SevenZipKitInit.cpp, outside SevenZipKit).
MATCHES=$(grep -rnE '#include .*MyInitGuid\.h' SevenZipKit 2>/dev/null || true)
violation "don't include MyInitGuid.h (SevenZipKitInit.cpp defines the GUIDs; duplicates break linking)" "$MATCHES"

# 6. No external codecs. Ignore #-comment lines; exclude this script, which names the flag below.
MATCHES=$(grep -rnE -e '-DZ7_EXTERNAL_CODECS' 7zzUI.xcodeproj/project.pbxproj Scripts/*.sh Scripts/engine/*.mak 2>/dev/null | grep -v '^Scripts/check-architecture.sh:' | grep -vE '^[^:]*:[0-9]+:[[:space:]]*#' || true)
violation "no -DZ7_EXTERNAL_CODECS (changes class layouts, looks for codec dylibs)" "$MATCHES"

# 7. Engine is force-loaded.
if ! grep -qF -e '-force_load,$(SEVENZIP_ENGINE_DIR)/lib/lib7zip.a' 7zzUI.xcodeproj/project.pbxproj; then
    violation "lib7zip.a must be linked with -force_load or format registrars are dead-stripped" "7zzUI.xcodeproj/project.pbxproj: missing -force_load"
fi

if [ "$FAILURES" -eq 0 ]; then
    printf '✓ architecture\n'
    exit 0
fi
exit 1
