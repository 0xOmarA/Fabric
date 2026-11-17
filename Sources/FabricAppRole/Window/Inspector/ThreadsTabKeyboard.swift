package import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricSync

/// A key the Threads tab acts on (R8): Return opens the thread of the selected row's card in the thread panel, as a
/// click on its replies does; ⌥↓ and ⌥↑ select the next or previous card's root. The plain arrow keys move the selection
/// over the cards' message rows as the table moves it. None of them sends anything or marks anything read: the tab
/// reports no reading, so a selection passing over a thread leaves its unread mark as it was.
package enum ThreadsTabKeyMove: Sendable, Equatable {
    /// Return or Enter: open the selected row's thread.
    case open
    /// ⌥↓: the next card's root.
    case nextCard
    /// ⌥↑: the previous card's root.
    case previousCard

    /// The move `event` asks for; nil for any other key (the table handles it).
    package init?(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (event.keyCode, modifiers) {
        case (36, []), (76, []): self = .open
        case (125, [.option]): self = .nextCard
        case (126, [.option]): self = .previousCard
        default: return nil
        }
    }
}

extension ThreadListViewController {
    /// Acts on `move`; false when there is nothing to act on (no row selected, no card in that direction), so the key
    /// goes on up the responder chain.
    func key(_ move: ThreadsTabKeyMove) -> Bool {
        let selected = table.selectedRow
        switch move {
        case .open:
            guard rows.indices.contains(selected) else {
                return false
            }
            openThread(at: selected)
            return true
        case .nextCard, .previousCard:
            let roots = cardRoots
            guard !roots.isEmpty else {
                return false
            }
            let current = rows.indices.contains(selected) ? roots.lastIndex { $0 <= selected } : nil
            let target: Int? =
                switch (move, current) {
                case (.nextCard, nil): roots.first
                case (.nextCard, let index?): roots.indices.contains(index + 1) ? roots[index + 1] : nil
                case (.previousCard, nil): nil
                case (.previousCard, let index?): index > 0 && selected == roots[index] ? roots[index - 1] : roots[index]
                case (.open, _): nil
                }
            guard let target, target != selected else {
                return false
            }
            table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
            table.scrollRowToVisible(target)
            return true
        }
    }

    /// The row of each card's root (its first message row), top to bottom.
    package var cardRoots: [Int] {
        rows.indices.filter { index in
            let row = rows[index]
            return row.item?.id == TimelineRowID.item(.event(row.id.root))
        }
    }
}
