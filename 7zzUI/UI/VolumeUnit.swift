//
//  VolumeUnit.swift
//  7zzUI
//
//  The unit of a custom volume size.
//

import SwiftUI

nonisolated enum VolumeUnit: String, CaseIterable, Identifiable, Sendable {
    case kb
    case mb
    case gb

    var id: String { rawValue }

    var multiplier: UInt64 {
        switch self {
        case .kb: 1 << 10
        case .mb: 1 << 20
        case .gb: 1 << 30
        }
    }

    var title: String {
        switch self {
        case .kb: "KB"
        case .mb: "MB"
        case .gb: "GB"
        }
    }
}
