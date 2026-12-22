//
//  ArchiveBrowser+NestedArchives.swift
//  7zzUI
//
//  Archives inside the archive: opening one as the next level of
//  the stack.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension ArchiveBrowser {
    // MARK: - Nested archives

    /// Whether double-clicking `node` should open it as an archive rather
    /// than preview it. The same narrow list a drop uses — `.exe` opens in
    /// the engine, but a person double-clicking one wants to look at it.
    func looksLikeArchive(_ node: ArchiveNode) -> Bool {
        !node.isDirectory
            && ArchiveNaming.droppedArchiveExtensions.contains(node.lowercasedFileExtension)
    }

    /// Opens `node` as an archive and pushes it onto the stack.
    ///
    /// In place when the container allows it — a tar inside a tar costs
    /// nothing. Otherwise the entry is unpacked to the window's scratch
    /// folder first, which is what 7-Zip's own file manager does too: a
    /// compressed stream cannot be read from the middle.
    func descend(into node: ArchiveNode) async {
        guard let level = current, let index = node.record?.index, !node.isDirectory,
            activity == nil
        else { return }

        // In place first. The parent's password is not a guess worth making:
        // an inner archive has its own, if it has one at all.
        var password: String?
        var incorrect = false
        inPlace: while true {
            do {
                let nested = try await level.archive.openEntry(index, password: provider(password))
                push(await makeLevel(nested, title: node.name, password: password, isInPlace: true))
                return
            } catch  where error.sevenZipCode == .unsupported {
                // The ordinary case for anything compressed. Unpack it.
                break inPlace
            } catch  where error.isPasswordProblem {
                guard let answer = await askPassword(for: node.name, incorrect: incorrect) else { return }
                password = answer.password
                incorrect = true
            } catch {
                problem = String(
                    localized: "“\(node.name)” could not be opened: \(error.archiveDescription.lowercased()).")
                return
            }
        }

        guard let file = await extractForViewing(node, in: level) else { return }
        password = nil
        incorrect = false
        while true {
            do {
                let nested = try await Archive.open(file, password: provider(password))
                var level = await makeLevel(
                    nested, title: node.name,
                    password: nested.hasEncryptedHeader ? password : nil,
                    isInPlace: false)
                level.unpackedFile = file
                push(level)
                return
            } catch  where error.isPasswordProblem {
                guard let answer = await askPassword(for: node.name, incorrect: incorrect) else { return }
                password = answer.password
                incorrect = true
            } catch {
                problem = String(localized: "“\(node.name)” is not an archive 7zzUI can open.")
                return
            }
        }
    }
}
