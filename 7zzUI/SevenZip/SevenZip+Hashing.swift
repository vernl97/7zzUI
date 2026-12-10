//
//  SevenZip+Hashing.swift
//  7zzUI
//
//  Checksumming files and folders with the engine.
//

import Foundation
@preconcurrency import SevenZipKit

nonisolated extension SevenZip {
    // MARK: - Hashing files
    /// Every hash the engine computes, e.g. `CRC32`, `SHA256`, `BLAKE2sp`.
    public static var hashMethods: [String] { SZKHasher.methodNames }

    /// Checksums files and folders (recursively) off the caller's thread.
    public static func hash(
        _ urls: [URL], methods: [String],
        onProgress: ProgressObserver? = nil
    ) async throws -> HashReport {
        try await withTaskCancellationState { isCancelled in
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let report = try SZKHasher.hashURLs(
                            urls, methods: methods,
                            progress: progressBridge(isCancelled, onProgress))
                        continuation.resume(returning: HashReport(report))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }
}
