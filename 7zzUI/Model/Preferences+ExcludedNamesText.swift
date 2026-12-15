//
//  Preferences+ExcludedNamesText.swift
//  7zzUI
//
//  The skipped names as the comma-separated text the Settings field edits.
//

import Foundation

extension Preferences {
    /// `a, b ,, c` → `["a", "b", "c"]`, with `\r` written out as `\\r`.
    var excludedNamesText: String {
        get {
            excludedNames.joined(separator: ", ")
                .replacing("\r", with: "\\r")
        }
        set {
            excludedNames =
                newValue
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).replacing("\\r", with: "\r") }
                .filter { !$0.isEmpty }
        }
    }
}
