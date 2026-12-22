//
//  CompressionProfile.swift
//  SevenZipCore
//
//  Everything that decides how an archive is compressed, as one value that
//  can be named, saved and picked again — and what it will cost in memory.
//

import Foundation

/// A compression method, as `-m` names it.
public nonisolated enum CompressionMethod: String, Codable, CaseIterable, Identifiable, Sendable {
    case lzma2 = "LZMA2"
    case lzma = "LZMA"
    case ppmd = "PPMd"
    case bzip2 = "BZip2"
    case deflate = "Deflate"
    case deflate64 = "Deflate64"
    case copy = "Copy"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .lzma2: "LZMA2"
        case .lzma: "LZMA"
        case .ppmd: String(localized: "PPMd (text)")
        case .bzip2: "BZip2"
        case .deflate: "Deflate"
        case .deflate64: "Deflate64"
        case .copy: String(localized: "None (store)")
        }
    }

    /// What `format` can hold, the default first. Formats not listed choose
    /// their method themselves (tar stores, gzip deflates, xz is LZMA2).
    public static func offered(for format: String) -> [CompressionMethod] {
        switch format {
        case "7z": [.lzma2, .lzma, .ppmd, .bzip2, .deflate, .copy]
        case "zip": [.deflate, .deflate64, .bzip2, .lzma, .ppmd, .copy]
        default: []
        }
    }

    /// Whether the method has a dictionary (or, for PPMd, a model size) the
    /// person can choose.
    public var hasDictionary: Bool {
        switch self {
        case .lzma2, .lzma, .ppmd: true
        default: false
        }
    }
}

/// How a 7z archive groups files into blocks. Bigger blocks compress
/// better; smaller ones let a single file come out without decoding the rest.
public nonisolated enum SolidMode: Codable, Hashable, Sendable {
    case automatic
    case off
    case blockSize(UInt64)
    case wholeArchive

    /// `-ms` as the engine takes it; `nil` leaves the engine's choice.
    public var property: String? {
        switch self {
        case .automatic: nil
        case .off: "off"
        case .wholeArchive: "on"
        case .blockSize(let bytes): "\(bytes >> 20)m"
        }
    }

    public static let offered: [SolidMode] = [
        .automatic, .off, .blockSize(64 << 20), .blockSize(256 << 20),
        .blockSize(1 << 30), .blockSize(4 << 30), .wholeArchive,
    ]

    public var title: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .off: String(localized: "Off — every file on its own")
        case .wholeArchive: String(localized: "One block for everything")
        case .blockSize(let bytes): String(localized: "Blocks of \(Display.bytes(bytes))")
        }
    }
}

public nonisolated struct CompressionProfile: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var format: String
    /// 7-Zip's 0…9 scale.
    public var level: Int
    /// `nil` for the format's own default.
    public var method: CompressionMethod?
    /// Bytes; `nil` for the level's default. For PPMd, the model size.
    public var dictionary: UInt64?
    public var solid: SolidMode
    /// `nil` for as many as the machine has.
    public var threads: Int?
    /// Extra 7-Zip `-m` parameters, space-separated (e.g. `f=BCJ2 hc=off`).
    public var parameters: String?

    public init(
        id: UUID = UUID(),
        name: String,
        format: String,
        level: Int,
        method: CompressionMethod? = nil,
        dictionary: UInt64? = nil,
        solid: SolidMode = .automatic,
        threads: Int? = nil,
        parameters: String? = nil
    ) {
        self.id = id
        self.name = name
        self.format = format
        self.level = level
        self.method = method
        self.dictionary = dictionary
        self.solid = solid
        self.threads = threads
        self.parameters = parameters
    }

    /// The built-in three, which cannot be edited or deleted.
    public var isBuiltIn: Bool { Self.builtIn.contains { $0.id == id } }

    /// The name to show: the built-in ones are translated, a saved one is
    /// what the person typed.
    public var displayName: String {
        switch id {
        case Self.fast.id: String(localized: "Fast")
        case Self.normal.id: String(localized: "Normal")
        case Self.maximum.id: String(localized: "Maximum")
        default: name
        }
    }

    public static let fast = CompressionProfile(
        id: UUID(uuidString: "00000000-0000-0000-0000-00000000F457")!,
        name: "Fast", format: "7z", level: 3)
    public static let normal = CompressionProfile(
        id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!,
        name: "Normal", format: "7z", level: 5)
    public static let maximum = CompressionProfile(
        id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A9")!,
        name: "Maximum", format: "7z", level: 9)
    public static let builtIn = [fast, normal, maximum]
}
