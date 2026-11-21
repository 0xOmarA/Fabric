public import AppKit

/// A C56 progress pill above the composer stays the same width while its label and percentage update.
open class ComposerUploadProgress: ComposerSurfacePlate {
    /// The independent overlay's height and distance from the field.
    package static let height: CGFloat = 28
    /// The space between the bottom of the pill and the glass.
    package static let gapAboveBox: CGFloat = 14
    /// The caption's leading padding.
    private static let leading: CGFloat = 24
    /// The percentage's trailing padding.
    private static let trailing: CGFloat = 16
    /// The space between caption and percentage.
    private static let gap: CGFloat = 40
    /// The native labels' line height.
    private static let lineHeight: CGFloat = 20
    /// The measured upload typography.
    package static let fontSize: CGFloat = 15

    /// The visible upload caption.
    package let label = NSTextField(labelWithString: "")
    /// The value in a stable column.
    package let percentage = NSTextField(labelWithString: "")
    /// The width held for this locale's longest value.
    private let valueWidth: CGFloat

    /// Creates the progress pill with localized finishing text and the host's theme.
    package init(captionFont: NSFont, valueFont: NSFont, ink: NSColor, fill: NSColor, finishing: String, complete: String) {
        let widest = [complete, finishing].map { ($0 as NSString).size(withAttributes: [.font: valueFont]).width }.max() ?? 0
        valueWidth = widest.rounded(.up) + 2 * ComposerFieldMetrics.placeholderInset
        super.init(radius: Self.height / 2) { (fill, nil) }
        for field in [label, percentage] {
            field.font = captionFont
            field.textColor = ink
            field.maximumNumberOfLines = 1
            addSubview(field)
        }
        label.lineBreakMode = .byTruncatingMiddle
        percentage.alignment = .right
        percentage.font = valueFont
        identifier = NSUserInterfaceItemIdentifier("fabric.part.composer-upload")
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

    /// The upload progress is composed in code.
    public required init?(coder: NSCoder) { nil }

    /// Updates spoken and visible progress together.
    package func show(caption: String, value: String) {
        label.stringValue = caption
        percentage.stringValue = value
        setAccessibilityLabel(caption)
        setAccessibilityValue(value)
        needsLayout = true
    }

    /// Fits the displayed caption and the reserved value column within the composer width.
    package func width(limit: CGFloat) -> CGFloat {
        let title = label.attributedStringValue.size().width.rounded(.up) + 2 * ComposerFieldMetrics.placeholderInset
        return min(Self.leading + title + Self.gap + valueWidth + Self.trailing, max(limit, 0))
    }

    /// Places the caption and value above the same baseline.
    override public func layout() {
        super.layout()
        let top = ((bounds.height - Self.lineHeight) / 2).rounded()
        percentage.frame = CGRect(x: bounds.width - Self.trailing - valueWidth, y: top, width: valueWidth, height: Self.lineHeight)
        label.frame = CGRect(
            x: Self.leading, y: top, width: max(percentage.frame.minX - Self.gap - Self.leading, 0), height: Self.lineHeight)
    }
}
