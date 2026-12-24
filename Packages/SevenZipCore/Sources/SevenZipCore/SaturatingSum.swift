//
//  SaturatingSum.swift
//  SevenZipCore
//
//  Adding up sizes that come out of an archive.
//

extension UInt64 {
    /// The sum, or the largest value when it would not fit.
    ///
    /// Sizes in an archive are whatever its author wrote: two entries claiming
    /// 2⁶³ bytes each are enough to overflow, and plain `+` then stops the app.
    public nonisolated func addingSaturated(_ other: UInt64) -> UInt64 {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? .max : sum
    }
}
