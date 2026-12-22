//
//  PermissionsTests.swift
//  7zzUITests
//
//  The permission list says what is true now: a menu the Finder has not
//  loaded since it restarted is a problem even when it is switched on, and a
//  folder shows up once it is granted and goes once it is forgotten.
//

import SevenZipCore
import XCTest

@testable import _7zzUI

@MainActor
final class PermissionsTests: XCTestCase {
    private let finderStart = Date(timeIntervalSince1970: 1_800_000_000)

    func testAMenuLoadedSinceTheFinderStartedIsFine() {
        let (status, _) = PermissionReport.finderMenuLoad(
            lastBeat: finderStart.addingTimeInterval(2),
            finderLaunched: finderStart)
        XCTAssertEqual(status, .ok)
    }

    func testAMenuNotLoadedSinceTheFinderRestartedIsAProblem() {
        // The case this check exists for: switched on, failed to launch, and
        // the Finder not trying again until it is relaunched.
        let (status, detail) = PermissionReport.finderMenuLoad(
            lastBeat: finderStart.addingTimeInterval(-600),
            finderLaunched: finderStart)
        XCTAssertEqual(status, .problem)
        XCTAssertTrue(detail.contains("Relaunch"), detail)
    }

    func testAMenuNeverLoadedIsAProblem() {
        XCTAssertEqual(PermissionReport.finderMenuLoad(lastBeat: nil, finderLaunched: finderStart).0, .problem)
    }

    func testTheHeartbeatIsSeenByTheApp() throws {
        try XCTSkipUnless(hasSignedTeamIdentifier(), "app group container requires a team-signed build")
        FinderMenuHeartbeat.beat(always: true)
        FinderMenuHeartbeat.waitForPendingWrite()
        let beat = try XCTUnwrap(FinderMenuHeartbeat.lastBeat)
        XCTAssertLessThan(abs(beat.timeIntervalSinceNow), 5)
    }

    func testTheSharedContainerChecksOut() async throws {
        try XCTSkipUnless(FinderIntegration.isInstalled, "the Finder extension is not embedded in this configuration")
        try XCTSkipUnless(hasSignedTeamIdentifier(), "app group container requires a team-signed build")
        let shared = await PermissionReport.finderChecks().first { $0.id == "finder.group" }
        XCTAssertEqual(shared?.status, .ok)
    }

    func testAGrantedFolderIsListedAndCanBeForgotten() async throws {
        let folder = URL(filePath: NSTemporaryDirectory()).appending(
            component: "Granted-\(UUID().uuidString)",
            directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        await FolderAccess.shared.grant(folder)
        defer { FolderAccess.shared.forget(folder) }
        let listed = await PermissionReport.folderChecks().first { $0.title.hasSuffix(folder.lastPathComponent) }
        XCTAssertEqual(listed?.status, .ok)

        FolderAccess.shared.forget(folder)
        let after = await PermissionReport.folderChecks()
        XCTAssertFalse(after.contains { $0.title.hasSuffix(folder.lastPathComponent) })
    }

    func testAFolderThatIsGoneNeedsAttention() async throws {
        let folder = URL(filePath: NSTemporaryDirectory()).appending(
            component: "Gone-\(UUID().uuidString)",
            directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await FolderAccess.shared.grant(folder)
        defer { FolderAccess.shared.forget(folder) }
        try FileManager.default.removeItem(at: folder)

        let listed = await PermissionReport.folderChecks().first { $0.title.hasSuffix(folder.lastPathComponent) }
        XCTAssertEqual(listed?.status, .warning)
    }

    func testAncestorsStopBeforeTheRoot() {
        // The rule the whole design rests on: a grant for an ancestor covers
        // everything under it, but the walk stops before `/` — a grant for
        // the root itself would never be consulted, which is why `/` must
        // not be an offering in the first place.
        let ancestors = FolderAccess.selfAndAncestors(
            of: URL(filePath: "/Users/me/Documents", directoryHint: .isDirectory))
        XCTAssertEqual(ancestors, ["/Users/me/Documents", "/Users/me", "/Users"])
        XCTAssertFalse(ancestors.contains("/"))
    }

    func testTheRootFolderIsNotGrantable() {
        XCTAssertFalse(FolderAccess.isGrantable(URL(filePath: "/")))
    }

    func testAReadOnlyFolderIsNotGrantable() throws {
        let folder = URL(filePath: NSTemporaryDirectory()).appending(
            component: "ReadOnly-\(UUID().uuidString)",
            directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            // Restore writability first, or the folder cannot be removed.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false))
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555], ofItemAtPath: folder.path(percentEncoded: false))

        XCTAssertFalse(FolderAccess.isGrantable(folder))
    }

    func testANormallyCreatedFolderIsGrantable() throws {
        let folder = URL(filePath: NSTemporaryDirectory()).appending(
            component: "Grantable-\(UUID().uuidString)",
            directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        XCTAssertTrue(FolderAccess.isGrantable(folder))
    }

    func testPathsUnderTheHomeFolderAreShortened() {
        let home = PermissionReport.realHome
        XCTAssertEqual(PermissionReport.displayPath(home), "~")
        XCTAssertEqual(PermissionReport.displayPath(home.appending(component: "Pictures")), "~/Pictures")
        XCTAssertEqual(PermissionReport.displayPath(URL(filePath: "/Volumes/Disk")), "/Volumes/Disk")
    }
}
