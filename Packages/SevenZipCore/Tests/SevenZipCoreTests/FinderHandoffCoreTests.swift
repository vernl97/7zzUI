import Foundation
import SevenZipCore
import Testing

struct FinderHandoffCoreTests {
    @Test func actionDefaultsAndQuickFormatsMatchContract() {
        let defaultActions = Set(FinderAction.allCases.filter(\.isOnByDefault))
        #expect(defaultActions == [.extract, .browse, .test, .compress, .checksums])
        #expect(FinderAction.extract.needsArchives)
        #expect(!FinderAction.forceExtract.needsArchives)
        #expect(FinderAction.allCases.compactMap(\.quickFormat).sorted() == ["7z", "zip"])
    }

    @Test func menuSettingsDecodesLegacyPayloadWithExternalVolumesEnabled() throws {
        let legacyJSON = Data(#"{"enabled":["extract","compress"],"usesSubmenu":false}"#.utf8)
        let decoded = try JSONDecoder().decode(FinderMenuSettings.self, from: legacyJSON)
        #expect(decoded.enabled == [.extract, .compress])
        #expect(!decoded.usesSubmenu)
        #expect(decoded.showsInExternalVolumes)
    }

    @Test func menuSettingsFiltersActionsAndVolumes() {
        let settings = FinderMenuSettings(
            enabled: [.extract, .forceExtract, .compress],
            usesSubmenu: true,
            showsInExternalVolumes: false
        )
        #expect(settings.actions(forArchives: true) == [.extract, .compress])
        #expect(settings.actions(forArchives: false) == [.forceExtract, .compress])
        let volume = URL(filePath: "/Volumes/External")
        #expect(settings.directoryURLs(mountedVolumes: [volume]) == [URL(filePath: "/")])

        let withExternal = FinderMenuSettings(
            enabled: [.extract], usesSubmenu: true, showsInExternalVolumes: true
        )
        #expect(withExternal.directoryURLs(mountedVolumes: [volume]).count == 2)
    }

    @Test func archiveCheckIsNeededOnlyWhenActionsDependOnTheSelection() {
        let plainOnly = FinderMenuSettings(enabled: [.compress, .checksums], usesSubmenu: true)
        #expect(!plainOnly.needsArchiveCheck)
        #expect(plainOnly.actions(forArchives: true) == plainOnly.actions(forArchives: false))

        let archives = FinderMenuSettings(enabled: [.extract], usesSubmenu: true)
        #expect(archives.needsArchiveCheck)

        let force = FinderMenuSettings(enabled: [.forceExtract], usesSubmenu: true)
        #expect(force.needsArchiveCheck)
    }

    @Test func handoffURLUsesExpectedSchemeAndRoundTripsCodable() throws {
        let date = Date(timeIntervalSince1970: 1_750_000_000)
        let item = URL(filePath: "/tmp/example.7z")
        let handoff = FinderHandoff(action: .browse, urls: [item], now: date)
        #expect(handoff.url.scheme == FinderHandoff.scheme)
        #expect(handoff.url.host() == "finder")
        #expect(handoff.url.lastPathComponent == handoff.id.uuidString)

        let data = try JSONEncoder().encode(handoff)
        let decoded = try JSONDecoder().decode(FinderHandoff.self, from: data)
        #expect(decoded.id == handoff.id)
        #expect(decoded.action == .browse)
        #expect(decoded.paths == handoff.paths)
        #expect(decoded.date == date)
    }
}
