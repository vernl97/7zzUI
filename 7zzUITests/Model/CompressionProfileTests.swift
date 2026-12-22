//
//  CompressionProfileTests.swift
//  7zzUITests
//
//  Compression profiles: what they ask the engine for, what they say it will
//  cost, and that a saved one comes back the way it was saved.
//

import SevenZipCore
import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class CompressionProfileTests: XCTestCase {
    var fixtures: Fixtures!
    var suiteName: String!
    var suite: UserDefaults!
    var preferences: Preferences!

    override func setUp() async throws {
        try await super.setUp()
        fixtures = try Fixtures()
        suiteName = "7zzUITests-\(UUID().uuidString)"
        suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        preferences = Preferences(defaults: suite)
        preferences.revealWhenDone = false
    }

    override func tearDown() async throws {
        fixtures?.destroy()
        if let suiteName {
            suite?.removePersistentDomain(forName: suiteName)
            UserDefaults.standard.removeSuite(named: suiteName)
        }
        try await super.tearDown()
    }

    // MARK: - What a profile asks for

    func testTheBuiltInProfilesOnlySetALevel() {
        for profile in CompressionProfile.builtIn {
            XCTAssertEqual(profile.methodProperties, [:], profile.name)
        }
        XCTAssertEqual(CompressionProfile.maximum.compressionLevel, .ultra)
    }

    func testEveryChoiceBecomesAnEngineProperty() {
        var profile = CompressionProfile(
            name: "Text", format: "7z", level: 7, method: .ppmd,
            dictionary: 16 << 20, solid: .off, threads: 2)
        XCTAssertEqual(profile.methodProperties, ["m": "PPMd", "mem": "16384k", "s": "off", "mt": "2"])

        profile.method = .lzma2
        profile.solid = .blockSize(256 << 20)
        XCTAssertEqual(profile.methodProperties["d"], "16384k")
        XCTAssertEqual(profile.methodProperties["s"], "256m")
    }

    func testAMethodTheFormatLacksIsNotPassedOn() {
        // LZMA2 is 7z's; zip has LZMA but not LZMA2. Solid is 7z-only too.
        let profile = CompressionProfile(
            name: "x", format: "zip", level: 5, method: .lzma2,
            dictionary: 1 << 20, solid: .off)
        XCTAssertNil(profile.methodProperties["m"])
        XCTAssertNil(profile.methodProperties["s"])
        XCTAssertEqual(profile.effectiveMethod, .deflate)
        XCTAssertNil(profile.methodProperties["d"], "Deflate has no dictionary to choose")
    }

    func testDefaultDictionariesFollowTheEngine() {
        // LzmaEnc.c: 2^(2L+16) up to level 4, 2^(L+20) up to 8, 256 MB at 9.
        func dictionary(_ level: Int) -> UInt64? {
            CompressionProfile(name: "", format: "7z", level: level).effectiveDictionary
        }
        XCTAssertEqual(dictionary(1), 256 << 10)
        XCTAssertEqual(dictionary(3), 4 << 20)
        XCTAssertEqual(dictionary(5), 32 << 20)
        XCTAssertEqual(dictionary(7), 128 << 20)
        XCTAssertEqual(dictionary(9), 256 << 20)
    }

    // MARK: - Memory

    func testMemoryGrowsWithTheDictionaryAndTheThreads() throws {
        var profile = CompressionProfile(name: "", format: "7z", level: 5, threads: 1)
        let small = try XCTUnwrap(MemoryEstimate(profile))
        profile.dictionary = 256 << 20
        let big = try XCTUnwrap(MemoryEstimate(profile))
        XCTAssertGreaterThan(big.compress, small.compress)
        XCTAssertEqual(big.decompress, (256 << 20) + (2 << 20), "decoding needs the dictionary and 2 MB")

        profile.threads = 8
        let threaded = try XCTUnwrap(MemoryEstimate(profile))
        XCTAssertGreaterThan(threaded.compress, big.compress)
        XCTAssertEqual(threaded.decompress, big.decompress, "threads do not change decoding")
    }

    func testTheLzma2FormulaMatches7Zip() throws {
        // One thread, level 5, 32 MB dictionary, worked by hand through
        // CompressDialog.cpp: hash 16 MB·4, dictionary 32 MB·4 twice, 2 MB,
        // plus a block of dict + 64 KB, grown by half.
        let profile = CompressionProfile(
            name: "", format: "zip", level: 5, method: .lzma,
            dictionary: 32 << 20, threads: 1)
        let estimate = try XCTUnwrap(MemoryEstimate(profile))
        let hash: UInt64 = (16 << 20) * 4
        let perThread = hash + (32 << 20) * 8 + (2 << 20)
        var block: UInt64 = (32 << 20) + (1 << 16)
        block += block >> 1
        XCTAssertEqual(estimate.compress, perThread + block)
        XCTAssertEqual(MemoryEstimate.lzma2ChunkSize(32 << 20), 128 << 20)
    }

    func testAutomaticThreadsFitTheMachineTheWay7ZipDoes() throws {
        // Ultra, 256 MB dictionary, sixteen cores, 8 GB: at full width it
        // would want far more than the Mac has, so the engine drops block
        // threads until it fits 80% — and the estimate says so.
        let profile = CompressionProfile(name: "", format: "7z", level: 9)
        let fitted = try XCTUnwrap(MemoryEstimate(profile, processors: 16, physicalMemory: 8 << 30))
        XCTAssertLessThanOrEqual(fitted.compress, (8 << 30) / 100 * 80)
        XCTAssertLessThan(try XCTUnwrap(fitted.threads), 16)

        var forced = profile
        forced.threads = 16
        let wide = try XCTUnwrap(MemoryEstimate(forced, processors: 16, physicalMemory: 8 << 30))
        XCTAssertEqual(wide.threads, 16, "a number the person chose is not second-guessed")
        XCTAssertGreaterThan(wide.compress, fitted.compress)
        XCTAssertTrue(wide.isExcessive(physicalMemory: 8 << 30))
    }

    func testStoringCostsNothingToSpeakOf() throws {
        let estimate = try XCTUnwrap(MemoryEstimate(CompressionProfile(name: "", format: "7z", level: 0)))
        XCTAssertEqual(estimate, MemoryEstimate(compress: 1 << 20, decompress: 1 << 20))
    }

    func testAnEstimatePastTheEnginesOwnLimitIsFlagged() {
        let estimate = MemoryEstimate(compress: 7 << 30, decompress: 1 << 30)
        XCTAssertTrue(estimate.isExcessive(physicalMemory: 8 << 30))
        XCTAssertFalse(estimate.isExcessive(physicalMemory: 16 << 30))
    }

}
