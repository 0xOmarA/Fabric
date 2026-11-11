import AppKit

/// A select box named and given its role through the helpers, which write the cell too.
final class SelectBox: NSButton {
    /// A box read as `label`.
    init(label: String) {
        super.init(frame: .zero)
        setVoiceOverRole(.popUpButton)
        setVoiceOverLabel(label)
        // A comment that says setAccessibilityRole(.popUpButton) is no call.
        toolTip = "setAccessibilityLabel(label)"
        setAccessibilityElement(true)
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }
}

/// A card that is one element, its rows views.
final class CardRows: NSView {
    /// The list.
    private let table = NSTableView()
    /// The link button.
    private let link = NSButton(title: "Open", target: nil, action: nil)

    /// The card, named; its button's cell named directly; a panel hidden.
    func build(rows: [NSButton]) {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Card")
        table.setAccessibilityLabel("Rows")
        link.cell?.setAccessibilityLabel("Open")
        link.hideFromVoiceOver(because: .rowAction)
        let panel = NSView()
        panel.setAccessibilityElement(false)
        rows.first?.setAccessibilityLabel("First")
        rows.forEach { $0.setAccessibilityRole(.radioButton) }
    }

    /// A header view named like the link button, which the function's own declaration shadows.
    func header() -> NSView {
        let link = NSView()
        link.setAccessibilityLabel("Header")
        return link
    }
}
