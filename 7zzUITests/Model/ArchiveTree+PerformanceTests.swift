//
//  PerformanceBenchmarkTests.swift
//  7zzUITests
//
//  A synthetic 30,000-entry tree through the hot paths a browser hits:
//  building, sorting, searching, summarising, describing rows and finding a
//  pasted checksum. Timings print as `BENCH <name>: <ms> ms` for eyeballing
//  across runs; the assertions only pin the shapes the timings rely on.
//

import Foundation
import XCTest

@testable import _7zzUI

@MainActor
final class PerformanceBenchmarkTests: XCTestCase {

    func testHotPathTimings() async throws {
        // MARK: - Setup (untimed)

        // Depth 4 throughout: project/module/folder/item, like a source
        // checkout with assets, documents and archives mixed in.
        let extensions = [".swift", ".png", ".pdf", ".json", ".txt", ".zip", ".mp4"]
        var records: [EntryRecord] = []
        records.reserveCapacity(30_000)
        for i in 0..<30_000 {
            let top = i / 5_000
            let middle = (i / 500) % 10
            let leaf = (i / 50) % 10
            let size = UInt64(1_024 + (i * 37) % 1_000_000)
            let path =
                "project_\(top)/module_\(middle)/folder_\(leaf)/item_\(i)\(extensions[i % extensions.count])"
            records.append(
                EntryRecord(
                    index: i, path: path, size: size, packedSize: size / 3 + 17,
                    checksum: UInt32(i % 65_536) * 257,
                    posixPermissions: i % 7 == 0 ? 0o755 : 0o644))
        }

        let clock = ContinuousClock()

        // MARK: - tree_build

        let buildStart = clock.now
        var tree = ArchiveTree(records: records)
        let buildElapsed = clock.now - buildStart
        printBench("tree_build", buildElapsed)
        XCTAssertEqual(tree.fileCount, 30_000)
        XCTAssertEqual(tree.allNodes.count(where: \.isDirectory) + 30_000, tree.allNodes.count)

        // MARK: - tree_sort_name

        let sortStart = clock.now
        tree.sort(using: [KeyPathComparator(\ArchiveNode.name, comparator: .localizedStandard)])
        let sortElapsed = clock.now - sortStart
        printBench("tree_sort_name", sortElapsed)
        XCTAssertEqual(tree.roots.first?.name, "project_0")

        // MARK: - tree_sort_kind

        let kindSortStart = clock.now
        tree.sort(using: [KeyPathComparator(\ArchiveNode.kindDescription, comparator: .localizedStandard)])
        let kindSortElapsed = clock.now - kindSortStart
        printBench("tree_sort_kind", kindSortElapsed)
        let sampleKinds = tree.roots.first?.children.map(\.kindDescription) ?? []
        XCTAssertEqual(
            sampleKinds,
            sampleKinds.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            "the fast kind comparator keeps the column order")

        // MARK: - tree_search_filter

        let searchStart = clock.now
        let imageHits = tree.matches(
            "item_12", filter: .images,
            comparators: [KeyPathComparator(\ArchiveNode.name, comparator: .localizedStandard)])
        let plainHits = tree.matches("item_42", filter: .everything, comparators: [])
        let searchElapsed = clock.now - searchStart
        printBench("tree_search_filter", searchElapsed)
        XCTAssertFalse(imageHits.isEmpty)
        XCTAssertTrue(imageHits.allSatisfy { $0.name.lowercased().hasSuffix(".png") })
        XCTAssertFalse(plainHits.isEmpty)

        // MARK: - tree_search_one_char

        let oneCharStart = clock.now
        let oneCharHits = tree.matches(
            "i", filter: .everything,
            comparators: [KeyPathComparator(\ArchiveNode.name, comparator: .localizedStandard)])
        let oneCharElapsed = clock.now - oneCharStart
        printBench("tree_search_one_char", oneCharElapsed)
        XCTAssertGreaterThan(oneCharHits.count, 20_000)

        // MARK: - tree_summary_root

        let summaryStart = clock.now
        let summary = tree.summary(of: Set(tree.roots.map(\.id)))
        let summaryElapsed = clock.now - summaryStart
        printBench("tree_summary_root", summaryElapsed)
        XCTAssertEqual(summary.files, 30_000)
        XCTAssertEqual(summary.bytes, tree.totalSize)

        // MARK: - node_display

        let displayNodes = Array(tree.allNodes.prefix(5_000))
        var displaySink = 0
        let displayStart = clock.now
        for node in displayNodes {
            displaySink += node.kindDescription.count
            displaySink += node.permissionsDescription.count
            displaySink += node.ratioDescription.count
        }
        let displayElapsed = clock.now - displayStart
        printBench("node_display", displayElapsed)
        XCTAssertEqual(displayNodes.count, 5_000)
        XCTAssertGreaterThan(displaySink, 0)

        // MARK: - checksum_match_500 (setup untimed: hash 500 real files)

        // `report` is read-only outside the model, so the 500 items x 3
        // methods are produced the way ChecksumsTests produces them: by
        // running the model on files. Only the matching loop is timed.
        let directory = FileManager.default.temporaryDirectory
            .appending(component: "PerformanceBenchmarkTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var urls: [URL] = []
        urls.reserveCapacity(500)
        for i in 0..<500 {
            let url = directory.appending(component: "bench_\(i).txt")
            let contents = "content \(i) \(String(repeating: "x", count: i % 97))\n"
            try contents.write(to: url, atomically: true, encoding: .utf8)
            urls.append(url)
        }

        let model = ChecksumModel(source: .files(urls))
        model.methods = ["CRC32", "SHA256", "MD5"]
        model.run()
        let deadline = Date().addingTimeInterval(30)
        while model.isRunning || model.report == nil {
            if Date() > deadline {
                XCTFail("no checksum report")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        let report = try XCTUnwrap(model.report)
        XCTAssertEqual(report.items.count, 500)
        XCTAssertEqual(report.methods.count, 3)
        guard let expectedDigest = report.items[123].digests.first else {
            XCTFail("item 123 carries no digest")
            return
        }
        model.expected = expectedDigest

        var matchSink = 0
        let checksumStart = clock.now
        for item in report.items {
            for method in report.methods where model.isMatch(item, method: method) {
                matchSink += 1
            }
        }
        let checksumElapsed = clock.now - checksumStart
        printBench("checksum_match_500", checksumElapsed)
        XCTAssertGreaterThanOrEqual(matchSink, 1)
    }

    // MARK: - Timing helpers

    private func printBench(_ name: String, _ duration: Duration) {
        print("BENCH \(name): \(String(format: "%.3f", milliseconds(duration))) ms")
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000
            + Double(duration.components.attoseconds) / 1e15
    }
}
