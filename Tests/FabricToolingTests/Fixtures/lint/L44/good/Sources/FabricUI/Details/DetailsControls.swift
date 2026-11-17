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

/// A row that answers its actions through the getter, as an outside client asks for them.
final class GoodRow: NSView {
    /// Unban.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        // A comment that says setAccessibilityCustomActions([]) is no call.
        [NSAccessibilityCustomAction(name: "Unban") { true }]
    }
}

/// A button whose cell answers its actions: the cell is what an outside client reaches.
final class GoodPhotoButton: NSButton {
    /// The button's cell.
    override class var cellClass: AnyClass? {
        get { GoodPhotoCell.self }
        set {}
    }

    /// Choose Photo…, which the cell gives.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Choose Photo…") { true }]
    }
}

/// The cell of that button, which answers the button's actions through the button it holds.
final class GoodPhotoCell: NSButtonCell {
    /// The button whose actions the cell answers.
    weak var button: GoodPhotoButton?

    /// The button's actions.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        button?.accessibilityCustomActions()
    }
}
