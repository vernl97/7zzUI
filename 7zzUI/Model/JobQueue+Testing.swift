//
//  JobQueue+Testing.swift
//  7zzUI
//
//  Testing an archive by decoding and checksumming every entry.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension JobQueue {
    // MARK: - Testing

    /// Decodes every entry and checksums it as it goes. A damaged entry is a
    /// finding, not a failure: the job finishes and the report says so.
    func test(_ archiveURL: URL, for job: Job) async throws -> (ArchiveOutcome, URL) {
        try await withSecurityScopedAccess(to: [archiveURL], scope: securityScope) {
            try await performTest(archiveURL, for: job)
        }
    }

    private func performTest(_ archiveURL: URL, for job: Job) async throws -> (ArchiveOutcome, URL) {
        var password = preferences.offersKeychain ? await PasswordStore.load(for: archiveURL) : nil
        let loaded = password
        var remember = false
        var archive: Archive
        while true {
            do {
                archive = try await Archive.open(
                    archiveURL, password: provider(password), qos: job.operationQoS)
                break
            } catch  where error.isPasswordProblem {
                guard
                    let answer = await askPassword(
                        for: archiveURL, job: job,
                        incorrect: password != nil)
                else { throw CancellationError() }
                password = answer.password
                remember = answer.remember
            }
        }

        if password == nil, archive.hasEncryptedEntries {
            guard let answer = await askPassword(for: archiveURL, job: job, incorrect: false)
            else { throw CancellationError() }
            password = answer.password
            remember = answer.remember
        }

        while true {
            do {
                let report = try await archive.hash(
                    methods: ["CRC32"],
                    threadLimit: threadLimitForOperation(),
                    password: provider(password),
                    onProgress: progressSink(job), qos: job.operationQoS)
                let testReport = try await TestReport.build(
                    archiveName: archiveURL.lastPathComponent, report: report)
                try Task.checkCancellation()
                // A wrong password shows up as every encrypted entry failing
                // its check; that is a question to ask again, not a finding.
                let passwordFailures = report.failures.filter(\.isPasswordProblem)
                if !passwordFailures.isEmpty, passwordFailures.count == report.failures.count {
                    throw NSError(domain: SZKErrorDomain, code: SZKError.Code.passwordWrong.rawValue)
                }
                job.testReport = testReport
                trimTestReports()
                // Entries that still refuse it leave the password unproven.
                if passwordFailures.isEmpty {
                    await settleKeychain(
                        worked: password, remember: remember, loaded: loaded, for: archiveURL)
                }
                return (ArchiveOutcome(files: report.files, bytes: report.bytes), archiveURL)
            } catch  where error.isPasswordProblem {
                // Only "incorrect" when a password was actually tried: an
                // archive without encrypted headers fails the first time
                // with none, and that is a plain request.
                guard let answer = await askPassword(for: archiveURL, job: job, incorrect: password != nil)
                else { throw CancellationError() }
                password = answer.password
                remember = answer.remember
                job.restartMeasurement()
            }
        }
    }
}
