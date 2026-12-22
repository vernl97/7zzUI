//
//  MainListCells.swift
//  7zzUI
//
//  The Name, Size and Kind cells of the main window's list.
//

import AppKit
import QuickLook
import SevenZipCore
import SwiftUI

/// A gathered file's icon and name, or a job's row: one Name cell.
struct MainListNameCell: View {
    let row: MainRow

    var body: some View {
        switch row {
        case .archive(let url, let metadata), .item(let url, let metadata):
            FileNameCell(url: url, icon: metadata.icon)
        case .job(let job):
            JobRow(job: job)
        }
    }
}

/// A gathered file's size; for a job, how much it has done or made.
struct MainListSizeCell: View {
    let row: MainRow

    var body: some View {
        Text(size)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    private var size: String {
        switch row {
        case .archive(_, let metadata), .item(_, let metadata):
            return metadata.size
        case .job(let job):
            // As the Finder does mid-copy: the Kind column has the progress.
            guard let outcome = job.outcome else { return "--" }
            return Display.bytes(job.isExtraction ? outcome.bytes : outcome.archiveSize)
        }
    }
}

/// The Finder's Kind for a file; for a job, what it is doing or did.
struct MainListKindCell: View {
    let row: MainRow

    var body: some View {
        Text(kind)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var kind: String {
        switch row {
        case .archive(_, let metadata), .item(_, let metadata):
            return metadata.kind
        case .job(let job):
            return job.statusLine
        }
    }
}
