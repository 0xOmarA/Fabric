public import AppKit

/// The collection that opens its selection through native keyboard and focus.
package final class FilesCollectionView: NSCollectionView {
    /// Called for Return and Space.
    package var onOpenSelection: () -> Void = {}
    /// Moves forward from the selection into its inline actions.
    package var focusActions: () -> Bool = { false }
    /// Escape from a filtered grid returns to the query that produced it.
    package var returnToQuery: () -> Bool = { false }
    /// A printable key starts another search while the grid has focus.
    package var typeToSearch: (NSEvent) -> Bool = { _ in false }
    /// Reports when the grid gains or loses focus.
    package var onFocus: (Bool) -> Void = { _ in }
    /// Whether the grid is the keyboard's current responder.
    package private(set) var focused = false

    /// A flow layout keeps the same gutters and row spacing for tiles and documents.
    package static func flowLayout(itemSize: CGSize? = nil) -> NSCollectionViewFlowLayout {
        let metrics = FileEntryMetrics.self
        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = metrics.gap
        layout.minimumLineSpacing = metrics.gap
        layout.sectionInset = NSEdgeInsets(top: 0, left: metrics.tabInset, bottom: metrics.gap, right: metrics.tabInset)
        if let itemSize { layout.itemSize = itemSize }
        return layout
    }

    /// Moves the existing items to tiles of `size` without altering their selection or identity, in one frame: the
    /// items take their new places in the next layout pass with no transition, and `restoreAnchor` puts the reading
    /// position back before that frame is drawn (DECISIONS.md, Motion: a resize that adds a column is final at once).
    package func reflow(itemSize size: CGSize, restoreAnchor: () -> Void) {
        guard let layout = collectionViewLayout as? NSCollectionViewFlowLayout else { return }
        if layout.itemSize != size {
            layout.itemSize = size
        } else {
            layout.invalidateLayout()
        }
        restoreAnchor()
    }

    /// The grid is a key-view stop.
    override package var acceptsFirstResponder: Bool { true }

    /// Gains the focus.
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            focused = true
            onFocus(true)
        }
        return became
    }

    /// Loses the focus.
    override package func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            focused = false
            onFocus(false)
        }
        return resigned
    }

    package func selectFirstResult() -> Bool {
        guard let section = (0..<numberOfSections).first(where: { numberOfItems(inSection: $0) > 0 }) else { return false }
        let first = IndexPath(item: 0, section: section)
        selectItems(at: [first], scrollPosition: .nearestVerticalEdge)
        delegate?.collectionView?(self, didSelectItemsAt: [first])
        return true
    }

    /// Opens the current selection when asked. AppKit handles navigation.
    override package func keyDown(with event: NSEvent) {
        if selectionIndexPaths.isEmpty, [.upArrow, .downArrow, .leftArrow, .rightArrow].contains(event.specialKey), selectFirstResult() { return }
        if event.keyCode == 53, event.modifierFlags.intersection([.shift, .control, .command, .option]).isEmpty, returnToQuery() { return }
        if event.keyCode == 48, event.modifierFlags.intersection([.shift, .control, .command, .option]).isEmpty, focusActions() { return }
        if event.keyCode == Self.returnKey || event.keyCode == Self.spaceKey {
            onOpenSelection()
        } else if !typeToSearch(event) {
            super.keyDown(with: event)
        }
    }

    /// The key code of Return.
    private static let returnKey: UInt16 = 36
    /// The key code of Space.
    private static let spaceKey: UInt16 = 49
}

/// Native controls placed by the Files tab shell.
package enum FilesTabControls {
    /// The filename count or footer status label.
    package static func label() -> NSTextField { NSTextField(labelWithString: "") }

    /// The standard footer action.
    package static func action(titled title: String) -> NSButton { NSButton(title: title, target: nil, action: nil) }
}
