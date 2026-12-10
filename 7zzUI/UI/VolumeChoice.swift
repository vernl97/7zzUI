//
//  VolumeChoice.swift
//  7zzUI
//
//  Whether the volume size is a preset or a custom entry.
//

import SwiftUI

enum VolumeChoice: Hashable {
    case preset(UInt64)
    case custom
}
