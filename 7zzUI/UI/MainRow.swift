//
//  MainRow.swift
//  7zzUI
//
//  One row of the main window's table: something gathered, or a job.
//

import AppKit
import QuickLook
import SwiftUI

/// One row of the main window's table: something gathered, or a job. The
/// gathered ones carry their metadata so the sortable columns can read it.
enum MainRow: Identifiable {
    case archive(URL, StagedFileMetadata)
    case item(URL, StagedFileMetadata)
    case job(Job)

    enum ID: Hashable {
        case archive(URL)
        case item(URL)
        case job(UUID)
    }

    var id: ID {
        switch self {
        case .archive(let url, _): .archive(url)
        case .item(let url, _): .item(url)
        case .job(let job): .job(job.id)
        }
    }

    /// The file on disk for a gathered row; a job has none until it finishes.
    var fileURL: URL? {
        switch self {
        case .archive(let url, _), .item(let url, _): url
        case .job: nil
        }
    }

    // Keys for the column comparators.
    var sortName: String {
        switch self {
        case .archive(let url, _), .item(let url, _): url.lastPathComponent
        case .job(let job): job.title
        }
    }

    /// Real bytes, so 9 KB sorts before 10 MB. A folder has none to show,
    /// and -1 puts folders first when ascending, last when descending.
    var sortSize: Int64 {
        switch self {
        case .archive(_, let metadata), .item(_, let metadata): metadata.bytes ?? -1
        case .job(let job):
            job.outcome.map { Int64(clamping: job.isExtraction ? $0.bytes : $0.archiveSize) } ?? -1
        }
    }

    var sortKind: String {
        switch self {
        case .archive(_, let metadata), .item(_, let metadata): metadata.kind
        case .job(let job): job.statusLine
        }
    }
}

extension MainRow.ID {
    var isJob: Bool {
        if case .job = self { true } else { false }
    }
}
