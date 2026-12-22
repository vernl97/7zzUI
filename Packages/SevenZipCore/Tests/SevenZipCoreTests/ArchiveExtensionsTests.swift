import SevenZipCore
import Testing

struct ArchiveExtensionsTests {
    @Test func matchesStandardAndSplitArchives() {
        #expect(ArchiveExtensions.matches("report.zip"))
        #expect(ArchiveExtensions.matches("ARCHIVE.7Z"))
        #expect(ArchiveExtensions.matches("backup.tar.gz"))
        #expect(ArchiveExtensions.matches("split.001"))
        #expect(ArchiveExtensions.matches("site.tgz.aa"))
        #expect(!ArchiveExtensions.matches("notes.aa"))
        #expect(!ArchiveExtensions.matches("readme.txt"))
    }

    @Test func joinedNameHandlesOnlyArchiveFirstSplitPiece() {
        #expect(ArchiveExtensions.joinedName(ofFirstSplitPiece: "site.tgz.aa") == "site.tgz")
        #expect(ArchiveExtensions.joinedName(ofFirstSplitPiece: "data.7z.AA") == "data.7z")
        #expect(ArchiveExtensions.joinedName(ofFirstSplitPiece: "site.tgz.ab") == nil)
        #expect(ArchiveExtensions.joinedName(ofFirstSplitPiece: "notes.aa") == nil)
    }

    @Test func stemStripsAtMostTwoArchiveExtensionsAndRespectsExtra() {
        #expect(ArchiveExtensions.stem(of: "photos.tar.gz") == "photos")
        #expect(ArchiveExtensions.stem(of: "site.tgz.aa") == "site")
        #expect(ArchiveExtensions.stem(of: "notes.2026.zip") == "notes.2026")
        #expect(ArchiveExtensions.stem(of: "app.1.2.3.tar.xz") == "app.1.2.3")
        #expect(ArchiveExtensions.stem(of: "custom.pak", dropping: ["pak"]) == "custom")
    }
}
