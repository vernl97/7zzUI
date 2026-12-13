//
//  PasswordStore.swift
//  7zzUI
//
//  Optional Keychain storage for archive passwords.
//
//  Saving is opt-in per prompt, never automatic. The password still reaches
//  the engine the same way it always does — through `ICryptoGetTextPassword2`,
//  in process — so nothing here widens the exposure the roadmap set out to
//  avoid: no argv, no temporary file, no subprocess.
//

import Foundation
import OSLog
import Security

/// One archive that has a password in the Keychain. Only the account name
/// (the archive's path) is read back — never `kSecValueData`, so listing the
/// saved passwords never touches the passwords themselves.
nonisolated struct SavedArchivePassword: Identifiable, Equatable, Sendable {
    let path: String

    var id: String { path }
    var name: String { URL(filePath: path).lastPathComponent }
    var folderPath: String {
        URL(filePath: path).deletingLastPathComponent().path(percentEncoded: false)
    }
    var url: URL { URL(filePath: path) }
}

nonisolated enum PasswordStore {
    private static let service = "7zzUI archive password"
    private static let log = Logger(subsystem: "com.lahloh.7zzUI", category: "keychain")

    /// Keyed by path, so moving or renaming an archive loses the saved
    /// password. That is the honest trade: an inode would survive the move and
    /// then hand the password to whatever later took the same inode.
    private static func account(for archive: URL) -> String {
        archive.standardized.path(percentEncoded: false)
    }

    static func password(for archive: URL) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: archive),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            if status != errSecItemNotFound {
                log.error("lookup failed: \(status, privacy: .public)")
            }
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String, for archive: URL) {
        guard let data = password.data(using: .utf8) else { return }
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: archive),
        ]

        var status = SecItemUpdate(
            identity as CFDictionary,
            [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = identity
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "7zzUI — \(archive.lastPathComponent)"
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status != errSecSuccess {
            log.error("save failed: \(status, privacy: .public)")
        }
    }

    static func forget(_ archive: URL) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(for: archive),
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            log.error("delete failed: \(status, privacy: .public)")
        }
    }

    /// Every archive with a saved password, sorted the way the Finder sorts
    /// names. Attributes only: asking for the data would decrypt every item
    /// just to draw a list.
    static func savedArchives() -> [SavedArchivePassword] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        guard status == errSecSuccess, let results = items as? [[String: Any]] else {
            if status != errSecItemNotFound {
                log.error("list failed: \(status, privacy: .public)")
            }
            return []
        }
        return
            results
            .compactMap { $0[kSecAttrAccount as String] as? String }
            .map(SavedArchivePassword.init(path:))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Deletes by the stored account string, so a caller that already has a
    /// path (from `savedArchives()`) need not rebuild the URL.
    static func forget(path: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: path,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            log.error("delete failed: \(status, privacy: .public)")
        }
    }

    static func forgetAll() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            log.error("delete all failed: \(status, privacy: .public)")
        }
    }

    // Async entry points for UI-side callers: Security's main-thread checker
    // flags SecItem* calls on the main thread, and a locked or slow keychain
    // can genuinely stall the UI there. The sync versions stay for tests.
    static func load(for archive: URL) async -> String? {
        await Task.detached { password(for: archive) }.value
    }

    static func discard(for archive: URL) async {
        await Task.detached { forget(archive) }.value
    }

    static func store(_ password: String, for archive: URL) async {
        await Task.detached { save(password, for: archive) }.value
    }

    static func loadSavedArchives() async -> [SavedArchivePassword] {
        await Task.detached { savedArchives() }.value
    }

    static func discard(path: String) async {
        await Task.detached { forget(path: path) }.value
    }

    static func discardAll() async {
        await Task.detached { forgetAll() }.value
    }
}
