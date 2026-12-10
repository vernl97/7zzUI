//
//  JobQueue+Progress.swift
//  7zzUI
//
//  Reporting an operation's progress to its job.
//

import AppKit
import Foundation
import Observation
import SevenZipKit

extension JobQueue {
    // MARK: - Progress

    func progressSink(_ job: Job) -> ProgressObserver {
        let throttle = ProgressThrottle()
        // The engine calls back from its own thread. `Job` is main-actor
        // isolated, so all this closure may do with it is hop back.
        return { progress in
            guard throttle.allow() else { return }
            Task { @MainActor in job.record(progress) }
        }
    }

    func provider(_ password: String?) -> PasswordProvider? {
        guard let password else { return nil }
        return { password }
    }
}
