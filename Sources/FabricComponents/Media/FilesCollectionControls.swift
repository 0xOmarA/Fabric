public import AppKit

/// The collection that opens its selection through native keyboard and focus.
package final class FilesCollectionView: NSCollectionView {
    /// Called for Return and Space.
    package var onOpenSelection: () -> Void = {}
    /// Reports when the grid gains or loses focus.
    package var onFocus: (Bool) -> Void = { _ in }
    /// Whether the grid is the keyboard's current responder.
    package private(set) var focused = false

    /// A change in columns finishes its native transition before the next layout.
    package private(set) var isReflowing = false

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

    /// Moves the existing items to the next layout without altering their selection or identity.
    package func reflow(to layout: NSCollectionViewFlowLayout, duration: TimeInterval, restoreAnchor: () -> Void,
                        completion: @escaping @MainActor () -> Void) {
        isReflowing = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().collectionViewLayout = layout
            restoreAnchor()
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isReflowing = false
                completion()
            }
        }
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

    /// Opens the current selection when asked. AppKit handles navigation.
    override package func keyDown(with event: NSEvent) {
        if event.keyCode == Self.returnKey || event.keyCode == Self.spaceKey {
            onOpenSelection()
        } else {
            super.keyDown(with: event)
        }
    }

    /// The key code of Return.
    private static let returnKey: UInt16 = 36
    /// The key code of Space.
    private static let spaceKey: UInt16 = 49
}

/// The native segment selector follows the host window's Keyboard Navigation setting.
package final class FilesSegmentedControl: NSSegmentedControl {
    /// The current window's navigation policy.
    package var keyboardNavigation: () -> Bool = { false }

    /// The host's active navigation policy admits enabled selectors.
    override package var acceptsFirstResponder: Bool {
        isEnabled && keyboardNavigation()
    }

    /// Only a visible, focusable selector appears in the key loop.
    override package var canBecomeKeyView: Bool {
        acceptsFirstResponder && !isHiddenOrHasHiddenAncestor
    }
}

/// Native controls placed by the Files tab shell.
package enum FilesTabControls {
    /// The filename count or footer status label.
    package static func label() -> NSTextField { NSTextField(labelWithString: "") }

    /// The standard footer action.
    package static func action(titled title: String) -> NSButton { NSButton(title: title, target: nil, action: nil) }
}
