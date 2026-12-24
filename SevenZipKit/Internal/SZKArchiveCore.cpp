//
//  SZKArchiveCore.cpp
//  SevenZipKit
//
//  Opening archives, and the COM callbacks that opening needs.
//

#include "SZKArchiveCore.hpp"

#include <algorithm>

#include "Common/MyWindows.h"

#include "Common/MyCom.h"
#include "Common/StringConvert.h"
#include "Common/Wildcard.h"
#include "Windows/FileDir.h"
#include "Windows/FileName.h"
#include "Windows/PropVariant.h"
#include "Windows/PropVariantConv.h"
#include "7zip/Archive/IArchive.h"
#include "7zip/UI/Common/ArchiveExtractCallback.h"
#include "7zip/UI/Common/ArchiveOpenCallback.h"
#include "7zip/UI/Common/LoadCodecs.h"
#include "7zip/UI/Common/OpenArchive.h"
#include "7zip/UI/Common/Property.h"

#include <cstdio>
#include <cstring>
#include <string_view>
#include <unordered_map>

#include <cerrno>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

#include "Common/ComTry.h"

#include "SZKArchiveImpl.hpp"
#include "SZKHashInternal.hpp"
#include "SZKEngineCoreInternal.hpp"
#include "SZKStatus.hpp"

namespace szk {
namespace {

// ---------------------------------------------------------------------------
// PROPVARIANT readers
// ---------------------------------------------------------------------------

using NWindows::NCOM::CPropVariant;

bool ReadBool(IInArchive *archive, UInt32 index, PROPID propID, bool &value)
{
    CPropVariant prop;
    if (archive->GetProperty(index, propID, &prop) != S_OK || prop.vt != VT_BOOL) {
        return false;
    }
    value = (prop.boolVal != VARIANT_FALSE);
    return true;
}

bool ReadUInt64(IInArchive *archive, UInt32 index, PROPID propID, std::uint64_t &value)
{
    CPropVariant prop;
    if (archive->GetProperty(index, propID, &prop) != S_OK) {
        return false;
    }
    UInt64 converted = 0;
    if (!ConvertPropVariantToUInt64(prop, converted)) {
        return false;
    }
    value = converted;
    return true;
}

bool ReadUInt32(IInArchive *archive, UInt32 index, PROPID propID, std::uint32_t &value)
{
    CPropVariant prop;
    if (archive->GetProperty(index, propID, &prop) != S_OK || prop.vt != VT_UI4) {
        return false;
    }
    value = prop.ulVal;
    return true;
}

/// FILETIME counts 100 ns ticks from 1601-01-01; we answer in nanoseconds from
/// 1970-01-01, which is what Foundation wants.
constexpr std::int64_t kTicksBetween1601And1970 = 116444736000000000LL;

bool FileTimeToUnixNanoseconds(const FILETIME &time, std::int64_t &nanoseconds)
{
    const std::uint64_t ticks =
        (static_cast<std::uint64_t>(time.dwHighDateTime) << 32) | time.dwLowDateTime;
    if (ticks == 0) {
        return false;  // 7-Zip uses an all-zero FILETIME for "not set".
    }
    // Any 64 bits can be in the archive. A date that nanoseconds cannot reach
    // -- before 1677 or after 2262 -- counts as not set.
    std::int64_t since1970 = 0;
    return !__builtin_sub_overflow(ticks, kTicksBetween1601And1970, &since1970)
        && !__builtin_mul_overflow(since1970, 100, &nanoseconds);
}

bool ReadTime(IInArchive *archive, UInt32 index, PROPID propID, std::int64_t &nanoseconds)
{
    CPropVariant prop;
    if (archive->GetProperty(index, propID, &prop) != S_OK || prop.vt != VT_FILETIME) {
        return false;
    }
    return FileTimeToUnixNanoseconds(prop.filetime, nanoseconds);
}

/// Maps a per-entry extraction result. `kDataError` on an encrypted entry is
/// how 7-Zip says "wrong password": with the data itself encrypted it cannot
/// distinguish a bad key from corruption, so the encrypted flag is the signal.
/// See IsPasswordOrDamage and SettlePasswordFailures for when it is damage.
Status StatusFromOperationResult(Int32 opRes, bool encrypted)
{
    namespace Op = NArchive::NExtract::NOperationResult;
    switch (opRes) {
        case Op::kOK:                    return Status::ok;
        case Op::kUnsupportedMethod:     return Status::unsupported;
        case Op::kDataError:             return encrypted ? Status::passwordWrong : Status::damaged;
        case Op::kCRCError:              return encrypted ? Status::passwordWrong : Status::damaged;
        case Op::kUnavailable:
        case Op::kUnexpectedEnd:
        case Op::kDataAfterEnd:
        case Op::kIsNotArc:
        case Op::kHeadersError:          return Status::damaged;
        case Op::kWrongPassword:         return Status::passwordWrong;
        default:                         return Status::failed;
    }
}

/// Whether this result leaves it open which of the two it was. A handler that
/// can check the password first says kWrongPassword, which does not.
bool IsPasswordOrDamage(Int32 opRes, bool encrypted)
{
    namespace Op = NArchive::NExtract::NOperationResult;
    return encrypted && (opRes == Op::kDataError || opRes == Op::kCRCError);
}

const char *DescribeOperationResult(Int32 opRes)
{
    namespace Op = NArchive::NExtract::NOperationResult;
    switch (opRes) {
        case Op::kOK:                return "";
        case Op::kUnsupportedMethod: return "unsupported compression method";
        case Op::kDataError:         return "data error";
        case Op::kCRCError:          return "checksum mismatch";
        case Op::kUnavailable:       return "data unavailable";
        case Op::kUnexpectedEnd:     return "unexpected end of archive";
        case Op::kDataAfterEnd:      return "unexpected data after the end of the archive";
        case Op::kIsNotArc:          return "not an archive";
        case Op::kHeadersError:      return "damaged headers";
        case Op::kWrongPassword:     return "wrong password";
        default:                     return "extraction failed";
    }
}

void ReadText(IInArchive *archive, UInt32 index, PROPID propID, Text &out)
{
    out.clear();
    CPropVariant prop;
    if (archive->GetProperty(index, propID, &prop) != S_OK || prop.vt != VT_BSTR
        || !prop.bstrVal) {
        return;
    }
    AssignTextFromBSTR(out, prop.bstrVal);
}

/// Half of physical memory: generous for any honest archive, well short of
/// what gets a process jetsam'd.
std::uint64_t DefaultMemoryLimit()
{
    std::uint64_t physical = 0;
    size_t size = sizeof(physical);
    if (sysctlbyname("hw.memsize", &physical, &size, nullptr, 0) != 0 || physical == 0) {
        return 4ULL << 30;
    }
    return physical / 2;
}

}  // namespace

// ---------------------------------------------------------------------------
// Mapping engine results onto our vocabulary
// ---------------------------------------------------------------------------

Result ResultFromHRESULT(HRESULT hr, bool passwordWasAsked, bool passwordWasSupplied,
                         bool passwordUnavailable)
{
    Result result;
    if (hr == S_OK) {
        return result;
    }

    if (hr == E_ABORT) {
        // We abort for two different reasons, and callers need to tell them
        // apart: nobody could supply a password, versus somebody declined to.
        result.status = passwordUnavailable ? Status::passwordRequired : Status::cancelled;
        return result;
    }

    // 7-Zip reports a bad password the same way it reports corrupt data,
    // because with an encrypted header it genuinely cannot tell the two apart.
    // What it *can* tell us is whether a password was involved at all.
    if (hr == S_FALSE || hr == E_FAIL) {
        if (passwordWasAsked) {
            result.status = passwordWasSupplied ? Status::passwordWrong
                                                : Status::passwordRequired;
            return result;
        }
        result.status = (hr == S_FALSE) ? Status::notAnArchive : Status::damaged;
        return result;
    }

    if (hr == E_NOTIMPL) {
        result.status = Status::unsupported;
        return result;
    }
    if (hr == E_INVALIDARG) {
        // The handler refused the job as specified. In practice this is
        // almost always a single-stream format -- gzip, bzip2, xz -- being
        // handed more than one file.
        result.status = Status::unsupported;
        result.message = "the format rejected these options";
        return result;
    }
    if (hr == E_OUTOFMEMORY) {
        result.status = Status::failed;
        result.message = "out of memory";
        return result;
    }
    // Off Windows the engine wraps errno in a facility of its own, and all of
    // those are about a file it could not open, read or write.
    constexpr unsigned kErrnoFacility = 0x800;
    if (((static_cast<unsigned>(hr) >> 16) & 0x1FFF) == kErrnoFacility) {
        const int code = static_cast<int>(static_cast<unsigned>(hr) & 0xFFFF);
        switch (code) {
            case ENOSPC:
            case EDQUOT: result.status = Status::diskFull; break;
            case ENOENT: result.status = Status::missing; break;
            default:     result.status = Status::unreadable; break;
        }
        result.message = std::strerror(code);
        return result;
    }

    result.status = Status::failed;
    char buffer[32];
    std::snprintf(buffer, sizeof(buffer), "engine error 0x%08X", static_cast<unsigned>(hr));
    result.message = buffer;
    return result;
}

namespace {

// ---------------------------------------------------------------------------
// Open callback
// ---------------------------------------------------------------------------

/// Bridges 7-Zip's open-time callbacks to our std::function handlers.
///
/// IOpenCallbackUI is a plain virtual interface, not a COM one: CArchiveLink
/// wraps it in its own COpenCallbackImp, which is what handles multi-volume
/// sets and hands the password down.
class COpenCallback Z7_final: public IOpenCallbackUI {
public:
    COpenCallback(const PasswordProvider &password, const OpenProgressHandler &progress)
        : password_(password), progress_(progress) {}

    bool PasswordWasAsked = false;
    bool PasswordWasSupplied = false;
    /// Asked for a password with no provider wired up at all.
    bool PasswordUnavailable = false;

    HRESULT Open_CheckBreak() override
    {
        // The handler doubles as the cancel check, and handlers call this far
        // more often than SetCompleted: a header scan can run for seconds
        // without reporting any bytes, and cancel must not wait for it.
        if (!cancelled_ && progress_ && !progress_(completedFiles_, completedBytes_)) {
            cancelled_ = true;
        }
        return cancelled_ ? E_ABORT : S_OK;
    }

    HRESULT Open_SetTotal(const UInt64 *files, const UInt64 *bytes) override
    {
        UNUSED_VAR(files) UNUSED_VAR(bytes)
        return Open_CheckBreak();
    }

    HRESULT Open_SetCompleted(const UInt64 *files, const UInt64 *bytes) override
    {
        if (files) { completedFiles_ = *files; }
        if (bytes) { completedBytes_ = *bytes; }
        return Open_CheckBreak();
    }

    HRESULT Open_Finished() override { return S_OK; }

    HRESULT Open_CryptoGetTextPassword(BSTR *password) override
    {
        PasswordWasAsked = true;
        if (!password_) {
            PasswordUnavailable = true;
            return E_ABORT;
        }
        std::string supplied;
        if (!password_(supplied)) {
            cancelled_ = true;
            return E_ABORT;
        }
        PasswordWasSupplied = true;
        Wipe(Supplied);
        Supplied = supplied;
        return PasswordToBstr(supplied, password);
    }

    ~COpenCallback() { Wipe(Supplied); }

    /// The last password handed over; the right one once opening succeeds.
    std::string Supplied;

private:
    const PasswordProvider &password_;
    const OpenProgressHandler &progress_;
    std::uint64_t completedFiles_ = 0;
    std::uint64_t completedBytes_ = 0;
    bool cancelled_ = false;
};

/// Opens `filePath`, or `stream` under that name when there is one, letting
/// the engine work out the format.
HRESULT OpenLink(CArchiveLink &link, CCodecs *codecs, const UString &filePath, IInStream *stream,
                 COpenCallback &callback)
{
    const CObjectVector<COpenType> types;   // empty: let the engine sniff the format
    const CIntVector excludedFormats;
    // COpenOptions leaves `props` uninitialised -- its constructor sets every
    // other pointer to NULL but not this one, and every upstream caller
    // assigns it. Reading it unset is a crash inside Open, not a null check.
    const CObjectVector<CProperty> noProperties;

    COpenOptions options;
    options.props = &noProperties;
    options.codecs = codecs;
    options.types = &types;
    options.excludedFormats = &excludedFormats;
    options.stdInMode = false;
    options.stream = stream;
    options.filePath = filePath;
    return link.Open_Strict(options, &callback);
}

}  // namespace

// ---------------------------------------------------------------------------
// Archive
// ---------------------------------------------------------------------------

Archive::Archive(std::unique_ptr<Impl> impl) : impl_(std::move(impl)) {}

Archive::~Archive() = default;

std::unique_ptr<Archive> Archive::Open(const std::string &path,
                                       const PasswordProvider &password,
                                       const OpenProgressHandler &progress,
                                       Result &result)
{
    CCodecs *codecs = SharedCodecs();
    if (!codecs) {
        result.status = Status::failed;
        result.message = "the engine failed to start";
        return nullptr;
    }

    auto impl = std::make_unique<Impl>();
    COpenCallback callback (password, progress);

    const HRESULT hr = OpenLink(impl->link, codecs, GetUnicodeString(path.c_str(), CP_UTF8), nullptr, callback);
    if (hr != S_OK) {
        result = ResultFromHRESULT(hr, callback.PasswordWasAsked, callback.PasswordWasSupplied,
                                   callback.PasswordUnavailable);
        return nullptr;
    }
    if (callback.PasswordWasAsked && callback.PasswordWasSupplied) {
        impl->provenPassword = callback.Supplied;
    }
    return Finish(std::move(impl),
                  callback.PasswordWasAsked && callback.PasswordWasSupplied, progress, result);
}

Result Archive::ReadPreviewListing(const std::string &path,
                                   std::uint32_t maximumSorted,
                                   std::uint32_t maximumRows,
                                   const PasswordProvider &password,
                                   const OpenProgressHandler &progress,
                                   PreviewListing &listing)
{
    listing = PreviewListing{};

    CCodecs *codecs = SharedCodecs();
    if (!codecs) {
        Result result;
        result.status = Status::failed;
        result.message = "the engine failed to start";
        return result;
    }

    auto impl = std::make_unique<Impl>();
    COpenCallback callback(password, progress);

    const HRESULT hr = OpenLink(impl->link, codecs, GetUnicodeString(path.c_str(), CP_UTF8), nullptr, callback);
    if (hr != S_OK) {
        return ResultFromHRESULT(hr, callback.PasswordWasAsked, callback.PasswordWasSupplied,
                                 callback.PasswordUnavailable);
    }

    const CArc *arc = impl->link.GetArc();
    IInArchive *inArchive = arc->Archive;

    if (arc->FormatIndex >= 0) {
        listing.formatName = TextFromUString(codecs->Formats[(unsigned)arc->FormatIndex].Name);
    }
    listing.hasPhysicalSize = arc->PhySize_Defined;
    listing.physicalSize = arc->PhySize;

    UInt32 count = 0;
    if (inArchive->GetNumberOfItems(&count) != S_OK) {
        Result result;
        result.status = Status::damaged;
        result.message = "the archive would not report its contents";
        return result;
    }
    listing.entryCount = count;

    const bool sorted = count <= maximumSorted;
    const std::uint32_t materialized = sorted ? count : std::min(count, maximumRows);
    // Not trusted further than Finish trusts it: `count` is what the header claims.
    listing.entries.reserve(std::min<std::uint32_t>(materialized, 1u << 20));

    UString itemPath;
    for (UInt32 i = 0; i < count; i++) {
        if (progress && (i & 0xFFF) == 0 && !progress(i, count)) {
            Result result;
            result.status = Status::cancelled;
            return result;
        }

        bool isDirectory = false;
        bool isEncrypted = false;
        ReadBool(inArchive, i, kpidIsDir, isDirectory);
        ReadBool(inArchive, i, kpidEncrypted, isEncrypted);
        if (isEncrypted) {
            listing.hasEncrypted = true;
        }
        std::uint64_t size = 0;
        const bool hasSize = ReadUInt64(inArchive, i, kpidSize, size);
        if (!isDirectory) {
            listing.fileCount++;
            if (hasSize) {
                if (UINT64_MAX - listing.totalBytes < size) {
                    listing.totalBytes = UINT64_MAX;
                } else {
                    listing.totalBytes += size;
                }
            }
        }

        if (i < materialized) {
            EntryInfo entry;
            entry.index = i;
            if (arc->GetItem_Path(i, itemPath) == S_OK) {
                entry.path = TextFromUString(itemPath);
            }
            entry.isDirectory = isDirectory;
            entry.isEncrypted = isEncrypted;
            entry.hasSize = hasSize;
            entry.size = size;
            entry.hasModified = ReadTime(inArchive, i, kpidMTime, entry.modified);
            listing.entries.push_back(std::move(entry));
        }
    }

    return Result{};
}

std::unique_ptr<Archive> Archive::OpenEntry(std::uint32_t index,
                                            const PasswordProvider &password,
                                            const OpenProgressHandler &progress,
                                            Result &result)
{
    CCodecs *codecs = SharedCodecs();
    const CArc *arc = impl_->link.GetArc();
    if (!codecs || !arc || index >= entries_.size()) {
        result.status = Status::failed;
        result.message = "no such entry";
        return nullptr;
    }

    // The same three steps CArchiveLink::Open takes for a kpidMainSubfile, but
    // for an entry of our choosing. Each can fail for a perfectly ordinary
    // reason -- the handler has no GetStream, or its stream only reads
    // forwards -- and every one of them means "extract it instead".
    CMyComPtr<IInArchiveGetStream> getStream;
    if (arc->Archive->QueryInterface(IID_IInArchiveGetStream, (void **)&getStream) != S_OK
        || !getStream) {
        result.status = Status::unsupported;
        result.message = "this format cannot open an entry in place";
        return nullptr;
    }
    CMyComPtr<ISequentialInStream> sequential;
    if (getStream->GetStream(index, &sequential) != S_OK || !sequential) {
        result.status = Status::unsupported;
        result.message = "this entry cannot be opened in place";
        return nullptr;
    }
    CMyComPtr<IInStream> stream;
    if (sequential.QueryInterface(IID_IInStream, &stream) != S_OK || !stream) {
        result.status = Status::unsupported;
        result.message = "this entry can only be read from start to end";
        return nullptr;
    }

    UString itemPath;
    arc->GetItem_Path(index, itemPath);

    auto impl = std::make_unique<Impl>();
    COpenCallback callback (password, progress);

    const HRESULT hr = OpenLink(impl->link, codecs, itemPath, stream, callback);
    if (hr != S_OK) {
        result = ResultFromHRESULT(hr, callback.PasswordWasAsked, callback.PasswordWasSupplied,
                                   callback.PasswordUnavailable);
        return nullptr;
    }
    if (callback.PasswordWasAsked && callback.PasswordWasSupplied) {
        impl->provenPassword = callback.Supplied;
    }
    return Finish(std::move(impl),
                  callback.PasswordWasAsked && callback.PasswordWasSupplied, progress, result);
}

std::unique_ptr<Archive> Archive::Finish(std::unique_ptr<Impl> impl, bool headerEncrypted,
                                         const OpenProgressHandler &progress, Result &result)
{
    CCodecs *codecs = SharedCodecs();
    std::unique_ptr<Archive> archive (new Archive(std::move(impl)));
    const CArc *arc = archive->impl_->link.GetArc();
    IInArchive *inArchive = arc->Archive;

    // --- archive-level facts
    ArchiveInfo &info = archive->info_;
    if (arc->FormatIndex >= 0) {
        info.formatIndex = static_cast<std::uint32_t>(arc->FormatIndex);
        info.formatName = TextFromUString(codecs->Formats[(unsigned)arc->FormatIndex].Name);
    }
    info.hasPhysicalSize = arc->PhySize_Defined;
    info.physicalSize = arc->PhySize;
    info.readOnly = arc->IsReadOnly;
    info.headerEncrypted = headerEncrypted;
    // VolumePaths holds the *additional* volumes the engine opened; the one we
    // were handed is not in it (upstream comments its Add out). So a plain
    // archive gives an empty list, and a 4-part set gives three.
    const CArchiveLink &link = archive->impl_->link;
    info.volumeCount = link.VolumePaths.Size() + 1;
    FOR_VECTOR (v, link.VolumePaths) {
        info.volumePaths.push_back(TextFromUString(link.VolumePaths[v]));
    }

    // --- entries
    UInt32 count = 0;
    if (inArchive->GetNumberOfItems(&count) != S_OK) {
        result.status = Status::damaged;
        result.message = "the archive would not report its contents";
        return nullptr;
    }

    // `count` comes straight from the archive's header: a crafted one can claim
    // four billion entries, and reserving for them all is a bad_alloc (or a
    // multi-gigabyte allocation) before the first entry is read. Grow on demand
    // past a sane head start instead.
    constexpr UInt32 kMaxReserve = 1u << 20;
    archive->entries_.reserve(std::min(count, kMaxReserve));
    UString itemPath;
    for (UInt32 i = 0; i < count; i++) {
        if (progress && (i & 0xFFF) == 0 && !progress(i, count)) {
            result.status = Status::cancelled;
            return nullptr;
        }
        EntryInfo entry;
        entry.index = i;

        if (arc->GetItem_Path(i, itemPath) == S_OK) {
            entry.path = TextFromUString(itemPath);
        }

        ReadBool(inArchive, i, kpidIsDir, entry.isDirectory);
        ReadBool(inArchive, i, kpidEncrypted, entry.isEncrypted);

        entry.hasSize = ReadUInt64(inArchive, i, kpidSize, entry.size);
        entry.hasPackedSize = ReadUInt64(inArchive, i, kpidPackSize, entry.packedSize);
        entry.hasCRC = ReadUInt32(inArchive, i, kpidCRC, entry.crc);
        entry.hasModified = ReadTime(inArchive, i, kpidMTime, entry.modified);
        // Creation and access times are not read: nothing in the app shows
        // them, and each is a COM query per entry on open.
        entry.hasAttributes = ReadUInt32(inArchive, i, kpidAttrib, entry.attributes);
        ReadText(inArchive, i, kpidMethod, entry.method);

        // 7-Zip stows the POSIX mode in the top 16 bits of the Windows
        // attribute word, flagged by FILE_ATTRIBUTE_UNIX_EXTENSION. That is
        // where the symlink bit lives on archives written by Unix tools.
        if (entry.hasAttributes && (entry.attributes & FILE_ATTRIBUTE_UNIX_EXTENSION) != 0) {
            entry.hasPosixMode = true;
            entry.posixMode = entry.attributes >> 16;
            entry.isSymbolicLink = ((entry.posixMode & 0xF000) == 0xA000);  // S_IFLNK
        } else if (entry.hasAttributes) {
            entry.isSymbolicLink =
                (entry.attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
        }

        archive->entries_.push_back(std::move(entry));
    }

    return archive;
}

void Archive::ReleaseEntryStorage()
{
    for (EntryInfo &entry : entries_) {
        Text().swap(entry.path);
        Text().swap(entry.method);
    }
}

// ---------------------------------------------------------------------------
// Extraction callback
// ---------------------------------------------------------------------------

namespace {

/// What the callback needs to know about the entry it is told about by name.
struct SelectedEntry {
    std::uint64_t size = 0;
    std::uint32_t index = 0;
};

/// By archive-relative path bytes (UTF-32LE on disk, matching wchar_t).
using SelectedByPath = std::unordered_map<std::string_view, SelectedEntry>;

std::string_view ViewOfText(const Text &text)
{
    if (text.empty()) {
        return {};
    }
    return std::string_view(reinterpret_cast<const char *>(text.data()), text.size());
}

/// Bridges CArchiveExtractCallback's questions to our std::function handlers.
///
/// CArchiveExtractCallback (3242 lines of upstream) does the actual work:
/// building output paths, applying attributes and timestamps, restoring
/// symlinks and hard links. This object only answers it.
class CExtractCallback Z7_final:
    public IFolderArchiveExtractCallback,
    public IFolderArchiveExtractCallback2,
    public ICryptoGetTextPassword,
    public CMyUnknownImp
{
    Z7_COM_QI_BEGIN2(IFolderArchiveExtractCallback)
    Z7_COM_QI_ENTRY(IFolderArchiveExtractCallback2)
    Z7_COM_QI_ENTRY(ICryptoGetTextPassword)
    Z7_COM_QI_END
    Z7_COM_ADDREF_RELEASE

    Z7_IFACE_COM7_IMP(IProgress)
    Z7_IFACE_COM7_IMP(IFolderArchiveExtractCallback)
    Z7_IFACE_COM7_IMP(IFolderArchiveExtractCallback2)
    Z7_IFACE_COM7_IMP(ICryptoGetTextPassword)

public:
    CExtractCallback(const ProgressHandler &progress,
                     const PasswordProvider &password,
                     const OverwriteHandler &overwrite,
                     const SelectedByPath &selectedByPath,
                     ExtractOutcome &outcome,
                     std::uint64_t archiveSize)
        : progress_(progress), password_(password), overwrite_(overwrite),
          selectedByPath_(selectedByPath), outcome_(outcome)
    {
        state_.archiveSize = archiveSize;
    }

    ~CExtractCallback() { Wipe(Supplied); }

    bool Cancelled = false;
    bool PasswordWasAsked = false;
    bool PasswordWasSupplied = false;
    bool PasswordUnavailable = false;
    /// The last password handed over, and whether an encrypted entry with
    /// something in it then decoded and passed its check.
    std::string Supplied;
    bool PasswordProven = false;

    /// Records a link that was left out because it leads outside.
    HRESULT RefuseLink(const UString &path, const UString &target)
    {
        EntryFailure failure;
        failure.path = TextFromUString(path);
        failure.status = Status::unsafeLink;
        failure.message = "leads outside the destination: ";
        failure.message += UnicodeStringToMultiByte(target, CP_UTF8).Ptr();
        outcome_.failures.push_back(std::move(failure));
        return CheckBreak();
    }

    /// Delivers the final snapshot once the engine has finished its callbacks.
    HRESULT Finish()
    {
        if (Cancelled) {
            return S_OK;
        }
        if (PollControl() != S_OK) {
            return E_ABORT;
        }
        if (state_.totalBytes == 0) {
            state_.archiveBytesRead = std::min(state_.completedBytes, state_.archiveSize);
        }
        if (!progress_.report(state_, true)) {
            Cancelled = true;
            return E_ABORT;
        }
        return S_OK;
    }

private:
    HRESULT CheckBreak() const { return Cancelled ? E_ABORT : S_OK; }

    /// Lightweight cancel/pause/QoS check, run at every engine checkpoint.
    HRESULT PollControl()
    {
        if (Cancelled) {
            return E_ABORT;
        }
        if (!progress_.check()) {
            Cancelled = true;
            return E_ABORT;
        }
        return S_OK;
    }

    /// Reports the current state, letting the handler cancel.
    HRESULT Report()
    {
        if (PollControl() != S_OK) {
            return E_ABORT;
        }
        // A handler that can't total its output -- gzip learns its sizes
        // only by decoding to the end -- never calls SetTotal, and counts
        // progress in bytes read from the archive instead (CLocalProgress
        // with inSizeIsMain). The archive's file size is then the total.
        // Reading the file position instead would need our own stream in
        // place of the link's, and that breaks opening split volumes.
        if (state_.totalBytes == 0) {
            state_.archiveBytesRead = std::min(state_.completedBytes, state_.archiveSize);
        }
        if (!progress_.report(state_)) {
            Cancelled = true;
            return E_ABORT;
        }
        return S_OK;
    }

    const ProgressHandler &progress_;
    const PasswordProvider &password_;
    const OverwriteHandler &overwrite_;
    const SelectedByPath &selectedByPath_;
    ExtractOutcome &outcome_;

    Progress state_;
    /// NAskMode for the entry in flight. kSkip marks an entry the engine is
    /// only decoding on the way to one we asked for.
    Int32 askMode_ = NArchive::NExtract::NAskMode::kExtract;
    /// Sticky answers from "…to all" decisions.
    bool overwriteAll_ = false;
    bool skipAll_ = false;
};

Z7_COM7F_IMF(CExtractCallback::SetTotal(UInt64 total))
{
    COM_TRY_BEGIN
    state_.totalBytes = total;
    return Report();
    COM_TRY_END
}

Z7_COM7F_IMF(CExtractCallback::SetCompleted(const UInt64 *completeValue))
{
    COM_TRY_BEGIN
    if (completeValue) {
        state_.completedBytes = *completeValue;
    }
    return Report();
    COM_TRY_END
}

Z7_COM7F_IMF(CExtractCallback::AskOverwrite(
    const wchar_t *existName, const FILETIME *existTime, const UInt64 *existSize,
    const wchar_t *newName, const FILETIME *newTime, const UInt64 *newSize,
    Int32 *answer))
{
    COM_TRY_BEGIN
    RINOK(CheckBreak())

    if (overwriteAll_) { *answer = NOverwriteAnswer::kYes; return S_OK; }
    if (skipAll_)      { *answer = NOverwriteAnswer::kNo;  return S_OK; }

    if (!overwrite_) {
        // No handler wired up and the policy still said ask: the safe reading
        // of "ask" with nobody to ask is "do not destroy anything".
        *answer = NOverwriteAnswer::kNo;
        return S_OK;
    }

    OverwriteRequest request;
    AssignTextFromWide(request.existingPath, existName);
    AssignTextFromWide(request.incomingPath, newName);
    if (existSize) { request.hasExistingSize = true; request.existingSize = *existSize; }
    if (newSize)   { request.hasIncomingSize = true; request.incomingSize = *newSize; }
    if (existTime) {
        request.hasExistingModified = FileTimeToUnixNanoseconds(*existTime, request.existingModified);
    }
    if (newTime) {
        request.hasIncomingModified = FileTimeToUnixNanoseconds(*newTime, request.incomingModified);
    }

    switch (overwrite_(request)) {
        case OverwriteDecision::overwrite:    *answer = NOverwriteAnswer::kYes; break;
        case OverwriteDecision::overwriteAll: overwriteAll_ = true;
                                              *answer = NOverwriteAnswer::kYes; break;
        case OverwriteDecision::skip:         *answer = NOverwriteAnswer::kNo; break;
        case OverwriteDecision::skipAll:      skipAll_ = true;
                                              *answer = NOverwriteAnswer::kNo; break;
        case OverwriteDecision::autoRename:   *answer = NOverwriteAnswer::kAutoRename; break;
        case OverwriteDecision::cancel:
            Cancelled = true;
            return E_ABORT;
    }
    return S_OK;
    COM_TRY_END
}

Z7_COM7F_IMF(CExtractCallback::PrepareOperation(const wchar_t *name, Int32 isFolder,
                                                Int32 askExtractMode, const UInt64 *position))
{
    COM_TRY_BEGIN
    UNUSED_VAR(position)
    askMode_ = askExtractMode;
    if (name) {
        AssignTextFromWide(state_.currentPath, name);
    } else {
        state_.currentPath.clear();
    }
    state_.currentIsDirectory = (isFolder != 0);
    // Solid blocks walk the entries nobody asked for one by one. They send no
    // snapshot, but the path is kept: in a damaged block they fail too, and
    // the failure is reported under it.
    return askExtractMode == NArchive::NExtract::NAskMode::kSkip ? PollControl() : Report();
    COM_TRY_END
}

Z7_COM7F_IMF(CExtractCallback::MessageError(const wchar_t *message))
{
    COM_TRY_BEGIN
    // These are filesystem-level problems -- could not create a folder, could
    // not open an output file. The engine reports them here and still returns
    // kOK from SetOperationResult, because the *decoding* worked; so this is
    // the only place they surface. The message names the path it is about, so
    // we do not attach the entry we happen to be on.
    EntryFailure failure;
    failure.status = Status::unreadable;
    if (message) {
        failure.message = UnicodeStringToMultiByte(UString(message), CP_UTF8).Ptr();
    }
    // The engine has only the sentence to say which kind it was.
    if (failure.message.starts_with("Dangerous link")) {
        failure.status = Status::unsafeLink;
    } else if (failure.message.find(std::strerror(ENOSPC)) != std::string::npos) {
        failure.status = Status::diskFull;
    }
    outcome_.failures.push_back(std::move(failure));
    return CheckBreak();
    COM_TRY_END
}

Z7_COM7F_IMF(CExtractCallback::SetOperationResult(Int32 opRes, Int32 encrypted))
{
    COM_TRY_BEGIN
    return ReportExtractResult(opRes, encrypted, nullptr);
    COM_TRY_END
}

Z7_COM7F_IMF(CExtractCallback::ReportExtractResult(Int32 opRes, Int32 encrypted,
                                                   const wchar_t *name))
{
    COM_TRY_BEGIN
    if (opRes == NArchive::NExtract::NOperationResult::kOK) {
        // Count only what was really written. In a solid archive the engine
        // walks every entry of a block to reach the ones that were asked for
        // and reports kOK for those too, flagged kSkip -- which is also why
        // CArchiveExtractCallback's own NumFiles overcounts a partial extract.
        if (askMode_ != NArchive::NExtract::NAskMode::kSkip) {
            if (state_.currentIsDirectory) {
                outcome_.folders++;
            } else {
                outcome_.files++;
                const auto found = selectedByPath_.find(ViewOfText(state_.currentPath));
                if (found != selectedByPath_.end()) {
                    outcome_.bytes += found->second.size;
                    // An empty entry decodes under any password.
                    if (encrypted != 0 && found->second.size > 0) {
                        PasswordProven = true;
                    }
                }
            }
        }
        return CheckBreak();
    }

    EntryFailure failure;
    if (name) {
        AssignTextFromWide(failure.path, name);
    } else {
        failure.path = state_.currentPath;
    }
    failure.status = StatusFromOperationResult(opRes, encrypted != 0);
    failure.message = DescribeOperationResult(opRes);
    failure.passwordOrDamage = IsPasswordOrDamage(opRes, encrypted != 0);
    outcome_.failures.push_back(std::move(failure));
    return CheckBreak();
    COM_TRY_END
}

Z7_COM7F_IMF(CExtractCallback::CryptoGetTextPassword(BSTR *password))
{
    COM_TRY_BEGIN
    PasswordWasAsked = true;
    if (!password_) {
        PasswordUnavailable = true;
        return E_ABORT;
    }
    std::string supplied;
    if (!password_(supplied)) {
        Cancelled = true;
        return E_ABORT;
    }
    PasswordWasSupplied = true;
    Wipe(Supplied);
    Supplied = supplied;
    return PasswordToBstr(supplied, password);
    COM_TRY_END
}

}  // namespace

// ---------------------------------------------------------------------------
// What CArchiveExtractCallback keeps to itself
// ---------------------------------------------------------------------------

namespace {

/// Upstream is never patched, and two jobs below need members it keeps
/// private. An explicit instantiation may name a private member; that is all
/// this is. Should upstream rename one, this stops compiling rather than
/// misbehaving.
template <typename Tag, typename Tag::Member Pointer>
struct PrivateMember {
    friend typename Tag::Member MemberPointer(Tag) { return Pointer; }
};

struct OpenFileTag {
    using Member = CMyComPtr<ISequentialOutStream> CArchiveExtractCallback::*;
    friend Member MemberPointer(OpenFileTag);
};
struct DiskPathTag {
    using Member = FString CArchiveExtractCallback::*;
    friend Member MemberPointer(DiskPathTag);
};
struct PostLinksTag {
    using Member = CObjectVector<CPostLink> CArchiveExtractCallback::*;
    friend Member MemberPointer(PostLinksTag);
};
struct SetPostLinksTag {
    using Member = HRESULT (CArchiveExtractCallback::*)() const;
    friend Member MemberPointer(SetPostLinksTag);
};
struct CloseReparseAndFileTag {
    using Member = HRESULT (CArchiveExtractCallback::*)();
    friend Member MemberPointer(CloseReparseAndFileTag);
};
template struct PrivateMember<OpenFileTag, &CArchiveExtractCallback::_outFileStream>;
template struct PrivateMember<DiskPathTag, &CArchiveExtractCallback::_diskFilePath>;
template struct PrivateMember<PostLinksTag, &CArchiveExtractCallback::_postLinks>;
template struct PrivateMember<SetPostLinksTag, &CArchiveExtractCallback::SetPostLinks>;
template struct PrivateMember<CloseReparseAndFileTag,
                              &CArchiveExtractCallback::CloseReparseAndFile>;

/// The file the extractor still has open, or empty. The engine closes each
/// one as it completes, so one left open has only part of its contents.
/// A cancelled extraction deletes it: guessing the path from the entry's name
/// is not an option, because after an auto-rename that name belongs to a file
/// of the person's own.
FString UnfinishedFile(const CArchiveExtractCallback &extractor)
{
    const CMyComPtr<ISequentialOutStream> &stream = extractor.*MemberPointer(OpenFileTag{});
    return stream ? extractor.*MemberPointer(DiskPathTag{}) : FString();
}

// ---------------------------------------------------------------------------
// Links that stay inside the destination
// ---------------------------------------------------------------------------

/// How many folders deep `path`'s parent folder lies below `root`, following
/// whatever symbolic links are really on the disk; -1 when it is not inside.
///
/// Walks up from the folder comparing identities rather than comparing path
/// strings: names that differ only in case or in Unicode normalisation are the
/// same folder on most Mac volumes, and an archive can use that to hide one
/// link behind another. The walk never looks above `root` for a folder that is
/// inside it, so it also works with a sandbox grant for `root` alone.
int DepthOfParentBelow(const struct stat &root, const FString &path)
{
    FString folder = path;
    const int slash = folder.ReverseFind_PathSepar();
    if (slash < 0) {
        return -1;
    }
    folder.DeleteFrom(static_cast<unsigned>(slash) + 1);

    int fd = ::open(folder, O_SEARCH | O_CLOEXEC);
    int depth = -1;
    struct stat previous = {};
    for (int level = 0; fd >= 0; level++) {
        struct stat current;
        if (::fstat(fd, &current) != 0) {
            break;
        }
        if (current.st_dev == root.st_dev && current.st_ino == root.st_ino) {
            depth = level;
            break;
        }
        // The top of the file system is its own parent.
        if (level > 0 && current.st_dev == previous.st_dev
            && current.st_ino == previous.st_ino) {
            break;
        }
        previous = current;
        const int parent = ::openat(fd, "..", O_SEARCH | O_CLOEXEC);
        ::close(fd);
        fd = parent;
    }
    if (fd >= 0) {
        ::close(fd);
    }
    return depth;
}

/// The number of `..` a relative link target starts with, or -1 when one comes
/// after a named folder, where it could undo a link instead of a folder.
int LeadingParentSteps(const FString &target)
{
    int steps = 0;
    bool named = false;
    const std::string_view text(target.Ptr(), target.Len());
    for (std::size_t start = 0; start <= text.size();) {
        const std::size_t end = std::min(text.find('/', start), text.size());
        const std::string_view part = text.substr(start, end - start);
        if (part == "..") {
            if (named) {
                return -1;
            }
            steps++;
        } else if (!part.empty() && part != ".") {
            named = true;
        }
        start = end + 1;
    }
    return steps;
}

/// Whether creating this link now keeps both it and what it leads to inside
/// `destination`.
///
/// The engine's own check works out where a link leads from the names in the
/// archive. That is wrong once a folder in the link's path is itself a link
/// this archive made: `a -> ../x` moves everything below `a` up a level, and
/// the `..` of the next link then climbs out. So look at the real folder.
/// Every link passing this holds the next extraction into the same folder
/// inside too, since all of them resolve within it.
bool LinkStaysInside(const CPostLink &link, const FString &destination)
{
    struct stat root;
    if (::stat(destination, &root) != 0) {
        return false;
    }
    const int depth = DepthOfParentBelow(root, link.fullProcessedPath_from);
    if (depth < 0) {
        return false;
    }
    const FString target = us2fs(link.LinkInfo.LinkPath);
    const int climbs = LeadingParentSteps(target);
    if (climbs < 0) {
        return false;
    }
    if (link.LinkInfo.Is_AnySymLink() && link.LinkInfo.isRelative) {
        return climbs <= depth;
    }
    // Anything else is a path from the destination. For a hard link, what it
    // names has to be inside as well: it becomes a second name for that file.
    return climbs == 0
        && (link.LinkInfo.Is_AnySymLink()
            || DepthOfParentBelow(root, destination + target) >= 0);
}

/// Finishes an extraction the way CArchiveExtractCallback_Closer does, except
/// that every link is checked against the disk right before it is made.
///
/// Extract() alone does not finish the job. CloseArc() flushes the last file,
/// creates the symbolic and hard links that had to wait until their targets
/// existed, and stamps folder times. Without it symlinks land as empty regular
/// files and folder timestamps are whatever the OS left.
class CheckedCloser {
public:
    CheckedCloser(CArchiveExtractCallback &extractor, CExtractCallback &callback,
                  const FString &destination)
        : extractor_(extractor), callback_(callback), destination_(destination) {}
    CheckedCloser(const CheckedCloser &) = delete;
    CheckedCloser &operator=(const CheckedCloser &) = delete;

    /// If Extract throws, unwinding still closes.
    ~CheckedCloser()
    {
        try {
            Close();
        } catch (...) {
        }
    }

    HRESULT Close()
    {
        if (closed_) {
            return S_OK;
        }
        closed_ = true;
        // Closing the last file can add one more link, so it comes first;
        // CloseArc() finds nothing left to close.
        HRESULT result = (extractor_.*MemberPointer(CloseReparseAndFileTag{}))();
        const HRESULT linked = CreateLinks();
        if (result == S_OK) {
            result = linked;
        }
        const HRESULT finished = extractor_.CloseArc();
        return result == S_OK ? finished : result;
    }

private:
    /// Hands the engine its links one at a time: whether a link is safe
    /// depends on the ones made before it.
    HRESULT CreateLinks()
    {
        CObjectVector<CPostLink> &pending = extractor_.*MemberPointer(PostLinksTag{});
        const CObjectVector<CPostLink> links = pending;
        pending.Clear();
        FOR_VECTOR (i, links) {
            const CPostLink &link = links[i];
            if (!LinkStaysInside(link, destination_)) {
                RINOK(callback_.RefuseLink(link.item_Path, link.LinkInfo.LinkPath))
                continue;
            }
            pending.Add(link);
            const HRESULT made = (extractor_.*MemberPointer(SetPostLinksTag{}))();
            pending.Clear();
            RINOK(made)
        }
        return S_OK;
    }

    CArchiveExtractCallback &extractor_;
    CExtractCallback &callback_;
    const FString destination_;
    bool closed_ = false;
};

}  // namespace

// ---------------------------------------------------------------------------
// Archive::Extract
// ---------------------------------------------------------------------------

Result Archive::Extract(const std::vector<std::uint32_t> &indices,
                        const ExtractOptions &options,
                        const ProgressHandler &progress,
                        const PasswordProvider &password,
                        const OverwriteHandler &overwrite,
                        ExtractOutcome &outcome)
{
    Result result;

    const CArc *arc = impl_->link.GetArc();
    IInArchive *inArchive = arc->Archive;

    // An index past the end is out-of-bounds in the handler, which trusts it.
    for (const std::uint32_t index : indices) {
        if (index >= entries_.size()) {
            result.status = Status::failed;
            result.message = "no such entry";
            return result;
        }
    }
    // Empty means "everything" below, so a destination that is not there must
    // not quietly mean the working directory.
    if (!options.testOnly && options.destinationDirectory.empty()) {
        result.status = Status::failed;
        result.message = "no destination directory";
        return result;
    }

    // Upstream 7-Zip's extractor applies the global `mt` property through
    // ISetProperties before Extract (OpenArchive.cpp / SetProperties()).
    // The 7z, zip, bzip2 and xz handlers honour _numThreads for decoding;
    // zstd, rar, tar and other handlers either ignore `mt` or decode on a
    // single thread, and handlers without ISetProperties expose no
    // per-extract thread control at all. In those cases the limit is
    // accepted and cannot lower their thread count -- there is no public
    // engine hook to force it.
    //
    // Always set the property, even when the limit is 0 (automatic): the
    // handler keeps _numThreads across calls on a reused Archive, so skipping
    // the call after a limited run would leave that cap sticky. Upstream's
    // CCommonMethodProps::SetCommonProperty resets _numThreads to the
    // processor count before calling ParseMtProp2; VT_BOOL TRUE leaves that
    // automatic count in place and clears _numThreads_WasForced.
    CMyComPtr<ISetProperties> setProperties;
    if (inArchive->QueryInterface(IID_ISetProperties, (void **)&setProperties) == S_OK
        && setProperties) {
        const wchar_t *names[] = { L"mt" };
        CPropVariant value;
        if (options.threadLimit > 0) {
            value = static_cast<UInt32>(options.threadLimit);
        } else {
            value = true;
        }
        const HRESULT setHr = setProperties->SetProperties(names, &value, 1);
        if (setHr != S_OK) {
            result = ResultFromHRESULT(setHr, false, false, false);
            return result;
        }
    }

    // Declared before the extractor so it is destroyed after it: the engine
    // keeps a pointer to the hash and may touch it while the extractor winds
    // down.
    CCapturingHash hash;

    // Only a single archive: with a sub-archive in the link (a tar opened
    // inside gzip) progress counts the inner one, not this file.
    const std::uint64_t archiveSize = impl_->link.Arcs.Size() == 1 ? arc->FileSize : 0;
    const auto pollCancelled = [&]() {
        return progress && !progress.check();
    };

    // PrepareOperation reports the archive-relative path, so this is enough
    // to total the bytes we write and to look an entry up again. Entry paths are not retained after boxing,
    // so ask the engine for them again -- only for the selected entries, and
    // reading each path once.
    SelectedByPath selectedByPath;
    std::vector<Text> pathStorage;
    const std::size_t mapCount = indices.empty() ? entries_.size() : indices.size();
    selectedByPath.reserve(mapCount);
    pathStorage.reserve(mapCount);
    UString itemPath;
    const auto addEntry = [&](std::uint32_t index) {
        const EntryInfo &entry = entries_[index];
        if (!entry.hasSize || entry.isDirectory
            || arc->GetItem_Path(index, itemPath) != S_OK) {
            return;
        }
        Text path = TextFromUString(itemPath);
        const SelectedEntry selected {entry.size, index};
        const auto found = selectedByPath.find(ViewOfText(path));
        if (found != selectedByPath.end()) {
            found->second = selected;  // duplicate path: later entry wins, as before
            return;
        }
        pathStorage.push_back(std::move(path));
        selectedByPath.emplace(ViewOfText(pathStorage.back()), selected);
    };
    if (indices.empty()) {
        for (std::size_t i = 0; i < entries_.size(); i++) {
            if ((i & 0xFFF) == 0 && pollCancelled()) {
                result.status = Status::cancelled;
                return result;
            }
            addEntry(static_cast<std::uint32_t>(i));
        }
    } else {
        for (std::size_t n = 0; n < indices.size(); n++) {
            if ((n & 0xFFF) == 0 && pollCancelled()) {
                result.status = Status::cancelled;
                return result;
            }
            addEntry(indices[n]);
        }
    }

    CMyComPtr2_Create<IArchiveExtractCallback, CArchiveExtractCallback> extractor;
    auto *callbackSpec = new CExtractCallback(progress, password, overwrite, selectedByPath, outcome,
                                              archiveSize);
    CMyComPtr<IFolderArchiveExtractCallback> callback (callbackSpec);

    CExtractNtOptions ntOptions;  // defaults already enable symlinks and hard links
    ntOptions.MemLimit = options.memoryLimit != 0 ? options.memoryLimit : DefaultMemoryLimit();
    // 7-Zip's default dangerous-link level (5) rejects relative links with
    // `..` and links whose target traverses another symlink (<= 9). Every
    // macOS .framework bundle uses chained relative symlinks (e.g. Foo ->
    // Versions/Current/Foo where Versions/Current -> A), so the default drops
    // them and reports an error. Level 10 allows relative and chained links
    // and keeps the < 20 guards, which re-root absolute targets under the
    // destination and refuse a target that leaves it by name. Leaving it by
    // way of another link is what CheckedCloser below is for.
    ntOptions.SymLinks_DangerousLevel = 10;

    NExtract::NPathMode::EEnum pathMode = (options.paths == PathPolicy::flatten)
        ? NExtract::NPathMode::kNoPaths
        : NExtract::NPathMode::kFullPaths;

    NExtract::NOverwriteMode::EEnum overwriteMode;
    switch (options.overwrite) {
        case OverwritePolicy::ask:            overwriteMode = NExtract::NOverwriteMode::kAsk; break;
        case OverwritePolicy::overwrite:      overwriteMode = NExtract::NOverwriteMode::kOverwrite; break;
        case OverwritePolicy::skip:           overwriteMode = NExtract::NOverwriteMode::kSkip; break;
        case OverwritePolicy::autoRename:     overwriteMode = NExtract::NOverwriteMode::kRename; break;
        case OverwritePolicy::renameExisting: overwriteMode = NExtract::NOverwriteMode::kRenameExisting; break;
    }

    extractor->InitForMulti(false, pathMode, overwriteMode, NExtract::NZoneIdMode::kNone, false);

    FString destination;
    if (!options.testOnly) {
        destination = us2fs(GetUnicodeString(options.destinationDirectory.c_str(), CP_UTF8));
        NWindows::NFile::NName::NormalizeDirPathPrefix(destination);
        // CArchiveExtractCallback creates the archive's own subfolders but not
        // the directory we point it at; upstream's Extract() does this first.
        if (!destination.IsEmpty() && !NWindows::NFile::NDir::CreateComplexDir(destination)) {
            result.status = Status::unreadable;
            result.message = "could not create the destination directory";
            return result;
        }
    }

    // Paths are archive-relative. Asked to, strip the folders every selected
    // entry shares -- computed from the engine's own split of each path, the
    // same parts CArchiveExtractCallback compares against, so a `./` prefix
    // or a doubled slash cannot make the two disagree. An entry outside the
    // prefix would be an E_FAIL, which by construction there is none of.
    UStringVector removePathParts;
    if (options.relativeToCommonParent && !indices.empty()
        && options.paths == PathPolicy::fullPaths) {
        bool first = true;
        CReadArcItem item;
        for (std::size_t n = 0; n < indices.size(); n++) {
            if ((n & 0xFFF) == 0 && pollCancelled()) {
                result.status = Status::cancelled;
                return result;
            }
            const std::uint32_t index = indices[n];
            if (arc->GetItem(index, item) != S_OK) {
                removePathParts.Clear();
                break;
            }
            UStringVector &parent = item.PathParts;
            if (!parent.IsEmpty()) {
                parent.DeleteBack();
            }
            if (first) {
                removePathParts = parent;
                first = false;
                continue;
            }
            unsigned shared = 0;
            while (shared < removePathParts.Size() && shared < parent.Size()
                   && CompareFileNames(removePathParts[shared], parent[shared]) == 0) {
                shared++;
            }
            removePathParts.DeleteFrom(shared);
            if (removePathParts.IsEmpty()) {
                break;
            }
        }
    }
    // Hashing rides along on a test: CArchiveExtractCallback routes each
    // entry's decoded bytes through the hash stream when one is set.
    if (!options.hashMethods.empty()) {
        const HRESULT set = hash.Bundle.SetMethods(HashMethodNames(options.hashMethods));
        if (set != S_OK) {
            result.status = Status::unsupported;
            result.message = "unknown hash method";
            return result;
        }
        extractor->SetHashMethods(&hash);
        hash.Items.reserve(indices.empty() ? entries_.size() : indices.size());
    }

    extractor->Init(ntOptions, nullptr /* no wildcard filter: we select by index */,
                    arc, callback, false /* stdOutMode */, options.testOnly,
                    destination, removePathParts, false, arc->GetEstmatedPhySize());

    // An empty index list means "everything", which the engine spells as a
    // null pointer with a count of -1.
    const UInt32 *indexList = indices.empty() ? nullptr : indices.data();
    const UInt32 indexCount = indices.empty() ? (UInt32)(Int32)-1
                                              : static_cast<UInt32>(indices.size());

    // Built before Extract so that if Extract throws, unwinding still closes.
    CheckedCloser closer (*extractor.ClsPtr(), *callbackSpec, destination);

    HRESULT hr = inArchive->Extract(indexList, indexCount,
                                    options.testOnly ? 1 : 0, extractor.Interface());

    // Closing gives that file its size, date and permissions, and from then on
    // it passes for the whole thing. Only for a cancel or a full disk: what
    // could be read of a damaged archive is worth keeping.
    const bool ranOutOfSpace =
        ResultFromHRESULT(hr, false, false, false).status == Status::diskFull;
    const FString unfinished = callbackSpec->Cancelled || ranOutOfSpace
        ? UnfinishedFile(*extractor.ClsPtr()) : FString();

    const HRESULT closeResult = closer.Close();
    if (!unfinished.IsEmpty()) {
        NWindows::NFile::NDir::DeleteFileAlways(unfinished);
    }
    if (hr == S_OK) {
        hr = closeResult;
    }
    callbackSpec->Finish();

    outcome.bytesProcessed = extractor->UnpackSize;
    if (!options.hashMethods.empty()) {
        outcome.hashMethods = hash.MethodNames();
        outcome.hashes = std::move(hash.Items);
        outcome.hashSums = hash.DataSums();
    }

    // The same password proved right before: by opening the entry list, or in
    // an earlier run.
    const bool passwordIsRight = callbackSpec->PasswordProven
        || (callbackSpec->PasswordWasSupplied && !impl_->provenPassword.empty()
            && callbackSpec->Supplied == impl_->provenPassword);
    if (callbackSpec->PasswordProven) {
        Wipe(impl_->provenPassword);
        impl_->provenPassword = callbackSpec->Supplied;
    }
    const auto checksPasswordFirst = [&](const EntryFailure &failure) {
        // AES in a zip comes with two bytes to check the password against, so
        // a wrong one gets as far as the data once in 65,536 tries.
        const auto found = selectedByPath.find(ViewOfText(failure.path));
        if (found == selectedByPath.end()) {
            return false;
        }
        CPropVariant method;
        return inArchive->GetProperty(found->second.index, kpidMethod, &method) == S_OK
            && method.vt == VT_BSTR && method.bstrVal
            && UString(method.bstrVal).Find(L"AES-") >= 0
            && arc->FormatIndex >= 0
            && SharedCodecs()->Formats[(unsigned)arc->FormatIndex].Name.IsEqualTo_Ascii_NoCase("zip");
    };
    for (EntryFailure &failure : outcome.failures) {
        if (failure.passwordOrDamage && (passwordIsRight || checksPasswordFirst(failure))) {
            failure.status = Status::damaged;
        }
    }

    if (hr != S_OK) {
        result = ResultFromHRESULT(hr, callbackSpec->PasswordWasAsked,
                                   callbackSpec->PasswordWasSupplied,
                                   callbackSpec->PasswordUnavailable);
        if (result.status == Status::passwordWrong && passwordIsRight) {
            result.status = Status::damaged;
        }
        return result;
    }
    if (callbackSpec->Cancelled) {
        result.status = Status::cancelled;
        return result;
    }

    // The engine can finish cleanly while individual entries failed -- a bad
    // password on one file in a zip, say. Surface that rather than hiding it
    // behind an overall S_OK.
    if (!outcome.failures.empty()) {
        result.status = outcome.failures.front().status;
        result.message = outcome.failures.front().message;
    }
    return result;
}

Result Archive::Test(const std::vector<std::uint32_t> &indices,
                     const ProgressHandler &progress,
                     const PasswordProvider &password,
                     ExtractOutcome &outcome,
                     std::uint32_t threadLimit)
{
    ExtractOptions options;
    options.testOnly = true;
    options.threadLimit = threadLimit;
    return Extract(indices, options, progress, password, nullptr, outcome);
}

Result Archive::CheckPassword(const std::string &password, const ProgressHandler &progress)
{
    if (!impl_->provenPassword.empty() && impl_->provenPassword == password) {
        return {};
    }

    // An entry in a solid block costs everything before it in that block.
    IInArchive *inArchive = impl_->link.GetArc()->Archive;
    std::vector<std::pair<std::uint64_t, std::uint32_t>> candidates;
    std::uint32_t currentBlock = UINT32_MAX;
    std::uint64_t blockBytes = 0;
    for (std::uint32_t i = 0; i < entries_.size(); i++) {
        const EntryInfo &entry = entries_[i];
        if (entry.isDirectory || !entry.isEncrypted || !entry.hasSize || entry.size == 0) {
            continue;
        }
        std::uint64_t cost = entry.size;
        std::uint32_t block = 0;
        if (ReadUInt32(inArchive, i, kpidBlock, block)) {
            blockBytes = (block == currentBlock) ? blockBytes : 0;
            currentBlock = block;
            // Sizes come from the archive, and only order the candidates.
            blockBytes = (UINT64_MAX - blockBytes < cost) ? UINT64_MAX : blockBytes + cost;
            cost = blockBytes;
        }
        candidates.emplace_back(cost, i);
    }

    // More than one, because the cheapest may be the damaged one, or a zip
    // entry with a password of its own.
    constexpr std::size_t kAttempts = 3;
    const std::size_t attempts = std::min(candidates.size(), kAttempts);
    std::partial_sort(candidates.begin(), candidates.begin() + static_cast<std::ptrdiff_t>(attempts),
                      candidates.end());
    // Cancelling works; the bytes are not part of the work being shown.
    const ProgressHandler control ([&progress] { return progress.check(); }, nullptr);
    const PasswordProvider provider = [&password](std::string &supplied) {
        supplied = password;
        return true;
    };
    Result result;
    for (std::size_t n = 0; n < attempts; n++) {
        ExtractOutcome outcome;
        result = Test({candidates[n].second}, control, provider, outcome);
        // Damaged is an answer too: that is only said of a password known to
        // be right.
        if (result.ok() || result.status == Status::damaged) {
            return {};
        }
        if (result.status == Status::cancelled) {
            return result;
        }
    }
    return result;
}

}  // namespace szk
