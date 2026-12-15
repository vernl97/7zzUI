//
//  VolumeSize.swift
//  7zzUI
//
//  Volume sizes people actually need: media that still exists, and the FAT32 limit.
//

import SwiftUI

/// Volume sizes people actually need: media that still exists, and the
/// FAT32 file size limit that still bites.
nonisolated struct VolumeSize: Sendable {
    let bytes: UInt64
    let title: String

    static let offered: [VolumeSize] = [
        VolumeSize(bytes: 0, title: String(localized: "No — one file")),
        VolumeSize(bytes: 10 << 20, title: String(localized: "10 MB")),
        VolumeSize(bytes: 100 << 20, title: String(localized: "100 MB")),
        VolumeSize(bytes: 650 << 20, title: String(localized: "650 MB (CD)")),
        VolumeSize(bytes: 700 << 20, title: String(localized: "700 MB (CD)")),
        VolumeSize(bytes: 1 << 30, title: String(localized: "1 GB")),
        VolumeSize(bytes: 4095 << 20, title: String(localized: "4 GB (FAT32 limit)")),
        VolumeSize(bytes: 4_480 << 20, title: String(localized: "4.7 GB (DVD)")),
    ]

    static func parse(_ text: String, unit: VolumeUnit) -> UInt64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.replacing(",", with: ".")
        guard let value = Double(normalized), value.isFinite, value > 0 else { return nil }
        let raw = value * Double(unit.multiplier)
        guard raw.isFinite, raw >= 1, raw < Double(UInt64.max) else { return nil }
        return UInt64(raw.rounded())
    }

    static func decompose(_ bytes: UInt64) -> (String, VolumeUnit) {
        let unit: VolumeUnit =
            if bytes.isMultiple(of: 1 << 30) {
                .gb
            } else if bytes >= (1 << 20) {
                .mb
            } else {
                .kb
            }
        if bytes.isMultiple(of: unit.multiplier) {
            return ("\(bytes / unit.multiplier)", unit)
        }
        let value = Double(bytes) / Double(unit.multiplier)
        return (value.formatted(.number.precision(.fractionLength(2)).grouping(.never)), unit)
    }
}
