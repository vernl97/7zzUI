//
//  Archive+ThreadLimit.swift
//  7zzUI
//
//  Per-operation thread limits, and capping raw `mt` method properties to them.
//

import Foundation

/// Helpers for the per-operation thread cap. `nil` or a non-positive value
/// means automatic: no extra limit. The engine enforces the same cap again in
/// SZKUpdateCore; this pure helper makes the methodProperties half testable.
nonisolated enum ThreadLimit {
    /// The value handed to the Objective-C options: 0 is automatic, positive
    /// is a cap. Values above the engine's 32-bit core field are clamped.
    static func optionValue(_ limit: Int?) -> Int {
        guard let limit, limit > 0 else { return 0 }
        return min(limit, Int(UInt32.max))
    }

    /// Returns `properties` with the global `mt` property capped to `limit`.
    ///
    /// A nil or non-positive limit leaves the properties untouched. Otherwise
    /// a smaller positive existing `mt` is preserved; a missing, non-positive,
    /// invalid or larger `mt` is replaced by the limit. Case-variant duplicate
    /// `mt` keys collapse into one `mt`, matching the engine's capping.
    static func cappedMethodProperties(
        _ properties: [String: String]?,
        limit: Int?
    ) -> [String: String]? {
        guard let limit, limit > 0 else { return properties }
        let cap = min(limit, Int(UInt32.max))
        var result = properties ?? [:]
        let mtKeys = result.keys.filter { $0.caseInsensitiveCompare("mt") == .orderedSame }
        guard !mtKeys.isEmpty else {
            result["mt"] = String(cap)
            return result
        }

        var supplied: Int?
        for key in mtKeys {
            guard let value = result[key].flatMap(positiveThreadCount) else { continue }
            supplied = min(supplied ?? value, value)
        }
        if mtKeys.count == 1, let supplied, supplied <= cap {
            return result
        }

        for key in mtKeys {
            result.removeValue(forKey: key)
        }
        result["mt"] = String(min(supplied ?? cap, cap))
        return result
    }

    /// Strict decimal positive integer, matching the engine-side parser.
    private static func positiveThreadCount(_ text: String) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        guard let value = Int(text), value > 0 else { return nil }
        return value
    }
}
