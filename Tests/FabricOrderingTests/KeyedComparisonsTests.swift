import FabricOrdering
import Testing

/// The keyed comparisons compare the key and nothing else.
struct KeyedComparisonsTests {
    /// A value whose `note` is outside its key.
    private struct Noted: KeyedEquatable {
        let key: Int
        let note: String
        var equalityKey: Int { key }
    }

    /// A value ordered by `rank`, whose `label` is outside its key.
    private struct Ranked: KeyedComparable {
        let rank: Int
        let label: String
        var orderKey: Int { rank }
    }

    /// Values with the same key are equal whatever else differs, and different keys are different.
    @Test func equalityReadsOnlyTheKey() {
        // Arrange
        let one = Noted(key: 1, note: "a")

        // Act
        let sameKey = one == Noted(key: 1, note: "b")
        let otherKey = one == Noted(key: 2, note: "a")

        // Assert
        #expect(sameKey)
        #expect(!otherKey)
    }

    /// Order follows the key, and values of equal keys are equal, so sorting and equality agree.
    @Test func orderAndEqualityReadTheSameKey() {
        // Arrange
        let values = [Ranked(rank: 3, label: "c"), Ranked(rank: 1, label: "a")]

        // Act
        let sorted = values.sorted().map(\.label)

        // Assert
        #expect(sorted == ["a", "c"])
        #expect(Ranked(rank: 1, label: "z") < Ranked(rank: 2, label: "a"))
        #expect(!(Ranked(rank: 2, label: "a") < Ranked(rank: 1, label: "z")))
        #expect(Ranked(rank: 3, label: "x") == Ranked(rank: 3, label: "y"))
    }
}
