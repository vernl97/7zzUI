//
//  SZKArchiveCore.hpp
//  SevenZipKit
//
//  Opening an archive and reading what is in it.
//
//  Like SZKEngineCore.hpp, this exposes standard C++ only: the 7-Zip COM
//  headers stay inside the .cpp. Text is UTF-32LE bytes, decoded by the
//  Objective-C layer.
//

#ifndef SZKArchiveCore_hpp
#define SZKArchiveCore_hpp

#include <cstdint>
#include <functional>
#include <map>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "SZKEngineCore.hpp"

namespace szk {

enum class Status {
    ok,
    cancelled,
    passwordRequired,   ///< encrypted, and no password was supplied
    passwordWrong,      ///< a password was supplied and did not work
    notAnArchive,       ///< no handler recognised the file
    unreadable,         ///< the file could not be opened or read
    damaged,            ///< a handler recognised it but the data is broken
    unsupported,        ///< recognised, but this build cannot process it
    diskFull,           ///< no room left where the output goes
    missing,            ///< the file to read is not there
    unsafeLink,         ///< a link that would lead outside the destination
    passwordUnsupported, ///< the format cannot store this password
    failed              ///< anything else; `message` carries the detail
};

struct Result {
    Status status = Status::ok;
    std::string message;   ///< UTF-8, engine-supplied, may be empty

    bool ok() const { return status == Status::ok; }
};

/// One entry inside an archive. The `has*` flags matter: plenty of formats
/// leave timestamps, CRCs or sizes undefined, and zero is a real value.
struct EntryInfo {
    std::uint32_t index = 0;
    Text path;                      ///< as stored, '/'-separated
    bool isDirectory = false;
    bool isSymbolicLink = false;
    bool isEncrypted = false;

    bool hasSize = false;
    std::uint64_t size = 0;
    bool hasPackedSize = false;
    std::uint64_t packedSize = 0;
    bool hasCRC = false;
    std::uint32_t crc = 0;

    /// Nanoseconds since 1970. Negative means before 1970, which is legal.
    bool hasModified = false;
    std::int64_t modified = 0;

    /// Windows attribute word. 7-Zip stores POSIX mode in its high 16 bits
    /// when FILE_ATTRIBUTE_UNIX_EXTENSION is set; `posixMode` unpacks that.
    bool hasAttributes = false;
    std::uint32_t attributes = 0;
    bool hasPosixMode = false;
    std::uint32_t posixMode = 0;

    Text method;                    ///< e.g. "LZMA2:24", may be empty
};

struct ArchiveInfo {
    Text formatName;
    std::uint32_t formatIndex = 0;
    bool hasPhysicalSize = false;
    std::uint64_t physicalSize = 0;
    /// The entry list itself is encrypted: opening needed a password.
    bool headerEncrypted = false;
    bool readOnly = false;
    /// Number of volume files, 1 for an ordinary archive. This counts the
    /// volumes the engine actually opened, which for a split set is every
    /// volume it had to read to build the entry list.
    std::uint32_t volumeCount = 1;
    /// The additional volumes, if any: the path passed to Open is not repeated.
    std::vector<Text> volumePaths;
};

/// Asked for a password. Return false to cancel the operation.
/// The string is UTF-8.
using PasswordProvider = std::function<bool(std::string &password)>;

/// Called while opening. Return false to cancel.
using OpenProgressHandler = std::function<bool(std::uint64_t files, std::uint64_t bytes)>;

/// A bounded listing of an archive, for Quick Look previews.
///
/// Reading a listing still visits every entry to total the whole archive, but
/// only keeps the displayed fields for the entries the preview can show: all
/// entries when there are at most `maximumSorted`, otherwise only the first
/// `maximumRows` in archive order. `entries` holds the five displayed fields;
/// everything else stays at its default.
struct PreviewListing {
    Text formatName;
    bool hasPhysicalSize = false;
    std::uint64_t physicalSize = 0;

    /// Every entry, files and folders alike.
    std::uint64_t entryCount = 0;
    /// Files (not folders) in the whole archive.
    std::uint64_t fileCount = 0;
    /// Sum of the files' sizes, saturating at UINT64_MAX.
    std::uint64_t totalBytes = 0;
    /// Any entry, folder included, is encrypted.
    bool hasEncrypted = false;
    std::vector<EntryInfo> entries;
};

/// Where extracted entries land relative to the destination directory.
enum class PathPolicy {
    fullPaths,   ///< keep the archive's directory structure
    flatten      ///< drop directories, write every file into the destination
};

/// What to do when a file is already there.
enum class OverwritePolicy {
    ask,             ///< call the OverwriteHandler
    overwrite,
    skip,
    autoRename,      ///< rename the incoming file
    renameExisting   ///< rename what is already on disk
};

/// One collision, handed to the OverwriteHandler.
struct OverwriteRequest {
    Text existingPath;
    bool hasExistingSize = false;
    std::uint64_t existingSize = 0;
    bool hasExistingModified = false;
    std::int64_t existingModified = 0;

    Text incomingPath;
    bool hasIncomingSize = false;
    std::uint64_t incomingSize = 0;
    bool hasIncomingModified = false;
    std::int64_t incomingModified = 0;
};

enum class OverwriteDecision {
    overwrite,
    overwriteAll,
    skip,
    skipAll,
    autoRename,
    cancel
};

/// Answers a collision. Only called when the policy is `ask`.
using OverwriteHandler = std::function<OverwriteDecision(const OverwriteRequest &)>;

/// How far along an operation is.
struct Progress {
    /// Total bytes the engine expects to process; 0 until it knows.
    std::uint64_t totalBytes = 0;
    std::uint64_t completedBytes = 0;
    /// How far the engine has read through the archive file itself, and
    /// its size. gzip only learns how big it unpacks to by decoding to the
    /// end, so totalBytes stays 0 for it and these are the only measure of
    /// how far along an extraction is. archiveBytesRead is 0 whenever
    /// totalBytes is known.
    std::uint64_t archiveBytesRead = 0;
    std::uint64_t archiveSize = 0;
    /// Entry being worked on right now; empty between entries.
    Text currentPath;
    bool currentIsDirectory = false;
};

/// Called as work proceeds, on the calling thread. Return false to cancel:
/// the engine unwinds cooperatively and the operation reports Status::cancelled.
///
/// The lightweight `check()` runs at every engine checkpoint so cancellation,
/// pausing and QoS changes stay prompt. `report()` carries a UI snapshot; the
/// bridge throttles building and delivering it, and always forwards a final
/// snapshot.
class ProgressHandler {
public:
    using ControlHandler = std::function<bool()>;
    using ReportHandler = std::function<bool(const Progress &, bool isFinal)>;

    ProgressHandler() = default;
    ProgressHandler(ControlHandler control, ReportHandler report)
        : control_(std::move(control)), report_(std::move(report)) {}

    explicit operator bool() const { return static_cast<bool>(report_); }

    bool check() const { return !control_ || control_(); }

    bool report(const Progress &state, bool isFinal = false) const
    {
        return !report_ || report_(state, isFinal);
    }

private:
    ControlHandler control_;
    ReportHandler report_;
};

/// What went wrong with one entry, when the operation as a whole carried on.
struct EntryFailure {
    Text path;
    Status status = Status::failed;
    std::string message;
    /// An encrypted entry decoded to garbage: the password may be wrong, or
    /// the data damaged. `status` says passwordWrong until something proves
    /// the password right.
    bool passwordOrDamage = false;
};

struct ExtractOptions {
    /// UTF-8 path of the directory to write into. Created if missing.
    std::string destinationDirectory;
    PathPolicy paths = PathPolicy::fullPaths;
    OverwritePolicy overwrite = OverwritePolicy::autoRename;
    /// Decode and verify everything, write nothing. This is `test`.
    bool testOnly = false;
    /// Write the selected entries relative to the deepest folder they all sit
    /// in, rather than with their full archive path: picking `a/b/c.txt`
    /// writes `c.txt`, not `a/b/c.txt`. Only meaningful with `fullPaths`.
    bool relativeToCommonParent = false;
    /// Most memory, in bytes, one decoder may ask for -- LZMA2 and zstd read
    /// the size they want from the archive's own header, so without a ceiling
    /// a crafted file can ask for more than the machine has and get the app
    /// killed. 0 means half of physical memory.
    std::uint64_t memoryLimit = 0;
    /// Maximum decoder threads for this extraction. 0 means automatic/no
    /// extra limit; a positive value is passed as the global `mt` property
    /// through ISetProperties, the same hook upstream 7-Zip's extractor uses.
    /// Only handlers that honour `mt` for decoding (7z, zip, bzip2, xz) are
    /// affected; formats without that property stay at their own defaults.
    std::uint32_t threadLimit = 0;
    /// Hash every entry as it decodes, with these engine method names. Used
    /// with `testOnly` by HashEntries; empty for no hashing.
    std::vector<std::string> hashMethods;
};

/// One entry's checksums; see SZKHashCore.hpp for how digests are written.
struct HashedItem {
    Text path;
    bool isDirectory = false;
    std::uint64_t size = 0;
    std::vector<std::string> digests;
};

struct ExtractOutcome {
    /// Files and folders actually written (or verified, when testing).
    std::uint64_t files = 0;
    std::uint64_t folders = 0;
    /// Bytes of those files.
    std::uint64_t bytes = 0;
    /// Bytes the engine decoded, which for a partial extract from a solid
    /// archive is larger: it has to decode a whole block to reach one entry.
    /// This is the figure progress reporting counts against.
    std::uint64_t bytesProcessed = 0;
    std::vector<EntryFailure> failures;
    /// With `hashMethods`: the methods as the engine names them, each
    /// entry's digests, and the sum over all of them.
    std::vector<std::string> hashMethods;
    std::vector<HashedItem> hashes;
    std::vector<std::string> hashSums;
};

/// An open archive. Non-copyable, and not safe to use from two threads at once
/// -- 7-Zip handlers keep mutable state on the stream.
class Archive {
public:
    /// Opens `path`. `password` may be empty, in which case an encrypted
    /// archive comes back as Status::passwordRequired.
    static std::unique_ptr<Archive> Open(const std::string &path,
                                         const PasswordProvider &password,
                                         const OpenProgressHandler &progress,
                                         Result &result);

    /// Reads a bounded preview listing from `path`, then closes the archive
    /// before returning. Cancellation is checked while opening and every few
    /// thousand entries after that.
    static Result ReadPreviewListing(const std::string &path,
                                     std::uint32_t maximumSorted,
                                     std::uint32_t maximumRows,
                                     const PasswordProvider &password,
                                     const OpenProgressHandler &progress,
                                     PreviewListing &listing);

    ~Archive();

    Archive(const Archive &) = delete;
    Archive &operator=(const Archive &) = delete;

    const ArchiveInfo &info() const { return info_; }

    /// Every entry, in the archive's own order. Read once on open.
    const std::vector<EntryInfo> &entries() const { return entries_; }

    /// Drops the per-entry path and method strings once the Objective-C layer
    /// has copied them. Sizes and flags remain for extraction totals and
    /// update pair counts; extraction re-reads paths from the engine.
    void ReleaseEntryStorage();

    /// Extracts `indices`, or everything when `indices` is empty. Indices are
    /// positions in `entries()`.
    ///
    /// Partial extraction goes through the engine's own index list rather than
    /// a name filter, so selecting three files out of forty thousand costs
    /// three files' worth of work.
    Result Extract(const std::vector<std::uint32_t> &indices,
                   const ExtractOptions &options,
                   const ProgressHandler &progress,
                   const PasswordProvider &password,
                   const OverwriteHandler &overwrite,
                   ExtractOutcome &outcome);

    /// Opens entry `index` as an archive in its own right, reading it
    /// straight out of this one -- no temporary file.
    ///
    /// Only works where the handler can hand out a seekable stream for an
    /// entry (`IInArchiveGetStream`): tar, iso, dmg, cpio, ar and a few more.
    /// Compressed formats such as 7z, zip or gzip cannot, and answer
    /// Status::unsupported; the caller extracts the entry instead.
    ///
    /// The result reads through this archive's stream, so it must not outlive
    /// it and must not be used from another thread at the same time.
    std::unique_ptr<Archive> OpenEntry(std::uint32_t index,
                                       const PasswordProvider &password,
                                       const OpenProgressHandler &progress,
                                       Result &result);

    // Rewriting -- Delete, Rename and Add -- lives in SZKUpdateCore.hpp,
    // with the rest of the writing. They need this class's engine objects,
    // hence the friendship.

    /// Decodes and verifies without writing anything.
    Result Test(const std::vector<std::uint32_t> &indices,
                const ProgressHandler &progress,
                const PasswordProvider &password,
                ExtractOutcome &outcome,
                std::uint32_t threadLimit = 0);

    /// Whether `password` opens the entries that are encrypted, found out by
    /// decoding the cheapest of them. Ok when nothing here can tell.
    ///
    /// For writing: the engine encrypts new entries with whatever it is given,
    /// and one mistyped password makes an archive no single password opens.
    Result CheckPassword(const std::string &password, const ProgressHandler &progress);

private:
    friend struct Rewriter;
    class Impl;
    explicit Archive(std::unique_ptr<Impl> impl);

    /// Reads the archive-level facts and the entry list once the link is open.
    static std::unique_ptr<Archive> Finish(std::unique_ptr<Impl> impl,
                                           bool headerEncrypted,
                                           const OpenProgressHandler &progress,
                                           Result &result);

    std::unique_ptr<Impl> impl_;
    ArchiveInfo info_;
    std::vector<EntryInfo> entries_;
};

}  // namespace szk

#endif /* SZKArchiveCore_hpp */
