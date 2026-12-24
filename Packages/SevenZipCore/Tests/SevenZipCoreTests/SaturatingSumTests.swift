import SevenZipCore
import Testing

struct SaturatingSumTests {
    @Test func aSumThatDoesNotFitStopsAtTheLargestValue() {
        #expect(UInt64(2).addingSaturated(3) == 5)
        #expect((UInt64(1) << 63).addingSaturated(1 << 63) == .max)
        #expect(UInt64.max.addingSaturated(1) == .max)
    }
}
