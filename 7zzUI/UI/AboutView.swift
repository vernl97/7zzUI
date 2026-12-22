//
//  AboutView.swift
//  7zzUI
//
//  About 7zzUI: who made what, and under which terms.
//
//  The licences are shown from the files that ship, not retyped: 7-Zip's
//  three texts travel inside SevenZipKit.framework with the engine they
//  cover, and 7zzUI's own is a copy of the repository's LICENSE that a test
//  keeps identical. The unRAR restriction in particular has to be reproduced
//  word for word, which is easiest to get right by never writing it down.
//

import AppKit
import SevenZipKit
import SwiftUI

/// One licence text the window can show.
enum CreditDocument: String, CaseIterable, Identifiable {
    case app, sevenZip, lgpl, unRAR

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .app: "7zzUI"
        case .sevenZip: "7-Zip"
        case .lgpl: "GNU LGPL"
        case .unRAR: "unRAR"
        }
    }

    /// Where the text is: the app bundle for 7zzUI's own, the framework's
    /// resources for everything that came with the engine.
    var url: URL? {
        switch self {
        case .app: Bundle.main.url(forResource: "7zzUI-License", withExtension: "txt")
        case .sevenZip: Self.engine.url(forResource: "7-Zip-License", withExtension: "txt")
        case .lgpl: Self.engine.url(forResource: "7-Zip-copying", withExtension: "txt")
        case .unRAR: Self.engine.url(forResource: "7-Zip-unRarLicense", withExtension: "txt")
        }
    }

    /// The text, with 7-Zip's Windows line endings made ordinary. Read once
    /// per document, not on every body evaluation.
    var text: String? { Self.texts[self] ?? nil }

    private var loadedText: String? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        return text.replacingOccurrences(of: "\r\n", with: "\n")
    }

    private static let texts: [CreditDocument: String?] = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, $0.loadedText) })

    private static var engine: Bundle { Bundle(for: SZKEngine.self) }
}

struct AboutView: View {
    @State private var shown: CreditDocument = .app

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return String(localized: "Version \(short) (\(build))")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(20)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Picker("License", selection: $shown) {
                    ForEach(CreditDocument.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(summary(of: shown))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            Divider()
            // The licence is the document this window shows, so it runs to
            // the window's edges on a text background, as a document does,
            // rather than sitting in a rounded card inside the pane.
            ScrollView {
                Text(
                    shown.text
                        ?? String(localized: "This text is missing from the app. It should not be: please report it.")
                )
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .background(.background)
            .accessibilityLabel(Text("License text"))
        }
        .frame(minWidth: 600, minHeight: 620)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 80, height: 80)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("7zzUI")
                    .font(.title.bold())
                Text(version)
                    .foregroundStyle(.secondary)
                Text("A native Mac app for 7-Zip, with the 7-Zip \(SZKEngine.upstreamVersion) engine built in.")
                    .padding(.top, 6)
                    .fixedSize(horizontal: false, vertical: true)
                Text("© 2026 Vernes Lahloh. 7zzUI is free software under the MIT License.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                Text("Based on 7-Mac by Michediana. Thank you for the original work.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("7-Zip © 1999–2026 Igor Pavlov. unRAR code © Alexander Roshal.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    Link("7-zip.org", destination: URL(string: "https://www.7-zip.org")!)
                    Link("7-Zip source", destination: URL(string: "https://github.com/ip7z/7zip")!)
                }
                .font(.callout)
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
    }

    private func summary(of document: CreditDocument) -> String {
        switch document {
        case .app:
            String(localized: "The app itself: its interface and the Swift code around the engine.")
        case .sevenZip:
            String(
                localized:
                    "The 7-Zip engine is in SevenZipKit.framework, inside the app, and is covered by these terms. It is linked dynamically, so it can be replaced with another build of the same library."
            )
        case .lgpl:
            String(
                localized:
                    "The GNU Lesser General Public License, version 2.1, that most of 7-Zip is distributed under.")
        case .unRAR:
            String(
                localized:
                    "The RAR decoder comes with an extra restriction: it may not be used to re-create the RAR compression algorithm. 7zzUI reads RAR archives and never writes them."
            )
        }
    }
}

#Preview {
    AboutView()
}
