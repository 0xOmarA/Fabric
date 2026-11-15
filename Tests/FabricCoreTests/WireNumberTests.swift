import FabricCore
import Testing

/// The ranges numbers from the wire are brought into (hostile-input audit A10): every function at both ends of `Int64`,
/// at its own bounds and just past them.
struct WireNumberTests {
    /// A count is never negative and never above a billion.
    @Test(arguments: [
        (Int64.min, 0), (-1, 0), (0, 0), (7, 7), (1_000_000_000, 1_000_000_000), (1_000_000_001, 1_000_000_000), (Int64.max, 1_000_000_000),
    ] as [(Int64, Int64)])
    func countIsClamped(raw: Int64, count: Int64) {
        #expect(WireNumber.count(raw) == count)
    }

    /// A duration is never negative and never above a century.
    @Test func millisecondsAreClamped() {
        #expect(WireNumber.milliseconds(.min) == 0)
        #expect(WireNumber.milliseconds(30_000) == 30_000)
        #expect(WireNumber.milliseconds(.max) == WireNumber.durationCeiling)
        #expect(WireNumber.durationCeiling == 100 * 31_557_600_000)
    }

    /// Any other integer stays within canonical JSON's range, whose sums of two cannot leave `Int64`.
    @Test func integerStaysInCanonicalJSONRange() {
        #expect(WireNumber.integer(.max) == (1 << 53) - 1)
        #expect(WireNumber.integer(.min) == -((1 << 53) - 1))
        #expect(WireNumber.integer(-12) == -12)
    }

    /// A timestamp inside 1970 to 9999 is kept; outside it is unknown, or pinned to the nearer edge.
    @Test func timestampsOutsideTheWindowAreUnknownOrPinned() {
        let last = WireNumber.timestampWindow.upperBound
        #expect(WireNumber.instant(0) == ServerInstant(milliseconds: 0))
        #expect(WireNumber.instant(last) == ServerInstant(milliseconds: last))
        #expect(WireNumber.instant(last + 1) == nil)
        #expect(WireNumber.instant(-1) == nil)
        #expect(WireNumber.pinnedInstant(.max) == ServerInstant(milliseconds: last))
        #expect(WireNumber.pinnedInstant(.min) == ServerInstant(milliseconds: 0))
        #expect(WireNumber.pinnedInstant(1_700_000_000_000) == ServerInstant(milliseconds: 1_700_000_000_000))
    }
}
