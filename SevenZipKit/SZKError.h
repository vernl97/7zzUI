//
//  SZKError.h
//  SevenZipKit
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const SZKErrorDomain;

/// Why an operation did not succeed.
///
/// `SZKErrorPasswordWrong` and `SZKErrorDamaged` are genuinely hard to tell
/// apart for an encrypted archive: a bad key and bad data both decode to
/// garbage. It is reported as damage once the password is known to be right —
/// it opened the entry list, or another entry in the same run — and as a wrong
/// password otherwise.
typedef NS_ERROR_ENUM(SZKErrorDomain, SZKError) {
    /// A handler returned an error we have no better name for.
    SZKErrorFailed = 1,
    /// A progress or password handler asked to stop.
    SZKErrorCancelled,
    /// Encrypted, and no password was available.
    SZKErrorPasswordRequired,
    /// A password was supplied and did not work.
    SZKErrorPasswordWrong,
    /// No handler recognised the file.
    SZKErrorNotAnArchive,
    /// The file or destination could not be opened, read or written.
    SZKErrorUnreadable,
    /// Recognised, but the data is broken.
    SZKErrorDamaged,
    /// Recognised, but this build cannot do what was asked.
    SZKErrorUnsupported,
    /// The disk being written to has no room left.
    SZKErrorDiskFull,
    /// The file to read is not there (any more).
    SZKErrorFileMissing,
    /// A link in the archive that would lead outside the destination; it was
    /// left out.
    SZKErrorUnsafeLink,
    /// The format cannot store this password: zip takes printable ASCII only.
    SZKErrorPasswordUnsupported,
};

NS_ASSUME_NONNULL_END
