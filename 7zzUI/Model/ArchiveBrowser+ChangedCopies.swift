//
//  ArchiveBrowser+ChangedCopies.swift
//  7zzUI
//
//  Copies another app changed: they are not part of the archive, and would
//  go with the scratch folder when the window closes.
//

import Foundation

extension ArchiveBrowser {
    // MARK: - Changed copies

    /// Every browser that handed a copy to another app, for the app to ask
    /// before it quits.
    private static let handedOut = NSHashTable<ArchiveBrowser>.weakObjects()

    static var withChangedCopies: [ArchiveBrowser] {
        handedOut.allObjects.filter { !$0.changedCopies.isEmpty }
    }

    /// Remembers a copy another app is now reading, so cache eviction never
    /// pulls the file out from under it, and how it looked, so a change saved
    /// there is noticed. Opened twice, the first look counts.
    func rememberOpenedExternally(_ url: URL) {
        let url = url.standardizedFileURL
        guard openedExternally[url] == nil, let stamp = FileStamp(of: url) else { return }
        openedExternally[url] = stamp
        Self.handedOut.add(self)
    }

    /// The handed-out copies that are no longer what was unpacked.
    var changedCopies: [URL] {
        openedExternally.compactMap { url, stamp in
            guard let now = FileStamp(of: url) else { return nil }
            return now == stamp ? nil : url
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Lets the person save changed copies somewhere before they are deleted.
    /// Asked once per change.
    func offerChangedCopies() async {
        let changed = changedCopies
        guard !changed.isEmpty else { return }
        await interaction?.offerToKeep(changed, archiveName: self.url.lastPathComponent)
        for url in changed { openedExternally[url] = FileStamp(of: url) }
    }

    /// Copies `files` into `folder`, never over anything already there.
    nonisolated static func save(_ files: [URL], into folder: URL) async throws -> [URL] {
        try await Task.detached(priority: .userInitiated) {
            try files.map { file in
                let target = ArchiveNaming.unique(folder.appending(component: file.lastPathComponent))
                try FileManager.default.copyItem(at: file, to: target)
                return target
            }
        }.value
    }
}
