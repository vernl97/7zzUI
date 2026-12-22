//
//  MainListTests.swift
//  7zzUITests
//
//  The main list works out selected files in list order without copying its
//  staged row arrays together, and keeps valid row IDs in one place.
//

import XCTest

@testable import _7zzUI

@MainActor
final class MainListTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appending(component: "MainList-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        try await super.tearDown()
    }

    private func row(_ name: String, archive: Bool) -> (MainRow, URL) {
        let url = folder.appending(component: name)
        FileManager.default.createFile(atPath: url.path, contents: Data())
        let metadata = StagedFileMetadata(url: url)
        return archive ? (MainRow.archive(url, metadata), url) : (MainRow.item(url, metadata), url)
    }

    func testFilesInSelectionKeepListOrderAndSkipJobs() throws {
        let first = row("one.zip", archive: true)
        let second = row("two.zip", archive: true)
        let item = row("item.txt", archive: false)
        let archives = [first.0, second.0]
        let items = [item.0]
        let job = Job(.extract(archive: first.1))
        let ids: Set<MainRow.ID> = [.archive(second.1), .item(item.1), .job(job.id), .archive(first.1)]

        let files = MainList.files(in: ids, archives: archives, items: items)

        XCTAssertEqual(files, [first.1, second.1, item.1])
        XCTAssertTrue(MainList.files(in: [], archives: archives, items: items).isEmpty)
    }

    func testValidIDsMatchGatheredRowsAndJobs() {
        let archive = folder.appending(component: "one.zip")
        let item = folder.appending(component: "item.txt")
        let job = Job(.extract(archive: archive))

        let ids = MainList.validIDs(archives: [archive], items: [item], jobs: [job])

        XCTAssertEqual(ids, [.archive(archive), .item(item), .job(job.id)])
    }
}
