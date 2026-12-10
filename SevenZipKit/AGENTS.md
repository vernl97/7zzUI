# SevenZipKit — agent notes

Loaded only when working in this folder. The root `AGENTS.md` still applies; `README.md` here has the longer *why*.

LGPL, Objective-C++ and C++, built as a **dynamic** framework so the engine stays relinkable. Never add Swift here
(the Swift façade is MIT and lives in `7zzUI/SevenZip/`), and never link engine code statically into the app.

## Where things live

| Job | C++ (sees 7-Zip) | Obj-C façade |
|---|---|---|
| Engine, formats, codecs | `Internal/SZKEngineCore.{hpp,cpp}` | `SZKEngine`, `SZKFormat` |
| Opening and reading archives, extraction | `Internal/SZKArchiveCore.{hpp,cpp}` (+ `SZKArchiveImpl.hpp`) | `SZKArchive`, `SZKArchiveEntry` |
| Creating and updating archives | `Internal/SZKUpdateCore.{hpp,cpp}` | `SZKArchive`, `SZKOptions` |
| Checksums | `Internal/SZKHashCore.{hpp,cpp}` (+ `SZKHashInternal.hpp`) | `SZKHash` |
| HRESULT → status, shared C++ helpers | `Internal/SZKStatus.hpp`, `SZKEngineCoreInternal.hpp` | `SZKError`, `Internal/SZKBridging.{h,mm}` |

The boundary (enforced by `Scripts/check-architecture.sh`): 7-Zip headers are included only by the `.cpp` files and
the private `*Internal.hpp` / `*Impl.hpp` / `SZKStatus.hpp`. The public `*Core.hpp` headers are plain standard C++,
because they are what the `.mm` files import. 7-Zip's `typedef int BOOL` must never meet Objective-C's.

COM callbacks (`IArchiveExtractCallback`, `ICryptoGetTextPassword2`, `IProgress`, update callbacks) are implemented
in the `*Core.cpp` files and surface to Swift as blocks; passwords only ever travel through those callbacks.

## Adding a file

This folder is **not** a file-system synchronized group. A new file needs `PBXFileReference` and `PBXBuildFile`
entries in `7zzUI.xcodeproj/project.pbxproj` — easiest in Xcode:
- a public header: `ATTRIBUTES = (Public, )` in the Headers phase, plus `#import <SevenZipKit/X.h>` in `SevenZipKit.h`;
- a private header (`+Private.h`, `*.hpp`): project visibility, no umbrella import;
- `.mm` / `.cpp`: the SevenZipKit target's Sources phase.

## Engine build

- The `SevenZipEngine` aggregate target runs `Scripts/build-7zip-engine.sh`: it verifies the tarball's SHA-256 from
  `Scripts/upstream-pin.sh` (a mismatch is a hard failure) and skips rebuilding via a stamp of hash + archs +
  deployment target. Upstream is never patched; the custom makefiles and `SevenZipKitInit.cpp` in `Scripts/engine/`
  are copied into the extracted tree. It is the only target with user-script sandboxing off.
- `-force_load` of `lib7zip.a`, a single definer of the GUIDs and no `-DZ7_EXTERNAL_CODECS` are enforced by the
  architecture check; `README.md` explains each.
- Engine upgrades go through `Scripts/bump-7zip-engine.sh`, never by hand.
- Test engine-facing changes with the full suite: `Scripts/check-fast.sh` does that automatically for any change here.
