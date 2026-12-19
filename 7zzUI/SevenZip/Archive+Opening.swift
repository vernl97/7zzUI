//
//  Archive+Opening.swift
//  7zzUI
//
//  Opening an archive, and an entry inside it as a nested archive.
//

import Foundation
@preconcurrency import SevenZipKit

nonisolated extension Archive {
    // MARK: - Opening
    /// Opens the archive at `url`.
    ///
    /// Throws `SZKError.passwordRequired` when the entry list is encrypted and
    /// `password` is absent or declines.
    ///
    /// Cancelling the surrounding `Task` stops reading the headers and throws
    /// `CancellationError`.
    public static func open(
        _ url: URL, password: PasswordProvider? = nil, qos: OperationQoS? = nil
    ) async throws -> Archive {
        try await withTaskCancellationState { flag in
            try await withCheckedThrowingContinuation { continuation in
                Self.openQueue.async {
                    qos?.applyToCurrentThread()
                    do {
                        let opened = try SZKArchive(
                            at: url, passwordProvider: password.map(bridge),
                            isCancelled: { flag.isCancelled })
                        continuation.resume(returning: Archive(opened))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }

    static let openQueue = DispatchQueue(
        label: "com.lahloh.7zzUI.archive.open",
        attributes: .concurrent)

    /// Opens entry `index` as an archive without extracting it, reading
    /// through this archive's stream.
    ///
    /// Works for containers that can seek inside an entry — tar, iso, dmg,
    /// cpio, ar. Formats that compress their entries throw
    /// `SZKError.unsupported`; extract the entry and open the file instead.
    public func openEntry(
        _ index: Int, password: PasswordProvider? = nil, qos: OperationQoS? = nil
    ) async throws -> Archive {
        try await withTaskCancellationState { flag in
            try await withCheckedThrowingContinuation { continuation in
                nonisolated(unsafe) let archive = self.archive
                queue.async {
                    qos?.applyToCurrentThread()
                    do {
                        let nested = try archive.openEntry(
                            at: UInt(index),
                            passwordProvider: password.map(bridge),
                            isCancelled: { flag.isCancelled })
                        continuation.resume(returning: Archive(nested, parent: self))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }
}
