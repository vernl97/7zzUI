<div align="center">

<img src="docs/images/icon.png" width="160" alt="7zzUI icon">

# 7zzUI

**A native Mac app for 7-Zip.**
Open about 60 archive formats, create 7z and zip archives, and edit archives in place,
using the real 7-Zip engine built into the app.

![macOS 14.4+](https://img.shields.io/badge/macOS-14.4%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)
![7-Zip 26.06](https://img.shields.io/badge/7--Zip-26.06-blue)
![Universal](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-lightgrey)
![License: MIT](https://img.shields.io/badge/license-MIT-green)

<br>

<img src="docs/images/browser.png" width="820" alt="7zzUI browsing a zip archive">

</div>

---

## Why 7zzUI

Most 7-Zip front ends on the Mac run the `7zz` command-line tool and read its text output.
7zzUI builds the 7-Zip library from upstream source and calls it directly. This makes
three things possible:

- **Passwords stay out of the command line.** Each password goes from the app to the
  engine through a callback. It is never written to disk and never shows up in `ps`.
- **Progress is measured in bytes.** You get exact byte counts, throughput and ETA,
  not just a percentage.
- **Archive details come with their real types.** Sizes, dates, CRCs and POSIX
  attributes are read as values from the engine, not parsed from text.

You don't need Homebrew, a separate binary or a terminal.

## Features

**Open and extract**
- Reads about 60 formats: 7z, zip, rar/rar5, tar, gz, bz2, xz, zstd, cab, iso, dmg, wim,
  vhd/vmdk/qcow2, deb, rpm, pkg/xip and more
- Browse the archive as a tree that shows size, compression ratio, method, CRC and attributes, with sorting, search and filters
- Opens nested archives such as `.tar.gz` as a single tree
- Extracts only the items you select, either by dragging them to the Finder or by dropping the archive to extract it next to itself
- Previews files inside the archive with Quick Look (press space)

**Create and edit**
- Compresses through the standard macOS save panel, with format, profile and password options alongside
- Creates 7z, zip, tar, wim, gzip, bzip2 and xz archives
- Saves compression profiles for format, level, dictionary, method, solid block and threads, with a memory estimate
- Splits archives into multiple volumes and encrypts 7z headers
- Adds, deletes and renames items inside an existing archive, with undo/redo (⌘Z / ⇧⌘Z)

**Job control**
- In **Settings → Jobs**, choose how many operations may run at once overall, and separately for extractions and compressions; extractions and compressions queue separately while still respecting the overall limit. By default jobs run one at a time until you raise a limit
- Limit threads per operation, using Automatic or a bounded number
- Choose a task priority (Quality of Service), and optionally use the lowest priority on battery, with your configured priority restored on AC power

**Fits into macOS**
- Adds a 7zzUI submenu to the Finder context menu, plus a Services / Quick Action
- Shows Quick Look previews and thumbnails for archives in the Finder
- Can save passwords to the Keychain if you choose
- Includes a hash panel (SHA-256/512/3, MD5, BLAKE2sp, CRC32/64, xxh64) with checksum comparison, and a test that checks archive integrity
- Runs fully sandboxed, supports dark mode and accessibility, and is localized in
  English, Italian, German, French, Spanish, Dutch, Polish and Portuguese

## Install

Download the signed and notarized `7zzUI-<version>.zip` from the
[Releases](https://github.com/vernl97/7zzUI/releases) page, unzip it and move 7zzUI to
Applications. Or build the app from source as shown below.

To show the Finder menu, enable it once in **System Settings → General → Login Items &
Extensions → Finder**. Go to 7zzUI **Settings → Permissions** to see whether it's enabled.

## Build from source

You need Xcode 27 or later (Xcode 26's actool crashes on the app's Icon Composer icon). Without the maintainer's
signing team, build ad hoc by adding `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER=`
to `xcodebuild`; app-group features (the Finder menu hand-off) need a real team. The 7-Zip source is vendored as a pinned release tarball
in `Vendor/7zip/`, and its checksum is verified when you build.

```sh
git clone https://github.com/vernl97/7zzUI.git
cd 7zzUI
open 7zzUI.xcodeproj        # build and run the "7zzUI" scheme
```

A Debug build is named `7zzUIDebug` and has its own bundle ID, preferences and
sandbox container, so it can run beside the installed release app. (The Finder
hand-off app group is shared with the release app, since both point at the same
menu settings.) It deliberately leaves the Finder menu extension out, so
running a Debug build never registers a second extension with the Finder. To
work on the menu itself, build once with `make finder`, then enable
**7zzUIDebug** in **System Settings → General → Login Items & Extensions →
Finder** and launch the built `7zzUIDebug.app` directly: an Xcode Run rebuilds
Debug with the menu extension left out again.

To check that the engine the app carries actually works, run the smoke test:

```sh
Scripts/smoke-test.sh Release
```

The first build compiles the engine for arm64 and x86_64 (about 15 seconds). Later
builds skip that step unless the source, architectures or deployment target change.

## Releasing

Releases update themselves through [Sparkle](https://sparkle-project.org). Each GitHub
release carries the notarized `7zzUI-<version>.zip` and an `appcast.xml`. The app reads
the appcast of the latest release.

Push a tag and the [Release workflow](.github/workflows/release.yml) does the rest:

```sh
git tag v1.1 && git push origin v1.1
```

To build the same release locally, run `Scripts/release.sh 1.1` (add `--publish` to
create the GitHub release too). The build number is the commit count on `HEAD`. Builds
from source carry no Sparkle key, so they never offer updates.

A weekly [workflow](.github/workflows/update-7zip-engine.yml) runs
`Scripts/bump-7zip-engine.sh`, which looks for a newer upstream 7-Zip release and updates
the vendored tarball, its pinned checksum and the version references.

## How it's built

```
7zzUI.app
├─ Contents/MacOS/7zzUI              Swift / SwiftUI app
├─ Contents/PlugIns/                 Finder menu, Quick Look preview, thumbnails
└─ Contents/Frameworks/
   └─ SevenZipKit.framework          7-Zip engine + Obj-C++ shim (LGPL)
```

7-Zip's API is COM-style: abstract C++ vtables that keep their own reference counts.
A thin Objective-C++ shim implements the engine's callbacks and exposes them to Swift as
closures and `AsyncStream`s.

## License

The app's own code is released under the [MIT License](LICENSE).

The 7-Zip engine is © Igor Pavlov and licensed under the **GNU LGPL**, with the
**unRAR restriction**: the unRAR code may not be used to recreate the RAR compression
algorithm. All of the engine's code is linked dynamically through `SevenZipKit.framework`,
so you can replace it with your own build. The full license texts are in the app under
**Help → Licenses**.

7zzUI is an independent project. It is not affiliated with or endorsed by the 7-Zip
project.
