//
//  Archive+ThreadLimitTests.swift
//  7zzUITests
//
//  Per-operation thread limits: option defaults and copying, the pure
//  methodProperties capping helper, and engine acceptance for archives.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class ArchiveThreadLimitTests: XCTestCase {
    private var fixtures: Fixtures!

    override func setUpWithError() throws {
        fixtures = try Fixtures()
    }

    override func tearDown() {
        fixtures.destroy()
        fixtures = nil
    }

    // MARK: - Option plumbing

    func testOptionThreadLimitDefaultsToZeroAndCopies() {
        let extract = SZKExtractOptions(destinationDirectory: fixtures.path("out-options"))
        XCTAssertEqual(extract.threadLimit, 0)
        extract.threadLimit = 3
        let extractCopy = extract.copy() as? SZKExtractOptions
        XCTAssertEqual(extractCopy?.threadLimit, 3)

        let create = SZKCreateOptions()
        XCTAssertEqual(create.threadLimit, 0)
        create.threadLimit = 4
        let createCopy = create.copy() as? SZKCreateOptions
        XCTAssertEqual(createCopy?.threadLimit, 4)
    }

    // MARK: - Pure mt capping

    func testCappedMethodPropertiesAddsMtWhenAbsent() {
        XCTAssertEqual(
            ThreadLimit.cappedMethodProperties(["m": "LZMA2"], limit: 2),
            ["m": "LZMA2", "mt": "2"])
        XCTAssertEqual(ThreadLimit.cappedMethodProperties(nil, limit: 3), ["mt": "3"])
    }

    func testCappedMethodPropertiesCapsALargerExistingMt() {
        XCTAssertEqual(
            ThreadLimit.cappedMethodProperties(["mt": "8", "m": "LZMA2"], limit: 2),
            ["mt": "2", "m": "LZMA2"])
    }

    func testCappedMethodPropertiesPreservesASmallerExistingMt() {
        let properties = ["mt": "1", "m": "LZMA2"]
        XCTAssertEqual(
            ThreadLimit.cappedMethodProperties(properties, limit: 4), properties)
    }

    func testCappedMethodPropertiesLeavesUntouchedWithoutAPositiveLimit() {
        let properties = ["mt": "8", "m": "LZMA2"]
        XCTAssertEqual(ThreadLimit.cappedMethodProperties(properties, limit: nil), properties)
        XCTAssertEqual(ThreadLimit.cappedMethodProperties(properties, limit: 0), properties)
        XCTAssertEqual(ThreadLimit.cappedMethodProperties(properties, limit: -2), properties)
        XCTAssertNil(ThreadLimit.cappedMethodProperties(nil, limit: nil))
        XCTAssertNil(ThreadLimit.cappedMethodProperties(nil, limit: 0))

        XCTAssertEqual(ThreadLimit.optionValue(nil), 0)
        XCTAssertEqual(ThreadLimit.optionValue(0), 0)
        XCTAssertEqual(ThreadLimit.optionValue(-1), 0)
        XCTAssertEqual(ThreadLimit.optionValue(4), 4)
    }

    func testCappedMethodPropertiesCollapsesDuplicatesAndReplacesInvalidValues() {
        XCTAssertEqual(
            ThreadLimit.cappedMethodProperties(["MT": "8", "mt": "3"], limit: 2),
            ["mt": "2"])
        XCTAssertEqual(
            ThreadLimit.cappedMethodProperties(["MT": "3", "mt": "8"], limit: 4),
            ["mt": "3"])
        XCTAssertEqual(
            ThreadLimit.cappedMethodProperties(["mt": "off"], limit: 2),
            ["mt": "2"])
        XCTAssertEqual(
            ThreadLimit.cappedMethodProperties(["mt": "0"], limit: 2),
            ["mt": "2"])
    }

    // MARK: - Engine acceptance

    func testCreationCapsMethodPropertiesAndExtractionAcceptsTheLimit() async throws {
        for format in ["7z", "zip"] {
            let url = fixtures.path("limit.\(format)")
            let created = try await Archive.create(
                at: url, from: [fixtures.tree], format: format,
                methodProperties: ["mt": "8"], threadLimit: 1)
            XCTAssertGreaterThan(created.archiveSize, 0)
            XCTAssertTrue(created.entryErrors.isEmpty, "\(created.entryErrors)")

            let destination = fixtures.path("out-limit-\(format)")
            let outcome = try await Archive.open(url).extract(
                to: destination, threadLimit: 1)
            XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)")
            XCTAssertEqual(
                Fixtures.differences(
                    between: fixtures.tree,
                    and: destination.appendingPathComponent("tree")), [])
        }
    }

    func testExtractionAcceptsThreadLimitForAHandlerWithoutAnMtControl() async throws {
        let url = fixtures.path("limit.tar")
        try await Archive.create(at: url, from: [fixtures.tree], format: "tar", threadLimit: 0)
        let destination = fixtures.path("out-limit-tar")
        let outcome = try await Archive.open(url).extract(to: destination, threadLimit: 2)
        XCTAssertTrue(outcome.entryErrors.isEmpty, "\(outcome.entryErrors)")
        XCTAssertEqual(
            Fixtures.differences(
                between: fixtures.tree,
                and: destination.appendingPathComponent("tree")), [])
    }
    func testTestingAndHashingAcceptAndResetThreadLimitsOnReuse() async throws {
        let url = fixtures.path("limit-test.7z")
        try await Archive.create(at: url, from: [fixtures.tree], format: "7z")
        let archive = try await Archive.open(url)
        let cap = min(2, Preferences.maxThreadsPerOperationLimit)

        for limit in [cap, nil, 1, 0] as [Int?] {
            let outcome = try await archive.test(threadLimit: limit)
            XCTAssertTrue(outcome.entryErrors.isEmpty, "test \(String(describing: limit))")
            XCTAssertGreaterThan(outcome.bytes, 0)

            let report = try await archive.hash(
                methods: ["CRC32"], threadLimit: limit)
            XCTAssertTrue(report.failures.isEmpty, "hash \(String(describing: limit))")
            XCTAssertEqual(report.bytes, outcome.bytes)
        }

        // Defaults remain automatic when the new argument is omitted.
        let defaultOutcome = try await archive.test()
        XCTAssertTrue(defaultOutcome.entryErrors.isEmpty)
        let defaultReport = try await archive.hash(methods: ["CRC32"])
        XCTAssertTrue(defaultReport.failures.isEmpty)
    }

    // MARK: - Per-operation Quality of Service

    func testEngineOperationAppliesRequestedQoSAndLiveUpdates() async throws {
        let url = fixtures.path("qos.7z")
        try await Archive.create(at: url, from: [fixtures.tree], threadLimit: 1)
        let qos = OperationQoS(.userInteractive)
        let observed = QoSObserverBox()
        let archive = try await Archive.open(url, qos: qos)
        let destination = fixtures.path("out-qos")
        _ = try await archive.extract(
            to: destination,
            threadLimit: 1,
            qos: qos,
            onProgress: { _ in observed.record(OperationQoS.currentThreadQualityOfService()) })
        XCTAssertTrue(observed.values.contains(.userInteractive), "\(observed.values)")

        let background = OperationQoS(.background)
        let observedBackground = QoSObserverBox()
        let secondDestination = fixtures.path("out-qos-background")
        _ = try await Archive.open(url, qos: background).extract(
            to: secondDestination,
            threadLimit: 1,
            qos: background,
            onProgress: { _ in
                observedBackground.record(OperationQoS.currentThreadQualityOfService())
            })
        XCTAssertTrue(observedBackground.values.contains(.background), "\(observedBackground.values)")
    }
}

/// Progress callbacks arrive off the main actor; collect the observed thread
/// QoS under a lock.
private nonisolated final class QoSObserverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [QualityOfService] = []

    var values: [QualityOfService] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func record(_ value: QualityOfService) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }
}
