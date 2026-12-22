//
//  Display.swift
//  SevenZipCore
//
//  Number and duration formatting for the queue UI.
//

import Foundation

public nonisolated enum Display {
    /// `1.2 MB`, in the units the Finder uses.
    public static func bytes(_ count: UInt64) -> String {
        count.formatted(.byteCount(style: .file))
    }

    /// The Finder's Date Modified: "Today at 14:05", "26 Oct 2026 at 15:33".
    /// Relative day names and the "at" come from the formatter itself, so
    /// every language gets its own.
    private static let modifiedFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    public static func modified(_ date: Date) -> String {
        modifiedFormatter.string(from: date)
    }

    /// `8.4 MB/s`.
    public static func rate(_ bytesPerSecond: Double) -> String {
        let clamped = UInt64(max(0, bytesPerSecond.rounded()))
        return "\(bytes(clamped))/s"
    }

    /// A coarse "time left". Deliberately coarse: a remaining-time estimate
    /// that reads `1m 43s` claims a precision the measurement does not have.
    public static func remaining(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<2: String(localized: "a moment left")
        // Limits at the half, where the rounding turns: "60 seconds", "60
        // minutes" and "1 hours" never show.
        case ..<59.5: String(localized: "\(Int(seconds.rounded())) seconds left")
        case ..<90: String(localized: "about a minute left")
        case ..<3570: String(localized: "about \(Int((seconds / 60).rounded())) minutes left")
        case ..<5400: String(localized: "about an hour left")
        default: String(localized: "about \(Int((seconds / 3600).rounded())) hours left")
        }
    }

    /// The Finder's copy window's estimate: "About 5 minutes", capitalised
    /// to follow its "18,26 GB - ", with no "left". Seconds come in steps of
    /// five, as the Finder's do, so the line does not tick every update.
    public static func approximately(_ seconds: TimeInterval) -> String {
        if seconds < 57.5 {
            let rounded = max(5, Int((seconds / 5).rounded()) * 5)
            return String(localized: "About \(rounded) seconds")
        }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 2 { return String(localized: "About a minute") }
        if minutes < 60 { return String(localized: "About \(minutes) minutes") }
        let hours = Int((seconds / 3600).rounded())
        if hours < 2 { return String(localized: "About an hour") }
        return String(localized: "About \(hours) hours")
    }

    /// Something `count` can count.
    public enum Noun { case file, folder, item, match, problem, thread }

    /// `3 files`, `1 folder`.
    ///
    /// Each phrase is a plural variation in the string catalog, so every
    /// language supplies its own forms: Polish has three ("2 pliki",
    /// "5 plików"), and a plain singular/plural pair cannot express them.
    public static func count(_ n: UInt64, _ noun: Noun) -> String {
        let n = Int(clamping: n)
        return switch noun {
        case .file: String(localized: "\(n) files")
        case .folder: String(localized: "\(n) folders")
        case .item: String(localized: "\(n) items")
        case .match: String(localized: "\(n) matches")
        case .problem: String(localized: "\(n) problems")
        case .thread: String(localized: "\(n) threads")
        }
    }
}
