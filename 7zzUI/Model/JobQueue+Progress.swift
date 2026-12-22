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
        let coalescer = ProgressCoalescer { progress in
            job.record(progress)
        }
        // The engine calls back from its own thread. `Job` is main-actor
        // isolated, so all this closure may do with it is hop back — through
        // the coalescer, which keeps at most one drain task per job in flight.
        return { progress in
            guard throttle.allow() else { return }
            coalescer.offer(progress)
        }
    }

    func provider(_ password: String?) -> PasswordProvider? {
        guard let password else { return nil }
        return { password }
    }
}
