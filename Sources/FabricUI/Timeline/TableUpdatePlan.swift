package import AppKit

/// Compare the rows actually on screen with the final rows, after filtering and local echoes.
/// Carry the old positions of retained rows through removals, moves and insertions in that order.
/// A changed row keeps its view unless the new content needs a different cell type.
nonisolated package struct TableUpdatePlan: Equatable {
    package let batches: [TableBatch]
    package let updates: [Int]

    package init<Item: Identifiable & Equatable>(
        from old: [Item], to new: [Item], replacing: (Item, Item) -> Bool = { _, _ in false }
    ) {
        guard !old.isEmpty else {
            batches = new.isEmpty ? [] : [.insert(IndexSet(integersIn: new.indices))]
            updates = []
            return
        }

        // Only the first occurrence can reuse a view if a page repeats an identity.
        var previous: [Item.ID: Int] = [:]
        previous.reserveCapacity(old.count)
        for index in old.indices.reversed() {
            previous[old[index].id] = index
        }
        var retained = Array(repeating: false, count: old.count)
        var order: [Int] = []
        var inserted = IndexSet()
        var changed: [Int] = []
        for (index, item) in new.enumerated() {
            guard let before = previous.removeValue(forKey: item.id) else {
                inserted.insert(index)
                continue
            }
            if old[before] != item {
                if replacing(old[before], item) {
                    inserted.insert(index)
                    continue
                }
                changed.append(index)
            }
            retained[before] = true
            order.append(before)
        }

        var edits: [TableBatch] = []
        let removed = IndexSet(old.indices.filter { !retained[$0] })
        if !removed.isEmpty { edits.append(.remove(removed)) }
        if !order.elementsEqual(old.indices.lazy.filter({ retained[$0] })) {
            var current = old.indices.filter { retained[$0] }
            for (to, row) in order.enumerated() where current[to] != row {
                guard let from = current[to...].firstIndex(of: row) else { continue }
                current.insert(current.remove(at: from), at: to)
                edits.append(.move(from: from, to: to))
            }
        }
        if !inserted.isEmpty { edits.append(.insert(inserted)) }
        batches = edits
        updates = changed
    }

    package var isEmpty: Bool { batches.isEmpty && updates.isEmpty }

    @MainActor package func apply(to table: NSTableView, animation: NSTableView.AnimationOptions = []) {
        for batch in batches {
            switch batch {
            case .remove(let rows): table.removeRows(at: rows, withAnimation: animation)
            case .insert(let rows): table.insertRows(at: rows, withAnimation: animation)
            case .move(let from, let to): table.moveRow(at: from, to: to)
            }
        }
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
