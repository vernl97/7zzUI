//
//  FinderHandoff+MenuItemsTests.swift
//  7zzUITests
//
//  The Finder menu's configurable items: which ones a selection gets, how the
//  choice is stored, and what each new item asks the app to do.
//

import SevenZipCore
import XCTest

@testable import _7zzUI

@MainActor
final class FinderHandoffMenuItemsTests: XCTestCase {
    func testNewInstallsKeepTheMenuTheyAlwaysHad() {
        let settings = FinderMenuSettings.standard

        XCTAssertEqual(settings.enabled, [.extract, .browse, .test, .compress, .checksums])
        XCTAssertFalse(settings.enabled.contains(.forceExtract))
        XCTAssertTrue(settings.usesSubmenu)
        XCTAssertTrue(settings.showsInExternalVolumes)
    }

    func testArchiveCommandsAreLeftOutOfASelectionThatIsNotAllArchives() {
        var settings = FinderMenuSettings.standard
        settings.enabled.formUnion([.extractHere, .compressZip, .forceExtract])

        XCTAssertEqual(
            settings.actions(forArchives: false),
            [.forceExtract, .compress, .compressZip, .checksums])
        XCTAssertEqual(
            settings.actions(forArchives: true),
            [.extract, .extractHere, .browse, .test, .compress, .compressZip, .checksums])
    }

    func testForceExtractIsOfferedOnlyWhenTheSelectionIsNotAllArchives() {
        let settings = FinderMenuSettings(
            enabled: [.extract, .forceExtract], usesSubmenu: true)

        XCTAssertTrue(settings.actions(forArchives: false).contains(.forceExtract))
        XCTAssertFalse(settings.actions(forArchives: true).contains(.forceExtract))
    }

    func testForceExtractIsOffByDefaultAndNeedsNoArchiveSelection() {
        XCTAssertFalse(FinderAction.forceExtract.needsArchives)
        XCTAssertFalse(FinderAction.forceExtract.isOnByDefault)
        XCTAssertNil(FinderAction.forceExtract.quickFormat)
        XCTAssertEqual(FinderAction.forceExtract.title, String(localized: "Extract Anyway"))
    }

    func testNothingEnabledLeavesNothingToShow() {
        let settings = FinderMenuSettings(enabled: [], usesSubmenu: false)

        XCTAssertTrue(settings.actions(forArchives: true).isEmpty)
    }

    func testSettingsSurviveEncoding() throws {
        let settings = FinderMenuSettings(
            enabled: [.extractToFolder, .compress7z], usesSubmenu: false,
            showsInExternalVolumes: false)

        let decoded = try JSONDecoder().decode(
            FinderMenuSettings.self,
            from: JSONEncoder().encode(settings))

        XCTAssertEqual(decoded, settings)
    }

    func testSettingsWithoutTheExternalVolumesChoiceKeepTheMenuThere() throws {
        let legacy = Data(#"{"enabled":["extract"],"usesSubmenu":false}"#.utf8)

        let decoded = try JSONDecoder().decode(FinderMenuSettings.self, from: legacy)

        XCTAssertEqual(decoded.enabled, [.extract])
        XCTAssertFalse(decoded.enabled.contains(.forceExtract))
        XCTAssertFalse(decoded.usesSubmenu)
        XCTAssertTrue(decoded.showsInExternalVolumes)
    }

    func testOtherVolumesAreWatchedOnlyWhenAllowed() {
        let root = URL(filePath: "/")
        let volume = URL(filePath: "/Volumes/Archive")
        let settings = FinderMenuSettings(
            enabled: [.extract], usesSubmenu: true, showsInExternalVolumes: true)
        var restricted = settings
        restricted.showsInExternalVolumes = false

        XCTAssertEqual(settings.directoryURLs(mountedVolumes: [volume]), [root, volume])
        XCTAssertEqual(restricted.directoryURLs(mountedVolumes: [volume]), [root])
    }

    func testOnlyTheOneClickCompressionsNameAFormat() {
        XCTAssertEqual(FinderAction.allCases.compactMap(\.quickFormat).sorted(), ["7z", "zip"])
    }

    func testQuickCompressionStemsMatchTheNameTheAppWrites() {
        XCTAssertEqual(ArchiveExtensions.stem(of: "photos.tar.gz"), "photos")
        XCTAssertEqual(ArchiveExtensions.stem(of: "site.tgz.aa"), "site")
        XCTAssertEqual(ArchiveExtensions.stem(of: "notes.2026.zip"), "notes.2026")
        XCTAssertEqual(ArchiveExtensions.stem(of: "backup.zip"), "backup")
    }

    private var suiteName: String!
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "FinderHandoffMenuItemsTests-\(UUID().uuidString)"
        let preferences = Preferences(defaults: UserDefaults(suiteName: suiteName)!)
        preferences.revealWhenDone = false
        model = AppModel(preferences: preferences)
        model.hasOtherOpenWindows = { false }
        model.onRequestTerminate = {}
    }

    override func tearDown() async throws {
        model?.queue.cancelAll()
        model = nil
        if let suiteName { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        try await super.tearDown()
    }

    /// The temporary folder is writable, so no folder-grant panel can appear.
    private func request(_ action: FinderAction, _ names: [String]) -> FinderHandoff {
        FinderHandoff(
            action: action,
            urls: names.map { FileManager.default.temporaryDirectory.appending(component: $0) })
    }

    private func placement(of job: Job) -> ExtractPlacement? {
        if case .extract(_, let placement, _) = job.request { placement } else { nil }
    }

    func testEachExtractItemQueuesAnExtractionWithItsOwnPlacement() async {
        let expected: [(FinderAction, ExtractPlacement)] = [
            (.extract, .preference), (.extractTo, .ask),
            (.extractHere, .beside), (.extractToFolder, .besideInFolder),
        ]
        for (action, placement) in expected {
            await model.perform(request(action, ["a.7z"]))
            XCTAssertEqual(model.queue.jobs.last.flatMap(placement(of:)), placement, "\(action)")
            XCTAssertTrue(model.shouldTerminateAfterProgress, "\(action) quits the app when done")
        }
    }

    func testOneClickCompressionQueuesAJobInTheChosenFormatWithoutASheet() async throws {
        await model.perform(request(.compressZip, ["notes.txt"]))

        let job = try XCTUnwrap(model.queue.jobs.first)
        guard case .compress(let compression) = job.request else {
            return XCTFail("expected a compression, got \(job.request)")
        }
        XCTAssertEqual(compression.formatName, "zip")
        XCTAssertEqual(compression.output.pathExtension, "zip")
        XCTAssertEqual(compression.output.lastPathComponent, "notes.txt.zip")
        XCTAssertNil(compression.password)
        XCTAssertNil(model.compressionDraft)
        XCTAssertEqual(model.pendingWindows, [.progress])
        XCTAssertTrue(model.shouldTerminateAfterProgress, "no main window: the progress window quits when done")
    }

    func testOneClickCompressionLeavesTheSheetsDefaultsAlone() async {
        let format = model.preferences.defaultFormat
        let profile = model.preferences.profileID

        await model.perform(request(.compressZip, ["notes.txt"]))

        XCTAssertEqual(model.preferences.defaultFormat, format)
        XCTAssertEqual(model.preferences.profileID, profile)
    }
}
