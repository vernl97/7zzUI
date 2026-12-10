//
//  BrowserTarget.swift
//  7zzUI
//
//  What a browser window is opened on, carrying its own id.
//

import AppKit
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// What a browser window is opened on. Carries its own id so that opening
/// the same archive twice gives two windows rather than bringing back one
/// that may be deep inside a nested archive.
nonisolated struct BrowserTarget: Codable, Hashable, Sendable {
    var id = UUID()
    var url: URL
}
