public import AppKit

/// A table cell that presents one accessibility element and lets the underlying row receive pointer input.
open class MessageCellView: NSView {
    /// The host gives the cell its reusable identity and the semantic child for its row.
    package init(frame: CGRect, element: MessageAccessibilityCell, identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: frame)
        self.identifier = identifier
        element.frame = bounds
        element.autoresizingMask = [.width, .height]
        addSubview(element)
        setAccessibilityElement(false)
    }

    /// The host constructs the cell directly.
    public required init?(coder: NSCoder) { nil }

    /// The cell uses the row's top-down coordinates.
    public override var isFlipped: Bool { true }

    /// The underlying row owns its pointer targets.
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
