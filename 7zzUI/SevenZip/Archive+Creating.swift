//
//  Archive+Creating.swift
//  7zzUI
//
//  Creating an archive from files and folders on disk.
//

import Foundation
@preconcurrency import SevenZipKit

/// How the entries of a password-protected zip are encrypted. The raw value is
/// the engine's name for it.
nonisolated public enum ZipEncryption: String, CaseIterable, Sendable {
    /// Strong, and what every current archiver reads.
    case aes256 = "AES256"
    /// Broken since the nineties, but old tools know nothing else.
    case zipCrypto = "ZipCrypto"
}

nonisolated extension Archive {
    // MARK: - Creating
    /// Creates an archive at `url` from `sources`, scanning folders recursively.
    /// Paths are stored relative to each source's parent, so adding `/a/b/tree`
    /// stores `tree/…`. Fails if anything already exists at `url`.
    ///
    /// Files that cannot be read are skipped, not fatal: they come back in
    /// `entryErrors`. Only an archive with nothing in it is an error.
    @discardableResult
    public static func create(
        at url: URL,
        from sources: [URL],
        format: String? = nil,
        level: SZKCompressionLevel = .normal,
        password: String? = nil,
        zipEncryption: ZipEncryption = .aes256,
        encryptsHeader: Bool = false,
        volumeSize: UInt64 = 0,
        methodProperties: [String: String]? = nil,
        threadLimit: Int? = nil,
        qos: OperationQoS? = nil,
        excluding excludedNames: [String] = [],
        storesSymbolicLinks: Bool = true,
        storesHardLinks: Bool = true,
        pauseGate: PauseGate? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> ArchiveOutcome {
        let options = SZKCreateOptions()
        options.excludedNamePatterns = excludedNames
        options.storesSymbolicLinks = storesSymbolicLinks
        options.storesHardLinks = storesHardLinks
        options.formatName = format
        options.level = level
        options.password = password
        options.encryptsHeader = encryptsHeader
        options.volumeSize = volumeSize
        var methodProperties = methodProperties
        // Left to itself the engine encrypts a zip with ZipCrypto. An `em`
        // among the parameters is the person's own choice and stands.
        if password?.isEmpty == false, (format ?? url.pathExtension.lowercased()) == "zip",
            methodProperties?["em"] == nil
        {
            methodProperties = (methodProperties ?? [:]).merging(["em": zipEncryption.rawValue]) { $1 }
        }
        options.methodProperties = ThreadLimit.cappedMethodProperties(
            methodProperties, limit: threadLimit)
        options.threadLimit = ThreadLimit.optionValue(threadLimit)

        return try await withTaskCancellationState(pauseGate: pauseGate) { isCancelled in
            try await withCheckedThrowingContinuation { continuation in
                openQueue.async {
                    qos?.applyToCurrentThread()
                    do {
                        var outcome: SZKOutcome?
                        try SZKArchive.createArchive(
                            at: url,
                            from: sources,
                            options: options,
                            progress: progressBridge(
                                isCancelled, onProgress, pauseGate: pauseGate, qos: qos),
                            outcome: &outcome)
                        continuation.resume(returning: ArchiveOutcome(outcome ?? SZKOutcome()))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }
}
