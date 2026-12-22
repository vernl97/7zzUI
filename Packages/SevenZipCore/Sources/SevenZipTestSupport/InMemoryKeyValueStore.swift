import Foundation
import SevenZipCore

/// Thread-safe in-memory `KeyValueStore` for headless unit tests.
public final class InMemoryKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]

    public init(initial: [String: Any] = [:]) {
        self.storage = initial
    }

    public func string(forKey defaultName: String) -> String? {
        lock.withLock { storage[defaultName] as? String }
    }

    public func bool(forKey defaultName: String) -> Bool {
        lock.withLock { (storage[defaultName] as? Bool) ?? false }
    }

    public func integer(forKey defaultName: String) -> Int {
        lock.withLock { (storage[defaultName] as? Int) ?? 0 }
    }

    public func double(forKey defaultName: String) -> Double {
        lock.withLock { (storage[defaultName] as? Double) ?? 0 }
    }

    public func data(forKey defaultName: String) -> Data? {
        lock.withLock { storage[defaultName] as? Data }
    }

    public func object(forKey defaultName: String) -> Any? {
        lock.withLock { storage[defaultName] }
    }

    public func set(_ value: Any?, forKey defaultName: String) {
        _ = lock.withLock {
            if let value {
                storage[defaultName] = value
            } else {
                storage.removeValue(forKey: defaultName)
            }
        }
    }

    public func removeObject(forKey defaultName: String) {
        _ = lock.withLock {
            storage.removeValue(forKey: defaultName)
        }
    }
}
