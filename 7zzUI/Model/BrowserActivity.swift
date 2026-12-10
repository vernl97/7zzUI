//
//  BrowserActivity.swift
//  7zzUI
//
//  Progress for one slow operation, and the way to stop it.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

/// Something slow the browser is doing, with a way to stop it.
@MainActor @Observable
final class BrowserActivity {
    let title: String
    var completedBytes: UInt64 = 0
    var totalBytes: UInt64 = 0
    var onCancel: (() -> Void)?

    init(title: String) { self.title = title }

    var fractionCompleted: Double? {
        totalBytes == 0 ? nil : min(1, Double(completedBytes) / Double(totalBytes))
    }

    func cancel() { onCancel?() }
}
