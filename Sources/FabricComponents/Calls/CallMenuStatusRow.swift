package import AppKit

/// A readable noninteractive status inside a native call device menu.
@MainActor
package final class CallMenuStatusRow: NSView {
    /// The menu's current device or availability text.
    private let line: NSTextField
    /// The checkmark next to the choice in effect, if any.
    private let check = NSImageView()

    /// A native menu item with accessible text and an optional checkmark, with no action or tracking highlight.
    package static func item(_ title: String, checked: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.state = checked ? .on : .off
        item.isEnabled = false
        item.view = CallMenuStatusRow(title, checked: checked)
        return item
    }

    /// Draws the same ink for both statuses in the menu's inherited appearance.
    private init(_ title: String, checked: Bool) {
        let label = NSTextField(labelWithString: title)
        label.font = .menuFont(ofSize: 0)
        label.textColor = .labelColor
        line = label
        let metrics = CallMenuStatusMetrics.self
        let measured = NSAttributedString(string: title, attributes: [.font: label.font ?? .menuFont(ofSize: 0)]).size().width
        let textWidth = max(label.intrinsicContentSize.width, measured + metrics.textPadding).rounded(.up)
        let width = metrics.textInset + textWidth + metrics.trailingInset
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: metrics.height))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title)
        line.setAccessibilityElement(false)
        line.cell?.setAccessibilityElement(false)
        addSubview(line)
        if checked {
            let image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
            check.image = image?.withSymbolConfiguration(.init(pointSize: metrics.checkSide, weight: .medium))
            check.contentTintColor = .labelColor
            check.imageScaling = .scaleProportionallyDown
            check.setAccessibilityElement(false)
            addSubview(check)
        }
    }

    /// Status rows are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Fits the line and checkmark into the native menu's final width.
    override package func layout() {
        super.layout()
        let metrics = CallMenuStatusMetrics.self
        let textHeight = line.intrinsicContentSize.height
        line.frame = CGRect(
            x: metrics.textInset, y: (bounds.midY - textHeight / 2).rounded(),
            width: max(0, bounds.width - metrics.textInset - metrics.trailingInset), height: textHeight)
        check.frame = CGRect(
            x: metrics.checkInset, y: (bounds.midY - metrics.checkSide / 2).rounded(), width: metrics.checkSide, height: metrics.checkSide)
    }
}
