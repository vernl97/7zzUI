# AGENTS.md

Instructions for AI coding agents working in this repository.

7zzUI is a sandboxed SwiftUI Mac app (macOS 14.4+, universal) that embeds the real 7-Zip engine as a library — it never spawns `7zz`.

## Directory map

- `7zzUI/` — the app (MIT): `App/` delegate + Sparkle, `Model/` state, jobs, browsing, `SevenZip/` Swift façade over the engine, `UI/` SwiftUI views, `Support/` small helpers.
- `SevenZipKit/` — Obj-C++ framework wrapping the 7-Zip engine (LGPL); `Internal/` holds the C++ core.
- `7zzUIFinder/`, `7zzUIPreview/`, `7zzUIThumbnail/` — Finder Sync, Quick Look preview and thumbnail extensions.
- `7zzUITests/` — XCTest unit/integration tests, one file per area; fixtures generated at runtime.
- `Scripts/` — engine build, engine bump, smoke test, release, `check-fast.sh`.
- `Vendor/7zip/` — pinned upstream source tarball (never edit). `Assets/`, `docs/` — icon sources and README images.

## Rule: delegate execution to OpenCode CLI

The primary agent acts **only as architect and reviewer**. All implementation is delegated to **Muse Ember 1.1** through the **OpenCode CLI**, to keep primary-model token usage low:

```sh
opencode run --standalone -m opencode-go/muse-ember-1.1-free --auto --archived --title "<slice>" "<instructions>"
```

For long briefs, attach the brief file instead of inlining it:

```sh
opencode run --standalone -m opencode-go/muse-ember-1.1-free --auto --archived --title "<slice>" -f /tmp/7zzui-brief-<name>.md "Execute the attached brief."
```

### What stays with the primary agent
Planning, contract design (frozen interfaces), tricky debugging, and final diff review. Nothing else.

### What gets delegated
Code scouting/grepping, implementation, test writing, project scaffolding, doc updates, and any mechanical edit longer than ~15–20 lines.

## Commands

Xcode 26+ (CI release uses Xcode 27 because the Icon Composer app icon crashes Xcode 26's actool). Swift packages: Sparkle only.

```sh
# Fast check for agents: build + tests, terse output (pass a test class or Class/method to narrow it)
Scripts/check-fast.sh
Scripts/check-fast.sh ArchiveTreeTests

# Build (Debug, native arch)
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI -configuration Debug build

# Unit tests (XCTest, target 7zzUITests, run through the 7zzUI scheme)
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI test

# A single test class or method
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI test -only-testing:7zzUITests/JobQueueTests
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI test -only-testing:7zzUITests/JobQueueTests/testSomething

# Smoke test: builds the app, then checks bundle layout, universal slices,
# @rpath install_name, signing, licence files, entitlements and engine format count
Scripts/smoke-test.sh Release   # or Debug

# Check ip7z/7zip for a newer upstream engine and update tarball, SHA-256 pin and version refs
Scripts/bump-7zip-engine.sh [--dry-run]   # also run weekly by .github/workflows/update-7zip-engine.yml

# Local release (archive, Developer ID sign, notarize, appcast); --publish creates the GitHub release
Scripts/release.sh 1.1 [--publish]
```

A Release build for shipping needs `-destination 'generic/platform=macOS'`; without it xcodebuild narrows ARCHS to the host and the framework comes out single-arch. Releases are normally cut by pushing a `v*` tag (`.github/workflows/release.yml` just calls `Scripts/release.sh`). Build number = commit count on HEAD.

There is no linter configured.

Search noise is excluded via `.ignore` (read by ripgrep) and `.cursorignore`: string catalogs, `project.pbxproj`, vendored and binary files. They are still tracked; search one explicitly by passing its path, e.g. `rg KEY 7zzUI/Localizable.xcstrings`.

## Architecture

### Layers (and why they are split this way)

| Layer | Where | License |
|---|---|---|
| 7-Zip engine, from `Vendor/7zip/7z2606-src.tar.xz` | built by `Scripts/build-7zip-engine.sh` into a fat `lib7zip.a` | LGPL |
| C++ core implementing 7-Zip COM callbacks | `SevenZipKit/Internal/SZKEngineCore.{hpp,cpp}` — the only place that includes 7-Zip headers | LGPL |
| Obj-C façade (`SZKEngine`, `SZKArchive`, `SZKFormat`, `SZKHash`, …) | `SevenZipKit/*.{h,mm}` | LGPL |
| Swift façade (`SevenZip`, `Archive`) | `7zzUI/SevenZip/` in the **app** target | MIT |

- 7-Zip's `typedef int BOOL` clashes with Objective-C's `BOOL`, so 7-Zip headers and ObjC headers can never share a translation unit — keep them behind `SZKEngineCore.cpp`.
- Swift cannot implement 7-Zip's COM vtables (`IArchiveExtractCallback`, `ICryptoGetTextPassword2`, `IProgress`); the ObjC++ shim does, and surfaces them as closures / `AsyncStream`. Passwords flow through the callback, never argv or disk.
- `SevenZipKit.framework` must stay a **dynamic** framework (LGPL relinking). Don't move Swift wrapper code into the framework (it would become LGPL) and don't link engine code statically into the app.
- Never hardcode writable formats — use `SevenZip.writableFormats` (zstd, rar are read-only; no SFX on macOS).

### Engine build gotchas (see `SevenZipKit/README.md`, `Scripts/engine/README.md`)

- The `SevenZipEngine` aggregate target runs `build-7zip-engine.sh`; it verifies the tarball SHA-256 from `Scripts/upstream-pin.sh` (mismatch = hard failure) and skips rebuilding via a stamp of hash + archs + deployment target. Upstream is never patched; a custom bundle in `Scripts/engine/` is copied into the extracted tree.
- `lib7zip.a` must be linked with `-force_load`, otherwise format registrars are dead-stripped and the engine reports zero formats at runtime.
- Don't include `MyInitGuid.h` (duplicate GUID symbols); `SevenZipKitInit.cpp` is the one TU that defines them.
- Don't add `-DZ7_EXTERNAL_CODECS` — it changes class layouts and looks for external codec dylibs.
- `SevenZipEngine` is the only target with user-script sandboxing off; other script phases must declare inputs/outputs.

### App structure

- `7zzUI/_7zzUIApp.swift`: scenes — main `Window`, per-archive browser `WindowGroup`, checksums, about, extraction progress. All use `.handlesExternalEvents(matching: [])`; file opens are routed by `App/AppDelegate.swift`, which also disables window restoration.
- `Model/AppModel.swift`: `AppModel.shared` singleton (needed by the delegate before any window exists); owns `Preferences` and `JobQueue`, and implements `JobInteraction` (password prompts, folder-grant panels).
- `Model/JobQueue.swift` + `Job.swift`: jobs run strictly one at a time by design.
- `UI/`: SwiftUI views in a Finder-style single-list main window (`ContentView`, `BrowserView` + `BrowserInspectorView`, `ColumnHeaderStyle`). Extraction runs in its own small progress window (`ExtractionProgressView`) styled after the Finder's copy window; Finder-initiated extractions quit the app when done. `CompressPanel.swift` compresses through the real system save panel (shown as a sheet by `CompressPanelPresenter`) with format/profile/password in its accessory view and the advanced options sliding out — don't rebuild it as a hand-made sheet (it can't open the panel's folder browser).
- `Model/ArchiveBrowser.swift`, `ArchiveTree.swift`, `ArchiveEditor.swift`: browsing (incl. nested archives like `.tar.gz` as one tree) and in-place edits with undo/redo.
- `Model/FolderAccess.swift`: sandbox write access via app-scoped security-scoped bookmarks, one panel per folder; `~/Downloads` has its own entitlement. Entitlements are deliberately minimal and checked by the smoke test — don't add new ones casually.
- `Model/PasswordStore.swift`: optional Keychain storage, keyed by archive path (intentional). The password prompt (`UI/PasswordSheet.swift`) offers "remember" only when the `Preferences` toggle allows it.
- `App/Updater.swift`: Sparkle; source builds have no Sparkle public key and never offer updates.

### Extensions

- `7zzUIFinder`: Finder Sync menu. It can't open files directly (sandbox), so `FinderHandoff.swift` (compiled into both the extension and the app) writes a note into the shared app group and opens `sevenzzui://finder/<id>`; notes expire after 60 s.
- `7zzUIPreview` / `7zzUIThumbnail`: Quick Look preview and thumbnail providers.

## Conventions

- Project-wide `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` with approachable concurrency: engine-facing / background types must be marked `nonisolated` explicitly.
- Localization uses String Catalogs (`*.xcstrings`, with generated symbols) for 8 languages: en, it, de, fr, es, nl, pl, pt. New user-facing strings need entries in the relevant catalog.
- Test fixtures are generated at runtime (`7zzUITests/Fixtures.swift`), not committed archives, so both reader and writer are exercised.
- Every UI element should fit into macOS as closely as possible and resemble stock Apple apps (Finder, System Settings, Mail): prefer native controls, system panels and standard layouts over custom chrome, and match current macOS conventions (the `macos-golden-gate-design` skill in `.claude/skills/` covers them).
- Comments explain *why* (often a past failure); preserve that style.
