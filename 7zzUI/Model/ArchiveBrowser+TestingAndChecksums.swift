//
//  ArchiveBrowser+TestingAndChecksums.swift
//  7zzUI
//
//  Testing the entries and checksumming them: both decode the
//  selection.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Testing and checksums

    /// Decodes the selection, or everything, and shows what it found. The
    /// same pass computes CRC32s, which the report lists.
    func test() async {
        guard let level = current else { return }
        let indexes = selection.isEmpty ? nil : level.tree.entryIndexes(for: selection)
        var password = level.password
        if password == nil,
            level.archive.entries.contains(where: {
                $0.isEncrypted && (indexes?.contains(Int($0.index)) ?? true)
            })
        {
            guard let answer = await askPassword(for: level.title, incorrect: false) else { return }
            password = answer.password
        }
        var incorrect = false
        while true {
            let activity = BrowserActivity(title: String(localized: "Testing “\(level.title)”"))
            let attempt = password
            let threadLimit = preferences.maxThreadsPerOperation
            let result: Result<HashReport, any Error> = await perform(activity) {
                try await level.archive.hash(
                    indexes, methods: ["CRC32"],
                    threadLimit: threadLimit,
                    password: self.provider(attempt),
                    onProgress: self.progressSink(activity))
            }
            switch result {
            case .success(let report):
                let failures = report.failures.filter(\.isPasswordProblem)
                if !failures.isEmpty, failures.count == report.failures.count {
                    if level.id == levels.first?.id {
                        await discardStaleKeychainPassword(password)
                    }
                    incorrect = true
                    guard let answer = await askPassword(for: level.title, incorrect: incorrect)
                    else { return }
                    password = answer.password
                    continue
                }
                remember(password, for: level)
                do {
                    let testReport = try await TestReport.build(
                        archiveName: level.title, report: report)
                    try Task.checkCancellation()
                    shownTestReport = testReport
                } catch is CancellationError {
                    return
                } catch {
                    problem = String(
                        localized: "Testing “\(level.title)” did not work: \(error.archiveDescription.lowercased()).")
                    return
                }
                return
            case .failure(let error) where error.isPasswordProblem:
                if level.id == levels.first?.id {
                    await discardStaleKeychainPassword(password)
                }
                incorrect = true
                guard let answer = await askPassword(for: level.title, incorrect: incorrect) else { return }
                password = answer.password
            case .failure(let error) where error is CancellationError || error.sevenZipCode == .cancelled:
                return
            case .failure(let error):
                problem = String(
                    localized: "Testing “\(level.title)” did not work: \(error.archiveDescription.lowercased()).")
                return
            }
        }
    }

    /// Checksums of the selected entries, or all of them, as they decode.
    func showChecksums() async {
        guard let level = current else { return }
        let indexes = selection.isEmpty ? nil : level.tree.entryIndexes(for: selection)
        var password = level.password
        if password == nil,
            level.archive.entries.contains(where: {
                $0.isEncrypted && (indexes?.contains(Int($0.index)) ?? true)
            })
        {
            guard let answer = await askPassword(for: level.title, incorrect: false) else { return }
            password = answer.password
        }
        let title =
            selection.count == 1
            ? (level.tree.node(selection.first!)?.name ?? level.title)
            : level.title
        checksums = ChecksumModel(
            source: .entries(
                archive: level.archive, indexes: indexes,
                title: title, password: password,
                threadLimit: preferences.maxThreadsPerOperation))
    }
}
