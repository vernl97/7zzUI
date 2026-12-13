//
//  Updater.swift
//  7zzUI
//
//  Sparkle, reading the appcast that Scripts/release.sh attaches to each
//  GitHub release.
//

import Foundation
import Observation
import Sparkle

@Observable
final class Updater {
    static let shared = Updater()

    /// False while a check is already running, and always false in a build
    /// that cannot verify an update -- see `init`.
    private(set) var canCheckForUpdates = false

    var automaticallyChecksForUpdates: Bool = false {
        didSet {
            guard let controller,
                controller.updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates
            else { return }
            controller.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var automaticallyChecksObservation: NSKeyValueObservation?

    private init() {
        // A build from source has no public key, and Sparkle refuses to
        // install what it cannot verify. Better no menu item than one that
        // only ever ends in an error.
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        guard let key, !key.isEmpty else { return }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) {
            [weak self] _, change in
            // The change's value, not the updater's main-actor property: this
            // closure is @Sendable.
            let value = change.newValue ?? false
            MainActor.assumeIsolated { self?.canCheckForUpdates = value }
        }
        automaticallyChecksObservation = controller.updater.observe(
            \.automaticallyChecksForUpdates, options: [.initial, .new]
        ) { [weak self] _, change in
            let value = change.newValue ?? false
            MainActor.assumeIsolated {
                // The didSet guard already stops a change made through this
                // property from writing straight back to the updater.
                guard let self, self.automaticallyChecksForUpdates != value else { return }
                self.automaticallyChecksForUpdates = value
            }
        }
    }

    var isAvailable: Bool { controller != nil }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}
