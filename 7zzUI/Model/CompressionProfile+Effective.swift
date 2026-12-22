//
//  CompressionProfile+Effective.swift
//  7zzUI
//
//  Engine-specific bridge for `CompressionProfile`. Pure method/dictionary/parameter
//  resolution lives in `Packages/SevenZipCore`.
//

import Foundation
import SevenZipCore
import SevenZipKit

nonisolated extension CompressionProfile {
    var compressionLevel: SZKCompressionLevel {
        SZKCompressionLevel(rawValue: max(0, min(9, level))) ?? .normal
    }
}
