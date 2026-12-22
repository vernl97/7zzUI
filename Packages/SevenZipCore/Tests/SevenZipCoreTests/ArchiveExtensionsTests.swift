import SevenZipCore
import Testing

struct ArchiveExtensionsTests {
    @Test func matchesStandardAndSplitArchives() {
        #expect(ArchiveExtensions.matches("report.zip"))
        #expect(ArchiveExtensions.matches("ARCHIVE.7Z"))
        #expect(ArchiveExtensions.matches("backup.tar.gz"))
        #expect(ArchiveExtensions.matches("split.001"))
        #expect(ArchiveExtensions.matches("site.tgz.aa"))
        #expect(ArchiveExtensions.matches("data.7Z.AA"))
        #expect(!ArchiveExtensions.matches("notes.aa"))
        #expect(!ArchiveExtensions.matches("readme.txt"))
    }

    @Test func matchesParsesASCIISuffixesWithoutMatchingNonASCIINames() {
        #expect(ArchiveExtensions.matches("folder/archive.ZIP"))
        #expect(ArchiveExtensions.matches("name..zip"))
        #expect(!ArchiveExtensions.matches(".zip"))
        #expect(!ArchiveExtensions.matches("..zip"))
        #expect(!ArchiveExtensions.matches("folder/..zip"))
        #expect(ArchiveExtensions.matches("é.zip"))
        #expect(!ArchiveExtensions.matches("archive."))
        #expect(!ArchiveExtensions.matches("archive.Ä"))
        #expect(!ArchiveExtensions.matches("archive.zip "))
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
