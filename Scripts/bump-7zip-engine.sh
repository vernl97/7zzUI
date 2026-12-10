#!/bin/sh
#
# Checks ip7z/7zip for a newer upstream release and updates the vendored
# tarball, SHA-256 pin, and version references across the repository.
#
#     Scripts/bump-7zip-engine.sh [--dry-run]
#
set -eu

DRY_RUN=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        *)
            printf '%s: error: unknown argument: %s\n' "$(basename -- "$0")" "$arg" >&2
            exit 1
            ;;
    esac
done

SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(dirname -- "$SCRIPT_DIR")
. "$SCRIPT_DIR/upstream-pin.sh"

die() { printf '%s: error: %s\n' "$(basename -- "$0")" "$*" >&2; exit 1; }
note() { printf '%s\n' "$*" >&2; }

write_output() {
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
        printf '%s=%s\n' "$1" "$2" >> "$GITHUB_OUTPUT"
    fi
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# ---------------------------------------------------------------------------
# 1. Query the latest upstream release from ip7z/7zip and compare versions.
# ---------------------------------------------------------------------------
RELEASE_META="$WORK/release.json"
python3 - "$SEVENZIP_VERSION" "$RELEASE_META" <<'PY'
import json
import os
import re
import sys
import urllib.request

current_ver = sys.argv[1]
out_path = sys.argv[2]

req = urllib.request.Request(
    "https://api.github.com/repos/ip7z/7zip/releases/latest",
    headers={
        "Accept": "application/vnd.github+json",
        "User-Agent": "7zzUI-engine-updater",
    },
)
token = os.environ.get("GITHUB_TOKEN", "").strip()
if token:
    req.add_header("Authorization", f"Bearer {token}")

with urllib.request.urlopen(req, timeout=30) as resp:
    data = json.load(resp)

tag = data["tag_name"].lstrip("v").strip()
if not re.fullmatch(r"\d+\.\d+", tag):
    raise SystemExit(f"unexpected release tag format: {data['tag_name']!r}")

def ver_tuple(v):
    major, minor = v.split(".", 1)
    return (int(major), int(minor))

digits = tag.replace(".", "")
tarball = f"7z{digits}-src.tar.xz"
asset_url = ""
for asset in data.get("assets", []):
    if asset.get("name") == tarball:
        asset_url = asset.get("browser_download_url", "")
        break

if not asset_url:
    raise SystemExit(f"expected asset {tarball} not found in release {tag}")

meta = {
    "up_to_date": ver_tuple(tag) <= ver_tuple(current_ver),
    "tag": tag,
    "published_date": (data.get("published_at") or "")[:10],
    "html_url": data.get("html_url", ""),
    "tarball": tarball,
    "asset_url": asset_url,
    "origin_url": f"https://7-zip.org/a/{tarball}",
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(meta, f)
PY

UP_TO_DATE=$(python3 -c "import json,sys; print('1' if json.load(open(sys.argv[1]))['up_to_date'] else '0')" "$RELEASE_META")
NEW_VERSION=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['tag'])" "$RELEASE_META")
NEW_TARBALL=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['tarball'])" "$RELEASE_META")
NEW_ORIGIN=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['origin_url'])" "$RELEASE_META")
ASSET_URL=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['asset_url'])" "$RELEASE_META")
RELEASE_URL=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['html_url'])" "$RELEASE_META")
PUBLISHED_DATE=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['published_date'])" "$RELEASE_META")

if [ "$UP_TO_DATE" = "1" ]; then
    note "7-Zip engine is already up to date ($SEVENZIP_VERSION)"
    write_output "updated" "false"
    exit 0
fi

if [ "$DRY_RUN" = "1" ]; then
    note "Update available: $SEVENZIP_VERSION -> $NEW_VERSION ($NEW_TARBALL)"
    note "  origin:      $NEW_ORIGIN"
    note "  fallback:    $ASSET_URL"
    note "  release url: $RELEASE_URL"
    write_output "updated" "false"
    exit 0
fi

# ---------------------------------------------------------------------------
# 2. Download the new source tarball (7-zip.org first, GitHub asset fallback)
#    and verify its layout.
# ---------------------------------------------------------------------------
TMP_TARBALL="$WORK/$NEW_TARBALL"
note "Downloading $NEW_TARBALL ($SEVENZIP_VERSION -> $NEW_VERSION)..."
if ! curl -fsSL --retry 3 -o "$TMP_TARBALL" "$NEW_ORIGIN"; then
    note "Primary origin failed ($NEW_ORIGIN), falling back to GitHub release asset..."
    curl -fsSL --retry 3 -o "$TMP_TARBALL" "$ASSET_URL" \
        || die "failed to download $NEW_TARBALL from both $NEW_ORIGIN and $ASSET_URL"
fi

if ! tar -tJf "$TMP_TARBALL" | grep -q '^CPP/7zip/Bundles/Format7zF/'; then
    die "unexpected tarball layout in $NEW_TARBALL: CPP/7zip/Bundles/Format7zF/ not found"
fi

NEW_DATE=$(tar -xOJf "$TMP_TARBALL" C/7zVersion.h 2>/dev/null \
    | python3 -c '
import re, sys
m = re.search(r"#define\s+MY_DATE\s+\"([^\"]+)\"", sys.stdin.read())
print(m.group(1) if m else "")
')
[ -n "$NEW_DATE" ] || NEW_DATE="$PUBLISHED_DATE"
[ -n "$NEW_DATE" ] || die "could not determine release date for $NEW_VERSION"

NEW_SHA256=$(shasum -a 256 "$TMP_TARBALL" | cut -d' ' -f1)

# ---------------------------------------------------------------------------
# 3. Replace the vendored tarball and update all pinned references.
# ---------------------------------------------------------------------------
OLD_TARBALL_PATH="$REPO_ROOT/Vendor/7zip/$SEVENZIP_TARBALL"
NEW_TARBALL_PATH="$REPO_ROOT/Vendor/7zip/$NEW_TARBALL"
cp "$TMP_TARBALL" "$NEW_TARBALL_PATH"
if [ "$OLD_TARBALL_PATH" != "$NEW_TARBALL_PATH" ] && [ -f "$OLD_TARBALL_PATH" ]; then
    rm -f "$OLD_TARBALL_PATH"
fi

python3 - "$REPO_ROOT" "$SEVENZIP_VERSION" "$SEVENZIP_TARBALL" "$NEW_VERSION" "$NEW_TARBALL" "$NEW_SHA256" "$NEW_ORIGIN" "$NEW_DATE" <<'PY'
import os
import re
import sys

(
    repo_root,
    old_ver,
    old_tarball,
    new_ver,
    new_tarball,
    new_sha256,
    new_origin,
    new_date,
) = sys.argv[1:9]


def update_file(rel_path, transform):
    path = os.path.join(repo_root, rel_path)
    with open(path, "r", encoding="utf-8") as f:
        before = f.read()
    after = transform(before)
    if after == before:
        raise SystemExit(f"no changes applied to {rel_path}")
    with open(path, "w", encoding="utf-8") as f:
        f.write(after)


def sub_once(pattern, repl, text, label):
    updated, count = re.subn(pattern, repl, text, count=1, flags=re.MULTILINE)
    if count != 1:
        raise SystemExit(f"expected 1 match for {label}, found {count}")
    return updated


def update_upstream_pin(text):
    text = sub_once(r'^SEVENZIP_VERSION="[^"]+"$', f'SEVENZIP_VERSION="{new_ver}"', text, "SEVENZIP_VERSION")
    text = sub_once(r'^SEVENZIP_TARBALL="[^"]+"$', f'SEVENZIP_TARBALL="{new_tarball}"', text, "SEVENZIP_TARBALL")
    text = sub_once(r'^SEVENZIP_SHA256="[^"]+"$', f'SEVENZIP_SHA256="{new_sha256}"', text, "SEVENZIP_SHA256")
    text = sub_once(r'^SEVENZIP_ORIGIN="[^"]+"$', f'SEVENZIP_ORIGIN="{new_origin}"', text, "SEVENZIP_ORIGIN")
    return text


def update_upstream_txt(text):
    text = sub_once(r'^    version:  \S+  \([^)]+\)\r?$', f'    version:  {new_ver}  ({new_date})', text, "UPSTREAM.txt version")
    text = sub_once(r'^    file:     \S+\r?$', f'    file:     {new_tarball}', text, "UPSTREAM.txt file")
    text = sub_once(r'^    origin:   \S+\r?$', f'    origin:   {new_origin}', text, "UPSTREAM.txt origin")
    text = sub_once(r'^    sha256:   [0-9a-f]+\r?$', f'    sha256:   {new_sha256}', text, "UPSTREAM.txt sha256")
    return text


def update_pbxproj(text):
    if old_tarball not in text:
        raise SystemExit(f"{old_tarball} not found in project.pbxproj")
    return text.replace(old_tarball, new_tarball)


def update_engine_tests(text):
    text = sub_once(
        rf'XCTAssertEqual\(SZKEngine\.upstreamVersion, "{re.escape(old_ver)}"\)',
        f'XCTAssertEqual(SZKEngine.upstreamVersion, "{new_ver}")',
        text,
        "SevenZipTests engineVersion",
    )
    if "SZKEngine.upstreamDate" in text:
        text = sub_once(
            r'XCTAssertEqual\(SZKEngine\.upstreamDate, "[^"]+"\)',
            f'XCTAssertEqual(SZKEngine.upstreamDate, "{new_date}")',
            text,
            "SevenZipTests engineDate",
        )
    return text


def update_smoke_test(text):
    return sub_once(
        rf'check "engine reports its version"  "{re.escape(old_ver)}"',
        f'check "engine reports its version"  "{new_ver}"',
        text,
        "smoke-test.sh engine version",
    )


def update_readme(text):
    text = sub_once(
        rf'!\[7-Zip {re.escape(old_ver)}\]\(https://img\.shields\.io/badge/7--Zip-{re.escape(old_ver)}-blue\)',
        f'![7-Zip {new_ver}](https://img.shields.io/badge/7--Zip-{new_ver}-blue)',
        text,
        "README badge",
    )
    return text


update_file("Scripts/upstream-pin.sh", update_upstream_pin)
update_file("Vendor/7zip/UPSTREAM.txt", update_upstream_txt)
update_file("7zzUI.xcodeproj/project.pbxproj", update_pbxproj)
update_file("7zzUITests/SevenZip/SevenZipTests.swift", update_engine_tests)
update_file("Scripts/smoke-test.sh", update_smoke_test)
update_file("README.md", update_readme)
PY

write_output "updated" "true"
write_output "old_version" "$SEVENZIP_VERSION"
write_output "new_version" "$NEW_VERSION"
write_output "new_tarball" "$NEW_TARBALL"
write_output "new_sha256" "$NEW_SHA256"
write_output "release_url" "$RELEASE_URL"

note "Bumped 7-Zip engine: $SEVENZIP_VERSION -> $NEW_VERSION ($NEW_DATE)"
note "  tarball: Vendor/7zip/$NEW_TARBALL"
note "  sha256:  $NEW_SHA256"