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

# 1. 7-Zip headers only in the C++ translation units. Every Obj-C/Obj-C++ file
#    (Internal/ included) and the plain-C++ *Core.hpp headers the .mm files
#    import must reach neither 7-Zip headers nor the private C++ headers
#    (*Internal.hpp, *Impl.hpp, SZKStatus.hpp) that pull them in.
KIT_MATCHES=$(grep -nE '#(include|import) "((Common|Windows|7zip|C)/|.*(Internal|Impl)\.hpp"|.*SZKStatus\.hpp")' \
    $(find SevenZipKit \( -name '*.h' -o -name '*.m' -o -name '*.mm' \) -print) SevenZipKit/Internal/*Core.hpp 2>/dev/null || true)
APP_MATCHES=$(grep -rnE '#include "(Common|Windows|7zip|C)/' 7zzUI 7zzUIFinder 7zzUIPreview 7zzUIThumbnail 7zzUITests 2>/dev/null || true)
MATCHES="$KIT_MATCHES"
if [ -n "$APP_MATCHES" ]; then
    if [ -n "$MATCHES" ]; then
        MATCHES=$(printf '%s\n%s' "$MATCHES" "$APP_MATCHES")
    else
        MATCHES="$APP_MATCHES"
    fi
fi
violation "7-Zip headers only in SevenZipKit/Internal/*.cpp and private .hpp (its BOOL clashes with Objective-C's)" "$MATCHES"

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

# 8. Tests mirror sources: 7zzUITests/<Dir>/<Name>Tests.swift covers
#    7zzUI/<Dir>/<Name>.swift (or <stem>.swift in another target's tree,
#    for a <Name>+<Aspect>Tests.swift the part before the first +).
#    Root-level helpers such as Fixtures.swift do not end in Tests.swift.
MATCHES=""
while IFS= read -r test_file; do
    rel=${test_file#7zzUITests/}
    case "$rel" in
        */*) ;;
        *)
            if [ -n "$MATCHES" ]; then
                MATCHES=$(printf '%s\n%s' "$MATCHES" "$test_file")
            else
                MATCHES="$test_file"
            fi
            continue
            ;;
    esac
    stem=${rel%Tests.swift}
    base=${stem##*/}
    if [ -f "7zzUI/$stem.swift" ] || [ -f "$stem.swift" ] || [ -f "Packages/SevenZipCore/Sources/SevenZipCore/$base.swift" ] || compgen -G "Packages/SevenZipCore/Sources/SevenZipCore/*/$base.swift" >/dev/null; then
        continue
    fi
    case "$base" in
        *+*)
            before_plus=${base%%+*}
            case "$stem" in
                */*) plus_candidate=${stem%/*}/$before_plus ;;
                *) plus_candidate=$before_plus ;;
            esac
            if [ -f "7zzUI/$plus_candidate.swift" ] || [ -f "$plus_candidate.swift" ] || [ -f "Packages/SevenZipCore/Sources/SevenZipCore/$before_plus.swift" ] || compgen -G "Packages/SevenZipCore/Sources/SevenZipCore/*/$before_plus.swift" >/dev/null; then
                continue
            fi
            ;;
    esac
    if [ -n "$MATCHES" ]; then
        MATCHES=$(printf '%s\n%s' "$MATCHES" "$test_file")
    else
        MATCHES="$test_file"
    fi
done < <(find 7zzUITests -name '*Tests.swift' -type f | sort)
violation "tests mirror sources: 7zzUI/<Dir>/<Name>.swift ↔ 7zzUITests/<Dir>/<Name>Tests.swift (or <Name>+<Aspect>Tests.swift)" "$MATCHES"

# 9. Keep Swift source files focused (<= 400 lines across app, extensions, tests, and packages).
#    Split large types into Type+Topic.swift or extract SwiftUI subviews.
MATCHES=$(wc -l $(find 7zzUI 7zzUIFinder 7zzUIPreview 7zzUIThumbnail 7zzUITests Packages/SevenZipCore/Sources -name '*.swift' -type f 2>/dev/null | sort) 2>/dev/null \
    | awk '$2 != "total" && $1 > 400 { printf "%s: %d lines (limit 400)\n", $2, $1 }' || true)
violation "Swift files must stay <= 400 lines (split into Type+Topic.swift or extract subviews)" "$MATCHES"

# 10. SevenZipCore stays pure Foundation (no UI/engine/app-framework imports or forbidden singletons).
if [ -d Packages/SevenZipCore/Sources ]; then
    MATCHES=$(grep -rnE --include='*.swift' '^\s*import\s+(SwiftUI|AppKit|Cocoa|SevenZipKit|Sparkle|QuickLook|QuickLookUI|FinderSync|UniformTypeIdentifiers)\b' Packages/SevenZipCore/Sources 2>/dev/null || true)
    violation "SevenZipCore must stay Foundation-only (no UI, extension, or SevenZipKit imports)" "$MATCHES"

    CORE_NON_PORT=$(find Packages/SevenZipCore/Sources/SevenZipCore -name '*.swift' -not -path '*/Ports/*' -type f 2>/dev/null | sort)
    if [ -n "$CORE_NON_PORT" ]; then
        MATCHES=$(grep -nE 'UserDefaults\.standard|NSWorkspace\.shared|NotificationCenter\.default' $CORE_NON_PORT 2>/dev/null || true)
        violation "SevenZipCore must inject ports instead of UserDefaults.standard / NSWorkspace.shared / NotificationCenter.default outside Ports/" "$MATCHES"
    fi
fi

# 11. SevenZipKit must remain a dynamic framework (LGPL relinking).
if ! grep -A 25 'name = SevenZipKit;' 7zzUI.xcodeproj/project.pbxproj | grep -qF 'productType = "com.apple.product-type.framework";'; then
    violation "SevenZipKit must remain a dynamic framework (LGPL relinking)" "7zzUI.xcodeproj/project.pbxproj: SevenZipKit productType changed"
fi

# 12. Codebase map stays fresh (Scripts/gen-map.sh).
if [ -x Scripts/gen-map.sh ]; then
    if ! MAP_OUT=$(Scripts/gen-map.sh --check 2>&1); then
        violation "docs/CODEBASE_MAP.md must stay fresh (run make format or Scripts/gen-map.sh)" "$MAP_OUT"
    fi
fi

if [ "$FAILURES" -eq 0 ]; then
    printf '✓ architecture\n'
    exit 0
fi
exit 1
