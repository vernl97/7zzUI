import Foundation
import SevenZipCore
import SevenZipTestSupport
import Testing

private struct SeededLCG {
    private var state: UInt64

    init(seed: UInt64) { self.state = seed }

    mutating func nextUInt64() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }

    mutating func nextInt(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(nextUInt64() % span)
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[nextInt(0...(items.count - 1))]
    }
}

struct CoreMetamorphicHoldoutTests {
    @Test func archiveExtensionsStemIsBoundedAndConsistentAcrossRandomNames() {
        var rng = SeededLCG(seed: 0x7220_CAFE)
        let bases = ["backup", "photos.2026", "release.v1.2.3", "notes", "a-b_c"]
        let exts = ["7z", "zip", "tar", "gz", "tgz", "xz", "bz2", "txt", "md", "aa", "001"]
        for _ in 0..<250 {
            let base = rng.pick(bases)
            let ext1 = rng.pick(exts)
            let ext2 = rng.pick(exts)
            let name = "\(base).\(ext1).\(ext2)"
            let stemmed = ArchiveExtensions.stem(of: name)
            #expect(!stemmed.isEmpty)
            #expect(stemmed.count <= name.count)
            if ArchiveExtensions.joinedName(ofFirstSplitPiece: name) != nil {
                #expect(ArchiveExtensions.matches(name))
            }
            if ext2 == "txt" || ext2 == "md" {
                #expect(!ArchiveExtensions.matches(name))
                #expect(stemmed == name)
            }
        }
    }

    @Test func finderMenuSettingsNeverDuplicatesForceExtractAndLegacyDecodesSafely() throws {
        let legacy = Data(#"{"enabled":["extract","forceExtract","browse"],"usesSubmenu":true}"#.utf8)
        let settings = try JSONDecoder().decode(FinderMenuSettings.self, from: legacy)
        #expect(settings.showsInExternalVolumes)

        let forArchives = settings.actions(forArchives: true)
        #expect(forArchives.contains(.extract))
        #expect(!forArchives.contains(.forceExtract))

        let forPlain = settings.actions(forArchives: false)
        #expect(!forPlain.contains(.extract))
        #expect(forPlain.contains(.forceExtract))
    }

    @Test func memoryEstimateIsPositiveAndMonotonicAcrossCompressionLevels() {
        let levels = [1, 3, 5, 7, 9]
        var previous: UInt64 = 0
        for level in levels {
            let profile = CompressionProfile(
                name: "L\(level)", format: "7z", level: level, method: .lzma2, threads: 1
            )
            let estimate = MemoryEstimate(profile, processors: 4, physicalMemory: 64 << 30)
            let compress = estimate?.compress ?? 0
            #expect(compress > 0)
            #expect(compress >= previous)
            previous = compress
        }
    }

    @Test func rateEstimateAndClockStayDeterministicAndNonNegative() {
        let clock = FixedClock(now: Date(timeIntervalSince1970: 1_750_000_000))
        var estimate = RateEstimate()
        estimate.record(0, at: clock.now)
        for step in 1...10 {
            clock.advance(by: 1.0)
            estimate.record(UInt64(step) * 1_000_000, at: clock.now)
            #expect((estimate.bytesPerSecond ?? 0) > 0)
            if let remaining = estimate.secondsRemaining(
                completed: UInt64(step) * 1_000_000, total: 20_000_000
            ) {
                #expect(remaining >= 0)
                #expect(remaining.isFinite)
            }
        }
    }

    @Test func quarantineHelpersHandleMissingPathsWithoutThrowing() {
        let missing = URL(filePath: "/tmp/7zzui-holdout-missing-\(UUID().uuidString)")
        #expect(Quarantine.properties(of: missing) == nil)
        Quarantine.apply(Quarantine.Properties(raw: ["origin": "test"]), to: missing)
    }
}
