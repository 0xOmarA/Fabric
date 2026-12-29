public import AppKit

/// A one-line upload status with room reserved for the final progress value.
open class ComposerUploadProgress: FlippedProgrammaticView {
    private static let gap: CGFloat = 6

    /// The visible upload caption.
    package let label = NSTextField(labelWithString: "")
    /// The value in a stable column.
    package let percentage = NSTextField(labelWithString: "")
    /// The width held for this locale's longest value.
    private let valueWidth: CGFloat

    /// Creates the progress line with localized finishing text and the host's theme.
    package init(captionFont: NSFont, valueFont: NSFont, ink: NSColor, valueInk: NSColor, finishing: String, complete: String) {
        let widest = [complete, finishing].map { ($0 as NSString).size(withAttributes: [.font: valueFont]).width }.max() ?? 0
        valueWidth = widest.rounded(.up) + 2 * ComposerFieldMetrics.placeholderInset
        super.init(frame: .zero)
        for field in [label, percentage] {
            field.font = captionFont
            field.textColor = ink
            field.maximumNumberOfLines = 1
            addSubview(field)
        }
        label.lineBreakMode = .byTruncatingMiddle
        percentage.textColor = valueInk
        percentage.font = valueFont
        identifier = NSUserInterfaceItemIdentifier("fabric.part.composer-upload")
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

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
        guard limit >= valueWidth else { return 0 }
        let title = label.attributedStringValue.size().width.rounded(.up) + 2 * ComposerFieldMetrics.placeholderInset
        return min(title + Self.gap + valueWidth, limit)
    }

    /// Places the caption and value above the same baseline.
    override public func layout() {
        super.layout()
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let value = min(valueWidth, bounds.width)
        let caption = max(0, bounds.width - value - Self.gap)
        percentage.alignment = rtl ? .left : .right
        label.alignment = percentage.alignment
        percentage.frame = CGRect(x: rtl ? 0 : bounds.width - value, y: 0, width: value, height: bounds.height)
        label.frame = CGRect(x: rtl ? bounds.width - caption : 0, y: 0, width: caption, height: bounds.height)
    }
}
