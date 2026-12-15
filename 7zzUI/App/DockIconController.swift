//
//  DockIconController.swift
//  7zzUI
//
//  Keeps the Dock icon in step with the Dock icon policy and the
//  configuration windows that are open.
//

import AppKit
import SwiftUI

@MainActor
final class DockIconController {
    typealias PolicyApplier = @MainActor (NSApplication.ActivationPolicy) -> Void

    /// The controller the configuration windows report to. The app delegate
    /// keeps it alive; the reference is weak so views never extend its life.
    private(set) static weak var active: DockIconController?

    private let preferences: Preferences
    private let applyPolicy: PolicyApplier
    private var configurationWindows: Set<UUID> = []
    private var appliedPolicy: NSApplication.ActivationPolicy?

    init(
        preferences: Preferences,
        applyPolicy: @escaping PolicyApplier = { policy in
            _ = NSApp?.setActivationPolicy(policy)
        }
    ) {
        self.preferences = preferences
        self.applyPolicy = applyPolicy
    }

    /// Makes this the controller the configuration windows register with and
    /// applies the stored policy at once, before launch shows any window.
    func activate() {
        Self.active = self
        reevaluate()
    }

    /// Reassesses the activation policy, applying it only when it changes.
    func reevaluate() {
        let policy = resolvedActivationPolicy
        guard policy != appliedPolicy else { return }
        appliedPolicy = policy
        applyPolicy(policy)
    }

    /// Registers an open configuration window and returns its token.
    @discardableResult
    func configurationWindowDidOpen() -> UUID {
        let token = UUID()
        configurationWindows.insert(token)
        reevaluate()
        return token
    }

    /// Unregisters a configuration window that closed.
    func configurationWindowDidClose(_ token: UUID) {
        guard configurationWindows.remove(token) != nil else { return }
        reevaluate()
    }

    private var resolvedActivationPolicy: NSApplication.ActivationPolicy {
        switch preferences.dockIconPolicy {
        case .always:
            return .regular
        case .never:
            return .accessory
        case .onlyIfConfigurationWindowsOpen:
            return configurationWindows.isEmpty ? .accessory : .regular
        }
    }
}

/// Registers the view's window as one of the configuration windows whose
/// presence can keep the Dock icon visible.
extension View {
    func dockConfigurationWindow() -> some View {
        background(DockConfigurationWindowReader())
    }
}

private struct DockConfigurationWindowReader: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = TrackingView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? TrackingView)?.coordinator = context.coordinator
    }

    final class Coordinator: NSObject {
        private var token: UUID?
        private weak var window: NSWindow?

        func attach(to window: NSWindow?) {
            guard let window else {
                detach()
                return
            }
            guard self.window !== window else { return }
            detach()
            self.window = window
            token = DockIconController.active?.configurationWindowDidOpen()
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowWillClose(_:)),
                name: NSWindow.willCloseNotification, object: window)
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            if let token {
                DockIconController.active?.configurationWindowDidClose(token)
            }
            token = nil
            window = nil
        }

        @objc private func windowWillClose(_ notification: Notification) {
            detach()
        }
    }

    private final class TrackingView: NSView {
        weak var coordinator: Coordinator?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow !== window {
                coordinator?.detach()
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.attach(to: window)
        }
    }
}
