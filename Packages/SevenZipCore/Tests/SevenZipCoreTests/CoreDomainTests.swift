import Foundation
import SevenZipCore
import Testing

struct CoreDomainTests {
    @Test func displayFormattingAndRoundingBoundaries() {
        #expect(Display.remaining(1.0) == String(localized: "a moment left"))
        #expect(Display.remaining(45.2) == String(localized: "45 seconds left"))
        #expect(Display.remaining(70) == String(localized: "about a minute left"))
        #expect(Display.approximately(2) == String(localized: "About 5 seconds"))
        #expect(Display.approximately(90) == String(localized: "About 2 minutes"))
        #expect(!Display.bytes(1_048_576).isEmpty)
        #expect(!Display.rate(512_000).isEmpty)
        #expect(!Display.count(3, .file).isEmpty)
    }

    @Test func rateEstimateRecordsSuspendsAndRewinds() {
        var est = RateEstimate()
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        est.record(0, at: start)
        est.record(100, at: start.addingTimeInterval(0.1))  // ignored (< 0.25s)
        #expect(est.bytesPerSecond == nil)
        est.record(1_000, at: start.addingTimeInterval(1.0))
        #expect(est.bytesPerSecond == 1_000)
        #expect(est.secondsRemaining(completed: 1_000, total: 3_000) == 2.0)

        // Suspend drops time anchor so idle pause does not distort throughput.
        est.suspend()
        est.record(1_500, at: start.addingTimeInterval(60.0))
        #expect(est.bytesPerSecond == 1_000)

        // Rewind clears stale estimate.
        est.record(100, at: start.addingTimeInterval(62.0))
        #expect(est.bytesPerSecond == nil)
    }

    @Test func dockVisibilityMatchesConfigurationWindowCount() {
        #expect(DockVisibility.always.showsDockIcon(configurationWindowCount: 0))
        #expect(!DockVisibility.never.showsDockIcon(configurationWindowCount: 2))
        #expect(!DockVisibility.whenConfigurationWindowsOpen.showsDockIcon(configurationWindowCount: 0))
        #expect(DockVisibility.whenConfigurationWindowsOpen.showsDockIcon(configurationWindowCount: 1))
    }

    @Test func compressionProfileEffectiveMethodsParametersAndMemory() {
        #expect(CompressionProfile.fast.isBuiltIn)
        #expect(CompressionProfile.normal.effectiveMethod == .lzma2)
        let custom = CompressionProfile(
            name: "Text",
            format: "7z",
            level: 5,
            method: .ppmd,
            dictionary: 16 << 20,
            solid: .blockSize(64 << 20),
            threads: 2,
            parameters: "-mfb=64 qs"
        )
        let props = custom.methodProperties
        #expect(props["m"] == "PPMd")
        #expect(props["mem"] == "16384k")
        #expect(props["s"] == "64m")
        #expect(props["mt"] == "2")
        #expect(props["fb"] == "64")
        #expect(props["qs"] == "")

        let copy = CompressionProfile(name: "Store", format: "zip", level: 0, method: .copy)
        let copyMem = MemoryEstimate(copy, processors: 4, physicalMemory: 8 << 30)
        #expect(copyMem?.compress == 1 << 20)
        #expect(copyMem?.decompress == 1 << 20)
        #expect(copyMem?.isExcessive(physicalMemory: 8 << 30) == false)

        let normalMem = MemoryEstimate(.normal, processors: 4, physicalMemory: 16 << 30)
        #expect((normalMem?.compress ?? 0) > (copyMem?.compress ?? 0))
    }

    @Test func quarantinePropertiesEquatableAndSafeOnMissingURL() {
        let a = Quarantine.Properties(raw: ["k": "v"])
        let b = Quarantine.Properties(raw: ["k": "v"])
        #expect(a == b)
        let missing = URL(filePath: "/tmp/nonexistent-\(UUID().uuidString)")
        #expect(Quarantine.properties(of: missing) == nil)
        Quarantine.apply(a, to: missing)
        Quarantine.applyDirect(a, to: [missing])
    }
}
