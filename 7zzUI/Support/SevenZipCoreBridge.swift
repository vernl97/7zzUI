//
//  SevenZipCoreBridge.swift
//  7zzUI
//
//  Re-exports shared `SevenZipCore` symbols into the app module so existing
//  views and `@testable import _7zzUI` tests stay source-compatible.
//

import SevenZipCore

typealias ArchiveExtensions = SevenZipCore.ArchiveExtensions
typealias FinderAction = SevenZipCore.FinderAction
typealias FinderMenuSettings = SevenZipCore.FinderMenuSettings
typealias FinderHandoff = SevenZipCore.FinderHandoff
typealias FinderMenuHeartbeat = SevenZipCore.FinderMenuHeartbeat
typealias Display = SevenZipCore.Display
typealias RateEstimate = SevenZipCore.RateEstimate
typealias DockVisibility = SevenZipCore.DockVisibility
typealias Quarantine = SevenZipCore.Quarantine
typealias CompressionMethod = SevenZipCore.CompressionMethod
typealias SolidMode = SevenZipCore.SolidMode
typealias CompressionProfile = SevenZipCore.CompressionProfile
typealias MemoryEstimate = SevenZipCore.MemoryEstimate
