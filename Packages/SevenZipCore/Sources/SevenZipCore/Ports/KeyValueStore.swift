import Foundation

/// Minimal key-value preference seam so settings models can be tested without `UserDefaults.standard`.
// periphery:ignore - public SevenZipCore port consumed by SevenZipCoreTests and holdouts
public protocol KeyValueStore: Sendable {
    func string(forKey defaultName: String) -> String?
    func bool(forKey defaultName: String) -> Bool
    func integer(forKey defaultName: String) -> Int
    func double(forKey defaultName: String) -> Double
    func data(forKey defaultName: String) -> Data?
    func object(forKey defaultName: String) -> Any?
    func set(_ value: Any?, forKey defaultName: String)
    func removeObject(forKey defaultName: String)
}

/// Production `KeyValueStore` backed by `UserDefaults`.
// periphery:ignore - production adapter for KeyValueStore
public final class UserDefaultsKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func string(forKey defaultName: String) -> String? {
        defaults.string(forKey: defaultName)
    }

    public func bool(forKey defaultName: String) -> Bool {
        defaults.bool(forKey: defaultName)
    }

    public func integer(forKey defaultName: String) -> Int {
        defaults.integer(forKey: defaultName)
    }

    public func double(forKey defaultName: String) -> Double {
        defaults.double(forKey: defaultName)
    }

    public func data(forKey defaultName: String) -> Data? {
        defaults.data(forKey: defaultName)
    }

    public func object(forKey defaultName: String) -> Any? {
        defaults.object(forKey: defaultName)
    }

    public func set(_ value: Any?, forKey defaultName: String) {
        defaults.set(value, forKey: defaultName)
    }

    public func removeObject(forKey defaultName: String) {
        defaults.removeObject(forKey: defaultName)
    }
}
