public import AppKit

/// The C58 explanation beneath a list of custom emoji in an encrypted room.
open class ComposerCompletionFooter: NSView {
    /// The shield slot aligns with the completion row's gutter.
    package static let glyphSize: CGFloat = 11
    /// The smaller supplementary text stands apart from completion titles.
    package static let fontSize: CGFloat = 11.5
    /// The shield's width and height.
    private static let glyphSlot: CGFloat = 12
    /// The distance from the leading edge to the sentence.
    private static let leading: CGFloat = 30
    /// The sentence's trailing margin.
    private static let trailing: CGFloat = 12
    /// There is room above and below each line.
    private static let verticalInset: CGFloat = 7
    /// The footer has a full-height single line at its widest.
    private static let singleLineHeight: CGFloat = 29
    /// A short line still receives its full font metrics.
    private static let sentenceMinimum: CGFloat = 15

    /// The rule separating results from the explanation.
    private let rule: ComposerSurfacePlate
    /// The decorative shield.
    private let shield = NSImageView()
    /// The full explanation remains readable even on a narrow popup.
    package let label = NSTextField(wrappingLabelWithString: "")

    /// Uses the same dynamic theme roles as the list above it.
    package init(image: NSImage?, font: NSFont, ink: NSColor, divider: @escaping () -> NSColor) {
        rule = ComposerSurfacePlate(radius: 0) { (divider(), nil) }
        super.init(frame: .zero)
        shield.image = image
        shield.contentTintColor = ink
        shield.setAccessibilityElement(false)
        shield.cell?.setAccessibilityElement(false)
        label.font = font
        label.textColor = ink
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        [rule, shield, label].forEach(addSubview)
    }

    /// The parent list creates the footer in code.
    public required init?(coder: NSCoder) { nil }

    /// Lays out the explanation from the top edge of the popup.
    override public var isFlipped: Bool { true }

    /// The popup's height grows with the whole explanation.
    package static func height(of text: String, width: CGFloat, font: NSFont) -> CGFloat {
        let available = max(width - leading - trailing, 1)
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font])
        return max(singleLineHeight, ceil(measured.height) + 2 * verticalInset)
    }

    /// The footer exists only while the current completions need this explanation.
    package func show(_ text: String?) {
        label.stringValue = text ?? ""
        isHidden = text == nil
        needsLayout = true
    }

    /// The first line and glyph share a vertical centre.
    override public func layout() {
        super.layout()
        let inset = Self.verticalInset
        let side = Self.glyphSlot
        rule.frame = CGRect(x: 0, y: 0, width: bounds.width, height: ComposerFieldMetrics.edge)
        shield.frame = CGRect(x: Self.trailing, y: inset + (Self.sentenceMinimum - side) / 2, width: side, height: side)
        label.frame = CGRect(x: Self.leading, y: inset, width: max(bounds.width - Self.leading - Self.trailing, 0),
                             height: max(bounds.height - 2 * inset, Self.sentenceMinimum))
    }
}
