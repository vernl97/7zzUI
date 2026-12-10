//
//  FileNameCell.swift
//  7zzUI
//
//  A gathered file's name cell: its icon and name.
//

import AppKit
import QuickLook
import SwiftUI

struct FileNameCell: View {
    let url: URL
    let icon: NSImage

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 16, height: 16)
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .help(url.path(percentEncoded: false))
    }
}
