//
//  DockActivationController.swift
//  7zzUI
//
//  Keeps the app's activation policy — and so its Dock icon — in step with
//  the Dock visibility preference and the open configuration windows.
//

import AppKit
import Observation

@MainActor
final class DockActivationController {
    private let application: NSApplication
    private let preferences: Preferences

    private var storedConfigurationWindowCount = 0
    private var appliedPolicy: NSApplication.ActivationPolicy
    private var isStarted = false

    /// How many configuration windows (Settings, 7-Zip Engine, …) are open.
    /// Negative values are clamped to zero; changing it applies the policy
    /// at once.
    var configurationWindowCount: Int {
        get { storedConfigurationWindowCount }
        set {
            let clamped = max(0, newValue)
            guard clamped != storedConfigurationWindowCount else { return }
            storedConfigurationWindowCount = clamped
            apply()
        }
    }

    /// The activation policy last applied by this controller.
    var currentPolicy: NSApplication.ActivationPolicy { appliedPolicy }

    init(application: NSApplication, preferences: Preferences) {
        self.application = application
        self.preferences = preferences
        self.appliedPolicy = application.activationPolicy()
    }

    /// Applies the current policy and starts observing the preference.
    /// Calling it again has no effect.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        apply()
        observeDockVisibility()
    }

    /// Applies the policy the preference and open configuration windows call for,
    /// ignoring redundant changes.
    func apply() {
        let desired = Self.policy(
            for: preferences.dockVisibility,
            configurationWindowCount: configurationWindowCount)
        guard desired != application.activationPolicy() else {
            appliedPolicy = desired
            return
        }
        appliedPolicy = desired
        application.setActivationPolicy(desired)
    }

    private func observeDockVisibility() {
        withObservationTracking {
            _ = preferences.dockVisibility
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.apply()
                self.observeDockVisibility()
            }
        }
    }

    /// The activation policy for a visibility choice and open configuration
    /// window count. Hidden-Dock modes use `.accessory`, not `.prohibited`, so
    /// their windows can still appear and be used.
    nonisolated static func policy(
        for visibility: DockVisibility, configurationWindowCount: Int
    ) -> NSApplication.ActivationPolicy {
        visibility.showsDockIcon(configurationWindowCount: configurationWindowCount)
            ? .regular : .accessory
    }
}
