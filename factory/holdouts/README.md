# 7zzUI Holdout Verification Suite

`factory/holdouts/` is listed in `immutable_paths` inside `factory/config.json` and is read-only/invisible to factory workers.

1. **`check_contracts.py` + `entitlements_golden.json`**: Verifies minimal entitlements match the golden snapshot, `SevenZipKit` stays dynamic with `-force_load` and no `-DZ7_EXTERNAL_CODECS`, `Vendor/7zip/*.tar.xz` matches `Scripts/upstream-pin.sh`'s SHA-256, and localization catalogs are complete.
2. **`Tests/HoldoutTests/CoreMetamorphicHoldoutTests.swift`**: Seeded property/metamorphic checks for `ArchiveExtensions`, `FinderMenuSettings`, `CompressionProfile`/`MemoryEstimate`, `RateEstimate`/`FixedClock`, and `Quarantine`.

## Running

```sh
factory/holdouts/run-holdouts.sh
```
