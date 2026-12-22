//
//  FinderHandoffTests.swift
//  7zzUITests
//
//  The Finder menu's note to the app: found by the URL that names it, only
//  once, and never when it is old or the URL is not ours.
//

import Security
import SevenZipCore
import XCTest

@testable import _7zzUI

/// True when the test host is signed with a real team ID (local Xcode builds)
/// rather than ad-hoc signed (CI without a development certificate). macOS
/// denies writes to `<team>.com.lahloh.7zzUI` without a matching team ID.
nonisolated func hasSignedTeamIdentifier() -> Bool {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return false }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return false }
    var info: CFDictionary?
    guard
        SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
            == errSecSuccess,
        let dict = info as? [String: Any],
        let team = dict[kSecCodeInfoTeamIdentifier as String] as? String
    else { return false }
    return !team.isEmpty
}

@MainActor
final class FinderHandoffTests: XCTestCase {
    private let archive = URL(filePath: "/tmp/handoff/sample.7z")
    private let folder = URL(filePath: "/tmp/handoff/Folder/", directoryHint: .isDirectory)

    func testTheAppGroupContainerIsReachable() throws {
        let group = try XCTUnwrap(FinderHandoff.groupID)
        XCTAssertTrue(group.hasSuffix(".com.lahloh.7zzUI"), group)
        XCTAssertNotNil(FinderHandoff.directory)
    }

    func testARequestIsFoundByItsURLAndOnlyOnce() throws {
        try XCTSkipUnless(hasSignedTeamIdentifier(), "app group container requires a team-signed build")
        let url = try FinderHandoff.post(.browse, for: [archive, folder])
        XCTAssertEqual(url.scheme, "sevenzzui")

        let request = try XCTUnwrap(FinderHandoff.take(url))
        XCTAssertEqual(request.action, .browse)
        XCTAssertEqual(request.urls.map(\.lastPathComponent), ["sample.7z", "Folder"])
        XCTAssertNil(FinderHandoff.take(url))
    }

    func testTwoRequestsDoNotOverwriteEachOther() throws {
        try XCTSkipUnless(hasSignedTeamIdentifier(), "app group container requires a team-signed build")
        let first = try FinderHandoff.post(.extract, for: [archive])
        let second = try FinderHandoff.post(.compress, for: [folder])
        XCTAssertEqual(FinderHandoff.take(second)?.action, .compress)
        XCTAssertEqual(FinderHandoff.take(first)?.action, .extract)
    }

    func testAStaleRequestIsDroppedAndRemoved() throws {
        try XCTSkipUnless(hasSignedTeamIdentifier(), "app group container requires a team-signed build")
        let then = Date.now.addingTimeInterval(-FinderHandoff.lifetime - 1)
        let url = try FinderHandoff.post(.extract, for: [archive], now: then)
        XCTAssertNil(FinderHandoff.take(url))
        let file = try XCTUnwrap(FinderHandoff.directory)
            .appending(component: "\(url.lastPathComponent).json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAnyOtherURLIsIgnored() {
        XCTAssertNil(FinderHandoff.take(URL(string: "sevenzzui://finder/not-an-id")!))
        XCTAssertNil(FinderHandoff.take(URL(string: "sevenzzui://elsewhere/\(UUID().uuidString)")!))
        XCTAssertNil(FinderHandoff.take(URL(string: "sevenzzui://finder/\(UUID().uuidString)")!))
        XCTAssertNil(FinderHandoff.take(archive))
    }

    func testTheSchemeIsRegistered() throws {
        let types = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertTrue(schemes.contains(FinderHandoff.scheme))
    }

    func testTheMenuAndADropAgreeOnWhatIsAnArchive() {
        // One list, two targets: this fails only if someone forks it again.
        XCTAssertEqual(ArchiveNaming.droppedArchiveExtensions, ArchiveExtensions.dropped)
    }
}
