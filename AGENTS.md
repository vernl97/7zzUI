# AGENTS.md

**Read [`docs/CODEBASE_MAP.md`](docs/CODEBASE_MAP.md) first to locate files**: every package, folder, state owner, entry point, and mirrored test suite on one page. Search only for what it doesn't answer.

Instructions for AI coding agents working in this repository.

7zzUI is a sandboxed SwiftUI Mac app (macOS 14.4+, universal) that embeds the real 7-Zip engine as a library.

## Directory map

- `7zzUI/` — the app (MIT): `App/` delegate + Sparkle, `Model/` state, jobs, browsing, `SevenZip/` Swift façade over the engine, `UI/` SwiftUI views, `Support/` small helpers.
- `SevenZipKit/` — Obj-C++ framework wrapping the 7-Zip engine (LGPL); `Internal/` holds the C++ core.
- `Packages/SevenZipCore/` — pure Foundation local SPM package (MIT): `ArchiveExtensions`, `FinderHandoff`, `Display`, `RateEstimate`, `DockVisibility`, `CompressionProfile`, `Quarantine`, `AccessibilityID`, and `Sendable` ports (`AppClock`, `KeyValueStore`, `WorkspaceClient`); ships `SevenZipTestSupport` fakes and fast `swift test` suite.
- `7zzUIFinder/`, `7zzUIPreview/`, `7zzUIThumbnail/` — Finder Sync, Quick Look preview and thumbnail extensions.
- `7zzUITests/` — XCTest unit/integration tests, one file per area; fixtures generated at runtime.
- `Scripts/` — engine build, engine bump, smoke test, release, `check-fast.sh`, `check-full.sh`, `gen-map.sh`.
- `factory/` — DeepSeek V4.1 Flash batch software factory (`config.json`, `scripts/`, `templates/`, `holdouts/`).
- `Vendor/7zip/` — pinned upstream source tarball (never edit). `Assets/` — icon design sources (`icon*.icon`, `layers/`), not wired into the build; the app icon that ships is `7zzUI/7zzUI-icon.icon`; `docs/` — README images and generated `CODEBASE_MAP.md`.

## Commands

**Xcode 27 or later is required** — Xcode 26's actool crashes on the Icon Composer app icon, so nothing builds (CI and releases pin 27; the fast check refuses older versions). Swift packages: Sparkle only.

```sh
make check
make check-full
make check-all
make test-one TEST=Class[/method]
make build
make map
ADHOC=1 make check
swift test --package-path Packages/SevenZipCore
factory/holdouts/run-holdouts.sh
```

`make help` lists the rest. Run `make check` before every commit; `make check-full` (or `ADHOC=1 Scripts/check-full.sh`) runs the canonical full gate (lint, architecture, localization, `SevenZipCore` tests, full `7zzUITests`, zero Swift warnings, Periphery `--strict`). `Scripts/check-fast.sh --diff-base develop` is safe for committed worktrees.

**The Finder extension.** Debug is `7zzUIDebug` with bundle ID `com.lahloh.7zzUI.debug` (its own container, preferences and extension IDs; the Finder hand-off app group stays shared with Release). It excludes `7zzUIFinder.appex` through `SEVENZZUI_EXCLUDED_EMBEDDED_EXTENSIONS`, so running it never registers a second Finder extension; `make finder` (or clearing that setting) embeds it for menu work. Launch the built app directly: an Xcode Run rebuilds with the appex excluded. Finder UI is shown only when the appex is present (`FinderIntegration.isInstalled`).

**Signing.** The project is signed with the maintainer's team. Without that identity, use `ADHOC=1` (ad-hoc signing, as in CI; app-group and Keychain tests skip themselves via `hasSignedTeamIdentifier()`). `Scripts/smoke-test.sh` and `Scripts/release.sh` need the real team. Releases are normally cut by pushing a `v*` tag; GitHub is short of macOS machines, so `retry-unassigned.yml` re-runs a run that got none, and `Scripts/release.sh <version> --publish` from a clean checkout with the tag pushed does the same from the maintainer's Mac; build number = commit count on HEAD.

Enforced by tools, not restated here: `Scripts/check-architecture.sh` (layering/licensing/test-mirror rules — read the script for the reasons), `Scripts/check-localization.py` (localization completeness), `swift-format` (`.swift-format`, via `make lint`/`make format`), and Periphery (`make unused`). Swift warnings are errors in Debug.

Search noise is excluded via `.ignore` (read by ripgrep) and `.cursorignore`: string catalogs, `project.pbxproj`, vendored and binary files. They are still tracked; search one explicitly by passing its path, e.g. `rg KEY 7zzUI/Localizable.xcstrings`.

## Recipes

- **Adding a file.** The app, test and extension targets are file-system synchronized folders: create the file and it builds. `SevenZipKit` is not: see `SevenZipKit/AGENTS.md`.
- **Sharing a file between the app and extensions.** Put pure Foundation code in `Packages/SevenZipCore/Sources/SevenZipCore/` (as `ArchiveExtensions.swift` and `FinderHandoff.swift` are) so the app, extensions, and tests import `SevenZipCore` cleanly with zero `membershipExceptions`.
- **Info.plist keys.** Info.plists are generated (`GENERATE_INFOPLIST_FILE = YES`): Xcode merges the `INFOPLIST_KEY_*` build settings with the source plists `7zzUI/Info.plist` (document types, UTIs, Services) and `7zzUIFinder/Info.plist`. Change a key where it is already defined; `Scripts/smoke-test.sh` checks the result.

## Architecture

### Layers (and why they are split this way)

| Layer | Where | License |
|---|---|---|
| 7-Zip engine, from `Vendor/7zip/7z2606-src.tar.xz` | built by `Scripts/build-7zip-engine.sh` into a fat `lib7zip.a` | LGPL |
| C++ core implementing 7-Zip COM callbacks | `SevenZipKit/Internal/SZK*Core.{hpp,cpp}` (engine, archive, hash, update) | LGPL |
| Obj-C façade (`SZKEngine`, `SZKArchive`, `SZKArchiveEntry`, `SZKError`, `SZKFormat`, `SZKHash`, `SZKOptions`, `SZKProgress`) | `SevenZipKit/*.{h,mm}` | LGPL |
| Swift façade (`SevenZip`, `Archive`) | `7zzUI/SevenZip/` in the **app** target | MIT |

- Swift cannot implement 7-Zip's COM vtables (`IArchiveExtractCallback`, `ICryptoGetTextPassword2`, `IProgress`); the ObjC++ shim does, and surfaces them as closures / `AsyncStream`. Passwords flow through the callback, never argv or disk.
- `SevenZipKit.framework` must stay a **dynamic** framework (LGPL relinking). Don't link engine code statically into the app.
- Never hardcode writable formats — use `SevenZip.writableFormats` (zstd, rar are read-only; no SFX on macOS).

Working inside `SevenZipKit/` (which file does what, adding files, the engine build) is covered by `SevenZipKit/AGENTS.md`, loaded there automatically. Outside it, remember only: script build phases other than `SevenZipEngine` run sandboxed and must declare their inputs/outputs.

### App structure

- All `_7zzUIApp.swift` scenes use `.handlesExternalEvents(matching: [])`; file opens route through `App/AppDelegate.swift`, which also disables window restoration.
- `AppModel.shared` exists because the delegate needs it before any window does; it owns `Preferences` and `JobQueue`, and implements `JobInteraction` in `AppModel+Interaction.swift`.
- Jobs run one at a time by default; Settings ▸ Jobs raises the limits, which `JobQueue+Scheduling.swift` enforces. Finder-initiated extractions quit the app when done.
- `CompressPanel.swift` must use the real system save panel (a sheet from `CompressPanelPresenter`) — a hand-made sheet can't open its folder browser.
- Entitlements are deliberately minimal and checked by the smoke test; write access only through app-scoped security-scoped bookmarks in `FolderAccess.swift`, one panel per folder.
- Nested archives (e.g. `.tar.gz`) browse as one tree, and edits are in place with undo/redo (`ArchiveTree.swift`, `ArchiveEditor.swift`).
- `PasswordStore` keys by archive path on purpose; the prompt offers "remember" only when `Preferences` allows it. Sparkle never offers updates in source builds (no public key).

### Extensions

- `7zzUIFinder`: Finder Sync menu. It can't open files directly (sandbox), so `FinderHandoff.swift` (compiled into both the extension and the app) writes a note into the shared app group and opens `sevenzzui://finder/<id>`; notes expire after 60 s.
- `7zzUIPreview` / `7zzUIThumbnail`: Quick Look preview and thumbnail providers.

## Conventions

- Project-wide `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` with approachable concurrency: engine-facing / background types must be marked `nonisolated` explicitly.
- Localization uses String Catalogs (`*.xcstrings`, with generated symbols); completeness is enforced by `Scripts/check-localization.py`. Brand or format-only keys opt out with Xcode's `"shouldTranslate" : false`. Catalogs are huge Xcode-formatted JSON: edit them in Xcode, or with a writer that keeps Xcode's `"key" : value` spacing and its expanded empty objects (open brace, blank line, close brace) — a plain `json.dump` rewrites the whole file.
- Tests are hermetic: each class gets its own `UserDefaults` suite and runtime-generated fixtures (`7zzUITests/Fixtures.swift`), never committed archives or the network. `PasswordStoreTests` uses the real login keychain on purpose, under a unique per-test key.
