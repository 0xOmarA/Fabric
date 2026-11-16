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
        // Arrange
        let sent = raw

        // Act
        let kept = WireNumber.count(sent)

        // Assert
        #expect(kept == count)
    }

    /// A duration is never negative and never above a century.
    @Test func millisecondsAreClamped() {
        // Arrange
        let sent: [Int64] = [.min, 30_000, .max]

        // Act
        let kept = sent.map(WireNumber.milliseconds)

        // Assert
        #expect(kept == [0, 30_000, 100 * 31_557_600_000])
    }

    /// Any other integer stays within canonical JSON's range, whose sums of two cannot leave `Int64`.
    @Test func integerStaysInCanonicalJSONRange() {
        // Arrange
        let sent: [Int64] = [.max, .min, -12]

        // Act
        let kept = sent.map(WireNumber.integer)

        // Assert
        #expect(kept == [(1 << 53) - 1, -((1 << 53) - 1), -12])
    }

    /// A timestamp inside 1970 to 9999 is kept; outside it is unknown, or pinned to the nearer edge.
    @Test func timestampsOutsideTheWindowAreUnknownOrPinned() {
        // Arrange
        let last = WireNumber.timestampWindow.upperBound
        let sent: [Int64] = [0, last, last + 1, -1, .max, .min, 1_700_000_000_000]

        // Act
        let unknownOutside = sent.map { WireNumber.instant($0)?.milliseconds }
        let pinned = sent.map { WireNumber.pinnedInstant($0).milliseconds }

        // Assert
        #expect(unknownOutside == [0, last, nil, nil, nil, nil, 1_700_000_000_000])
        #expect(pinned == [0, last, last, 0, last, 0, 1_700_000_000_000])
    }
}
