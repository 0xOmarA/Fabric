package import AppKit

/// The centered fallback text used when the shell has no ordinary content.
package final class CenteredStatusLine: NSView {
    /// The two shell placements leave different amounts of room at the sides.
    package enum Region {
        /// The narrower sidebar uses 12 pt.
        case sidebar
        /// The conversation uses 24 pt.
        case conversation
    }

    /// The native wrapping label and its static-text accessibility element.
    package let label = NSTextField(wrappingLabelWithString: "")

    /// A line in the host's semantic ink and font. An absent message hides the entire line.
    package init(_ text: String? = nil, font: NSFont? = nil, color: NSColor) {
        super.init(frame: .zero)
        label.alignment = .center
        if let font { label.font = font }
        label.textColor = color
        label.cell?.setAccessibilityRole(.staticText)
        label.frame = bounds
        label.autoresizingMask = [.width, .height]
        addSubview(label)
        show(text)
    }

    /// Lines are composed from their displayed message and appearance.
    package required init?(coder: NSCoder) { nil }

    /// Shows a single spoken message or clears the slot while a separate page owns the presentation.
    package func show(_ text: String?) {
        label.stringValue = text ?? ""
        label.setAccessibilityLabel(text)
        label.cell?.setAccessibilityLabel(text)
        isHidden = text == nil
    }

    /// Places the label in the middle of its available content area.
    package func center(in area: CGRect, region: Region) {
        let height: CGFloat = 40
        let sideInset: CGFloat = region == .sidebar ? 12 : 24
        frame = CGRect(x: area.minX + sideInset, y: area.midY - height / 2, width: max(area.width - 2 * sideInset, 0), height: height)
    }
}
