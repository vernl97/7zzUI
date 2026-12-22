#!/bin/sh
#
# Checks rather than claims: build the app and verify that the engine it
# carries actually works.
#
#     Scripts/smoke-test.sh [Debug|Release]
#
# Release is the interesting one -- that is where the framework has to come out
# universal.
#
set -eu

CONFIG=${1:-Release}
REPO_ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
. "$REPO_ROOT/Scripts/upstream-pin.sh"
WORK=$(mktemp -d)
# Keep the work dir (and the logs failure messages point at) when anything fails.
trap 'status=$?; if [ "$status" -eq 0 ]; then rm -rf "$WORK"; else printf "logs kept in %s\n" "$WORK" >&2; fi' EXIT

# The checks below include team signing and the app group, which an ad-hoc build cannot
# pass; say so up front rather than failing them one by one.
if ! security find-identity -v -p codesigning 2>/dev/null | grep -q 'Apple Development'; then
    printf 'smoke test needs an Apple Development identity for the project team; use Scripts/check-fast.sh --all instead\n' >&2
    exit 2
fi

pass=0
fail=0
check() {  # check <description> <expected> <actual>
    if [ "$2" = "$3" ]; then
        printf '  ok    %s\n' "$1"
        pass=$((pass + 1))
    else
        printf '  FAIL  %s\n        expected: %s\n        actual:   %s\n' "$1" "$2" "$3"
        fail=$((fail + 1))
    fi
}

# `xcodebuild -scheme` with no destination resolves to this Mac and narrows
# ARCHS to the native one, so a Release build comes out arm64-only. The generic
# destination is what produces the universal binary we ship.
printf 'building 7zzUI (%s)\n' "$CONFIG"
xcodebuild -project "$REPO_ROOT/7zzUI.xcodeproj" -scheme 7zzUI -configuration "$CONFIG" \
           -destination 'generic/platform=macOS' \
           -derivedDataPath "$WORK/dd" build >"$WORK/build.log" 2>&1 || {
    tail -40 "$WORK/build.log" >&2
    printf 'build failed; full log at %s\n' "$WORK/build.log" >&2
    exit 1
}

PRODUCTS="$WORK/dd/Build/Products/$CONFIG"
if [ "$CONFIG" = "Debug" ]; then
    APP_NAME=7zzUIDebug
else
    APP_NAME=7zzUI
fi
APP="$PRODUCTS/$APP_NAME.app"
FRAMEWORKS="$APP/Contents/Frameworks"
BINARY="$FRAMEWORKS/SevenZipKit.framework/Versions/A/SevenZipKit"

printf '\nbundle layout\n'
check "the app exists"              "yes" "$([ -d "$APP" ] && echo yes || echo no)"
check "the app signature is valid"  "yes" "$(codesign --verify --deep --strict "$APP" 2>/dev/null && echo yes || echo no)"
check "the framework is embedded"   "yes" "$([ -f "$BINARY" ] && echo yes || echo no)"
check "the framework is signed"     "yes" "$(codesign -v "$FRAMEWORKS/SevenZipKit.framework" 2>/dev/null && echo yes || echo no)"
check "licence texts ship with it"  "3"   "$(find "$FRAMEWORKS/SevenZipKit.framework/Versions/A/Resources" -name '7-Zip-*' 2>/dev/null | wc -l | tr -d ' ')"
# The About window shows all four; the app's own is a copy of LICENSE.
check "the app's licence ships"     "yes" "$(cmp -s "$APP/Contents/Resources/7zzUI-License.txt" "$REPO_ROOT/LICENSE" && echo yes || echo no)"

printf '\nlinkage\n'
# Upstream's dylib is born as b/m_arm64/7z.so, which the app
# cannot load.
check "install_name is @rpath-relative" \
      "@rpath/SevenZipKit.framework/Versions/A/SevenZipKit" \
      "$(otool -D "$BINARY" | tail -1)"

# Nothing from Homebrew, nothing to install alongside. Note that otool prints
# one section per slice for a universal binary, so collect and dedupe the
# indented dependency lines rather than slicing by line number.
foreign=$(otool -L "$BINARY" \
          | grep '^	' | awk '{print $1}' | sort -u \
          | grep -vE '^(/usr/lib/|/System/Library/Frameworks/|@rpath/SevenZipKit\.framework/)' \
          | tr '\n' ' ')
check "no non-system dependencies" "" "$foreign"

if [ "$CONFIG" = "Release" ]; then
    check "the framework is universal" "x86_64 arm64" "$(lipo -archs "$BINARY")"
    check "the app is universal"       "x86_64 arm64" "$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
    for x in 7zzUIFinder 7zzUIPreview 7zzUIThumbnail; do
        check "$x is universal" "x86_64 arm64" "$(lipo -archs "$APP/Contents/PlugIns/$x.appex/Contents/MacOS/$x")"
    done
fi

printf '\nengine\n'
# Ask the engine what it can actually do. This is the part that catches a
# -force_load regression: drop that flag and every check above still passes
# while the count here falls to zero.
#
# Headers come from the build products copy, because the embedded one has had
# them stripped on copy. The binary that gets *loaded* is still the embedded
# one -- install_name is @rpath-relative and the rpath below points into the
# app bundle -- and the probe reports back which copy it got.
cat > "$WORK/probe.m" <<'PROBE'
#import <SevenZipKit/SevenZipKit.h>
#import <stdio.h>
int main(void) {
    @autoreleasepool {
        NSMutableArray *writable = [NSMutableArray array];
        for (SZKFormat *f in SZKEngine.writableFormats) [writable addObject:f.name];
        [writable sortUsingSelector:@selector(compare:)];
        printf("%s\n", SZKEngine.upstreamVersion.UTF8String);
        printf("%lu\n", (unsigned long)SZKEngine.formats.count);
        printf("%s\n", [writable componentsJoinedByString:@" "].UTF8String);
        printf("%s\n", [[SZKEngine formatNamed:@"gzip"] wrappedExtensionForFileExtension:@"tgz"].UTF8String);
        printf("%d\n", [SZKEngine formatNamed:@"zstd"].isWritable);
        printf("%s\n", [NSBundle bundleForClass:SZKEngine.class].bundlePath.UTF8String);
    }
    return 0;
}
PROBE

clang -fobjc-arc -o "$WORK/probe" "$WORK/probe.m" \
      -F "$PRODUCTS" -framework SevenZipKit -framework Foundation \
      -Wl,-rpath,"$FRAMEWORKS" >>"$WORK/build.log" 2>&1 || {
    printf '  FAIL  could not link against the embedded framework\n'
    exit 1
}
"$WORK/probe" > "$WORK/probe.out"

check "engine reports its version"  "$SEVENZIP_VERSION" "$(sed -n 1p "$WORK/probe.out")"
check "60 formats are registered"   "60"    "$(sed -n 2p "$WORK/probe.out")"
check "the 7 writable formats"      "7z bzip2 gzip tar wim xz zip" "$(sed -n 3p "$WORK/probe.out")"
check "gzip unwraps .tgz to tar"    "tar"  "$(sed -n 4p "$WORK/probe.out")"
# Accepted limit, not a gap to fill: zstd reads but never writes.
check "zstd is read-only"           "0"     "$(sed -n 5p "$WORK/probe.out")"
check "the embedded copy is the one that loads" \
      "$FRAMEWORKS/SevenZipKit.framework" "$(sed -n 6p "$WORK/probe.out")"

printf '\nfinder integration\n'
# The app sits in front of the Finder: double-clicking an archive and the
# two Services entries. All three live in Info.plist, which is generated at
# build time from 7zzUI/Info.plist plus the INFOPLIST_KEY_* settings -- so
# checking the built bundle is the only check worth making.
plist="$APP/Contents/Info.plist"
handler() {  # handler <uti> -> the rank we claim for it, or "none"
    /usr/libexec/PlistBuddy -c 'Print :CFBundleDocumentTypes' "$plist" 2>/dev/null \
        | awk -v uti="$1" '
            /^ *Dict \{/ { rank = ""; found = 0 }
            $1 == "LSHandlerRank" { rank = $3 }
            $1 == uti { found = 1 }
            /^ *\}/ && found && rank { print rank; exit }
          ' | head -1
}
check "we own .7z"                 "Owner"     "$(handler org.7-zip.7-zip-archive)"
check "we own .rar"                "Owner"     "$(handler com.rarlab.rar-archive)"
# Archive Utility already opens .zip; taking it over is the user's decision,
# not ours to make at install time.
check "we are only an alternative for .zip" \
                                   "Alternate" "$(handler public.zip-archive)"
# The first piece of a split archive is only an alternative: `.aa` and `.001`
# do not make a file an archive on their own.
check "we are only an alternative for split volumes" \
                                   "Alternate" "$(handler com.lahloh.7zzUI.split-volume)"
# Importing a type is only worth it if we open it, at whatever rank.
unhandled=$(/usr/libexec/PlistBuddy -c 'Print :UTImportedTypeDeclarations' "$plist" \
    | awk '$1 == "UTTypeIdentifier" { print $3 }' \
    | while read -r uti; do [ -n "$(handler "$uti")" ] || printf '%s ' "$uti"; done)
check "every imported type is opened by us" "" "$unhandled"
check "both services are declared" "extractArchives compressItems" \
      "$(/usr/libexec/PlistBuddy -c 'Print :NSServices' "$plist" | awk '$1 == "NSMessage" { printf "%s ", $3 }' | sed 's/ $//')"
check "both services register under this app's name" "$APP_NAME $APP_NAME" \
      "$(/usr/libexec/PlistBuddy -c 'Print :NSServices' "$plist" | awk '$1 == "NSPortName" { printf "%s ", $3 }' | sed 's/ $//')"

printf '\nsandbox\n'
# Extracting means writing, so the app now
# asks for read-write and for app-scoped bookmarks. Those two and no more --
# in particular no disable-library-validation, which embedding the engine has
# never needed.
# The mach-lookup exception is Sparkle's: its sandboxed installer talks to
# the app over the -spks/-spki XPC names, and updates fail without it.
# get-task-allow is added by local development signing, not by us, and is
# absent from a Developer ID build; it says nothing about what we asked for.
entitlements=$(codesign -d --entitlements - --xml "$APP" 2>/dev/null \
               | plutil -convert json -o - - \
               | python3 -c 'import json, sys
keys = sorted(k for k in json.load(sys.stdin) if k != "com.apple.security.get-task-allow")
print(" ".join(keys))')
check "exactly the entitlements we mean to ship" \
      "com.apple.security.app-sandbox com.apple.security.application-groups com.apple.security.files.bookmarks.app-scope com.apple.security.files.downloads.read-write com.apple.security.files.user-selected.read-write com.apple.security.temporary-exception.mach-lookup.global-name" \
      "$entitlements"
check "Info.plist is not also copied in as a resource" \
      "" "$(find "$APP/Contents/Resources" -name 'Info.plist' -o -name '*.entitlements' 2>/dev/null | tr '\n' ' ' | sed 's/ $//')"

printf '\nquick look\n'
# The archive previews and thumbnails the Finder shows, from extensions
# that link the same embedded framework rather than carrying their own.
plugins="$APP/Contents/PlugIns"
extension_point() {  # extension_point <appex> -> its NSExtensionPointIdentifier
    /usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPointIdentifier' \
        "$plugins/$1.appex/Contents/Info.plist" 2>/dev/null
}
check "the preview extension is embedded"   "com.apple.quicklook.preview"   "$(extension_point 7zzUIPreview)"
check "the thumbnail extension is embedded" "com.apple.quicklook.thumbnail" "$(extension_point 7zzUIThumbnail)"
# Debug leaves the Finder menu out (see SEVENZZUI_EXCLUDED_EMBEDDED_EXTENSIONS).
if [ "$CONFIG" = "Release" ]; then
    extension_targets="7zzUIFinder 7zzUIPreview 7zzUIThumbnail"
    extension_count=3
else
    extension_targets="7zzUIPreview 7zzUIThumbnail"
    extension_count=2
fi
check "all embedded extensions are signed and sandboxed" "$extension_count" "$(for x in $extension_targets; do
        codesign -d --entitlements - --xml "$plugins/$x.appex" 2>/dev/null \
            | plutil -convert json -o - - \
            | python3 -c 'import json, sys; print(json.load(sys.stdin).get("com.apple.security.app-sandbox"))'
    done | grep -c True)"
check "the extensions use the app's framework, not a copy" "" \
      "$(find "$plugins" -name 'SevenZipKit.framework' | tr '\n' ' ' | sed 's/ $//')"

printf '\nfinder menu\n'
group_of() {  # group_of <bundle> -> the app groups it is signed with
    codesign -d --entitlements - --xml "$1" 2>/dev/null \
        | plutil -convert json -o - - \
        | python3 -c 'import json, sys; print(" ".join(json.load(sys.stdin).get("com.apple.security.application-groups", [])))'
}
# Thumbnails are drawn from the file name alone. Debug builds link their
# libraries from 7zzUIThumbnail.debug.dylib, so look at every Mach-O in there.
check "the thumbnail extension does not link the engine" "" \
      "$(otool -L "$plugins/7zzUIThumbnail.appex/Contents/MacOS/"* | grep SevenZipKit.framework)"
app_group=$(group_of "$APP")
check "app has an app group" "yes" "$([ -n "$app_group" ] && echo yes || echo no)"
if [ "$CONFIG" = "Release" ]; then
    # The 7zzUI submenu in the Finder. The extension carries no engine;
    # it passes the chosen item to the app through the app group they share.
    check "the Finder extension is embedded" "com.apple.FinderSync" "$(extension_point 7zzUIFinder)"
    check "app and extension share one app group" "$app_group" "$(group_of "$plugins/7zzUIFinder.appex")"
    check "the group the code reads is the one it is signed for" "$app_group" \
          "$(/usr/libexec/PlistBuddy -c 'Print :SevenZzUIAppGroup' "$plugins/7zzUIFinder.appex/Contents/Info.plist")"
    check "the Finder extension does not link the engine" "" \
          "$(otool -L "$plugins/7zzUIFinder.appex/Contents/MacOS/7zzUIFinder" | grep SevenZipKit)"
else
    check "the Finder extension is absent in Debug" "no" \
          "$([ -d "$plugins/7zzUIFinder.appex" ] && echo yes || echo no)"
fi

printf '\nlocalization\n'
check "Italian ships" "yes" "$([ -f "$APP/Contents/Resources/it.lproj/Localizable.strings" ] && echo yes || echo no)"
# What the Finder shows without asking the app: a file's Kind, the Services
# menu. Both come from Info.plist and need tables of their own.
check "Italian covers Info.plist and Services" "yes yes" \
      "$(for t in InfoPlist ServicesMenu; do [ -f "$APP/Contents/Resources/it.lproj/$t.strings" ] && printf 'yes ' || printf 'no '; done | sed 's/ $//')"

printf '\nunit tests\n'
# The checks above say the package is put together correctly. These say the
# engine behaves: round trips through every writable format, encrypted and
# split archives, partial extraction, cancellation.
if xcodebuild test -project "$REPO_ROOT/7zzUI.xcodeproj" -scheme 7zzUI \
        -configuration Debug -destination 'platform=macOS' \
        -derivedDataPath "$WORK/dd" >"$WORK/test.log" 2>&1; then
    printf '  ok    %s\n' "$(grep -oE 'Executed [0-9]+ tests, with [0-9]+ failures' "$WORK/test.log" | tail -1)"
    pass=$((pass + 1))
else
    printf '  FAIL  unit tests\n'
    grep -E "error:|failed" "$WORK/test.log" | head -20
    fail=$((fail + 1))
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
