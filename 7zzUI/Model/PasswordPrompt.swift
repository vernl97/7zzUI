//
//  PasswordPrompt.swift
//  7zzUI
//
//  The state behind a password sheet, and the job waiting on it.
//

import Foundation
import Observation

/// A sheet's worth of state, with exactly one way out.
@MainActor @Observable
final class PasswordPrompt: Identifiable {
    let id: UUID
    let archiveName: String
    let incorrect: Bool
    let offersKeychain: Bool

    var password = ""
    var remember = false

    private var finish: ((PasswordAnswer?) -> Void)?

    init(
        id: UUID = UUID(), archiveName: String, incorrect: Bool, offersKeychain: Bool,
        finish: @escaping (PasswordAnswer?) -> Void
    ) {
        self.id = id
        self.archiveName = archiveName
        self.incorrect = incorrect
        self.offersKeychain = offersKeychain
        self.finish = finish
    }

    /// Resumes the waiting job. Idempotent, because a sheet can be dismissed
    /// in more ways than it has buttons and resuming twice is a crash.
    func submit() {
        let answer = PasswordAnswer(password: password, remember: remember && offersKeychain)
        complete(password.isEmpty ? nil : answer)
    }

    func cancel() { complete(nil) }

    private func complete(_ answer: PasswordAnswer?) {
        guard let finish else { return }
        self.finish = nil
        finish(answer)
    }
}
