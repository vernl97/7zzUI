//
//  JobQueue+RetentionTests.swift
//  7zzUITests
//
//  What the queue keeps of jobs that are over: enough for their rows, and
//  not without limit.
//

import XCTest

@testable import _7zzUI

@MainActor
final class JobQueueRetentionTests: JobQueueSchedulingTestCase {
    private func secret(_ name: String) -> JobRequest {
        .compress(
            CompressionRequest(
                sources: [URL(filePath: "/tmp/source")], output: URL(filePath: "/tmp/\(name).7z"),
                formatName: "7z", profile: .fast, password: "secret", encryptsHeader: false))
    }

    private func selection(_ indexes: IndexSet?) -> JobRequest {
        .extractEntries(
            EntrySelection(
                archive: nil, archiveName: "a.7z", indexes: indexes, destination: URL(filePath: "/tmp/out"),
                password: "secret", title: "a.7z"))
    }

    private func assertReleased(_ job: Job, _ message: String) {
        XCTAssertNil(job.task, message)
        switch job.request {
        case .compress(let request):
            XCTAssertNil(request.password, message)
            XCTAssertTrue(request.sources.isEmpty, message)
            XCTAssertFalse(request.output.lastPathComponent.isEmpty, message)
        case .extractEntries(let selection):
            XCTAssertNil(selection.password, message)
            XCTAssertEqual(selection.indexes, [], message)
        default: XCTFail("unexpected request")
        }
    }

    func testAJobThatIsOverKeepsNoPasswordHoweverItEnded() async throws {
        for outcome in [OperationGate.Outcome.success, .failure, .cancelled] {
            for request in [secret("a"), selection(IndexSet(0..<100))] {
                let started = gate.started.count
                let job = queue.enqueue([request])[0]
                try await waitForStarts(started + 1)
                XCTAssertNotNil(job.task)
                gate.finish(job, with: outcome)
                try await finish(job)
                try await waitUntil { job.task == nil }
                assertReleased(job, "\(outcome)")
            }
        }
    }

    func testAJobCancelledWhileWaitingKeepsNoPassword() async throws {
        let first = queue.enqueue([extract("first")])[0]
        try await waitForStarts(1)
        let waiting = queue.enqueue([secret("waiting")])[0]
        waiting.cancel()
        XCTAssertEqual(waiting.state, .cancelled)
        assertReleased(waiting, "never started")
        gate.finish(first)
        try await finish(first)
    }

    func testAWholeArchiveSelectionStaysOne() {
        let job = Job(selection(nil))
        job.releasePayload()
        guard case .extractEntries(let released) = job.request else { return XCTFail("unexpected request") }
        XCTAssertNil(released.indexes)
    }

    func testJobsAreFoundByIDAndUnfinishedOnesKeptApart() async throws {
        preferences.maxConcurrentOperations = 1
        let jobs = queue.enqueue([extract("a"), extract("b"), extract("c")])
        try await waitForStarts(1)
        XCTAssertEqual(queue.unfinishedJobs.map(\.id), jobs.map(\.id))
        gate.finish(jobs[0])
        try await waitForStarts(2)
        XCTAssertEqual(queue.unfinishedJobs.map(\.id), jobs.dropFirst().map(\.id))
        XCTAssertIdentical(queue.job(withID: jobs[0].id), jobs[0])

        queue.remove(jobs[0])
        XCTAssertNil(queue.job(withID: jobs[0].id))
        XCTAssertIdentical(queue.job(withID: jobs[2].id), jobs[2])
        queue.cancelAll()
        gate.releaseAll()
        try await finish(jobs[1])
        XCTAssertFalse(queue.isBusy)
        queue.clearFinished()
        XCTAssertNil(queue.job(withID: jobs[1].id))
        XCTAssertTrue(queue.jobs.isEmpty && queue.unfinishedJobs.isEmpty)
    }

    func testOnlySoManyFinishedJobsStayListed() async throws {
        let old = (0..<JobQueue.finishedJobLimit + 5).map { _ in
            let job = Job(extract("old"))
            job.cancel()
            return job
        }
        queue.seedForPreview(old)
        let new = queue.enqueue([extract("new")])[0]
        XCTAssertEqual(queue.jobs.count, JobQueue.finishedJobLimit + 1)
        XCTAssertIdentical(queue.jobs.last, new)
        XCTAssertNil(queue.job(withID: old[4].id))
        XCTAssertNotNil(queue.job(withID: old[5].id))
        // Busy now: nothing goes until the batch is over.
        queue.enqueue([extract("newer")])
        XCTAssertEqual(queue.jobs.count, JobQueue.finishedJobLimit + 2)
    }

    // MARK: - Test reports

    private func tested(rows: Int) throws -> Job {
        let items = (0..<rows).map {
            HashReport.Item(id: $0, path: "\($0)", isDirectory: false, size: 1, digests: ["0"])
        }
        let report = HashReport(
            methods: ["CRC32"], items: items, dataSums: [], files: UInt64(rows), bytes: 0, failures: [])
        let job = Job(testArchive("a"))
        job.testReport = try TestReport(archiveName: "a.7z", report: report)
        return job
    }

    func testOldTestReportsGoButTheirVerdictStays() throws {
        let jobs = try [tested(rows: 10), tested(rows: 10), tested(rows: 10)]
        let summary = try XCTUnwrap(jobs[0].testReport?.summary)
        queue.seedForPreview(jobs)

        queue.trimTestReports(limit: 20)
        XCTAssertEqual(jobs.map { $0.testReport != nil }, [false, true, true])
        XCTAssertEqual(jobs[0].testVerdict?.summary, summary)
        XCTAssertEqual(jobs[0].testVerdict?.isHealthy, true)

        queue.trimTestReports(limit: 5)
        XCTAssertEqual(jobs.map { $0.testReport != nil }, [false, false, true], "the newest always stays")
    }
}
