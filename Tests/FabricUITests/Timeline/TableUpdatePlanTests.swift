import Foundation
import FabricUI
import Testing

/// The table operations a diff turns into (ES 1.8.4, 1.8.5): replayed on the old identities they produce the new list,
/// and a moved item is moved rather than removed and inserted.
@Suite
struct TableUpdatePlanTests {
    /// An identified item for diffing.
    struct Item: Identifiable, Equatable {
        /// Identity.
        let id: Int
        let content: Int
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
    /// the old identities yields the new identities, and every
    /// kept item that changed place is moved, never removed.
    @Test func replayedPlanProducesTheNewListForRandomEdits() {
        var seed = UInt64(0x51A7)
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(max(bound, 1)))
        }
        var mismatches = 0
        var extraRemovals = 0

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
            let plan = TableUpdatePlan(from: old, to: new)
            if Self.replay(plan.batches, on: old.map(\.id), new: new.map(\.id)) != new.map(\.id) {
                mismatches += 1
            }
            let kept = Set(new.map(\.id)).intersection(old.map(\.id))
            let removals = plan.batches.reduce(0) { total, batch in
                if case .remove(let indices) = batch { return total + indices.count }
                return total
            }
            extraRemovals += removals - (old.count - kept.count)
        }

        #expect(mismatches == 0)
        #expect(extraRemovals == 0)
    }

    /// A first page of rows is one insertion call, not one per row.
    @Test func runOfInsertionsIsOneBatch() {
        let new = (0..<100).map { Item(id: $0, content: 0) }

        let plan = TableUpdatePlan(from: [], to: new)

        #expect(plan.batches == [.insert(IndexSet(integersIn: 0..<100))])
    }

    /// One item moved to the front is one move, and an item whose content changed is an update at its new position.
    @Test func movedItemIsOneMoveAndChangedItemIsAnUpdate() {
        let old = [Item(id: 1, content: 0), Item(id: 2, content: 0), Item(id: 3, content: 0)]
        let new = [Item(id: 3, content: 0), Item(id: 1, content: 0), Item(id: 2, content: 5)]

        let plan = TableUpdatePlan(from: old, to: new)

        #expect(plan.batches == [.move(from: 2, to: 0)])
        #expect(plan.updates == [2])
    }

    /// A changed cell kind needs a fresh view, while a plain edit updates the existing one.
    @Test func replacedItemsAreRemovedAndInsertedAgainInsteadOfUpdated() {
        let old = (0..<6).map { Item(id: $0, content: 0) }
        let new = [Item(id: 1, content: 0), Item(id: 2, content: 7), Item(id: 3, content: 7), Item(id: 4, content: 7), Item(id: 9, content: 0), Item(id: 5, content: 0)]

        let plan = TableUpdatePlan(from: old, to: new) { _, row in row.id == 2 || row.id == 4 }

        #expect(plan.batches == [.remove(IndexSet([0, 2, 4])), .insert(IndexSet([1, 3, 4]))])
        #expect(plan.updates == [2])
        #expect(Self.replay(plan.batches, on: old.map(\.id), new: new.map(\.id)) == new.map(\.id))
    }
}
