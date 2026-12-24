//
//  ArchiveBrowser.swift
//  7zzUI
//
//  One browser window's worth of state: the archive, the archives opened out
//  of it, and everything the window can do with an entry short of writing it
//  somewhere permanent — that is the queue's job.
//
//  Nested archives are the reason this is a stack and not a single archive.
//  `sample.tar.gz` is a gzip stream holding one tar; what a person wants to
//  see is the tar's contents, so the browser opens both and shows the inner
//  one, with the outer still there to go back to.
//

import AppKit
import Foundation
import Observation
import SevenZipCore
import SevenZipKit

@MainActor @Observable
final class ArchiveBrowser {
    /// One archive in the stack.
    struct Level: Identifiable {
        let id = UUID()
        let archive: Archive
        var tree: ArchiveTree
        /// The file name, or the entry name for a nested archive.
        let title: String
        /// The one that worked, once one has. Kept for this window only.
        var password: String?
        /// Whether reading this level needs its parent's queue to be free:
        /// true for an archive opened in place, false for one unpacked to a
        /// file of its own.
        let isInPlace: Bool
        /// The scratch copy a nested archive is read from, when it has one.
        var unpackedFile: URL?
        /// The folder being looked at, by path — ids do not survive an
        /// edit, paths mostly do. Empty for the top of the archive.
        var folderPath = ""
    }

    enum Phase: Equatable {
        case opening
        case ready
        case failed(String)
    }

    /// The archive the window was opened on.
    let url: URL
    /// The root archive's quarantine properties, read while its security
    /// scope was open.
    var archiveQuarantine: Quarantine.Properties?
    /// Cached Open With answers per extension: the probe and Launch Services
    /// call belong in the model, not in a menu body.
    @ObservationIgnored var openWithApplications: [String: [URL]] = [:]
    var levels: [Level] = [] {
        didSet {
            recordVisit(leaving: oldValue)
            updateFolderTrailCache()
            cachedSelectionSummary = nil
        }
    }
    /// Where Back and Forward go: whole stacks, as Finder keeps whole
    /// windows. Levels are cheap to keep — the archive is shared and the
    /// tree is copied on write.
    var backHistory: [[Level]] = []
    var forwardHistory: [[Level]] = []
    /// Set while a change of `levels` is not a place the person went to.
    var isRewritingHistory = false
    var phase: Phase = .opening

    var selection: Set<ArchiveNode.ID> = [] {
        didSet { cachedSelectionSummary = nil }
    }
    /// What `selectionSummary` last worked out, until the selection or the
    /// levels change. Ignored by Observation: `selectionSummary` reads both
    /// of those itself, so the views showing it redraw when they change.
    @ObservationIgnored var cachedSelectionSummary: (files: Int, bytes: UInt64)?
    var sortOrder: [KeyPathComparator<ArchiveNode>] = [
        KeyPathComparator(\ArchiveNode.name, comparator: .localizedStandard)
    ]
    {
        didSet { resort() }
    }
    var searchText = "" {
        didSet {
            updateIsShowingMatches()
            refreshMatches()
        }
    }
    var filter: EntryFilter = .everything {
        didSet {
            updateIsShowingMatches()
            refreshMatches()
        }
    }

    /// Search results or a filtered list: flat, because a match is only
    /// useful where you can see it.
    var matches: [ArchiveNode] = []
    /// Stored, and kept current by the `searchText`/`filter` observers
    /// above, so table rows never trim the query on every render.
    var isShowingMatches = false
    /// A search is waiting or running, so empty `matches` are not an answer yet.
    var isSearching = false

    /// Bound to `.quickLookPreview`.
    var previewURL: URL?
    /// Everything the Quick Look panel can page through: the one previewed
    /// file, or every file of a multiple selection.
    var previewURLs: [URL] = []
    var passwordPrompt: PasswordPrompt?
    /// A problem worth an alert that does not end the window.
    var problem: String?
    /// Non-nil while a test report sheet is up.
    var shownTestReport: TestReport?
    /// Non-nil while a checksum sheet is up.
    var checksums: ChecksumModel?
    /// Every slow operation running right now, oldest first. A preview or a
    /// test is not serialized with edits, so a single slot let a preview
    /// during an edit take the edit's progress and Stop button with it, and
    /// clear them again when it finished while the edit still ran.
    var activities: [BrowserActivity] = []
    /// The one the window shows: the most recently started.
    var activity: BrowserActivity? { activities.last }

    let preferences: Preferences
    let queue: JobQueue
    /// Asks for folder access when an edit needs to write beside the
    /// archive. The app model in the app, nothing in tests.
    weak var interaction: (any JobInteraction)?
    /// The root archive's history. Only the root: an archive inside another
    /// is not a file that can be replaced.
    var editor: ArchiveEditor?
    /// The window's own, so Edit › Undo names the edit and ⌘Z reaches it.
    weak var undoManager: UndoManager?
    /// Undo entries whose step is gone, waiting to be taken off the menu.
    @ObservationIgnored var forgottenMenuTargets: [ArchiveEditor.MenuTarget] = []
    /// Edits, history steps and drags out queue up behind each other: each
    /// edit swaps the file the next one reads.
    var editChain: Task<Void, Never>?
    /// Previews and unpacked archives go here, and all of it goes when the
    /// window does.
    let scratch: URL
    /// Level id + node id → extracted copy, so a second look is instant.
    var extracted: [String: ExtractedCopy] = [:]
    /// Password retrieved from Keychain when opening the root archive, so
    /// it can be dropped once another one turns out to be right.
    var loadedKeychainPassword: String?
    /// Scratch subfolders queued for deletion once active drags finish reading.
    var deferredDeletions: [URL] = []
    /// Copies handed to another app, as they were then; eviction never
    /// deletes their files.
    @ObservationIgnored var openedExternally: [URL: FileStamp] = [:]
    /// Copies being gathered for one Quick Look session, protected from eviction.
    @ObservationIgnored var protectedExtracted: Set<URL> = []
    @ObservationIgnored var extractedUseSequence: UInt64 = 0
    /// How many previewed copies are kept, and how many bytes they may use:
    /// enough to page back through a folder of photos without unpacking again.
    nonisolated static let defaultExtractedLimit = 200
    nonisolated static let defaultExtractedByteLimit: UInt64 = 2 << 30
    let extractedLimit: Int
    let extractedByteLimit: UInt64
    let editorLimits: ArchiveEditor.Limits

    struct ExtractedCopy {
        let url: URL
        let byteCount: UInt64
        var useSequence: UInt64
    }

    /// Drags in flight, each still reading a file from the scratch folder.
    var readers = 0
    /// Serialized operations (edits, drags) queued or running.
    var pendingEdits = 0
    var isClosing = false

    init(
        url: URL, preferences: Preferences, queue: JobQueue,
        interaction: (any JobInteraction)? = nil,
        extractedLimit: Int = ArchiveBrowser.defaultExtractedLimit,
        extractedByteLimit: UInt64 = ArchiveBrowser.defaultExtractedByteLimit,
        editorLimits: ArchiveEditor.Limits = .standard
    ) {
        self.url = url
        self.preferences = preferences
        self.queue = queue
        self.interaction = interaction
        self.extractedLimit = extractedLimit
        self.extractedByteLimit = extractedByteLimit
        self.editorLimits = editorLimits
        scratch = Self.scratchRoot.appending(component: UUID().uuidString, directoryHint: .isDirectory)
    }

    var current: Level? { levels.last }
    /// What the table lists: the open folder's contents, or the top.
    var roots: [ArchiveNode] { currentFolder?.children ?? current?.tree.roots ?? [] }

    /// The folder the current level is open on; nil at the top.
    var currentFolder: ArchiveNode? {
        guard let level = current, !level.folderPath.isEmpty else { return nil }
        return level.tree.folder(at: level.folderPath)
    }

    /// The open folder and the ones above it, outermost first. Cached in
    /// `updateFolderTrailCache()` whenever `levels` (and so the current
    /// level's `folderPath` or tree) changes, rather than splitting and
    /// joining the path on every breadcrumb render.
    var folderTrail: [ArchiveNode] = []

    /// Cancellable background work, versioned so a late result can never
    /// overwrite a newer one.
    @ObservationIgnored var resortTask: Task<Void, Never>?
    @ObservationIgnored var resortGeneration = 0
    @ObservationIgnored var matchesTask: Task<Void, Never>?
    @ObservationIgnored var matchesGeneration = 0
    /// The tree `matches` came from. Node ids mean nothing in any other.
    @ObservationIgnored var matchesTree: ArchiveTree.ChildOrder?
}
