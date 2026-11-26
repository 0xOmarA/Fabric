public import AppKit

/// A section's label in the composer's completion list (C-424): Slack's list heading, 12 pt Semibold in the meta ink,
/// 24 pt tall, its words at the rows' 16 pt inset so they line up with the titles below. VoiceOver reads it as text.
open class ComposerCompletionSectionHeader: NSView {
    /// The heading's height.
    package static let height: CGFloat = 24
    /// The heading's type size.
    package static let fontSize: CGFloat = 12
    /// The words.
    package let label: NSTextField

    /// A heading saying `title` in `font` and `ink`.
    package init(title: String, font: NSFont, ink: NSColor) {
        label = NSTextField(labelWithString: title)
        super.init(frame: CGRect(x: 0, y: 0, width: ComposerCompletionPlacement.width, height: Self.height))
        label.font = font
        label.textColor = ink
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
    }

    /// The list creates its headings in code.
    public required init?(coder: NSCoder) { nil }

    /// Lays out from the top edge.
    override public var isFlipped: Bool { true }

    /// The words sit at the rows' inset, centred in the heading's height.
    override public func layout() {
        super.layout()
        let inset = CompactListRowVariant.completionInset
        let size = label.intrinsicContentSize
        label.frame = CGRect(x: inset, y: ((bounds.height - size.height) / 2).rounded(), width: max(bounds.width - 2 * inset, 0), height: size.height)
    }

    /// A heading is never a click target: a click on it chooses nothing.
    override public func hitTest(_ point: NSPoint) -> NSView? { nil }
}
