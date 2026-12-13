//
//  CompressionProfile+Memory.swift
//  7zzUI
//
//  What compressing with a profile will take in memory.
//

import Foundation

// MARK: - Memory

/// What compressing and decompressing will take, by the same arithmetic as
/// 7-Zip's own compress dialog (UI/GUI/CompressDialog.cpp,
/// GetMemoryUsage_Threads_Dict_DecompMem). An estimate — the engine may use
/// less for a small input — but the one 7-Zip itself shows.
nonisolated struct MemoryEstimate: Equatable, Sendable {
    let compress: UInt64
    let decompress: UInt64
    /// Threads the engine will really run: for "automatic" LZMA2 it drops
    /// threads until the estimate fits 80% of the RAM, and so do we.
    var threads: Int?

    init(compress: UInt64, decompress: UInt64, threads: Int? = nil) {
        self.compress = compress
        self.decompress = decompress
        self.threads = threads
    }

    init?(
        _ profile: CompressionProfile,
        processors: Int = ProcessInfo.processInfo.activeProcessorCount,
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        let level = max(0, min(9, profile.level))
        guard let method = profile.effectiveMethod else { return nil }
        if level == 0 || method == .copy {
            self.init(compress: 1 << 20, decompress: 1 << 20)
            return
        }
        let threads = UInt64(max(1, profile.threads ?? processors))
        let dictionary = profile.effectiveDictionary ?? 0

        var size: UInt64 = 0
        // 7z's strongest levels add a BCJ2 filter for executables.
        if profile.format == "7z" && level >= 9 {
            size += (12 << 20) * 2 + (5 << 20)
        }
        var zipThreads: UInt64 = 1
        if profile.format == "zip" {
            let subThreads: UInt64 = (method == .lzma && threads > 1 && level >= 5) ? 2 : 1
            zipThreads = threads / subThreads
            if zipThreads > 1 {
                size += zipThreads * (UInt64(MemoryLayout<Int>.size) << 23)
            } else {
                zipThreads = 1
            }
        }

        switch method {
        case .lzma, .lzma2:
            let dict = min(dictionary, UInt64(15) << 28)
            var hs = UInt32(truncatingIfNeeded: dict) &- 1
            hs |= hs >> 1
            hs |= hs >> 2
            hs |= hs >> 4
            hs |= hs >> 8
            hs >>= 1
            if hs >= 1 << 24 { hs >>= 1 }
            hs |= (1 << 16) - 1
            if level < 5 { hs |= (256 << 10) - 1 }
            let hashSize = UInt64(hs) + 1

            var perThread = hashSize * 4 + dict * 4
            if level >= 5 { perThread += dict * 4 }
            perThread += 2 << 20
            var matchThreads: UInt64 = 1
            if threads > 1 && level >= 5 {
                perThread += (2 << 20) + (4 << 20)
                matchThreads = 2
            }
            var blockThreads = threads / matchThreads
            if blockThreads == 0 { blockThreads = 1 }

            if method == .lzma2 && blockThreads != 1 {
                let chunk = Self.lzma2ChunkSize(dict)
                func usage(_ blocks: UInt64) -> UInt64 {
                    var packChunks = blocks + blocks / 8 + 1
                    if chunk < 1 << 26 { packChunks += 1 }
                    if chunk < 1 << 24 { packChunks += 1 }
                    if chunk < 1 << 22 { packChunks += 1 }
                    return size + blocks * (perThread + chunk) + packChunks * chunk
                }
                // 7zHandlerOut.cpp: with threads left to the engine, block
                // threads are dropped until the total fits 80% of the RAM.
                if profile.threads == nil && (profile.format == "7z" || profile.format == "xz") {
                    let limit = physicalMemory / 100 * 80
                    while blockThreads > 1 && usage(blockThreads) > limit { blockThreads -= 1 }
                }
                if blockThreads > 1 {
                    self.init(
                        compress: usage(blockThreads), decompress: dict + (2 << 20),
                        threads: Int(blockThreads * matchThreads))
                    return
                }
            }
            do {
                var block = dict + (1 << 16) + (matchThreads > 1 ? 1 << 20 : 0)
                block += block >> (block < 1 << 30 ? 1 : 2)
                block = min(block, UInt64(UInt32.max - (1 << 16) + 1))
                size += perThread + block
            }
            self.init(compress: size, decompress: dict + (2 << 20), threads: Int(matchThreads))

        case .ppmd:
            let decompress = dictionary + (2 << 20)
            // In zip every thread holds its own model; in 7z there is one.
            self.init(
                compress: size + decompress * (profile.format == "zip" ? threads : 1),
                decompress: decompress)

        case .deflate, .deflate64:
            self.init(compress: size + ((3 << 20) + (1 << 20)) * zipThreads, decompress: 2 << 20)

        case .bzip2:
            self.init(compress: size + (10 << 20) * threads, decompress: 7 << 20)

        case .copy:
            self.init(compress: 1 << 20, decompress: 1 << 20)
        }
    }

    /// Get_Lzma2_ChunkSize in CompressDialog.cpp.
    static func lzma2ChunkSize(_ dictionary: UInt64) -> UInt64 {
        let minimum: UInt64 = 1 << 20
        var size = min(max(dictionary << 2, minimum), 1 << 28)
        size = max(size, dictionary)
        size += minimum - 1
        return size & ~(minimum - 1)
    }

    /// Whether compressing would crowd the machine: past the 80% of RAM the
    /// engine itself allows when it picks the threads. Only a dictionary or
    /// a thread count chosen by hand gets there.
    func isExcessive(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        compress > physicalMemory / 100 * 80
    }
}
