//
//  DefaultApp.swift
//  7zzUI
//
//  Whether double-clicking an archive in the Finder opens 7zzUI, and making
//  it so. Asked once on the first launch, and again from Settings › Opening.
//

import AppKit
import UniformTypeIdentifiers

/// One row of the "open with" list: a format people double-click, and the
/// Info.plist types that make it up (a `.tgz` is its own type, apart from `.gz`).
nonisolated struct ArchiveFormatChoice: Identifiable, Sendable {
    /// Format names are proper names and are not translated.
    let name: String
    let typeIdentifiers: [String]

    var id: String { name }
    var contentTypes: [UTType] { typeIdentifiers.compactMap(UTType.init) }

    /// Filename extensions of every type in the row, e.g. "gz, tgz".
    var extensions: String {
        var seen = Set<String>()
        return
            contentTypes
            .flatMap { $0.tags[.filenameExtension] ?? [] }
            .filter { seen.insert($0).inserted }
            .joined(separator: ", ")
    }
}

nonisolated enum DefaultArchiveApp {
    /// Only the formats people actually double-click. macOS asks for consent
    /// once per type that another app owns and has no batch API, so handing
    /// over all ~26 declared types meant a wall of dialogs, some for types
    /// nobody opens by hand (Audible books, segmented archives, disc images
    /// that should keep mounting). Everything else stays declared in
    /// Info.plist, so Open With still lists 7zzUI for it.
    static let formats: [ArchiveFormatChoice] = {
        let declared = declaredTypeIdentifiers
        let candidates: [(String, [String])] = [
            ("ZIP", ["public.zip-archive"]),
            ("7-Zip", ["org.7-zip.7-zip-archive"]),
            ("RAR", ["com.rarlab.rar-archive"]),
            ("TAR", ["public.tar-archive"]),
            ("gzip", ["org.gnu.gnu-zip-archive", "org.gnu.gnu-zip-tar-archive"]),
            ("bzip2", ["public.bzip2-archive", "public.tar-bzip2-archive"]),
            ("xz", ["org.tukaani.xz-archive", "org.tukaani.tar-xz-archive"]),
        ]
        // Filtered by what Info.plist declares: setting a default for an
        // undeclared type would hand it to an app that cannot open it.
        return candidates.compactMap { name, identifiers in
            let kept = identifiers.filter(declared.contains)
            return kept.isEmpty ? nil : ArchiveFormatChoice(name: name, typeIdentifiers: kept)
        }
    }()

    /// Every archive format Info.plist declares, for the picker in Settings.
    /// The welcome step stays on the short list above because it applies
    /// everything at once; here the person ticks what they want, so the
    /// number of system dialogs is their choice. Split volumes (Audible
    /// books among them) and disc images are left out: nobody means to
    /// open those with an archive app, and disc images keep mounting.
    static let allFormats: [ArchiveFormatChoice] = {
        let documentTypes =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes")
            as? [[String: Any]] ?? []
        return documentTypes.compactMap { entry in
            guard let name = entry["CFBundleTypeName"] as? String,
                let identifiers = entry["LSItemContentTypes"] as? [String]
            else { return nil }
            let types = identifiers.compactMap(UTType.init)
            guard !types.isEmpty, !types.contains(where: { $0.conforms(to: .diskImage) }),
                !identifiers.contains("com.lahloh.7zzUI.split-volume")
            else { return nil }
            return ArchiveFormatChoice(name: name, typeIdentifiers: identifiers)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }()

    /// Every type in the curated list.
    static var contentTypes: [UTType] {
        formats.flatMap(\.contentTypes)
    }

    /// The curated types another app still opens: one system dialog each.
    static var typesToChange: [UTType] {
        contentTypes.filter { !opensWithUs($0) }
    }

    /// Asked off the main actor: Launch Services can be slow.
    static func typesToChangeCount() async -> Int {
        await Task.detached(priority: .utility) {
            typesToChange.count
        }.value
    }

    /// Which archive formats 7zzUI opens now, asked off the main actor.
    static func defaultFlags() async -> [String: Bool] {
        await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: allFormats.map { ($0.id, isDefault($0)) })
        }.value
    }

    static func isDefault(_ format: ArchiveFormatChoice) -> Bool {
        format.contentTypes.allSatisfy(opensWithUs)
    }

    /// Hands every curated type to 7zzUI. Returns the types the system
    /// refused; empty means it all went through.
    @discardableResult
    static func makeDefault() async -> [UTType] {
        let types = contentTypes
        return await Task.detached(priority: .userInitiated) {
            await makeDefault(types: types)
        }.value
    }

    @discardableResult
    static func makeDefault(_ format: ArchiveFormatChoice) async -> [UTType] {
        let types = format.contentTypes
        return await Task.detached(priority: .userInitiated) {
            await makeDefault(types: types)
        }.value
    }

    /// Gives the formats back to the app that opened them before 7zzUI took
    /// over, or to the first other app that can open them. macOS has no
    /// "unset", so a type can only be handed to someone else. Returns the
    /// types nobody else could take.
    @discardableResult
    static func release(_ format: ArchiveFormatChoice) async -> [UTType] {
        let types = format.contentTypes
        return await Task.detached(priority: .userInitiated) {
            var refused: [UTType] = []
            for type in types where opensWithUs(type) {
                let previous = UserDefaults.standard.string(forKey: previousHandlerKey(type))
                    .map { URL(fileURLWithPath: $0) }
                let ours = Bundle.main.bundleIdentifier
                let others = NSWorkspace.shared.urlsForApplications(toOpen: type)
                    .filter { Bundle(url: $0)?.bundleIdentifier != ours }
                let target =
                    previous.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                    ?? others.first
                guard let target else {
                    refused.append(type)
                    continue
                }
                do {
                    try await NSWorkspace.shared.setDefaultApplication(at: target, toOpen: type)
                } catch {
                    refused.append(type)
                }
            }
            return refused
        }.value
    }

    private static func previousHandlerKey(_ type: UTType) -> String {
        "previousHandler.\(type.identifier)"
    }

    /// Types we already open are skipped, so they never prompt. Called from
    /// a detached task, so Launch Services and Bundle reads stay off the main
    /// actor.
    private static func makeDefault(types: [UTType]) async -> [UTType] {
        let app = Bundle.main.bundleURL
        var refused: [UTType] = []
        for type in types where !opensWithUs(type) {
            // Remembered so unticking the format later can hand it back.
            if let handler = NSWorkspace.shared.urlForApplication(toOpen: type) {
                UserDefaults.standard.set(handler.path, forKey: previousHandlerKey(type))
            }
            do {
                try await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
            } catch {
                refused.append(type)
            }
        }
        return refused
    }

    private static var declaredTypeIdentifiers: Set<String> {
        let documentTypes =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes")
            as? [[String: Any]] ?? []
        return Set(documentTypes.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] })
    }

    private static func opensWithUs(_ type: UTType) -> Bool {
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: type) else { return false }
        return Bundle(url: handler)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }
}
