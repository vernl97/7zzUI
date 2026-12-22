//
//  MemoryLine.swift
//  7zzUI
//
//  The memory estimate in the compress options, with its warning.
//

import SevenZipCore
import SwiftUI

/// "About 1.2 GB to compress, 66 MB to open", and a warning when that is
/// more than the machine comfortably has.
struct MemoryLine: View {
    let estimate: MemoryEstimate?

    var body: some View {
        if let estimate {
            let excessive = estimate.isExcessive()
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    if let threads = estimate.threads {
                        Text(
                            "About \(Display.bytes(estimate.compress)) of memory to compress with \(Display.count(UInt64(threads), .thread)), \(Display.bytes(estimate.decompress)) to extract."
                        )
                    } else {
                        Text(
                            "About \(Display.bytes(estimate.compress)) of memory to compress, \(Display.bytes(estimate.decompress)) to extract."
                        )
                    }
                    if excessive {
                        Text("That is more than this Mac can spare. Choose a smaller dictionary or fewer threads.")
                            .foregroundStyle(.primary)
                    }
                }
            } icon: {
                Image(systemName: excessive ? "exclamationmark.triangle.fill" : "memorychip")
                    .foregroundStyle(excessive ? Color.orange : Color.secondary)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
