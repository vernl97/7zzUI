//
//  PowerSourceMonitor.swift
//  7zzUI
//
//  Tracks whether the Mac is running on battery power.
//

@preconcurrency import CoreFoundation
import Foundation
import IOKit.ps

/// Watches the current power source and reports changes on the main actor.
@MainActor
final class PowerSourceMonitor {
    /// Weak-safe callback context retained by the installed run-loop source.
    /// The callback can never reach a deallocated monitor.
    private nonisolated final class ObserverContext: @unchecked Sendable {
        weak var monitor: PowerSourceMonitor?

        init(monitor: PowerSourceMonitor) {
            self.monitor = monitor
        }
    }

    private(set) var isOnBattery: Bool

    /// Called after `isOnBattery` changes in `refresh()`.
    var onChange: (() -> Void)?

    private let provider: () -> Bool
    private let observesSystem: Bool
    private var runLoopSource: CFRunLoopSource?
    private var observerContext: Unmanaged<ObserverContext>?

    /// Whether a system power-source observer is currently installed.
    var isObservingSystem: Bool { runLoopSource != nil }

    /// - Parameters:
    ///   - isOnBattery: Supplies the current state. Tests inject a mutable
    ///     provider; production uses IOKit.
    ///   - observesSystem: Whether `start()` installs the IOKit power-source
    ///     notification run-loop source.
    init(
        isOnBattery: @escaping () -> Bool = PowerSourceMonitor.currentIsOnBattery,
        observesSystem: Bool = true
    ) {
        self.provider = isOnBattery
        self.observesSystem = observesSystem
        self.isOnBattery = isOnBattery()
    }

    /// Main-actor teardown: removes the run-loop source and releases its
    /// callback context only on the main actor, never from an off-main deinit.
    isolated deinit {
        stop()
    }

    /// Starts observing system power-source changes. Idempotent; also
    /// refreshes once so a change made since initialization is picked up.
    func start() {
        installSystemObserverIfNeeded()
        refresh()
    }

    /// Stops observing system power-source changes. Safe to call repeatedly.
    func stop() {
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let observerContext {
            self.observerContext = nil
            observerContext.release()
        }
    }

    /// Re-reads the provider and updates `isOnBattery`. `onChange` fires only
    /// when the value actually changes.
    func refresh() {
        let current = provider()
        guard current != isOnBattery else { return }
        isOnBattery = current
        onChange?()
    }

    private func installSystemObserverIfNeeded() {
        guard observesSystem, runLoopSource == nil else { return }
        let context = Unmanaged.passRetained(ObserverContext(monitor: self))
        guard
            let source = IOPSNotificationCreateRunLoopSource(
                { contextPointer in
                    guard let contextPointer else { return }
                    let context = Unmanaged<ObserverContext>.fromOpaque(contextPointer)
                        .takeUnretainedValue()
                    guard let monitor = context.monitor else { return }
                    Task { @MainActor in
                        monitor.refresh()
                    }
                }, context.toOpaque()
            )?.takeRetainedValue()
        else {
            context.release()
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        runLoopSource = source
        observerContext = context
    }

    /// Reads the power source currently supplying the Mac via IOKit.
    nonisolated static func currentIsOnBattery() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return false }
        guard
            let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
        else { return false }
        return type == (kIOPSBatteryPowerValue as String)
    }
}
