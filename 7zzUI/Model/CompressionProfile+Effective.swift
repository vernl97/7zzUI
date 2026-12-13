//
//  CompressionProfile+Effective.swift
//  7zzUI
//
//  What a profile resolves to when the engine runs it: the method and
//  dictionary it will actually use, and the `-m` properties to pass.
//

import Foundation
import SevenZipKit

nonisolated extension CompressionProfile {
    // MARK: - Effective

    /// The method that will actually be used.
    var effectiveMethod: CompressionMethod? {
        let offered = CompressionMethod.offered(for: format)
        if let method, offered.contains(method) { return method }
        if let first = offered.first { return first }
        switch format {
        case "xz": return .lzma2
        case "gzip": return .deflate
        case "bzip2": return .bzip2
        default: return nil
        }
    }

    /// The dictionary that will actually be asked for: the chosen one, or
    /// the one the engine picks for this level (LzmaEnc.c, PpmdEncoder.cpp).
    /// The engine may still shrink it to fit a small input.
    var effectiveDictionary: UInt64? {
        guard let method = effectiveMethod else { return nil }
        switch method {
        case .lzma2, .lzma:
            if let dictionary { return dictionary }
            let level = UInt64(max(0, min(9, self.level)))
            if level <= 4 { return 1 << (level * 2 + 16) }
            if level <= 8 { return 1 << (level + 20) }
            return 1 << 28
        case .ppmd:
            return dictionary ?? (1 << UInt64(max(0, min(9, level)) + 19))
        case .deflate: return 32 << 10
        case .deflate64: return 64 << 10
        case .bzip2: return 900 << 10
        case .copy: return nil
        }
    }

    /// `-m` properties for the engine. Only what differs from its defaults.
    var methodProperties: [String: String] {
        var properties: [String: String] = [:]
        if let method, CompressionMethod.offered(for: format).contains(method) {
            properties["m"] = method.rawValue
        }
        if let dictionary, effectiveMethod?.hasDictionary == true {
            // PPMd calls it `mem`; LZMA and LZMA2 call it `d`.
            properties[effectiveMethod == .ppmd ? "mem" : "d"] = "\(dictionary >> 10)k"
        }
        if format == "7z", let solid = solid.property {
            properties["s"] = solid
        }
        if let threads {
            properties["mt"] = "\(threads)"
        }
        for (key, value) in Self.parseParameters(parameters) {
            properties[key] = value
        }
        return properties
    }

    /// Parses space-separated 7-Zip `-m` parameters into key/value pairs.
    /// Accepts `key=value`, bare flags (`qs`), and optional `-m` prefixes.
    static func parseParameters(_ text: String?) -> [(String, String)] {
        guard let text else { return [] }
        var result: [(String, String)] = []
        for rawToken in text.split(whereSeparator: \.isWhitespace) {
            var token = String(rawToken)
            if token.hasPrefix("-m"), token.count > 2 {
                token.removeFirst(2)
            }
            if let equals = token.firstIndex(of: "=") {
                let key = String(token[..<equals])
                guard !key.isEmpty else { continue }
                let value = String(token[token.index(after: equals)...])
                result.append((key, value))
            } else if !token.isEmpty {
                result.append((token, ""))
            }
        }
        return result
    }

    var compressionLevel: SZKCompressionLevel {
        SZKCompressionLevel(rawValue: max(0, min(9, level))) ?? .normal
    }

    /// Dictionary sizes worth offering for `method`.
    static func dictionaries(for method: CompressionMethod) -> [UInt64] {
        switch method {
        case .lzma2, .lzma:
            [
                64 << 10, 1 << 20, 4 << 20, 16 << 20, 32 << 20, 64 << 20,
                128 << 20, 256 << 20, 512 << 20, 1 << 30,
            ]
        case .ppmd:
            [1 << 20, 4 << 20, 16 << 20, 64 << 20, 256 << 20, 1 << 30]
        default:
            []
        }
    }
}
