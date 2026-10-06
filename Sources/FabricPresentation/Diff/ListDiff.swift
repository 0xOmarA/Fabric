/// The changes that turn one list of identified items into the next: what a table applies inside one
/// `beginUpdates`/`endUpdates` (ES 1.8.4, 1.8.5).
///
/// Lists are diffed by identity (room ID, timeline item ID), so an item that changed keeps its row and is
/// reloaded, an item that moved is moved rather than removed and inserted (selection and keyboard focus follow
/// it, attack R1-P16), and the moves are the fewest possible: the items on a longest increasing run of old
/// positions stay put and only the others move.
///
/// ```swift
/// let diff = ListDiffer.diff(from: shown, to: built)
/// table.removeRows(at: diff.removals); table.insertRows(at: diff.insertions)
/// ```
nonisolated package struct ListDiff: Sendable, Equatable {
    /// Positions in the old list of items that are gone, ascending.
    package let removals: [Int]
    /// Positions in the new list of items that are new, ascending.
    package let insertions: [Int]
    /// Items that kept their identity but changed place, from old to new position, in new order.
    package let moves: [ListMove]
    /// Positions in the new list of kept items whose content changed, ascending.
    package let updates: [Int]

    /// A diff from its parts.
    package init(removals: [Int], insertions: [Int], moves: [ListMove], updates: [Int]) {
        self.removals = removals
        self.insertions = insertions
        self.moves = moves
        self.updates = updates
    }

    /// The diff of a first list: every item inserted.
    package static func inserting(count: Int) -> ListDiff {
        ListDiff(removals: [], insertions: Array(0..<count), moves: [], updates: [])
    }

    /// Whether the lists were equal.
    package var isEmpty: Bool {
        removals.isEmpty && insertions.isEmpty && moves.isEmpty && updates.isEmpty
    }
}

/// One item that changed place.
nonisolated package struct ListMove: Sendable, Hashable {
    /// Its position in the old list.
    package let from: Int
    /// Its position in the new list.
    package let to: Int

    /// A move from its positions.
    package init(from: Int, to: Int) {
        self.from = from
        self.to = to
    }
}

/// Computes `ListDiff`s in O(n log n): one pass to index both lists, a longest increasing subsequence of the old
/// positions of the kept items in new order, and a comparison of each kept item's content.
nonisolated package enum ListDiffer {
    /// The diff from `old` to `new`. Identities must be unique within each list; a repeated identity counts at its
    /// first position only.
    package static func diff<Item: Identifiable & Equatable>(from old: [Item], to new: [Item]) -> ListDiff {
        let oldPositions = positions(of: old)
        let newPositions = positions(of: new)
        let removals = old.indices.filter { newPositions[old[$0].id] == nil || oldPositions[old[$0].id] != $0 }
        var insertions: [Int] = []
        var kept: [KeptItem] = []
        for (index, item) in new.enumerated() {
            guard newPositions[item.id] == index, let from = oldPositions[item.id] else {
                insertions.append(index)
                continue
            }
            kept.append(KeptItem(from: from, to: index))
        }
        let staying = Set(longestIncreasingRun(of: kept.map(\.from)))
        let moves = kept.enumerated().filter { !staying.contains($0.offset) }.map { ListMove(from: $0.element.from, to: $0.element.to) }
        let updates = kept.filter { old[$0.from] != new[$0.to] }.map(\.to)
        return ListDiff(removals: removals, insertions: insertions, moves: moves, updates: updates)
    }

    /// The first position of each identity.
    private static func positions<Item: Identifiable>(of items: [Item]) -> [Item.ID: Int] {
        var positions: [Item.ID: Int] = [:]
        positions.reserveCapacity(items.count)
        for (index, item) in items.enumerated() where positions[item.id] == nil {
            positions[item.id] = index
        }
        return positions
    }

    /// The offsets into `values` of one longest strictly increasing subsequence (patience sorting).
    private static func longestIncreasingRun(of values: [Int]) -> [Int] {
        var tails: [Int] = []
        var predecessor = [Int?](repeating: nil, count: values.count)
        for (offset, value) in values.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if values[tails[middle]] < value {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            if low > 0 {
                predecessor[offset] = tails[low - 1]
            }
            if low == tails.count {
                tails.append(offset)
            } else {
                tails[low] = offset
            }
        }
        var run: [Int] = []
        var cursor = tails.last
        while let current = cursor {
            run.append(current)
            cursor = predecessor[current]
        }
        return run.reversed()
    }
}

/// A kept item's old and new positions.
nonisolated private struct KeptItem {
    /// Old position.
    let from: Int
    /// New position.
    let to: Int
}
