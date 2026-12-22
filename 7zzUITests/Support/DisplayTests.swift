//
//  DisplayTests.swift
//  7zzUITests
//
//  The time left, at the points where rounding would read oddly.
//

import SevenZipCore
import XCTest

@testable import _7zzUI

@MainActor
final class DisplayTests: XCTestCase {
    func testTheTimeLeftNeverReadsSixtyOrOneOfAPlural() {
        XCTAssertEqual(Display.remaining(59.7), String(localized: "about a minute left"))
        XCTAssertEqual(Display.remaining(95), String(localized: "about \(2) minutes left"))
        XCTAssertEqual(Display.remaining(3500), String(localized: "about \(58) minutes left"))
        XCTAssertEqual(Display.remaining(3595), String(localized: "about an hour left"))
        XCTAssertEqual(Display.remaining(5000), String(localized: "about an hour left"))
        XCTAssertEqual(Display.remaining(5500), String(localized: "about \(2) hours left"))
    }
}
