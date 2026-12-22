import Foundation
import SevenZipCore
import SevenZipTestSupport
import Testing

struct PortsTests {
    @Test func fixedClockAdvancesDeterministically() {
        let start = Date(timeIntervalSince1970: 1_750_000_000)
        let clock = FixedClock(now: start)
        #expect(clock.now == start)
        clock.advance(by: 42.5)
        #expect(clock.now == start.addingTimeInterval(42.5))
    }

    @Test func inMemoryKeyValueStoreReadsWritesAndRemoves() {
        let store = InMemoryKeyValueStore()
        #expect(store.string(forKey: "k") == nil)
        #expect(!store.bool(forKey: "flag"))
        store.set("value", forKey: "k")
        store.set(true, forKey: "flag")
        store.set(7, forKey: "count")
        store.set(2.5, forKey: "ratio")
        let payload = Data([1, 2, 3])
        store.set(payload, forKey: "blob")
        #expect(store.string(forKey: "k") == "value")
        #expect(store.bool(forKey: "flag"))
        #expect(store.integer(forKey: "count") == 7)
        #expect(store.double(forKey: "ratio") == 2.5)
        #expect(store.data(forKey: "blob") == payload)
        #expect(store.object(forKey: "k") as? String == "value")
        store.removeObject(forKey: "k")
        #expect(store.string(forKey: "k") == nil)
    }

    @Test func accessibilityIDsAreNonEmptyAndUnique() {
        let ids = [
            AccessibilityID.Main.jobList,
            AccessibilityID.Browser.extractButton,
            AccessibilityID.Browser.inspectorToggle,
            AccessibilityID.Compress.formatPicker,
            AccessibilityID.Progress.jobList,
            AccessibilityID.Progress.cancelAllButton,
            AccessibilityID.Settings.tabs,
        ]
        #expect(ids.allSatisfy { !$0.isEmpty })
        #expect(Set(ids).count == ids.count)
    }
}
