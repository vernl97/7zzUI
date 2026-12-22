//
//  OperationQoS.swift
//  7zzUI
//
//  The Foundation Quality of Service an operation's worker thread runs at.
//
//  The scheduler keeps one of these per job. Engine work reads it when it
//  starts and again at progress checkpoints, so a priority change (for
//  example switching to battery power) takes effect on running work instead
//  of only changing metadata on the job row.
//

import Darwin
import Foundation
import os

nonisolated public final class OperationQoS: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(uncheckedState: QualityOfService.default)

    init(_ qualityOfService: QualityOfService = .default) {
        state.withLock { $0 = qualityOfService }
    }

    var qualityOfService: QualityOfService {
        state.withLock { $0 }
    }

    func update(_ qualityOfService: QualityOfService) {
        state.withLock { $0 = qualityOfService }
    }

    /// Applies the current value to the calling thread. The engine calls this
    /// on its operation thread and from progress callbacks.
    func applyToCurrentThread() {
        let desired = Self.qosClass(for: qualityOfService)
        guard qos_class_self() != desired else { return }
        _ = pthread_set_qos_class_self_np(desired, 0)
    }

    /// The QoS class the calling thread actually has right now, read back
    /// from pthreads so tests observe the real execution class.
    static func currentThreadQualityOfService() -> QualityOfService {
        qualityOfService(for: qos_class_self())
    }

    static func qosClass(for qualityOfService: QualityOfService) -> qos_class_t {
        switch qualityOfService {
        case .background: QOS_CLASS_BACKGROUND
        case .utility: QOS_CLASS_UTILITY
        case .default: QOS_CLASS_DEFAULT
        case .userInitiated: QOS_CLASS_USER_INITIATED
        case .userInteractive: QOS_CLASS_USER_INTERACTIVE
        @unknown default: QOS_CLASS_DEFAULT
        }
    }

    static func qualityOfService(for qosClass: qos_class_t) -> QualityOfService {
        switch qosClass.rawValue {
        case QOS_CLASS_BACKGROUND.rawValue: .background
        case QOS_CLASS_UTILITY.rawValue: .utility
        case QOS_CLASS_DEFAULT.rawValue: .default
        case QOS_CLASS_USER_INITIATED.rawValue: .userInitiated
        case QOS_CLASS_USER_INTERACTIVE.rawValue: .userInteractive
        default: .default
        }
    }
}
