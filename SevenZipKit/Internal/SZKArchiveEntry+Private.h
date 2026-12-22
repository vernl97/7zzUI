//
//  SZKArchiveEntry+Private.h
//  SevenZipKit
//

#import "SZKArchiveEntry.h"

#import "SZKArchiveCore.hpp"

NS_ASSUME_NONNULL_BEGIN

@interface SZKArchiveEntry ()
/// `method` is passed in, not read from `entry`, so entries can share one string.
- (instancetype)initWithEntry:(const szk::EntryInfo &)entry
                       method:(NSString *)method NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
