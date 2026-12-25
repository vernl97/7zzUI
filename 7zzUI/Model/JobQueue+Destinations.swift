//
//  JobQueue+Destinations.swift
//  7zzUI
//
//  Choosing where a job writes, and keeping others off it until it has.
//

import Foundation

extension JobQueue {
    // MARK: - Destination reservations

    nonisolated static func destinationKey(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
    }

    /// Lets `choose` pick a destination and reserves what it says it will
    /// write, so another concurrent job steps aside to a unique name even
    /// before the first engine operation creates anything on disk. Give the
    /// keys back with `releaseDestinations(_:)`.
    ///
    /// Choosing looks at the disk, name after name in a crowded folder, so it
    /// runs off the main actor against a copy of the reservations. One made
    /// meanwhile may be for the same name: then it chooses again.
    func reserveDestination<Choice: Sendable>(
        _ choose: @escaping @Sendable (_ isReserved: (URL) -> Bool) -> (choice: Choice, writes: [URL])
    ) async -> (choice: Choice, keys: [String]) {
        while true {
            let reserved = reservedDestinationPaths
            let count = reservationCount
            let (choice, keys) = await Task.detached(priority: .userInitiated) {
                let (choice, writes) = choose {
                    !reserved.isEmpty && reserved.contains(Self.destinationKey($0))
                }
                return (choice, writes.map(Self.destinationKey))
            }.value
            guard count == reservationCount else { continue }
            if !keys.isEmpty {
                reservationCount += 1
                reservedDestinationPaths.formUnion(keys)
            }
            return (choice, keys)
        }
    }

    func releaseDestinations(_ keys: [String]) {
        reservedDestinationPaths.subtract(keys)
    }

    /// Where the whole of `archive` goes inside `base`, reserved.
    func reserveExtractionTarget(
        of archive: Archive, named name: URL, in base: URL, alwaysIntoSubfolder: Bool
    ) async -> (choice: ArchiveNaming.ExtractionTarget, keys: [String]) {
        await reserveDestination { isReserved in
            let target = ArchiveNaming.extractionTarget(
                entries: archive.entries, archive: name, in: base,
                alwaysIntoSubfolder: alwaysIntoSubfolder, isReserved: isReserved)
            // A lone item goes straight into `base`, which others share by
            // design; only the item itself is this job's.
            return (target, target.destination == base ? [target.result] : [target.destination])
        }
    }
}
