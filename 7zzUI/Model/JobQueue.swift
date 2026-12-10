//
//  JobQueue.swift
//  7zzUI
//
//  The queue, and the logic that actually runs a job.
//
//  Jobs run one at a time on purpose. Compression already saturates every
//  core the machine has, and two extractions racing for the same disk finish
//  later than the same two in sequence — a queue is the honest model, not a
//  limitation to work around.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

nonisolated struct PasswordAnswer: Sendable {
    var password: String
    var remember: Bool
}

/// The parts of a job that need a human. Implemented by `AppModel`, which
/// owns the windows the questions appear in.
@MainActor
protocol JobInteraction: AnyObject {
    /// `offersKeychain` false hides "remember": there is no file to key it to.
    func askPassword(for archive: URL, incorrect: Bool, offersKeychain: Bool) async -> PasswordAnswer?
    /// Presents an open panel and records the grant. `nil` means the user
    /// backed out.
    func askWritableFolder(message: String, suggesting: URL?) async -> URL?
}

@MainActor @Observable
final class JobQueue {
    private(set) var jobs: [Job] = []
    weak var interaction: (any JobInteraction)?
    @ObservationIgnored var onEnqueue: (([Job]) -> Void)?
    @ObservationIgnored var onIdle: (() -> Void)?

    private let preferences: Preferences
    private var pumping = false

    init(preferences: Preferences) {
        self.preferences = preferences
    }

    // MARK: - Queue

    var runningJob: Job? { jobs.first { $0.state == .running || $0.state == .paused } }
    var waitingCount: Int { jobs.count(where: { $0.state == .waiting }) }
    var hasFinishedJobs: Bool { jobs.contains(where: \.isFinished) }
    var isBusy: Bool { runningJob != nil || waitingCount > 0 }

    @discardableResult
    func enqueue(_ requests: [JobRequest]) -> [Job] {
        let new = requests.map(Job.init)
        jobs.append(contentsOf: new)
        onEnqueue?(new)
        pumpIfNeeded()
        return new
    }

    func clearFinished() {
        jobs.removeAll(where: \.isFinished)
    }

    func cancelAll() {
        for job in jobs where !job.isFinished { job.cancel() }
    }

    private func pumpIfNeeded() {
        guard !pumping else { return }
        pumping = true
        Task { @MainActor in
            while let next = jobs.first(where: { $0.state == .waiting }) {
                await run(next)
            }
            pumping = false
            if !isBusy {
                onIdle?()
            }
        }
    }

    private func run(_ job: Job) async {
        job.begin()
        // Unstructured on purpose: this is the handle `job.cancel()` pulls,
        // and it must not inherit cancellation from the pump.
        let task = Task { @MainActor in
            do {
                let (outcome, url) = try await perform(job)
                job.finish(outcome, at: url)
                if preferences.revealWhenDone, job.shouldRevealWhenDone {
                    job.revealResult()
                }
            } catch {
                job.fail(error)
            }
        }
        job.attach(task)
        await task.value
    }

    private func perform(_ job: Job) async throws -> (ArchiveOutcome, URL) {
        switch job.request {
        case .extract(let archive, let placement, _):
            try await extract(archive, placement: placement, for: job)
        case .extractEntries(let selection):
            try await extract(selection, for: job)
        case .compress(let request):
            try await compress(request, for: job)
        case .test(let archive):
            try await test(archive, for: job)
        }
    }

    // MARK: - Extraction

    private func extract(
        _ archiveURL: URL, placement: ExtractPlacement = .preference,
        for job: Job
    ) async throws -> (ArchiveOutcome, URL) {
        let scoped = archiveURL.startAccessingSecurityScopedResource()
        defer { if scoped { archiveURL.stopAccessingSecurityScopedResource() } }

        var password = preferences.offersKeychain ? await PasswordStore.load(for: archiveURL) : nil
        let loaded = password
        var remember = false

        // Opening is itself a password step: a 7z with an encrypted header
        // will not even list its entries without one.
        var archive: Archive
        while true {
            do {
                archive = try await Archive.open(archiveURL, password: provider(password))
                break
            } catch  where error.isPasswordProblem {
                await discardStale(loaded, ifStill: password, for: archiveURL)
                guard
                    let answer = await askPassword(
                        for: archiveURL, job: job,
                        incorrect: password != nil)
                else { throw CancellationError() }
                password = answer.password
                remember = answer.remember
            }
        }

        let base = try await destinationFolder(for: archiveURL, placement: placement, job: job)
        job.destinationFolder = base
        // "Extract to Folder" is the one placement that never shares the
        // folder: even a lone top-level entry goes inside its own.
        let target: ArchiveNaming.ExtractionTarget
        if placement == .besideInFolder {
            let folder = ArchiveNaming.unique(base.appending(component: ArchiveNaming.stem(of: archiveURL)))
            target = .init(destination: folder, result: folder)
        } else {
            target = ArchiveNaming.extractionTarget(
                entries: archive.entries,
                archive: archiveURL,
                in: base)
        }

        // Ask before starting rather than partway through. Encrypted entries
        // usually sit behind unencrypted ones, and discovering the password
        // problem after writing half the archive is a worse place to be.
        if password == nil,
            archive.hasEncryptedHeader || archive.entries.contains(where: \.isEncrypted)
        {
            guard let answer = await askPassword(for: archiveURL, job: job, incorrect: false)
            else { throw CancellationError() }
            password = answer.password
            remember = answer.remember
        }

        var retrying = false
        while true {
            do {
                let outcome = try await archive.extract(
                    to: target.destination,
                    // A retry replaces what the failed attempt already wrote.
                    // With the usual "keep both" policy it would instead leave
                    // a shadow copy of every entry extracted before the
                    // password went wrong.
                    overwrite: retrying ? .overwrite : preferences.overwritePolicy,
                    password: provider(password),
                    pauseGate: job.pauseGate,
                    onProgress: progressSink(job))
                if remember, let password { await PasswordStore.store(password, for: archiveURL) }
                return (outcome, target.result)
            } catch  where error.isPasswordProblem {
                await discardStale(loaded, ifStill: password, for: archiveURL)
                // Only "incorrect" when a password was actually tried: an
                // archive without encrypted headers fails the first time
                // with none, and that is a plain request.
                guard let answer = await askPassword(for: archiveURL, job: job, incorrect: password != nil)
                else { throw CancellationError() }
                password = answer.password
                remember = answer.remember
                retrying = true
                job.restartMeasurement()
            }
        }
    }

    /// Entries a browser picked, from the archive it already has open. No
    /// opening and no destination policy: the browser asked where.
    private func extract(
        _ selection: EntrySelection,
        for job: Job
    ) async throws -> (ArchiveOutcome, URL) {
        var folder = selection.destination
        if !FolderAccess.shared.prepare(folder) {
            job.note = String(localized: "Waiting for a destination")
            guard
                let chosen = await interaction?.askWritableFolder(
                    message: String(
                        localized:
                            "7zzUI needs permission to write into “\(folder.lastPathComponent)”. Choose it, or pick somewhere else."
                    ),
                    suggesting: folder)
            else { throw CancellationError() }
            folder = chosen
            job.note = nil
        }
        job.destinationFolder = folder

        // A selection goes straight into the folder, the way a file dragged
        // out of a window would. The whole archive is a drop by another name,
        // and gets a drop's destination.
        let target: ArchiveNaming.ExtractionTarget =
            selection.indexes == nil
            ? ArchiveNaming.extractionTarget(
                entries: selection.archive.entries,
                archive: URL(filePath: selection.archiveName),
                in: folder)
            : .init(destination: folder, result: folder)

        var password = selection.password
        var remember = false
        var retrying = false
        while true {
            do {
                let outcome = try await selection.archive.extract(
                    selection.indexes,
                    to: target.destination,
                    relativeToCommonParent: selection.indexes != nil,
                    // Replacing the failed attempt's files is only safe when
                    // the destination is the job's own new folder. A selection
                    // goes into a folder that already existed, where a
                    // same-named file belongs to the person, so the retry
                    // keeps their overwrite policy.
                    overwrite: retrying && selection.indexes == nil
                        ? .overwrite : preferences.overwritePolicy,
                    password: provider(password),
                    pauseGate: job.pauseGate,
                    onProgress: progressSink(job))
                // Keyed to the archive's real path: the name alone resolved
                // against nothing, so a saved password was never found again.
                if remember, let password, let keychainURL = selection.keychainURL {
                    await PasswordStore.store(password, for: keychainURL)
                }
                return (outcome, target.result)
            } catch  where error.isPasswordProblem {
                guard
                    let answer = await askPassword(
                        for: selection.keychainURL ?? URL(filePath: selection.archiveName),
                        job: job, incorrect: password != nil,
                        offersKeychain: selection.keychainURL != nil)
                else { throw CancellationError() }
                password = answer.password
                remember = answer.remember
                retrying = true
                job.restartMeasurement()
            }
        }
    }

    // MARK: - Testing

    /// Decodes every entry and checksums it as it goes. A damaged entry is a
    /// finding, not a failure: the job finishes and the report says so.
    private func test(_ archiveURL: URL, for job: Job) async throws -> (ArchiveOutcome, URL) {
        let scoped = archiveURL.startAccessingSecurityScopedResource()
        defer { if scoped { archiveURL.stopAccessingSecurityScopedResource() } }

        var password = preferences.offersKeychain ? await PasswordStore.load(for: archiveURL) : nil
        let loaded = password
        var remember = false
        var archive: Archive
        while true {
            do {
                archive = try await Archive.open(archiveURL, password: provider(password))
                break
            } catch  where error.isPasswordProblem {
                await discardStale(loaded, ifStill: password, for: archiveURL)
                guard
                    let answer = await askPassword(
                        for: archiveURL, job: job,
                        incorrect: password != nil)
                else { throw CancellationError() }
                password = answer.password
                remember = answer.remember
            }
        }

        if password == nil, archive.entries.contains(where: \.isEncrypted) {
            guard let answer = await askPassword(for: archiveURL, job: job, incorrect: false)
            else { throw CancellationError() }
            password = answer.password
            remember = answer.remember
        }

        while true {
            do {
                let report = try await archive.hash(
                    methods: ["CRC32"], password: provider(password),
                    onProgress: progressSink(job))
                let testReport = TestReport(archiveName: archiveURL.lastPathComponent, report: report)
                // A wrong password shows up as every encrypted entry failing
                // its check; that is a question to ask again, not a finding.
                let passwordFailures = report.failures.filter(\.isPasswordProblem)
                if !passwordFailures.isEmpty, passwordFailures.count == report.failures.count {
                    throw NSError(domain: SZKErrorDomain, code: SZKError.Code.passwordWrong.rawValue)
                }
                job.testReport = testReport
                if remember, let password { await PasswordStore.store(password, for: archiveURL) }
                return (ArchiveOutcome(files: report.files, bytes: report.bytes), archiveURL)
            } catch  where error.isPasswordProblem {
                await discardStale(loaded, ifStill: password, for: archiveURL)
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

    // MARK: - Compression

    private func compress(
        _ request: CompressionRequest,
        for job: Job
    ) async throws -> (ArchiveOutcome, URL) {
        var scoped: [URL] = []
        for source in request.sources where source.startAccessingSecurityScopedResource() {
            scoped.append(source)
        }
        defer { for url in scoped { url.stopAccessingSecurityScopedResource() } }

        var output = request.output
        let folder = output.deletingLastPathComponent()
        if !FolderAccess.shared.prepare(folder) {
            job.note = String(localized: "Waiting for a destination")
            guard
                let chosen = await interaction?.askWritableFolder(
                    message: String(localized: "Choose where to put \(output.lastPathComponent)."),
                    suggesting: folder)
            else { throw CancellationError() }
            output = chosen.appending(component: output.lastPathComponent)
            job.note = nil
        }

        // `create` refuses to write over an existing file, which is the right
        // default for the engine and the wrong one for a queue: two jobs may
        // have picked the same name minutes apart. A replace the person
        // confirmed is built beside the old file and swapped in only once it
        // is whole, so a failed or cancelled job leaves the old archive alone.
        // Split output never lands on the chosen name itself, so it always
        // steps aside.
        let replacing =
            request.replacesExisting && request.volumeSize == 0
            && output == request.output
            && FileManager.default.fileExists(atPath: output.path(percentEncoded: false))
        let destination = output
        if replacing {
            output = output.deletingLastPathComponent()
                .appending(component: ".7zzUI-\(UUID().uuidString)-\(output.lastPathComponent)")
        } else {
            output = ArchiveNaming.unique(output, splitIntoVolumes: request.volumeSize > 0)
        }
        var built = false
        defer {
            if replacing && !built { try? FileManager.default.removeItem(at: output) }
        }

        // A source macOS will not let us read at all — the Photos library is
        // the usual one, behind its own privacy switch — would go in as an
        // empty folder. Leave it out, and say so.
        // Probing opens files and lists folders: off the main actor.
        let candidates = request.sources
        let (sources, unreadable) = await Task.detached { Self.partitionReadable(candidates) }.value
        guard !sources.isEmpty else { throw unreadable[0] }

        let outcome = try await Archive.create(
            at: output,
            from: sources,
            format: request.formatName,
            level: request.profile.compressionLevel,
            password: request.password,
            encryptsHeader: request.encryptsHeader,
            volumeSize: request.volumeSize,
            methodProperties: request.profile.methodProperties,
            excluding: request.excludedNames,
            storesSymbolicLinks: request.storesSymbolicLinks,
            storesHardLinks: request.storesHardLinks,
            onProgress: progressSink(job)
        )
        .adding(entryErrors: unreadable)
        if replacing {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: output)
            built = true
            return (outcome, destination)
        }
        // Split output is `name.7z.001`, `.002`…; the first volume is what
        // to show, and what opens the set.
        if request.volumeSize > 0 {
            let first = output.appendingPathExtension("001")
            if FileManager.default.fileExists(atPath: first.path(percentEncoded: false)) {
                return (outcome, first)
            }
        }
        return (outcome, output)
    }

    /// Which sources can be read, and an error for each one that cannot.
    ///
    /// Only the sources themselves are tried: one listing per folder, not a
    /// second walk of the tree. A folder deeper down that cannot be read is
    /// left to the engine, which skips what it cannot open and reports it.
    nonisolated static func partitionReadable(_ sources: [URL]) -> ([URL], [NSError]) {
        var readable: [URL] = []
        var unreadable: [NSError] = []
        for source in sources {
            if canRead(source) {
                readable.append(source)
            } else {
                unreadable.append(
                    NSError(
                        domain: SZKErrorDomain, code: SZKError.Code.unreadable.rawValue,
                        userInfo: [
                            NSFilePathErrorKey: source.path(percentEncoded: false),
                            NSDebugDescriptionErrorKey: "not readable by this app",
                        ]))
            }
        }
        return (readable, unreadable)
    }

    private nonisolated static func canRead(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        // A link is stored as a link: what it points to is not ours to read.
        if values?.isSymbolicLink == true { return true }
        if values?.isDirectory == true {
            return (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) != nil
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        try? handle.close()
        return true
    }

    // MARK: - Asking

    private func destinationFolder(
        for archiveURL: URL, placement: ExtractPlacement,
        job: Job
    ) async throws -> URL {
        let suggestion: URL
        let policy: DestinationPolicy =
            switch placement {
            case .preference: preferences.destinationPolicy
            case .beside, .besideInFolder: .besideArchive
            case .ask: .ask
            }
        switch policy {
        case .besideArchive:
            suggestion = archiveURL.deletingLastPathComponent()
        case .fixedFolder:
            suggestion = preferences.fixedDestination ?? archiveURL.deletingLastPathComponent()
        case .ask:
            job.note = String(localized: "Waiting for a destination")
            defer { job.note = nil }
            guard
                let chosen = await interaction?.askWritableFolder(
                    message: String(localized: "Choose where to extract \(archiveURL.lastPathComponent)."),
                    suggesting: archiveURL.deletingLastPathComponent())
            else { throw CancellationError() }
            return chosen
        }

        if FolderAccess.shared.prepare(suggestion) { return suggestion }

        // Under App Sandbox a dropped file grants access to the file, not to
        // the folder holding it. One panel per folder, then never again.
        job.note = String(localized: "Waiting for a destination")
        defer { job.note = nil }
        guard
            let chosen = await interaction?.askWritableFolder(
                message: String(
                    localized:
                        "7zzUI needs permission to write into “\(suggestion.lastPathComponent)”. Choose it, or pick somewhere else."
                ),
                suggesting: suggestion)
        else { throw CancellationError() }
        return chosen
    }

    /// A password the Keychain handed us that the archive then refused is
    /// stale. Dropping it now keeps it from failing again on every open when
    /// the person does not tick "Remember" for the replacement.
    private func discardStale(_ loaded: String?, ifStill password: String?, for archive: URL) async {
        guard let loaded, loaded == password else { return }
        await PasswordStore.discard(for: archive)
    }

    private func askPassword(
        for archive: URL, job: Job, incorrect: Bool,
        offersKeychain: Bool = true
    ) async -> PasswordAnswer? {
        guard let interaction else { return nil }
        job.note =
            incorrect ? String(localized: "That password did not work") : String(localized: "Waiting for a password")
        defer { job.note = nil }
        return await interaction.askPassword(
            for: archive, incorrect: incorrect,
            offersKeychain: offersKeychain)
    }

    // MARK: - Progress

    private func progressSink(_ job: Job) -> ProgressObserver {
        let throttle = ProgressThrottle()
        // The engine calls back from its own thread. `Job` is main-actor
        // isolated, so all this closure may do with it is hop back.
        return { progress in
            guard throttle.allow() else { return }
            Task { @MainActor in job.record(progress) }
        }
    }

    private func provider(_ password: String?) -> PasswordProvider? {
        guard let password else { return nil }
        return { password }
    }

    #if DEBUG
        func seedForPreview(_ jobs: [Job]) {
            self.jobs = jobs
        }
    #endif
}

/// `SetCompleted` fires far more often than a screen refreshes. Dropping the
/// surplus here keeps the main actor out of it entirely.
nonisolated final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    private let interval: TimeInterval = 1.0 / 15

    func allow(_ now: Date = .now) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
    }
}

nonisolated extension Error {
    var isPasswordProblem: Bool {
        sevenZipCode == .passwordRequired || sevenZipCode == .passwordWrong
    }
}
