//
//  TarBuilder.swift
//  7zzUITests
//
//  Tar archives built byte by byte, for what our own writer never makes:
//  the same path twice, or thousands of entries without a file for each.
//

import Foundation

struct TarEntry {
    let name: String
    let data: Data
    var isDirectory = false
    /// Where a symbolic link leads; it has no data then.
    var symbolicLink: String?
}

func makeTar(_ entries: [TarEntry]) -> Data {
    var archive = Data()
    for entry in entries {
        var header = [UInt8](repeating: 0, count: 512)
        let name = Array(entry.name.utf8)
        precondition(name.count < 100)
        header.replaceSubrange(0..<name.count, with: name)
        putOctal(entry.isDirectory ? 0o755 : 0o644, width: 8, at: 100, in: &header)
        putOctal(0, width: 8, at: 108, in: &header)
        putOctal(0, width: 8, at: 116, in: &header)
        putOctal(entry.isDirectory ? 0 : entry.data.count, width: 12, at: 124, in: &header)
        putOctal(0, width: 12, at: 136, in: &header)
        for offset in 148..<156 { header[offset] = 0x20 }
        header[156] = entry.isDirectory ? 0x35 : 0x30
        if let target = entry.symbolicLink {
            precondition(target.utf8.count < 100 && entry.data.isEmpty)
            header[156] = 0x32
            header.replaceSubrange(157..<(157 + target.utf8.count), with: Array(target.utf8))
        }
        let magic = Array("ustar\0".utf8)
        header.replaceSubrange(257..<(257 + magic.count), with: magic)
        header.replaceSubrange(263..<265, with: [0x30, 0x30])
        let checksum = header.reduce(0) { $0 + Int($1) }
        let checksumBytes = Array(String(format: "%06o", checksum).utf8) + [0x00, 0x20]
        header.replaceSubrange(148..<156, with: checksumBytes)

        archive.append(contentsOf: header)
        if !entry.isDirectory {
            archive.append(entry.data)
            let remainder = entry.data.count % 512
            if remainder != 0 {
                archive.append(Data(count: 512 - remainder))
            }
        }
    }
    archive.append(Data(count: 1024))
    return archive
}

private func putOctal(
    _ value: Int, width: Int, at offset: Int, in header: inout [UInt8]
) {
    let text = String(value, radix: 8)
    let padded = String(repeating: "0", count: max(0, width - 1 - text.count)) + text
    let bytes = Array((String(padded.suffix(width - 1)) + "\0").utf8)
    header.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
}
