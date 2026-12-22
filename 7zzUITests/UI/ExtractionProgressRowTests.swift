//
//  ExtractionProgressRowTests.swift
//  7zzUITests
//
//  The progress row's fitted headline keeps the folder readable and only
//  shortens the archive name.
//

import XCTest

@testable import _7zzUI

@MainActor
final class ExtractionProgressRowTests: XCTestCase {
    func testHeadlineNamesArchiveAndFolder() {
        let job = Job(.extract(archive: URL(filePath: "/tmp/Photos.zip")))
        let row = ExtractionProgressRow(job: job, isDefault: false)
        XCTAssertEqual(row.headline(fitting: nil), String(localized: "Extracting “Photos.zip”"))

        job.begin()
        job.destinationFolder = URL(filePath: "/tmp/Downloads")
        XCTAssertEqual(
            row.headline(fitting: nil),
            String(localized: "Extracting “Photos.zip” to “Downloads”"))
    }

    func testFittedHeadlineShortensOnlyTheMiddleOfALongName() {
        let job = Job(.extract(archive: URL(filePath: "/tmp/ProjectBackupArchiveName.7z")))
        job.begin()
        job.destinationFolder = URL(filePath: "/tmp/Downloads")
        let row = ExtractionProgressRow(job: job, isDefault: false)

        let fitted = row.headline(fitting: 220)

        XCTAssertTrue(fitted.contains("…"), "a long name is shortened: \(fitted)")
        XCTAssertTrue(fitted.contains("Downloads"), "the folder stays readable: \(fitted)")
        XCTAssertEqual(row.headline(fitting: 20_000), row.headline(fitting: nil))
    }
}
