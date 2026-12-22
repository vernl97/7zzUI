//
//  ArchiveIcon+Formats.swift
//  7zzUIThumbnail
//
//  Archive format labels and palette colours for thumbnail icons.
//

import AppKit

struct Kind {
    let label: String
    let color: NSColor

    init(fileName: String) {
        var name = fileName as NSString
        // A volume stands for its set: `site.7z.001`, `site.tgz.aa`.
        let last = name.pathExtension.lowercased()
        if last == "aa" || (last.count == 3 && last.allSatisfy(\.isNumber)) {
            name = name.deletingPathExtension as NSString
        }
        let ext = name.pathExtension.lowercased()

        // A compressed tar reads as both: TAR.GZ, in the compressor's colour.
        // Only compressor extensions need to inspect the inner extension.
        if let compressor = Self.compressors[ext] {
            let stem = name.deletingPathExtension as NSString
            if stem.pathExtension.lowercased() == "tar" {
                label = "TAR.\(compressor.short)"
            } else {
                label = compressor.name
            }
            color = compressor.color
            return
        }
        if let (label, color) = Self.tarAliases[ext] ?? Self.formats[ext] {
            self.label = label
            self.color = color
            return
        }
        label = ext.isEmpty ? "ARCHIVE" : ext.uppercased()
        color = Palette.slate
    }

    private struct Compressor {
        let name: String
        let short: String
        let color: NSColor
    }

    private static let compressors: [String: Compressor] = [
        "gz": Compressor(name: "GZIP", short: "GZ", color: Palette.orange),
        "bz2": Compressor(name: "BZIP2", short: "BZ2", color: Palette.red),
        "xz": Compressor(name: "XZ", short: "XZ", color: Palette.teal),
        "zst": Compressor(name: "ZSTD", short: "ZST", color: Palette.cyan),
        "lzma": Compressor(name: "LZMA", short: "LZMA", color: Palette.lime),
        "lz": Compressor(name: "LZIP", short: "LZ", color: Palette.lime),
        "z": Compressor(name: "Z", short: "Z", color: Palette.stone),
    ]

    private static let tarAliases: [String: (String, NSColor)] = [
        "tgz": ("TAR.GZ", Palette.orange),
        "tbz": ("TAR.BZ2", Palette.red),
        "tbz2": ("TAR.BZ2", Palette.red),
        "txz": ("TAR.XZ", Palette.teal),
        "tzst": ("TAR.ZST", Palette.cyan),
        "taz": ("TAR.Z", Palette.stone),
    ]

    private static let formats: [String: (String, NSColor)] = [
        "7z": ("7Z", Palette.green),
        "zip": ("ZIP", Palette.blue),
        "zipx": ("ZIPX", Palette.blue),
        "jar": ("JAR", Palette.brown),
        "war": ("WAR", Palette.brown),
        "apk": ("APK", Palette.mint),
        "ipa": ("IPA", Palette.indigo),
        "rar": ("RAR", Palette.purple),
        "cbr": ("CBR", Palette.pink),
        "cbz": ("CBZ", Palette.pink),
        "cb7": ("CB7", Palette.pink),
        "cbt": ("CBT", Palette.pink),
        "tar": ("TAR", Palette.amber),
        "lzh": ("LZH", Palette.olive),
        "lha": ("LHA", Palette.olive),
        "arj": ("ARJ", Palette.slate),
        "cab": ("CAB", Palette.sky),
        "msi": ("MSI", Palette.sky),
        "wim": ("WIM", Palette.navy),
        "swm": ("SWM", Palette.navy),
        "esd": ("ESD", Palette.navy),
        "cpio": ("CPIO", Palette.stone),
        "rpm": ("RPM", Palette.crimson),
        "deb": ("DEB", Palette.magenta),
        "xar": ("XAR", Palette.slate),
        "iso": ("ISO", Palette.graphite),
        "udf": ("UDF", Palette.graphite),
        "squashfs": ("SQFS", Palette.steel),
        "sfs": ("SFS", Palette.steel),
        "chm": ("CHM", Palette.gold),
        "ar": ("AR", Palette.slate),
        "cramfs": ("CRAMFS", Palette.steel),
        "xip": ("XIP", Palette.slate),
        "cpgz": ("CPGZ", Palette.orange),
    ]
}

private enum Palette {
    static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255,
            green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static let green = rgb(0x2E9E5B)
    static let blue = rgb(0x2F6FDE)
    static let brown = rgb(0x8A5A3C)
    static let mint = rgb(0x1FA38A)
    static let indigo = rgb(0x5552D6)
    static let purple = rgb(0x8E44AD)
    static let pink = rgb(0xD6457F)
    static let amber = rgb(0xC98A1B)
    static let orange = rgb(0xE8722C)
    static let red = rgb(0xD64541)
    static let teal = rgb(0x178F9C)
    static let cyan = rgb(0x1C9FD1)
    static let lime = rgb(0x6DA330)
    static let stone = rgb(0x8C7B6B)
    static let olive = rgb(0x7D8A2E)
    static let slate = rgb(0x5E6B7D)
    static let sky = rgb(0x3A8FD6)
    static let navy = rgb(0x2C4A8C)
    static let crimson = rgb(0xB3263B)
    static let magenta = rgb(0xB8326E)
    static let graphite = rgb(0x4A4F57)
    static let steel = rgb(0x557A95)
    static let gold = rgb(0xB59A1F)
}
