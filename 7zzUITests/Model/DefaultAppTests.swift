//
//  DefaultAppTests.swift
//  7zzUITests
//
//  The curated archive types `DefaultArchiveApp` declares: every one is
//  in the app's Info.plist, and the odd ones are never asked about.
//

import SevenZipKit
import XCTest

@testable import _7zzUI

@MainActor
final class DefaultAppTests: XCTestCase {
    func testCuratedTypesAreDeclaredAndNeverAskAboutOddOnes() {
        let declared = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? [])
            .flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        let curated = DefaultArchiveApp.formats.flatMap(\.typeIdentifiers)
        XCTAssertFalse(curated.isEmpty)
        for identifier in curated {
            XCTAssertTrue(declared.contains(identifier), "\(identifier) is not declared in Info.plist")
        }
        for type in DefaultArchiveApp.contentTypes {
            XCTAssertFalse(type.conforms(to: .diskImage))
        }
        for excluded in [
            "com.audible.aa-audiobook", "com.macitbetter.segmented-archive", "com.lahloh.7zzUI.split-volume",
        ] {
            XCTAssertFalse(curated.contains(excluded))
        }
    }
}
