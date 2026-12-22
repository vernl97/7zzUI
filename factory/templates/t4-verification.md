# T4 Head-of-Factory Verification Checklist (7zzUI)

- [ ] Verify `factory/holdouts/run-holdouts.sh` passes (core metamorphic tests + LGPL/entitlements/upstream-SHA/localization contracts)
- [ ] Verify `SEVENZZUI_ADHOC=1 Scripts/check-full.sh` passes (lint, 12 architecture rules, localization, `SevenZipCore` tests, full `7zzUITests`, zero Swift warnings, Periphery `--strict`)
- [ ] Audit any touched `guarded_paths` (`SevenZipKit/`, `7zzUI/SevenZip/`, `AppDelegate.swift`, `_7zzUIApp.swift`, `Info.plist`, `Packages/SevenZipCore/`)
- [ ] Confirm `docs/CODEBASE_MAP.md` is fresh (`Scripts/gen-map.sh --check`)
- [ ] Merge `factory/<ticket-id>` into `develop` and run `python3 factory/scripts/factory.py accept <ticket-id>`
