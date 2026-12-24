//
//  Archive+Extracting.swift
//  7zzUI
//
//  Extracting entries to a folder.
//

import Foundation
@preconcurrency import SevenZipKit

nonisolated extension Archive {
    // MARK: - Extracting
    /// Extracts `selection`, or everything when it is `nil`, into `destination`.
    ///
    /// Selection is by entry index rather than by name pattern, so picking a
    /// handful out of a large archive costs a handful of entries' work. With
    /// `relativeToCommonParent` the selection lands without the folders its
    /// entries share, which is what extracting from a browser means.
    /// Cancelling the surrounding `Task` stops the engine cooperatively and
    /// throws `CancellationError`.
    @discardableResult
    public func extract(
        _ selection: IndexSet? = nil,
        to destination: URL,
        paths: SZKPathPolicy = .fullPaths,
        relativeToCommonParent: Bool = false,
        overwrite: SZKOverwritePolicy = .autoRename,
        threadLimit: Int? = nil,
        qos: OperationQoS? = nil,
        password: PasswordProvider? = nil,
        pauseGate: PauseGate? = nil,
        onOverwrite: (@Sendable (SZKOverwriteRequest) -> SZKOverwriteDecision)? = nil,
        onProgress: ProgressObserver? = nil
    ) async throws -> ArchiveOutcome {
        let options = SZKExtractOptions(destinationDirectory: destination)
        options.paths = paths
        options.relativeToCommonParent = relativeToCommonParent
        options.overwrite = overwrite
        options.threadLimit = ThreadLimit.optionValue(threadLimit)

        return try await run(pauseGate: pauseGate, qos: qos, onProgress: onProgress) {
            archive, progress in
            var outcome: SZKOutcome?
            do {
                try archive.extractIndexes(
                    selection,
                    options: options,
                    progress: progress,
                    passwordProvider: password.map(bridge),
                    overwriteHandler: onOverwrite,
                    outcome: &outcome)
            } catch {
                throw error.carrying(outcome)
            }
            return outcome
        }
    }
}

private nonisolated let partialOutcomeKey = "SevenZipPartialOutcome"

nonisolated extension Error {
    /// What a failed extraction did manage, and which entries it did not.
    var partialOutcome: ArchiveOutcome? {
        (self as NSError).userInfo[partialOutcomeKey] as? ArchiveOutcome
    }

    fileprivate func carrying(_ outcome: SZKOutcome?) -> any Error {
        guard let outcome else { return self }
        let error = self as NSError
        var userInfo = error.userInfo
        userInfo[partialOutcomeKey] = ArchiveOutcome(outcome)
        return NSError(domain: error.domain, code: error.code, userInfo: userInfo)
    }
}
