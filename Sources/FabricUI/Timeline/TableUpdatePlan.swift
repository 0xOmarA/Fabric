package import AppKit
package import FabricPresentation

/// The table operations that turn the rows a table shows into the next rows, in the order `NSTableView` applies them
/// inside one `beginUpdates`/`endUpdates` (ES 1.8.4, 1.8.5).
///
/// `ListDiff` speaks of old and new positions; a table applies each operation to its current rows, so the plan
/// replays the diff on the old identities: removals from the end first, then a walk over the new list that inserts
/// new items and moves kept ones into place. A moved row keeps its row view (selection and keyboard focus follow it,
/// attack R1-P16); updated rows are reported separately so the caller reconfigures their views in place instead of
/// replacing them. A kept row the caller names as replaced (its cell kind changed, and cells are reused by kind) is
/// removed and inserted again at its new position after everything else, so the table builds it a view of its new
/// kind; the caller then gives focus back to that view.
///
/// ```swift
/// let plan = TableUpdatePlan(from: shown.map(\.id), to: next.map(\.id), diff: diff)
/// table.beginUpdates(); plan.apply(to: table); table.endUpdates()
/// ```
nonisolated package struct TableUpdatePlan: Equatable {
    /// The operations in application order.
    package let operations: [TableOperation]
    /// Positions in the new list of kept rows whose content changed and whose views are reconfigured in place.
    package let updates: [Int]

    /// The plan from the identities `old` to `new` whose diff is `diff` (computed between the same two lists); the kept
    /// rows at the new positions `replaced` get new views instead of being reconfigured, and are left out of
    /// `updates`. Positions that are not kept rows of `new` are ignored.
    package init<ID: Hashable>(from old: [ID], to new: [ID], diff: ListDiff, replacing replaced: IndexSet = IndexSet()) {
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
        let replacements = replaced.filter { new.indices.contains($0) && !inserted.contains($0) }
        operations += replacements.reversed().map { TableOperation.remove($0) }
        operations += replacements.map { TableOperation.insert($0) }
        self.operations = operations
        updates = diff.updates.filter { !replacements.contains($0) }
    }

    /// Whether the plan changes nothing.
    package var isEmpty: Bool {
        operations.isEmpty && updates.isEmpty
    }

    /// Applies the operations to `table`, which must be inside `beginUpdates`; by default nothing animates, so no Core
    /// Animation work runs for rows outside the visible bounds (ES-B11). A person's sidebar fold passes its row
    /// animation (B-24). Runs of removals and of insertions go to the table as
    /// one call each, because each call costs the table a pass over its rows.
    @MainActor package func apply(to table: NSTableView, animation: NSTableView.AnimationOptions = []) {
        for batch in batches {
            switch batch {
            case .remove(let rows): table.removeRows(at: rows, withAnimation: animation)
            case .insert(let rows): table.insertRows(at: rows, withAnimation: animation)
            case .move(let from, let to): table.moveRow(at: from, to: to)
            }
        }
    }

    /// The operations with runs merged: removals of descending neighbouring rows (each applied after the one before,
    /// so together they are the rows before the run's first removal) and insertions of ascending neighbouring rows.
    package var batches: [TableBatch] {
        var batches: [TableBatch] = []
        for operation in operations {
            switch (operation, batches.last) {
            case (.remove(let index), .remove(let rows)?) where rows.first == index + 1:
                batches[batches.count - 1] = .remove(rows.union(IndexSet(integer: index)))
            case (.insert(let index), .insert(let rows)?) where rows.last == index - 1:
                batches[batches.count - 1] = .insert(rows.union(IndexSet(integer: index)))
            case (.remove(let index), _):
                batches.append(.remove(IndexSet(integer: index)))
            case (.insert(let index), _):
                batches.append(.insert(IndexSet(integer: index)))
            case (.move(let from, let to), _):
                batches.append(.move(from: from, to: to))
            }
        }
        return batches
    }
}

/// One call to the table: a run of removals or insertions as one index set, or one move.
nonisolated package enum TableBatch: Sendable, Hashable {
    /// Remove these rows, indexed before the removal.
    case remove(IndexSet)
    /// Insert rows at these final positions.
    case insert(IndexSet)
    /// Move one row.
    case move(from: Int, to: Int)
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
