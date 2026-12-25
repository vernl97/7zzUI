import Foundation
import SevenZipCore
import XCTest

@testable import _7zzUI

extension CompressionProfileTests {
    // MARK: - Saving

    func testASavedProfileComesBackAfterARestart() {
        let profile = CompressionProfile(name: "", format: "zip", level: 9, method: .bzip2, threads: 4)
        let saved = preferences.save(profile, as: "Archive for Windows")
        preferences.profileID = saved.id

        let reloaded = Preferences(defaults: suite)
        XCTAssertEqual(reloaded.profiles.count, CompressionProfile.builtIn.count + 1)
        XCTAssertEqual(reloaded.profile(withID: saved.id), saved)
        XCTAssertEqual(reloaded.profileID, saved.id)

        reloaded.deleteProfile(saved.id)
        XCTAssertEqual(reloaded.profileID, CompressionProfile.normal.id, "back to Normal")
        XCTAssertEqual(Preferences(defaults: suite).profiles.count, CompressionProfile.builtIn.count)
    }

    func testSavingUnderAnExistingNameReplacesIt() {
        let first = preferences.save(CompressionProfile(name: "", format: "7z", level: 3), as: "Mine")
        let second = preferences.save(CompressionProfile(name: "", format: "7z", level: 9), as: "Mine")
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(preferences.profile(withID: first.id).level, 9)
    }

    // MARK: - The sheet's model

    func testChoosingASavedProfileBringsItsFormat() async {
        let saved = preferences.save(CompressionProfile(name: "", format: "zip", level: 7), as: "Zip it")
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: preferences)
        XCTAssertEqual(draft.formatName, "7z")

        draft.choose(saved.id)
        XCTAssertEqual(draft.formatName, "zip")
        XCTAssertEqual(draft.output.pathExtension, "zip")
        XCTAssertFalse(draft.isModified)

        draft.profile.level = 1
        XCTAssertTrue(draft.isModified)
    }

    func testChangingFormatDropsAMethodItCannotUse() async {
        let draft = await CompressionDraft.make(sources: [fixtures.tree], preferences: preferences)
        draft.profile.method = .ppmd
        draft.profile.dictionary = 64 << 20
        draft.formatName = "tar"
        draft.formatChanged()
        XCTAssertNil(draft.profile.method)
        XCTAssertNil(draft.profile.dictionary)
        XCTAssertTrue(draft.availableMethods.isEmpty)
    }

    // MARK: - All of it, through the queue

    func testACompressionJobHonoursTheProfileVolumesAndExclusions() async throws {
        try "junk".write(to: fixtures.tree.appending(path: ".DS_Store"), atomically: true, encoding: .utf8)
        let queue = JobQueue(preferences: preferences)
        let output = fixtures.path("out/split.7z")
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let request = CompressionRequest(
            sources: [fixtures.tree], output: output, formatName: "7z",
            profile: CompressionProfile(name: "", format: "7z", level: 5, method: .ppmd),
            password: nil, encryptsHeader: false,
            volumeSize: 100 << 10,  // the 300 KB blob needs several
            excludedNames: preferences.creationExclusions)

        let job = try XCTUnwrap(queue.enqueue([.compress(request)]).first)
        let deadline = Date().addingTimeInterval(60)
        while !job.isFinished && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(job.state, .finished, job.statusLine)

        let first = try XCTUnwrap(job.resultURL)
        XCTAssertEqual(first.lastPathComponent, "split.7z.001", "the first volume is the result")
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: output.appendingPathExtension("002").path(percentEncoded: false)))

        let archive = try await Archive.open(first)
        XCTAssertGreaterThan(archive.volumeCount, 1)
        XCTAssertFalse(archive.entries.contains { $0.path.hasSuffix(".DS_Store") })
        let method = archive.entries.first { $0.path == "tree/hello.txt" }?.method ?? ""
        XCTAssertTrue(method.uppercased().hasPrefix("PPMD"), method)
    }

    // MARK: - Custom Volume Sizes

    func testCustomVolumeSizeParsing() {
        XCTAssertEqual(VolumeSize.parse("100", unit: .kb), 100 << 10)
        XCTAssertEqual(VolumeSize.parse("50", unit: .mb), 50 << 20)
        XCTAssertEqual(VolumeSize.parse("2", unit: .gb), 2 << 30)

        XCTAssertEqual(VolumeSize.parse("1.5", unit: .gb), 1_610_612_736)
        XCTAssertEqual(VolumeSize.parse("1,5", unit: .gb), 1_610_612_736)
        XCTAssertEqual(VolumeSize.parse("  250  ", unit: .mb), 250 << 20)

        XCTAssertNil(VolumeSize.parse("", unit: .mb))
        XCTAssertNil(VolumeSize.parse("   ", unit: .mb))
        XCTAssertNil(VolumeSize.parse("0", unit: .mb))
        XCTAssertNil(VolumeSize.parse("-5", unit: .mb))
        XCTAssertNil(VolumeSize.parse("abc", unit: .mb))
        XCTAssertNil(VolumeSize.parse("1e30", unit: .mb))
    }

    func testCustomVolumeSizeDecompose() {
        XCTAssertEqual(VolumeSize.decompose(1 << 30).0, "1")
        XCTAssertEqual(VolumeSize.decompose(1 << 30).1, .gb)
        XCTAssertEqual(VolumeSize.decompose(650 << 20).0, "650")
        XCTAssertEqual(VolumeSize.decompose(650 << 20).1, .mb)
        XCTAssertEqual(VolumeSize.decompose(512 << 10).0, "512")
        XCTAssertEqual(VolumeSize.decompose(512 << 10).1, .kb)
    }

    // MARK: - Custom Parameters

    func testCustomParametersParseIntoMethodProperties() {
        var profile = CompressionProfile(
            name: "Custom", format: "7z", level: 5,
            method: .lzma2, dictionary: 1 << 20, solid: .wholeArchive)
        profile.parameters = "f=BCJ2 -mfb=64 qs =bad s=off d=64k"

        let props = profile.methodProperties
        XCTAssertEqual(props["m"], "LZMA2")
        XCTAssertEqual(props["f"], "BCJ2")
        XCTAssertEqual(props["fb"], "64")
        XCTAssertEqual(props["qs"], "")
        XCTAssertEqual(props["s"], "off", "custom parameters should override solid setting")
        XCTAssertEqual(props["d"], "64k", "custom parameters should override dictionary")
        XCTAssertNil(props[""])

        profile.parameters = nil
        XCTAssertEqual(profile.methodProperties["s"], "on")

        profile.parameters = "   \t  "
        XCTAssertEqual(profile.methodProperties["s"], "on")
    }

    func testProfileDecodingWithoutParametersKey() throws {
        let data = try JSONEncoder().encode(CompressionProfile.normal)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        raw.removeValue(forKey: "parameters")
        let legacyData = try JSONSerialization.data(withJSONObject: raw)
        let decoded = try JSONDecoder().decode(CompressionProfile.self, from: legacyData)
        XCTAssertEqual(decoded.name, CompressionProfile.normal.name)
        XCTAssertNil(decoded.parameters)
    }

    func testCustomParametersReachTheArchive() async throws {
        let profile = CompressionProfile(
            name: "Custom", format: "7z", level: 5,
            parameters: "m=PPMd s=off")
        let output = fixtures.path("custom-params.7z")
        try await Archive.create(
            at: output, from: [fixtures.tree], format: "7z",
            level: profile.compressionLevel,
            methodProperties: profile.methodProperties)
        let archive = try await Archive.open(output)
        let method = archive.entries.first { $0.path == "tree/hello.txt" }?.method ?? ""
        XCTAssertTrue(method.uppercased().hasPrefix("PPMD"), method)
    }
}
