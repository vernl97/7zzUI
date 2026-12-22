//
//  Preferences+Profiles.swift
//  7zzUI
//
//  Built-in and saved compression profiles.
//

import Foundation
import SevenZipCore

extension Preferences {
    /// Built-in first, then the person's own, in the order they were saved.
    var profiles: [CompressionProfile] { CompressionProfile.builtIn + savedProfiles }

    func profile(withID id: UUID) -> CompressionProfile {
        profiles.first { $0.id == id } ?? .normal
    }

    /// Saves `profile` under `name`, replacing a saved one of the same name.
    @discardableResult
    func save(_ profile: CompressionProfile, as name: String) -> CompressionProfile {
        var saved = profile
        saved.name = name
        if let existing = savedProfiles.firstIndex(where: { $0.name == name }) {
            saved.id = savedProfiles[existing].id
            savedProfiles[existing] = saved
        } else {
            saved.id = UUID()
            savedProfiles.append(saved)
        }
        return saved
    }

    func deleteProfile(_ id: UUID) {
        savedProfiles.removeAll { $0.id == id }
        if profileID == id { profileID = CompressionProfile.normal.id }
    }

    /// What a new archive leaves out.
    var creationExclusions: [String] { excludesSystemFiles ? excludedNames : [] }
}
