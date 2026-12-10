# AGENTS.md

Instructions for AI coding agents working in this repository.

7zzUI is a sandboxed SwiftUI Mac app (macOS 14.4+, universal) that embeds the real 7-Zip engine as a library — it never spawns `7zz`.

## Directory map

- `7zzUI/` — the app (MIT): `App/` delegate + Sparkle, `Model/` state, jobs, browsing, `SevenZip/` Swift façade over the engine, `UI/` SwiftUI views, `Support/` small helpers.
- `SevenZipKit/` — Obj-C++ framework wrapping the 7-Zip engine (LGPL); `Internal/` holds the C++ core.
- `7zzUIFinder/`, `7zzUIPreview/`, `7zzUIThumbnail/` — Finder Sync, Quick Look preview and thumbnail extensions.
- `7zzUITests/` — XCTest unit/integration tests, one file per area; fixtures generated at runtime.
- `Scripts/` — engine build, engine bump, smoke test, release, `check-fast.sh`.
- `Vendor/7zip/` — pinned upstream source tarball (never edit). `Assets/` — icon design sources, not wired into the build; `docs/` — README images.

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

### When delegating does not pay
Delegate only when the subagent's output will be much larger than the brief: moving or splitting files, multi-file mechanical edits, build-and-fix loops, scaffolding with real logic. If the brief would already contain the final text (exact code snippets, translations, doc wording, a few config lines), make the edit directly: writing that brief costs as much as the edit, and reading the report and reviewing the diff come on top. Review every delegated diff either way.

## Commands

**Xcode 27 or later is required** — Xcode 26's actool crashes on the Icon Composer app icon, so nothing builds (CI and releases pin 27; the fast check refuses older versions). Swift packages: Sparkle only.

**Signing.** The project is signed with the maintainer's team (`DEVELOPMENT_TEAM` in `project.pbxproj`, `TEAM_ID` in `Scripts/release.sh`; the app group is `$(TeamIdentifierPrefix)com.lahloh.7zzUI`). On a machine without that team's Apple Development identity, the plain `xcodebuild` commands below fail to sign: add `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER=` (what CI does). `Scripts/check-fast.sh` does this automatically (force it with `SEVENZZUI_ADHOC=1`). Ad-hoc builds are a supported mode: app-group and Keychain tests skip themselves (`hasSignedTeamIdentifier()`). `Scripts/smoke-test.sh` and `Scripts/release.sh` need the real team.

Everyday shortcuts: `make check` (the fast check), `make check-all`, `make test-one TEST=Class[/method]`, `make build`, `make lint`, `make format`, `make check-loc`; `make help` lists them, `ADHOC=1` signs ad hoc. The raw commands they wrap:

```sh
# Fast check for agents: lint + architecture rules + build + the tests mirrored to your changed files
# (full suite if engine/project/fixtures changed). Terse output. Run it before every commit.
Scripts/check-fast.sh
Scripts/check-fast.sh --all                                   # everything, full suite
Scripts/check-fast.sh ChecksumsTests/testTheExportReadsBackWithShasum   # exact tests

# Format (deterministic; the fast check lints with --strict)
xcrun swift-format format -i --recursive --configuration .swift-format 7zzUI 7zzUIFinder 7zzUIPreview 7zzUIThumbnail 7zzUITests

# Build (Debug, native arch)
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI -configuration Debug build

# Unit tests (XCTest, target 7zzUITests, run through the 7zzUI scheme)
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI test
# …the same without the maintainer's signing identity (ad hoc, as CI)
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI test CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER=

# A single test class or method
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI test -only-testing:7zzUITests/JobQueueTests
xcodebuild -project 7zzUI.xcodeproj -scheme 7zzUI test -only-testing:7zzUITests/ChecksumsTests/testTheExportReadsBackWithShasum

# Release gate, not a per-change check (~6 min, needs the maintainer's team): fresh temp DerivedData,
# universal Release build, bundle layout, slices, @rpath, signing, licences, entitlements, engine
# format count, then the Debug test suite. Logs are kept on failure.
Scripts/smoke-test.sh Release   # or Debug

# Check ip7z/7zip for a newer upstream engine and update tarball, SHA-256 pin and version refs
Scripts/bump-7zip-engine.sh [--dry-run]   # also run weekly by .github/workflows/update-7zip-engine.yml (needs network)

# Local release (archive, Developer ID sign, notarize, appcast); --publish creates the GitHub release
Scripts/release.sh 1.1 [--publish]
```

A Release build for shipping needs `-destination 'generic/platform=macOS'`; without it xcodebuild narrows ARCHS to the host and the framework comes out single-arch. Releases are normally cut by pushing a `v*` tag (`.github/workflows/release.yml` just calls `Scripts/release.sh`). Build number = commit count on HEAD.

Static checks: Swift 6 language mode; Swift warnings are errors in Debug; `swift-format` (`.swift-format`); and
`Scripts/check-architecture.sh`, which enforces the layering/licensing rules (7-Zip headers only in
`SevenZipKit/Internal`, no Swift in the framework, no process spawning, no engine import in the Finder/thumbnail
extensions, no `MyInitGuid.h`, no external codecs, `-force_load`, and the test mirror below). Don't restate those
rules elsewhere; read the script for the reasons.

Search noise is excluded via `.ignore` (read by ripgrep) and `.cursorignore`: string catalogs, `project.pbxproj`, vendored and binary files. They are still tracked; search one explicitly by passing its path, e.g. `rg KEY 7zzUI/Localizable.xcstrings`.

## Recipes

- **Adding a file.** The app, test and extension targets are file-system synchronized folders: create the file and it builds. `SevenZipKit` is not: a new file needs `PBXFileReference` and `PBXBuildFile` entries in `project.pbxproj` (headers with `ATTRIBUTES = (Public, )` and an `#import <SevenZipKit/…>` in the umbrella `SevenZipKit/SevenZipKit.h`; `.mm`/`.cpp` in the target's Sources) — easiest done in Xcode.
- **Sharing a file between the app and the Finder extension.** Put it in `7zzUIFinder/` and add it to the app target's `membershipExceptions` in `project.pbxproj` (as `FinderHandoff.swift` and `ArchiveExtensions.swift` are); tests reach it through `@testable import _7zzUI`.
- **Info.plist keys.** Info.plists are generated (`GENERATE_INFOPLIST_FILE = YES`): Xcode merges the `INFOPLIST_KEY_*` build settings with the source plists `7zzUI/Info.plist` (document types, UTIs, Services) and `7zzUIFinder/Info.plist`. Change a key where it is already defined; `Scripts/smoke-test.sh` checks the result.
- **The app icon.** What ships is `7zzUI/7zzUI-icon.icon` (Icon Composer; `ASSETCATALOG_COMPILER_APPICON_NAME = 7zzUI-icon`). `Assets/icon*.icon` and `Assets/layers/` are design sources; editing them changes nothing in the app.

## Architecture

### Layers (and why they are split this way)

| Layer | Where | License |
|---|---|---|
| 7-Zip engine, from `Vendor/7zip/7z2606-src.tar.xz` | built by `Scripts/build-7zip-engine.sh` into a fat `lib7zip.a` | LGPL |
| C++ core implementing 7-Zip COM callbacks | `SevenZipKit/Internal/SZK*Core.{hpp,cpp}` (engine, archive, hash, update) — the only files that include 7-Zip headers, never in the same translation unit as Obj-C headers | LGPL |
| Obj-C façade (`SZKEngine`, `SZKArchive`, `SZKArchiveEntry`, `SZKError`, `SZKFormat`, `SZKHash`, `SZKOptions`, `SZKProgress`) | `SevenZipKit/*.{h,mm}` | LGPL |
| Swift façade (`SevenZip`, `Archive`) | `7zzUI/SevenZip/` in the **app** target | MIT |

- Swift cannot implement 7-Zip's COM vtables (`IArchiveExtractCallback`, `ICryptoGetTextPassword2`, `IProgress`); the ObjC++ shim does, and surfaces them as closures / `AsyncStream`. Passwords flow through the callback, never argv or disk.
- `SevenZipKit.framework` must stay a **dynamic** framework (LGPL relinking). Don't link engine code statically into the app.
- Never hardcode writable formats — use `SevenZip.writableFormats` (zstd, rar are read-only; no SFX on macOS).

### Engine build gotchas (see `SevenZipKit/README.md`, `Scripts/engine/README.md`)

- The `SevenZipEngine` aggregate target runs `build-7zip-engine.sh`; it verifies the tarball SHA-256 from `Scripts/upstream-pin.sh` (mismatch = hard failure) and skips rebuilding via a stamp of hash + archs + deployment target. Upstream is never patched; a custom bundle in `Scripts/engine/` is copied into the extracted tree.
- `SevenZipEngine` is the only target with user-script sandboxing off; other script phases must declare inputs/outputs.

### App structure

- `7zzUI/_7zzUIApp.swift`: scenes — main `Window`, per-archive browser `WindowGroup`, checksums, about, extraction progress. All use `.handlesExternalEvents(matching: [])`; file opens are routed by `App/AppDelegate.swift`, which also disables window restoration.
- `Model/AppModel.swift`: `AppModel.shared` singleton (needed by the delegate before any window exists); owns `Preferences` and `JobQueue`, and conforms to `JobInteraction`, implemented in `AppModel+Interaction.swift` (password prompts, folder-grant panels).
- `Model/JobQueue.swift` + `Job.swift`: jobs run strictly one at a time by design.
- `UI/`: SwiftUI views in a Finder-style single-list main window (`ContentView`, `BrowserView` + `BrowserInspectorView`, `ColumnHeaderStyle`). Extraction runs in its own small progress window (`ExtractionProgressView`) styled after the Finder's copy window; Finder-initiated extractions quit the app when done. `CompressPanel.swift` compresses through the real system save panel (shown as a sheet by `CompressPanelPresenter`) with format/profile/password in its accessory view and the advanced options sliding out — don't rebuild it as a hand-made sheet (it can't open the panel's folder browser).
- `Model/ArchiveBrowser*.swift`, `ArchiveTree.swift`, `ArchiveEditor.swift`: browsing (incl. nested archives like `.tar.gz` as one tree) and in-place edits with undo/redo.
- `Model/FolderAccess.swift`: sandbox write access via app-scoped security-scoped bookmarks, one panel per folder; `~/Downloads` has its own entitlement. Entitlements are deliberately minimal and checked by the smoke test — don't add new ones casually.
- `Model/PasswordStore.swift`: optional Keychain storage, keyed by archive path (intentional). The password prompt (`UI/PasswordSheet.swift`) offers "remember" only when the `Preferences` toggle allows it.
- `App/Updater.swift`: Sparkle; source builds have no Sparkle public key and never offer updates.

### Extensions

- `7zzUIFinder`: Finder Sync menu. It can't open files directly (sandbox), so `FinderHandoff.swift` (compiled into both the extension and the app) writes a note into the shared app group and opens `sevenzzui://finder/<id>`; notes expire after 60 s.
- `7zzUIPreview` / `7zzUIThumbnail`: Quick Look preview and thumbnail providers.

## Conventions

- Project-wide `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` with approachable concurrency: engine-facing / background types must be marked `nonisolated` explicitly.
- Localization uses String Catalogs (`*.xcstrings`, with generated symbols) for 8 languages: en, it, de, fr, es, nl, pl, pt-PT. Every user-facing string needs all 7 translations; `Scripts/check-localization.py` (in the fast check and CI) enforces it. Brand or format-only keys opt out with Xcode's `"shouldTranslate" : false`. Catalogs are huge Xcode-formatted JSON: edit them in Xcode, or with a writer that keeps Xcode's `"key" : value` spacing and its expanded empty objects (`{\n\n}`) — a plain `json.dump` rewrites the whole file.
- Tests mirror sources (enforced): `7zzUI/<Dir>/<Name>.swift` → `7zzUITests/<Dir>/<Name>Tests.swift`, or `<Name>+<Aspect>Tests.swift` for a second file; the class is named after the file without `+`. Other targets keep their folder: `7zzUIFinder/X.swift` → `7zzUITests/7zzUIFinder/XTests.swift`.
- Tests are hermetic: each class gets its own `UserDefaults` suite and runtime-generated fixtures (`7zzUITests/Fixtures.swift`), never committed archives or the network. `PasswordStoreTests` uses the real login keychain on purpose, under a unique per-test key.
- Prefer integration tests through the real engine and golden tests for exported formats over mocks. State-machine invariants are `assert`s with a message naming the transition (see `Job.swift`); they stop tests and Debug builds, not users.
- Large types are split into `Type+Topic.swift` extension files along their `// MARK:` sections. Exception: a SwiftUI `View` stays one declaration so its `@State`/`@Environment`/`@AppStorage` stay `private`; shrink a big view by extracting a subview with explicit inputs instead.
- Every UI element should fit into macOS as closely as possible and resemble stock Apple apps (Finder, System Settings, Mail): prefer native controls, system panels and standard layouts over custom chrome, and match current macOS conventions (the `macos-golden-gate-design` skill in `.claude/skills/` covers them).
- Comments explain *why* (often a past failure); preserve that style.
