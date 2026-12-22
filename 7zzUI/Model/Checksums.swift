//
//  Checksums.swift
//  7zzUI
//
//  Checksums of files or of archive entries, a comparison against the one a
//  download page printed, and the integrity report a test produces.
//

import AppKit
import Foundation
import Observation
import SevenZipCore
import SevenZipKit

/// What to checksum.
nonisolated enum ChecksumSource: Sendable {
    case files([URL])
    /// Entries of an archive a browser has open.
    case entries(
        archive: Archive, indexes: IndexSet?, title: String, password: String?,
        threadLimit: Int?)
}

/// What a checksum window is opened on.
nonisolated struct ChecksumTarget: Codable, Hashable, Sendable {
    var id = UUID()
    var urls: [URL]
}

@MainActor @Observable
final class ChecksumModel: Identifiable {
    let id = UUID()
    private(set) var source: ChecksumSource
    private(set) var title: String

    /// Which methods to compute. Remembered between windows.
    var methods: [String] {
        didSet { UserDefaults.standard.set(methods, forKey: Self.methodsKey) }
    }
    /// A checksum pasted from elsewhere, to find among the results.
    var expected = "" {
        didSet { recomputeMatches() }
    }

    private(set) var report: HashReport? {
        didSet { recomputeMatches() }
    }

    /// Non-directory items of `report`, computed once with the report off the
    /// main actor instead of on every table render.
    private(set) var files: [HashReport.Item] = []

    /// Lowercased digest → (item, method) pairs, built once with the report
    /// so a pasted checksum is a dictionary lookup instead of a full scan.
    @ObservationIgnored private(set) var digestIndex: [String: [(item: HashReport.Item.ID, method: String)]] = [:]

    /// Cached comparison results, rebuilt only when `expected` or `report`
    /// changes (see `Checksums+Comparing.swift`). Ignored by Observation:
    /// `matches` reads `expected`/`report` itself for tracking, then returns
    /// these without rescanning every digest on every cell render.
    @ObservationIgnored var cachedMatches: [(item: HashReport.Item.ID, method: String)]?
    /// Observed, unlike `cachedMatches`: the table's cells read it, and it is
    /// only assigned when it changes, so most keystrokes leave them alone.
    var matchedMethodsByItem: [HashReport.Item.ID: Set<String>] = [:]
    private(set) var isRunning = false
    private(set) var completedBytes: UInt64 = 0
    private(set) var totalBytes: UInt64 = 0
    private(set) var problem: String?
    /// The person pressed Stop: there is no report and no error, but the
    /// window must offer a way to start again instead of "Reading…" forever.
    private(set) var wasStopped = false
    private var task: Task<Void, Never>?
    /// Identifies the current run. A cancelled run finishes after its
    /// replacement has begun, and must not touch the replacement's state.
    private var generation = 0

    init(source: ChecksumSource) {
        self.source = source
        title = Self.title(of: source)
        let available = Set(SevenZip.hashMethods)
        methods = (UserDefaults.standard.stringArray(forKey: Self.methodsKey) ?? ["CRC32", "SHA256"])
            .filter(available.contains)
        if methods.isEmpty { methods = ["SHA256"] }
    }

    private static func title(of source: ChecksumSource) -> String {
        switch source {
        case .files(let urls):
            urls.count == 1 ? urls[0].lastPathComponent : Display.count(UInt64(urls.count), .item)
        case .entries(_, _, let title, _, _):
            title
        }
    }

    /// Files dropped on the window replace what it shows.
    func replace(with urls: [URL]) {
        guard !urls.isEmpty else { return }
        source = .files(urls)
        title = Self.title(of: source)
        expected = ""
        run()
    }

    private static let methodsKey = "ChecksumMethods"

    /// Everything the engine offers, in the order people look for them.
    static var availableMethods: [String] {
        let preferred = [
            "CRC32", "CRC64", "MD5", "SHA1", "SHA256", "SHA384", "SHA512",
            "SHA3-256", "XXH64", "BLAKE2sp",
        ]
        let engine = SevenZip.hashMethods
        return preferred.filter(engine.contains) + engine.filter { !preferred.contains($0) }.sorted()
    }

    func toggle(_ method: String) {
        if let position = methods.firstIndex(of: method) {
            guard methods.count > 1 else { return }  // one at least
            methods.remove(at: position)
        } else {
            // Keep the display order, whatever order they were ticked in.
            let order = Self.availableMethods
            methods = (methods + [method]).sorted {
                (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max)
            }
        }
    }

    var fractionCompleted: Double? {
        totalBytes == 0 ? nil : min(1, Double(completedBytes) / Double(totalBytes))
    }

    func run() {
        task?.cancel()
        generation += 1
        let run = generation
        files = []
        digestIndex = [:]
        report = nil
        problem = nil
        wasStopped = false
        completedBytes = 0
        totalBytes = 0
        isRunning = true
        let methods = methods
        let source = source
        let throttle = ProgressThrottle()
        let model = self
        let coalescer = ProgressCoalescer { progress in
            guard model.generation == run else { return }
            model.completedBytes = progress.completedBytes
            model.totalBytes = progress.totalBytes
        }
        let progress: ProgressObserver = { progress in
            guard throttle.allow() else { return }
            coalescer.offer(progress)
        }
        task = Task {
            defer { if generation == run { isRunning = false } }
            do {
                switch source {
                case .files(let urls):
                    // File hashing cannot be capped: upstream HashCalc
                    // ignores `mt`. Only archive-entry hashing decodes through
                    // a handler whose thread count `mt` controls.
                    // The security-scoped start/stop calls are synchronous
                    // sandbox XPC: thousands of dropped files used to freeze
                    // the main actor before hashing even began. The detached
                    // task holds the scopes for exactly the hash call and
                    // balances them there; cancelling this task cancels it.
                    let detached = Task.detached {
                        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
                        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
                        return try await SevenZip.hash(urls, methods: methods, onProgress: progress)
                    }
                    let result = try await withTaskCancellationHandler {
                        try await detached.value
                    } onCancel: {
                        detached.cancel()
                    }
                    try Task.checkCancellation()
                    let prepared = try await PreparedChecksumReport.build(result)
                    try Task.checkCancellation()
                    if generation == run { apply(prepared) }
                case .entries(
                    let archive, let indexes, _, let password, let threadLimit
                ):
                    let provider: PasswordProvider? = password.map { value in { @Sendable in value } }
                    let result = try await archive.hash(
                        indexes, methods: methods,
                        threadLimit: threadLimit,
                        password: provider, onProgress: progress)
                    try Task.checkCancellation()
                    let prepared = try await PreparedChecksumReport.build(result)
                    try Task.checkCancellation()
                    if generation == run { apply(prepared) }
                }
            } catch is CancellationError {
                if generation == run { wasStopped = true }
            } catch  where error.sevenZipCode == .cancelled {
                if generation == run { wasStopped = true }
            } catch {
                if generation == run { problem = error.archiveDescription }
            }
        }
    }

    func cancel() { task?.cancel() }

    /// Installs a finished report together with its precomputed views.
    private func apply(_ prepared: PreparedChecksumReport) {
        files = prepared.files
        digestIndex = prepared.digestIndex
        report = prepared.report
    }

    // Here, not in `Checksums+Exporting.swift`, so `problem` can stay private(set).
    func noteSaveFailure(_ message: String) { problem = message }
}
