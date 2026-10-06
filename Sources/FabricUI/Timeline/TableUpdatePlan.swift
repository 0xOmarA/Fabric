package import AppKit
package import FabricPresentation

/// The table operations that turn the rows a table shows into the next rows, in the order `NSTableView` applies them
/// inside one `beginUpdates`/`endUpdates` (ES 1.8.4, 1.8.5).
///
/// `ListDiff` speaks of old and new positions; a table applies each operation to its current rows, so the plan
/// replays the diff on the old identities: removals from the end first, then a walk over the new list that inserts
/// new items and moves kept ones into place. A moved row keeps its row view (selection and keyboard focus follow it,
/// attack R1-P16); updated rows are reported separately so the caller reconfigures their views in place instead of
/// replacing them.
///
/// ```swift
/// let plan = TableUpdatePlan(from: shown.map(\.id), to: next.map(\.id), diff: diff)
/// table.beginUpdates(); plan.apply(to: table); table.endUpdates()
/// ```
nonisolated package struct TableUpdatePlan: Equatable {
    /// The operations in application order.
    package let operations: [TableOperation]
    /// Positions in the new list of kept rows whose content changed.
    package let updates: [Int]

    /// The plan from the identities `old` to `new` whose diff is `diff` (computed between the same two lists).
    package init<ID: Hashable>(from old: [ID], to new: [ID], diff: ListDiff) {
        var current = old
        var operations: [TableOperation] = []
        for index in diff.removals.sorted(by: >) where current.indices.contains(index) {
            current.remove(at: index)
            operations.append(.remove(index))
        }
        let inserted = Set(diff.insertions)
        for (index, id) in new.enumerated() {
            if inserted.contains(index) {
                current.insert(id, at: min(index, current.count))
                operations.append(.insert(index))
                continue
            }
            guard index < current.count, current[index] != id else {
                continue
            }
            guard let from = current[index...].firstIndex(of: id) else {
                current.insert(id, at: min(index, current.count))
                operations.append(.insert(index))
                continue
            }
            current.remove(at: from)
            current.insert(id, at: index)
            operations.append(.move(from: from, to: index))
        }
        self.operations = operations
        updates = diff.updates
    }

    /// Whether the plan changes nothing.
    package var isEmpty: Bool {
        operations.isEmpty && updates.isEmpty
    }

    /// Applies the operations to `table`, which must be inside `beginUpdates`; nothing animates, so no Core Animation
    /// work runs for rows outside the visible bounds (ES-B11).
    @MainActor package func apply(to table: NSTableView) {
        for operation in operations {
            switch operation {
            case .remove(let index): table.removeRows(at: IndexSet(integer: index), withAnimation: [])
            case .insert(let index): table.insertRows(at: IndexSet(integer: index), withAnimation: [])
            case .move(let from, let to): table.moveRow(at: from, to: to)
            }
        }
    }
}

/// One table operation, indexed into the table's rows at the moment it applies.
nonisolated package enum TableOperation: Sendable, Hashable {
    /// Remove the row at this position.
    case remove(Int)
    /// Insert a row at this position.
    case insert(Int)
    /// Move the row at one position to another, keeping its view.
    case move(from: Int, to: Int)
}
