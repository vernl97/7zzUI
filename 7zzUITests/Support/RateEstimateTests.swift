//
//  RateEstimateTests.swift
//  7zzUITests
//
//  How fast the engine is going: `RateEstimate`'s throughput and
//  time-remaining estimates.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

final class RateEstimateTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)

    func testNoEstimateFromASingleSample() {
        var rate = RateEstimate()
        rate.record(0, at: start)
        XCTAssertNil(rate.bytesPerSecond)
        XCTAssertNil(rate.secondsRemaining(completed: 0, total: 100))
    }

    func testSteadyThroughputConverges() {
        var rate = RateEstimate()
        // 1 MB every second.
        for second in 0...20 {
            rate.record(UInt64(second) * 1_000_000, at: start.addingTimeInterval(Double(second)))
        }
        let measured = try? XCTUnwrap(rate.bytesPerSecond)
        XCTAssertEqual(measured ?? 0, 1_000_000, accuracy: 20_000)
    }

    func testTimeRemainingFollowsTheRate() {
        var rate = RateEstimate()
        for second in 0...20 {
            rate.record(UInt64(second) * 1_000_000, at: start.addingTimeInterval(Double(second)))
        }
        let remaining = rate.secondsRemaining(completed: 20_000_000, total: 30_000_000)
        XCTAssertEqual(try XCTUnwrap(remaining), 10, accuracy: 0.5)
    }

    /// Samples taken microseconds apart measure the scheduler, not the disk.
    func testSamplesTooCloseTogetherAreIgnored() {
        var rate = RateEstimate()
        rate.record(0, at: start)
        rate.record(1_000_000, at: start.addingTimeInterval(0.001))
        XCTAssertNil(rate.bytesPerSecond, "a 1 ms window must not become 1 GB/s")
    }

    /// A retry after a wrong password rewinds the byte count; the old average
    /// describes a run that is no longer happening.
    func testRewindingTheCounterDropsTheEstimate() {
        var rate = RateEstimate()
        for second in 0...10 {
            rate.record(UInt64(second) * 1_000_000, at: start.addingTimeInterval(Double(second)))
        }
        XCTAssertNotNil(rate.bytesPerSecond)
        rate.record(0, at: start.addingTimeInterval(11))
        XCTAssertNil(rate.bytesPerSecond)
    }
}
