//
//  SZKArchive.mm
//  SevenZipKit
//

#import "SZKArchive.h"

#include <cstring>
#include <map>
#include <stdexcept>

#import "Internal/SZKArchiveEntry+Private.h"
#import "Internal/SZKBridging.h"
#import "Internal/SZKUpdateCore.hpp"
#import "Internal/SZKHash+Private.h"

#import "SZKArchiveEntry.h"

namespace {

/// Every path we hand the engine is a plain filesystem path. `NSURL.path`
/// rather than `fileSystemRepresentation` so that the round trip through
/// std::string stays UTF-8, which is what the engine expects.
///
/// Throws (inside SZKGuarded that is a failed Result) for anything that is not
/// a file URL with a real path: an empty path would otherwise mean "the
/// working directory" to the engine, which is never what a caller meant.
std::string PathFromURL(NSURL *url)
{
    if (!url.isFileURL || url.path.length == 0) {
        throw std::invalid_argument("not a file URL with a path");
    }
    return SZKUTF8(url.path);
}

std::vector<std::uint32_t> IndicesFromIndexSet(NSIndexSet *_Nullable indexes)
{
    std::vector<std::uint32_t> indices;
    if (!indexes) {
        return indices;   // empty means "everything"
    }
    if (indexes.count == 0) {
        return indices;
    }
    if (indexes.lastIndex > UINT32_MAX) {
        // Truncating would wrap onto some other, valid entry.
        throw std::out_of_range("entry index out of range");
    }
    indices.reserve(indexes.count);
    // A block captures a C++ object by const copy, so hand it a pointer to
    // the vector rather than the vector itself.
    auto *out = &indices;
    [indexes enumerateRangesUsingBlock:^(NSRange range, BOOL *stop) {
        (void)stop;
        for (NSUInteger offset = 0; offset < range.length; offset++) {
            out->push_back(static_cast<std::uint32_t>(range.location + offset));
        }
    }];
    return indices;
}

/// An empty, non-nil selection means "nothing"; the core spells "everything"
/// as an empty list, so the two must not meet there.
bool IsEmptySelection(NSIndexSet *_Nullable indexes)
{
    return indexes != nil && indexes.count == 0;
}

/// The core stores the thread cap unsigned; 0 means automatic and any
/// non-positive value from Objective-C is treated the same way.
std::uint32_t ThreadLimitFromInteger(NSInteger threadLimit)
{
    if (threadLimit <= 0) {
        return 0;
    }
    if (threadLimit > static_cast<NSInteger>(UINT32_MAX)) {
        return UINT32_MAX;
    }
    return static_cast<std::uint32_t>(threadLimit);
}

}  // namespace

@interface SZKArchive ()
- (instancetype)initWithArchive:(std::unique_ptr<szk::Archive>)archive url:(NSURL *)url;
@end

@interface SZKPreviewListing ()
- (instancetype)initWithListing:(const szk::PreviewListing &)listing;
@end

@implementation SZKPreviewListing

- (instancetype)initWithListing:(const szk::PreviewListing &)listing
{
    self = [super init];
    if (self) {
        _formatName = SZKStringFromText(listing.formatName);
        _physicalSize = listing.hasPhysicalSize ? @(listing.physicalSize) : nil;
        _entryCount = static_cast<NSUInteger>(listing.entryCount);
        _fileCount = static_cast<NSUInteger>(listing.fileCount);
        _totalBytes = listing.totalBytes;
        _hasEncrypted = listing.hasEncrypted;

        NSMutableArray<SZKArchiveEntry *> *boxed =
            [NSMutableArray arrayWithCapacity:listing.entries.size()];
        NSString *emptyMethod = @"";
        constexpr std::size_t kBatch = 4096;
        for (std::size_t start = 0; start < listing.entries.size(); start += kBatch) {
            @autoreleasepool {
                const std::size_t end = MIN(start + kBatch, listing.entries.size());
                for (std::size_t i = start; i < end; i++) {
                    [boxed addObject:[[SZKArchiveEntry alloc] initWithEntry:listing.entries[i]
                                                                     method:emptyMethod]];
                }
            }
        }
        _entries = [boxed copy];
    }
    return self;
}

@end

@implementation SZKArchive {
    std::unique_ptr<szk::Archive> _archive;
}

+ (instancetype)archiveAtURL:(NSURL *)url
            passwordProvider:(SZKPasswordProvider)passwordProvider
                 isCancelled:(SZKCancellationCheck)isCancelled
                       error:(NSError **)error
{
    szk::Result result;
    szk::PasswordProvider password = SZKMakePasswordProvider(passwordProvider);
    const szk::OpenProgressHandler cancellation = SZKMakeOpenCancellation(isCancelled);
    std::unique_ptr<szk::Archive> opened;
    result = SZKGuarded([&] {
        szk::Result opening;
        opened = szk::Archive::Open(PathFromURL(url), password, cancellation, opening);
        return opening;
    });

    if (!opened) {
        if (error) {
            *error = SZKErrorFromResult(result);
        }
        return nil;
    }
    return [[self alloc] initWithArchive:std::move(opened) url:url];
}

+ (SZKPreviewListing *)previewListingAtURL:(NSURL *)url
                             maximumSorted:(NSUInteger)maximumSorted
                                maximumRows:(NSUInteger)maximumRows
                           passwordProvider:(SZKPasswordProvider)passwordProvider
                                isCancelled:(SZKCancellationCheck)isCancelled
                                      error:(NSError **)error
{
    szk::PreviewListing listing;
    const szk::Result result = SZKGuarded([&] {
        const auto sorted =
            static_cast<std::uint32_t>(MIN(maximumSorted, static_cast<NSUInteger>(UINT32_MAX)));
        const auto rows =
            static_cast<std::uint32_t>(MIN(maximumRows, static_cast<NSUInteger>(UINT32_MAX)));
        return szk::Archive::ReadPreviewListing(PathFromURL(url), sorted, rows,
                                                SZKMakePasswordProvider(passwordProvider),
                                                SZKMakeOpenCancellation(isCancelled), listing);
    });
    if (!result.ok()) {
        if (error) {
            *error = SZKErrorFromResult(result);
        }
        return nil;
    }
    return [[SZKPreviewListing alloc] initWithListing:listing];
}

- (instancetype)initWithArchive:(std::unique_ptr<szk::Archive>)archive url:(NSURL *)url
{
    self = [super init];
    if (self) {
        _archive = std::move(archive);

        const szk::ArchiveInfo &info = _archive->info();
        _formatName = SZKStringFromText(info.formatName);
        _formatIndex = info.formatIndex;
        _physicalSize = info.hasPhysicalSize ? @(info.physicalSize) : nil;
        _hasEncryptedHeader = info.headerEncrypted;
        _volumeCount = info.volumeCount;

        NSMutableArray<NSURL *> *volumes =
            [NSMutableArray arrayWithCapacity:info.volumePaths.size()];
        for (const szk::Text &path : info.volumePaths) {
            [volumes addObject:[NSURL fileURLWithPath:SZKStringFromText(path)]];
        }
        _additionalVolumeURLs = [volumes copy];

        const std::vector<szk::EntryInfo> &entries = _archive->entries();
        NSMutableArray<SZKArchiveEntry *> *boxed =
            [NSMutableArray arrayWithCapacity:entries.size()];
        // Nearly every entry shares one of a few method names.
        std::map<szk::Text, NSString *> methodCache;
        constexpr std::size_t kBatch = 4096;
        for (std::size_t start = 0; start < entries.size(); start += kBatch) {
            @autoreleasepool {
                const std::size_t end = MIN(start + kBatch, entries.size());
                for (std::size_t i = start; i < end; i++) {
                    const szk::EntryInfo &entry = entries[i];
                    NSString *method;
                    const auto found = methodCache.find(entry.method);
                    if (found != methodCache.end()) {
                        method = found->second;
                    } else {
                        method = SZKStringFromText(entry.method);
                        methodCache.emplace(entry.method, method);
                    }
                    [boxed addObject:[[SZKArchiveEntry alloc] initWithEntry:entry method:method]];
                }
            }
        }
        _archive->ReleaseEntryStorage();
        _entries = [boxed copy];
        _url = [url copy];
    }
    return self;
}

- (SZKArchive *)openEntryAtIndex:(NSUInteger)index
                passwordProvider:(SZKPasswordProvider)passwordProvider
                     isCancelled:(SZKCancellationCheck)isCancelled
                           error:(NSError **)error
{
    if (index >= _entries.count) {
        if (error) {
            szk::Result result;
            result.status = szk::Status::failed;
            result.message = "no such entry";
            *error = SZKErrorFromResult(result);
        }
        return nil;
    }

    szk::Result result;
    szk::PasswordProvider password = SZKMakePasswordProvider(passwordProvider);
    const szk::OpenProgressHandler cancellation = SZKMakeOpenCancellation(isCancelled);
    std::unique_ptr<szk::Archive> opened;
    result = SZKGuarded([&] {
        szk::Result opening;
        opened = _archive->OpenEntry(static_cast<std::uint32_t>(index), password,
                                     cancellation, opening);
        return opening;
    });
    if (!opened) {
        if (error) {
            *error = SZKErrorFromResult(result);
        }
        return nil;
    }

    SZKArchive *nested = [[SZKArchive alloc] initWithArchive:std::move(opened) url:_url];
    // The nested handler reads through our stream: it must not outlive us.
    nested->_parentArchive = self;
    nested->_pathInParent = [_entries[index].path copy];
    return nested;
}

#pragma mark - Extracting

- (BOOL)extractIndexes:(NSIndexSet *)indexes
               options:(SZKExtractOptions *)options
              progress:(SZKProgressHandler)progress
      passwordProvider:(SZKPasswordProvider)passwordProvider
      overwriteHandler:(SZKOverwriteHandler)overwriteHandler
               outcome:(SZKOutcome *__autoreleasing *)outcome
                 error:(NSError **)error
{
    if (IsEmptySelection(indexes)) {
        if (outcome) { *outcome = [[SZKOutcome alloc] init]; }
        return YES;
    }
    szk::ExtractOptions coreOptions;
    coreOptions.memoryLimit = options.memoryLimit;
    coreOptions.threadLimit = ThreadLimitFromInteger(options.threadLimit);
    coreOptions.paths = (options.paths == SZKPathPolicyFlatten) ? szk::PathPolicy::flatten
                                                                : szk::PathPolicy::fullPaths;
    coreOptions.relativeToCommonParent = options.relativeToCommonParent;
    switch (options.overwrite) {
        case SZKOverwritePolicyAsk:            coreOptions.overwrite = szk::OverwritePolicy::ask; break;
        case SZKOverwritePolicyOverwrite:      coreOptions.overwrite = szk::OverwritePolicy::overwrite; break;
        case SZKOverwritePolicySkip:           coreOptions.overwrite = szk::OverwritePolicy::skip; break;
        case SZKOverwritePolicyAutoRename:     coreOptions.overwrite = szk::OverwritePolicy::autoRename; break;
        case SZKOverwritePolicyRenameExisting: coreOptions.overwrite = szk::OverwritePolicy::renameExisting; break;
    }

    return [self runExtract:indexes
                destination:options.destinationDirectory
                    options:coreOptions
                   progress:progress
           passwordProvider:passwordProvider
           overwriteHandler:overwriteHandler
                    outcome:outcome
                      error:error];
}

- (BOOL)testIndexes:(NSIndexSet *)indexes
           progress:(SZKProgressHandler)progress
   passwordProvider:(SZKPasswordProvider)passwordProvider
            outcome:(SZKOutcome *__autoreleasing *)outcome
              error:(NSError **)error
{
    return [self testIndexes:indexes
                 threadLimit:0
                    progress:progress
            passwordProvider:passwordProvider
                     outcome:outcome
                       error:error];
}

- (BOOL)testIndexes:(NSIndexSet *)indexes
        threadLimit:(NSInteger)threadLimit
           progress:(SZKProgressHandler)progress
   passwordProvider:(SZKPasswordProvider)passwordProvider
            outcome:(SZKOutcome *__autoreleasing *)outcome
              error:(NSError **)error
{
    if (IsEmptySelection(indexes)) {
        if (outcome) { *outcome = [[SZKOutcome alloc] init]; }
        return YES;
    }
    szk::ExtractOptions coreOptions;
    coreOptions.testOnly = true;
    coreOptions.threadLimit = ThreadLimitFromInteger(threadLimit);
    return [self runExtract:indexes
                destination:nil
                    options:coreOptions
                   progress:progress
           passwordProvider:passwordProvider
           overwriteHandler:nil
                    outcome:outcome
                      error:error];
}

- (SZKHashReport *)hashIndexes:(NSIndexSet *)indexes
                       methods:(NSArray<NSString *> *)methods
                      progress:(SZKProgressHandler)progress
              passwordProvider:(SZKPasswordProvider)passwordProvider
                         error:(NSError **)error
{
    return [self hashIndexes:indexes
                     methods:methods
                 threadLimit:0
                    progress:progress
            passwordProvider:passwordProvider
                       error:error];
}

- (SZKHashReport *)hashIndexes:(NSIndexSet *)indexes
                       methods:(NSArray<NSString *> *)methods
                   threadLimit:(NSInteger)threadLimit
                      progress:(SZKProgressHandler)progress
              passwordProvider:(SZKPasswordProvider)passwordProvider
                         error:(NSError **)error
{
    if (IsEmptySelection(indexes)) {
        return [[SZKHashReport alloc] initWithOutcome:szk::HashOutcome()];
    }
    szk::HashOutcome outcome;
    const szk::Result result = SZKGuarded([&] {
        std::vector<std::string> names;
        for (NSString *method in methods) {
            names.push_back(SZKUTF8(method));
        }
        return szk::HashEntries(*_archive, IndicesFromIndexSet(indexes), names,
                                SZKMakeProgressHandler(progress),
                                SZKMakePasswordProvider(passwordProvider), outcome,
                                ThreadLimitFromInteger(threadLimit));
    });
    // Entries that failed to decode are the point of a test report; only a
    // run that could not go at all is an error.
    const bool usable = result.ok() || (!outcome.items.empty()
                                        && result.status != szk::Status::cancelled
                                        && result.status != szk::Status::passwordRequired
                                        && result.status != szk::Status::passwordWrong);
    if (!usable) {
        if (error) {
            *error = SZKErrorFromResult(result);
        }
        return nil;
    }
    return [[SZKHashReport alloc] initWithOutcome:outcome];
}

- (BOOL)runExtract:(NSIndexSet *)indexes
      destination:(NSURL *)destination
          options:(szk::ExtractOptions)options
          progress:(SZKProgressHandler)progress
  passwordProvider:(SZKPasswordProvider)passwordProvider
  overwriteHandler:(SZKOverwriteHandler)overwriteHandler
           outcome:(SZKOutcome *__autoreleasing *)outcome
             error:(NSError **)error
{
    szk::ExtractOutcome coreOutcome;
    const szk::Result result = SZKGuarded([&] {
        if (destination) {
            options.destinationDirectory = PathFromURL(destination);
        }
        return _archive->Extract(IndicesFromIndexSet(indexes), options,
                                 SZKMakeProgressHandler(progress),
                                 SZKMakePasswordProvider(passwordProvider),
                                 SZKMakeOverwriteHandler(overwriteHandler),
                                 coreOutcome);
    });

    // The outcome is worth having either way: a run that wrote 900 of 1000
    // files should say so, not just fail.
    if (outcome) {
        *outcome = [[SZKOutcome alloc] initWithExtractOutcome:coreOutcome];
    }
    if (!result.ok()) {
        if (error) {
            *error = SZKErrorFromResult(result);
        }
        return NO;
    }
    return YES;
}

#pragma mark - Rewriting

- (NSString *)reasonNotModifiable
{
    try {
        const std::string why = szk::WhyNotModifiable(*_archive);
        return why.empty() ? nil : @(why.c_str());
    } catch (...) {
        return nil;
    }
}

static szk::ModifyOptions ModifyOptionsFor(NSURL *destinationURL, NSString *password,
                                           NSInteger threadLimit)
{
    szk::ModifyOptions options;
    options.outputPath = PathFromURL(destinationURL);
    if (password) {
        options.password = SZKUTF8(password);
    }
    options.threadLimit = ThreadLimitFromInteger(threadLimit);
    return options;
}

/// Passwords were copied into std::strings for the engine; scrub them on any exit.
struct ScopedPasswordWipe {
    std::string &password;
    ~ScopedPasswordWipe() noexcept
    {
        if (!password.empty()) {
            memset_s(&password[0], password.size(), 0, password.size());
        }
    }
};

/// Shared tail of the three rewrites: box the outcome, map the result.
static BOOL FinishRewrite(const szk::Result &result, const szk::CreateOutcome &coreOutcome,
                          SZKOutcome *__autoreleasing *outcome, NSError **error)
{
    if (outcome) {
        *outcome = [[SZKOutcome alloc] initWithFileCount:coreOutcome.files
                                             folderCount:coreOutcome.folders
                                             archiveSize:coreOutcome.archiveSize
                                                failures:coreOutcome.failures];
    }
    if (!result.ok()) {
        if (error) {
            *error = SZKErrorFromResult(result);
        }
        return NO;
    }
    return YES;
}

- (BOOL)writeDeletingIndexes:(NSIndexSet *)indexes
                       toURL:(NSURL *)destinationURL
                    password:(NSString *)password
                    progress:(SZKProgressHandler)progress
                     outcome:(SZKOutcome *__autoreleasing *)outcome
                       error:(NSError **)error
{
    return [self writeDeletingIndexes:indexes
                                toURL:destinationURL
                             password:password
                          threadLimit:0
                             progress:progress
                              outcome:outcome
                                error:error];
}

- (BOOL)writeDeletingIndexes:(NSIndexSet *)indexes
                       toURL:(NSURL *)destinationURL
                    password:(NSString *)password
                 threadLimit:(NSInteger)threadLimit
                    progress:(SZKProgressHandler)progress
                     outcome:(SZKOutcome *__autoreleasing *)outcome
                       error:(NSError **)error
{
    szk::CreateOutcome coreOutcome;
    const szk::Result result = SZKGuarded([&] {
        szk::ModifyOptions options = ModifyOptionsFor(destinationURL, password, threadLimit);
        ScopedPasswordWipe wipe{options.password};
        return szk::DeleteEntries(*_archive, IndicesFromIndexSet(indexes), options,
                                  SZKMakeProgressHandler(progress), coreOutcome);
    });
    return FinishRewrite(result, coreOutcome, outcome, error);
}

- (BOOL)writeRenaming:(NSDictionary<NSNumber *, NSString *> *)newPaths
                toURL:(NSURL *)destinationURL
             password:(NSString *)password
             progress:(SZKProgressHandler)progress
              outcome:(SZKOutcome *__autoreleasing *)outcome
                error:(NSError **)error
{
    return [self writeRenaming:newPaths
                         toURL:destinationURL
                      password:password
                   threadLimit:0
                      progress:progress
                       outcome:outcome
                         error:error];
}

- (BOOL)writeRenaming:(NSDictionary<NSNumber *, NSString *> *)newPaths
                toURL:(NSURL *)destinationURL
             password:(NSString *)password
          threadLimit:(NSInteger)threadLimit
             progress:(SZKProgressHandler)progress
              outcome:(SZKOutcome *__autoreleasing *)outcome
                error:(NSError **)error
{
    szk::CreateOutcome coreOutcome;
    const szk::Result result = SZKGuarded([&] {
        szk::ModifyOptions options = ModifyOptionsFor(destinationURL, password, threadLimit);
        ScopedPasswordWipe wipe{options.password};
        std::vector<std::pair<std::uint32_t, std::string>> renames;
        renames.reserve(newPaths.count);
        for (NSNumber *index in newPaths) {
            const long long raw = index.longLongValue;
            if (raw < 0 || static_cast<unsigned long long>(raw) > UINT32_MAX) {
                throw std::out_of_range("entry index out of range");
            }
            renames.emplace_back(static_cast<std::uint32_t>(raw), SZKUTF8(newPaths[index]));
        }
        return szk::RenameEntries(*_archive, renames, options,
                                  SZKMakeProgressHandler(progress), coreOutcome);
    });
    return FinishRewrite(result, coreOutcome, outcome, error);
}

- (BOOL)writeAddingURLs:(NSArray<NSURL *> *)sourceURLs
               inFolder:(NSString *)folderPath
            onlyIfNewer:(BOOL)onlyIfNewer
                  toURL:(NSURL *)destinationURL
               password:(NSString *)password
               progress:(SZKProgressHandler)progress
                outcome:(SZKOutcome *__autoreleasing *)outcome
                  error:(NSError **)error
{
    return [self writeAddingURLs:sourceURLs
                        inFolder:folderPath
                     onlyIfNewer:onlyIfNewer
                           toURL:destinationURL
                        password:password
                     threadLimit:0
                        progress:progress
                         outcome:outcome
                           error:error];
}

- (BOOL)writeAddingURLs:(NSArray<NSURL *> *)sourceURLs
               inFolder:(NSString *)folderPath
            onlyIfNewer:(BOOL)onlyIfNewer
                  toURL:(NSURL *)destinationURL
               password:(NSString *)password
            threadLimit:(NSInteger)threadLimit
               progress:(SZKProgressHandler)progress
                outcome:(SZKOutcome *__autoreleasing *)outcome
                  error:(NSError **)error
{
    szk::CreateOutcome coreOutcome;
    const szk::Result result = SZKGuarded([&] {
        szk::ModifyOptions options = ModifyOptionsFor(destinationURL, password, threadLimit);
        ScopedPasswordWipe wipe{options.password};
        std::vector<std::string> inputs;
        inputs.reserve(sourceURLs.count);
        for (NSURL *source in sourceURLs) {
            inputs.push_back(PathFromURL(source));
        }
        return szk::AddFiles(*_archive, inputs, SZKUTF8(folderPath),
                             onlyIfNewer ? szk::AddPolicy::onlyIfNewer
                                         : szk::AddPolicy::replace,
                             options, SZKMakeProgressHandler(progress),
                             coreOutcome);
    });
    return FinishRewrite(result, coreOutcome, outcome, error);
}

#pragma mark - Creating

+ (BOOL)createArchiveAtURL:(NSURL *)url
                  fromURLs:(NSArray<NSURL *> *)sourceURLs
                   options:(SZKCreateOptions *)options
                  progress:(SZKProgressHandler)progress
                   outcome:(SZKOutcome *__autoreleasing *)outcome
                     error:(NSError **)error
{
    szk::CreateOutcome coreOutcome;
    const szk::Result result = SZKGuarded([&] {
        szk::CreateOptions coreOptions;
        ScopedPasswordWipe wipe{coreOptions.password};
        coreOptions.archivePath = PathFromURL(url);
        if (options.formatName) {
            coreOptions.formatName = SZKUTF8(options.formatName);
        }
        coreOptions.level = static_cast<szk::CompressionLevel>(options.level);
        if (options.password) {
            coreOptions.password = SZKUTF8(options.password);
        }
        coreOptions.encryptHeader = options.encryptsHeader;
        coreOptions.volumeSize = options.volumeSize;
        coreOptions.threadLimit = ThreadLimitFromInteger(options.threadLimit);
        for (NSString *name in options.excludedNamePatterns) {
            coreOptions.excludedNames.emplace_back(SZKUTF8(name));
        }
        coreOptions.storesSymbolicLinks = options.storesSymbolicLinks;
        coreOptions.storesHardLinks = options.storesHardLinks;
        for (NSString *key in options.methodProperties) {
            coreOptions.methodProperties.emplace_back(SZKUTF8(key),
                                                      SZKUTF8(options.methodProperties[key]));
        }

        std::vector<std::string> inputs;
        inputs.reserve(sourceURLs.count);
        for (NSURL *source in sourceURLs) {
            inputs.push_back(PathFromURL(source));
        }
        return szk::Create(inputs, coreOptions,
                           SZKMakeProgressHandler(progress), coreOutcome);
    });

    if (outcome) {
        *outcome = [[SZKOutcome alloc] initWithFileCount:coreOutcome.files
                                             folderCount:coreOutcome.folders
                                             archiveSize:coreOutcome.archiveSize
                                                failures:coreOutcome.failures];
    }
    if (!result.ok()) {
        if (error) {
            *error = SZKErrorFromResult(result);
        }
        return NO;
    }
    return YES;
}

@end
