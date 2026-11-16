package import AppKit
internal import FabricStrings

/// The rows at the top of the conversation list for new conversations held for want of a connection (DESIGN 3.12.3): one
/// per conversation, "Not sent: a message to Ava Chen" in `failure` with the red glyph, a button whose press opens New
/// Message with its people and its text. The list frames itself under the strip, which is as tall as its rows and empty
/// while nothing is held.
package final class HeldConversationsStrip: NSView {
    /// One row's height.
    static let rowHeight: CGFloat = 28
    /// The rows' buttons, top first.
    package private(set) var buttons: [NSButton] = []
    /// What a press on the row at an index does.
    package var onOpen: (Int) -> Void = { _ in }

    /// The strip's height for its rows.
    package var height: CGFloat {
        CGFloat(buttons.count) * Self.rowHeight
    }

    /// Shows one row for each of `names` (the people a held message was written to, joined as the list shows them).
    package func show(_ names: [String]) {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = names.enumerated().map { index, name in
            let title = L10n.heldConversationRow(names: name)
            let button = NSButton(title: title, target: self, action: #selector(pressed(_:)))
            button.isBordered = false
            button.tag = index
            button.alignment = .left
            button.imagePosition = .imageLeading
            button.image = FabricSymbol.image(SymbolUse(.exclamationmarkCircleFill, 13))
            button.contentTintColor = FabricColor.color(.destructive)
            button.attributedTitle = NSAttributedString(
                string: title, attributes: [.font: FabricFont.font(size: 13, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.failure)])
            button.setAccessibilityLabel(title)
            addSubview(button)
            return button
        }
        needsLayout = true
    }

    /// Lays the rows out top first, inset as the list's rows are.
    package override func layout() {
        super.layout()
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: 16, y: bounds.height - CGFloat(index + 1) * Self.rowHeight, width: max(bounds.width - 32, 0), height: Self.rowHeight)
        }
    }

    /// A row was pressed.
    @objc private func pressed(_ sender: NSButton) {
        onOpen(sender.tag)
    }
}
