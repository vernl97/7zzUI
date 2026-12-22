//
//  ConfigurationWindowTracker.swift
//  7zzUI
//
//  Tracks the visible configuration windows (Settings, About 7zzUI and
//  7-Zip Engine) so the Dock icon and progress presentation can follow them.
//

import AppKit
import SevenZipCore
import SwiftUI

/// The windows that count as configuration windows.
nonisolated enum ConfigurationWindowKind: String, CaseIterable, Hashable, Sendable {
    case settings
    case about
    case engine

    /// Fallback classification by window identifier. The SwiftUI marker on
    /// each configuration view is the primary identification.
    static func classify(identifier: String?) -> Self? {
        guard let identifier else { return nil }
        switch identifier {
        case "about": return .about
        case "engine": return .engine
        case "settings", "Settings", "com.apple.SwiftUI.Settings": return .settings
        default: return nil
        }
    }
}

/// Pure state behind the tracker: which tagged windows exist and which are
/// currently visible. Generic over the window token so tests can use fake
/// identifiers without a live NSApp or NSWindow.
nonisolated struct ConfigurationWindowState<WindowID: Hashable> {
    private struct Entry {
        let kind: ConfigurationWindowKind
        var isVisible: Bool
    }

    private var entries: [WindowID: Entry] = [:]

    var visibleCount: Int {
        entries.values.count { $0.isVisible }
    }

    var visibleWindows: Set<WindowID> {
        Set(entries.compactMap { $0.value.isVisible ? $0.key : nil })
    }

    func kind(of window: WindowID) -> ConfigurationWindowKind? {
        entries[window]?.kind
    }

    func isVisible(_ window: WindowID) -> Bool {
        entries[window]?.isVisible ?? false
    }

    mutating func register(
        _ window: WindowID, kind: ConfigurationWindowKind, isVisible: Bool
    ) {
        entries[window] = Entry(kind: kind, isVisible: isVisible)
    }

    mutating func setVisible(_ window: WindowID, _ isVisible: Bool) {
        guard var entry = entries[window] else { return }
        entry.isVisible = isVisible
        entries[window] = entry
    }

    mutating func remove(_ window: WindowID) {
        entries.removeValue(forKey: window)
    }
}

/// Tracks live configuration windows and reports visibility changes. Window
/// show, close, hide/order-out and deminiaturize notifications all refresh
/// visibility from `NSWindow.isVisible`.
@MainActor
final class ConfigurationWindowTracker: NSObject {
    static let shared = ConfigurationWindowTracker()

    /// Called whenever the number of visible configuration windows changes.
    var onChange: ((Int) -> Void)?
    /// Called when a particular configuration window becomes visible.
    var onConfigurationWindowShown: ((NSWindow) -> Void)?

    private(set) var visibleCount = 0

    private var state = ConfigurationWindowState<ObjectIdentifier>()
    private var windows: [ObjectIdentifier: WeakWindow] = [:]
    private var closing: Set<ObjectIdentifier> = []
    private var visibleWindows: Set<ObjectIdentifier> = []
    private var isStarted = false

    private override init() {
        super.init()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let names: [Notification.Name] = [
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didResignMainNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didExposeNotification,
        ]
        for name in names {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowDidChange(_:)), name: name, object: nil)
        }
        refresh()
    }

    func track(_ window: NSWindow, kind: ConfigurationWindowKind) {
        let id = ObjectIdentifier(window)
        windows[id] = WeakWindow(window)
        closing.remove(id)
        state.register(id, kind: kind, isVisible: Self.isWindowVisible(window))
        publish()
    }

    func untrack(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard state.kind(of: id) != nil else { return }
        windows.removeValue(forKey: id)
        closing.remove(id)
        state.remove(id)
        publish()
    }

    /// Re-reads visibility for every tracked window.
    func refresh() {
        var dead: [ObjectIdentifier] = []
        for (id, box) in windows {
            guard let window = box.value else {
                dead.append(id)
                continue
            }
            guard !closing.contains(id) else { continue }
            state.setVisible(id, Self.isWindowVisible(window))
        }
        for id in dead {
            windows.removeValue(forKey: id)
            closing.remove(id)
            state.remove(id)
        }
        publish()
    }

    @objc private func windowDidChange(_ note: Notification) {
        guard let window = note.object as? NSWindow else {
            refresh()
            return
        }
        let id = ObjectIdentifier(window)
        guard state.kind(of: id) != nil else { return }

        if note.name == NSWindow.willCloseNotification {
            closing.insert(id)
            state.setVisible(id, false)
            publish()
            return
        }
        if closing.contains(id) {
            guard Self.isShowingEvent(note.name), Self.isWindowVisible(window) else { return }
            closing.remove(id)
        }
        state.setVisible(id, Self.isWindowVisible(window))
        publish()
    }

    private func publish() {
        let nowVisible = state.visibleWindows
        let newlyVisible = nowVisible.subtracting(visibleWindows)
        visibleWindows = nowVisible
        let count = nowVisible.count
        if count != visibleCount {
            visibleCount = count
            onChange?(count)
        }
        for id in newlyVisible {
            if let window = windows[id]?.value {
                onConfigurationWindowShown?(window)
            }
        }
    }

    private static func isWindowVisible(_ window: NSWindow) -> Bool {
        window.isVisible && !window.isMiniaturized
    }

    private static func isShowingEvent(_ name: Notification.Name) -> Bool {
        switch name {
        case NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
            NSWindow.didDeminiaturizeNotification, NSWindow.didExposeNotification,
            NSWindow.didChangeOcclusionStateNotification:
            return true
        default:
            return false
        }
    }
}

@MainActor
private final class WeakWindow {
    weak var value: NSWindow?

    init(_ window: NSWindow) {
        value = window
    }
}

/// Progress-window decisions that do not require a live application.
nonisolated enum DockProgressFallback {
    static func hidesDockIcon(
        for visibility: DockVisibility, configurationWindowCount: Int
    ) -> Bool {
        !visibility.showsDockIcon(configurationWindowCount: configurationWindowCount)
    }

    static func shouldPresentProgressWindow(
        explicit: Bool?, isMainWindowOpen: Bool, visibility: DockVisibility,
        configurationWindowCount: Int
    ) -> Bool {
        if hidesDockIcon(
            for: visibility, configurationWindowCount: configurationWindowCount)
        {
            return true
        }
        if let explicit { return explicit }
        return !isMainWindowOpen
    }
}

// MARK: - SwiftUI window marker

/// Place inside a configuration window's content to tag its NSWindow.
private struct ConfigurationWindowMarker: NSViewRepresentable {
    let kind: ConfigurationWindowKind

    func makeNSView(context: Context) -> ConfigurationWindowMarkerView {
        let view = ConfigurationWindowMarkerView()
        view.kind = kind
        return view
    }

    func updateNSView(_ nsView: ConfigurationWindowMarkerView, context: Context) {
        nsView.kind = kind
    }
}

@MainActor
private final class ConfigurationWindowMarkerView: NSView {
    var kind: ConfigurationWindowKind = .settings
    private weak var trackedWindow: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            if let trackedWindow {
                ConfigurationWindowTracker.shared.untrack(trackedWindow)
                self.trackedWindow = nil
            }
            return
        }
        if trackedWindow !== window {
            if let trackedWindow {
                ConfigurationWindowTracker.shared.untrack(trackedWindow)
            }
            trackedWindow = window
        }
        ConfigurationWindowTracker.shared.track(window, kind: kind)
    }
}

extension View {
    /// Marks this view's window as a configuration window for Dock policy.
    func configurationWindow(_ kind: ConfigurationWindowKind) -> some View {
        background(ConfigurationWindowMarker(kind: kind).allowsHitTesting(false))
    }
}
