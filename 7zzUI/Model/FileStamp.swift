//
//  FileStamp.swift
//  7zzUI
//
//  Telling whether a file is still the one last looked at.
//

import Darwin
import Foundation

/// Which file is at a path, and when its contents last changed. Two stamps are
/// equal as long as nobody wrote to the file or put another in its place.
nonisolated struct FileStamp: Equatable, Sendable {
    // Only ever compared, so nothing but the synthesized `==` reads these.
    private let device: dev_t  // periphery:ignore
    private let inode: ino_t  // periphery:ignore
    private let size: off_t  // periphery:ignore
    private let seconds: Int  // periphery:ignore
    private let nanoseconds: Int  // periphery:ignore

    /// `nil` when there is no file, or none that can be looked at.
    init?(of url: URL) {
        var info = stat()
        guard stat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = Int(info.st_mtimespec.tv_sec)
        nanoseconds = Int(info.st_mtimespec.tv_nsec)
    }
}
