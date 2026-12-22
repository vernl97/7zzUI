Implementation constraints:
- Keep every Swift file <= 400 lines (target < 300); split into `Type+Topic.swift` if needed.
- Never edit `7zzUI.xcodeproj/project.pbxproj`, `Vendor/7zip/`, entitlements, or `Scripts/check-*.sh`.
- Keep `Packages/SevenZipCore` Foundation-only (no AppKit/SwiftUI/SevenZipKit).
- Keep `SevenZipKit` LGPL dynamic Obj-C++/C++ with zero Swift files.
- Never spawn external processes (`Process`, `NSTask`, `posix_spawn`, `system`, `popen`).
- Run targeted `swift test --package-path Packages/SevenZipCore` inside parallel workers; never run competing `xcodebuild` builds without isolated `DERIVED_DATA_PATH`.
