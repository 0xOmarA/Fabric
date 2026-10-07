import FabricPresentation
import Foundation
import FabricUI
import Testing

/// The table operations a diff turns into (ES 1.8.4, 1.8.5): replayed on the old identities they produce the new list,
/// and a moved item is moved rather than removed and inserted.
@Suite(.timeLimit(.minutes(1)))
struct TableUpdatePlanTests {
    /// An identified item for diffing.
    struct Item: Identifiable, Equatable {
        /// Identity.
        let id: Int
        /// Content.
        let content: Int
    }

    /// The identities `operations` turn `old` into, applying each as a table does.
    static func replay(_ operations: [TableOperation], on old: [Int], new: [Int]) -> [Int] {
        var rows = old
        for operation in operations {
            switch operation {
            case .remove(let index): rows.remove(at: index)
            case .insert(let index): rows.insert(new[index], at: index)
            case .move(let from, let to):
                let moved = rows.remove(at: from)
                rows.insert(moved, at: to)
            }
        }
        return rows
    }

    /// The identities `batches` turn `old` into, applying each as a table does: a removal set indexes the rows before
    /// it, an insertion set the rows after it.
    static func replay(_ batches: [TableBatch], on old: [Int], new: [Int]) -> [Int] {
        var rows = old
        for batch in batches {
            switch batch {
            case .remove(let indexes):
                for index in indexes.reversed() {
                    rows.remove(at: index)
                }
            case .insert(let indexes):
                for index in indexes {
                    rows.insert(new[index], at: index)
                }
            case .move(let from, let to):
                let moved = rows.remove(at: from)
                rows.insert(moved, at: to)
            }
        }
        return rows
    }

    /// For 300 seeded random edits of a list (removals, insertions, moves and content changes), the plan replayed on
    /// the old identities yields the new identities, operation by operation and in merged batches alike, and every
    /// kept item that changed place is moved, never removed.
    @Test func replayedPlanProducesTheNewListForRandomEdits() {
        // Arrange
        var seed = UInt64(0x51A7)
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(max(bound, 1)))
        }
        var mismatches = 0
        var batchMismatches = 0
        var extraRemovals = 0

        // Act
        for _ in 0..<300 {
            let old = (0..<(5 + next(40))).map { Item(id: $0, content: 0) }
            var new = old.filter { _ in next(5) != 0 }.map { next(4) == 0 ? Item(id: $0.id, content: 1) : $0 }
            for _ in 0..<next(6) where !new.isEmpty {
                let item = new.remove(at: next(new.count))
                new.insert(item, at: next(new.count + 1))
            }
            for index in 0..<next(5) {
                new.insert(Item(id: 1_000 + index, content: 0), at: next(new.count + 1))
            }
            let diff = ListDiffer.diff(from: old, to: new)
            let plan = TableUpdatePlan(from: old.map(\.id), to: new.map(\.id), diff: diff)
            if Self.replay(plan.operations, on: old.map(\.id), new: new.map(\.id)) != new.map(\.id) {
                mismatches += 1
            }
            if Self.replay(plan.batches, on: old.map(\.id), new: new.map(\.id)) != new.map(\.id) {
                batchMismatches += 1
            }
            let kept = Set(new.map(\.id)).intersection(old.map(\.id))
            let removals = plan.operations.filter { if case .remove = $0 { true } else { false } }.count
            extraRemovals += removals - (old.count - kept.count)
        }

        // Assert
        #expect(mismatches == 0)
        #expect(batchMismatches == 0)
        #expect(extraRemovals == 0)
    }

    /// A first page of rows is one insertion call, not one per row.
    @Test func runOfInsertionsIsOneBatch() {
        // Arrange
        let new = (0..<100).map { Item(id: $0, content: 0) }

        // Act
        let plan = TableUpdatePlan(from: [Int](), to: new.map(\.id), diff: ListDiffer.diff(from: [Item](), to: new))

        // Assert
        #expect(plan.operations.count == 100)
        #expect(plan.batches == [.insert(IndexSet(integersIn: 0..<100))])
    }

    /// One item moved to the front is one move, and an item whose content changed is an update at its new position.
    @Test func movedItemIsOneMoveAndChangedItemIsAnUpdate() {
        // Arrange
        let old = [Item(id: 1, content: 0), Item(id: 2, content: 0), Item(id: 3, content: 0)]
        let new = [Item(id: 3, content: 0), Item(id: 1, content: 0), Item(id: 2, content: 5)]

        // Act
        let plan = TableUpdatePlan(from: old.map(\.id), to: new.map(\.id), diff: ListDiffer.diff(from: old, to: new))

        // Assert
        #expect(plan.operations == [.move(from: 2, to: 0)])
        #expect(plan.updates == [2])
    }

    /// Two changed items named as replaced (their row kind changed) after a removal are removed and inserted again at
    /// their new positions after the other operations, leave the updates, and the replayed plan still yields the new
    /// list; a replaced position that is a new item is ignored.
    @Test func replacedItemsAreRemovedAndInsertedAgainInsteadOfUpdated() {
        // Arrange
        let old = (0..<6).map { Item(id: $0, content: 0) }
        let new = [Item(id: 1, content: 0), Item(id: 2, content: 7), Item(id: 3, content: 7), Item(id: 4, content: 7), Item(id: 9, content: 0), Item(id: 5, content: 0)]

        // Act
        let plan = TableUpdatePlan(from: old.map(\.id), to: new.map(\.id), diff: ListDiffer.diff(from: old, to: new), replacing: IndexSet([1, 3, 4]))

        // Assert
        #expect(plan.operations == [.remove(0), .insert(4), .remove(3), .remove(1), .insert(1), .insert(3)])
        #expect(plan.updates == [2])
        #expect(Self.replay(plan.operations, on: old.map(\.id), new: new.map(\.id)) == new.map(\.id))
        #expect(Self.replay(plan.batches, on: old.map(\.id), new: new.map(\.id)) == new.map(\.id))
    }
}
