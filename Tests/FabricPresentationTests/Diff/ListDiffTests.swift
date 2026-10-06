import FabricPresentation
import Testing

/// The identity differ (ES 1.8.4, 1.8.5): removals, insertions, the fewest moves and content updates, checked by
/// applying the diff to the old list and comparing with the new one.
@Suite
struct ListDiffTests {
    /// A list where one item left, one arrived, one moved from the end to the front and one changed content: the diff
    /// names exactly those, and replaying it on the old list gives the new list.
    @Test func diffNamesRemovalsInsertionsTheFewestMovesAndUpdates() {
        // Arrange
        let old = [Row(id: "a", text: "1"), Row(id: "b", text: "1"), Row(id: "c", text: "1"), Row(id: "d", text: "1"), Row(id: "e", text: "1")]
        let new = [Row(id: "e", text: "1"), Row(id: "a", text: "1"), Row(id: "c", text: "2"), Row(id: "d", text: "1"), Row(id: "f", text: "1")]

        // Act
        let diff = ListDiffer.diff(from: old, to: new)
        let replayed = Self.replay(diff, old: old, new: new)

        // Assert
        #expect(diff.removals == [1])
        #expect(diff.insertions == [4])
        #expect(diff.moves == [ListMove(from: 4, to: 0)])
        #expect(diff.updates == [2])
        #expect(replayed == new)
    }

    /// Equal lists give an empty diff; a first list inserts everything.
    @Test func equalListsGiveNoChangesAndAFirstListInsertsEverything() {
        // Arrange
        let rows = (0..<50).map { Row(id: "r\($0)", text: "\($0)") }

        // Act
        let same = ListDiffer.diff(from: rows, to: rows)
        let first = ListDiff.inserting(count: rows.count)

        // Assert
        #expect(same.isEmpty)
        #expect(first.insertions == Array(0..<50))
        #expect(first.removals.isEmpty)
    }

    /// The new list rebuilt from the old one and the diff alone: kept items in their old order minus the moved ones,
    /// moved and inserted items placed at their new positions, updated contents taken from the new list.
    static func replay(_ diff: ListDiff, old: [Row], new: [Row]) -> [Row] {
        let removed = Set(diff.removals)
        let movedFrom = Set(diff.moves.map(\.from))
        var staying = old.enumerated().filter { !removed.contains($0.offset) && !movedFrom.contains($0.offset) }.map(\.element)
        var placed: [Int: Row] = [:]
        for move in diff.moves {
            placed[move.to] = old[move.from]
        }
        for index in diff.insertions {
            placed[index] = new[index]
        }
        var result: [Row] = []
        for index in 0..<new.count {
            if let row = placed[index] {
                result.append(row)
            } else {
                result.append(staying.removeFirst())
            }
        }
        for index in diff.updates {
            result[index] = new[index]
        }
        return result
    }
}

/// A row of a test list.
struct Row: Identifiable, Equatable, Sendable {
    /// Its identity.
    let id: String
    /// Its content.
    let text: String
}
