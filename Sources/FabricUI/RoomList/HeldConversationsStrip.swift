package import AppKit
internal import FabricStrings

/// One row at the top of the conversation list for something held for want of a connection (DESIGN 3.12.3).
nonisolated package enum HeldListRow: Sendable, Equatable {
    /// A new conversation with a first message, by its people's names joined as the list shows them: "Not sent: a
    /// message to Ava Chen", whose press opens New Message with its people and its text.
    case message(names: String)
    /// A room the Create Room form made, by its name ("" without one): "Not created: the room “Design”", with Create Now.
    case room(name: String)

    /// The row's words.
    package var title: String {
        switch self {
        case .message(let names): L10n.heldConversationRow(names: names)
        case .room(let name): name.isEmpty ? L10n.heldRoomRowUnnamed() : L10n.heldRoomRow(name: name)
        }
    }
}

/// The rows at the top of the conversation list for new conversations held for want of a connection (DESIGN 3.12.3): one
/// per held conversation or room, its words in `failure` with the red glyph, then at the trailing end Create Now (a room
/// only) and Delete. A held message's words are a button whose press opens New Message with its people and its text; a
/// room's are plain words. The list frames itself under the strip, which is as tall as its rows and empty while nothing
/// is held.
package final class HeldConversationsStrip: NSView {
    /// One row's height.
    static let rowHeight: CGFloat = 28
    /// The inset of a row's parts from the strip's edges, as the list's rows are inset.
    static let inset: CGFloat = 16
    /// Between a row's parts.
    static let gap: CGFloat = 8

    /// One row's views.
    package struct Row {
        /// What the row shows.
        package let content: HeldListRow
        /// The words: a button for a held message, which opens it; plain words for a room.
        package let words: NSView
        /// The press on a held message's words; nil for a room.
        package let open: NSButton?
        /// Create Now, on a room's row only.
        package let createNow: NSButton?
        /// Delete.
        package let delete: NSButton
    }

    /// The rows, top first.
    package private(set) var rows: [Row] = []
    /// What a press on a held message's words at an index does.
    package var onOpen: (Int) -> Void = { _ in }
    /// What Create Now on the room's row at an index does.
    package var onCreateNow: (Int) -> Void = { _ in }
    /// What Delete on the row at an index does.
    package var onDelete: (Int) -> Void = { _ in }

    /// The strip's height for its rows.
    package var height: CGFloat {
        CGFloat(rows.count) * Self.rowHeight
    }

    /// Shows one row for each of `items`.
    package func show(_ items: [HeldListRow]) {
        for row in rows {
            row.words.removeFromSuperview()
            row.createNow?.removeFromSuperview()
            row.delete.removeFromSuperview()
        }
        rows = items.enumerated().map { index, item in makeRow(item, at: index) }
        needsLayout = true
    }

    /// The views of `item`'s row at `index`.
    private func makeRow(_ item: HeldListRow, at index: Int) -> Row {
        let title = item.title
        let attributed = NSAttributedString(
            string: title, attributes: [.font: FabricFont.font(size: 13, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.failure)])
        let words: NSView
        let open: NSButton?
        switch item {
        case .message:
            let button = NSButton(title: title, target: self, action: #selector(opened(_:)))
            button.isBordered = false
            button.alignment = .left
            button.imagePosition = .imageLeading
            button.image = FabricSymbol.image(SymbolUse(.exclamationmarkCircleFill, 13))
            button.contentTintColor = FabricColor.color(.destructive)
            button.attributedTitle = attributed
            button.lineBreakMode = .byTruncatingTail
            button.tag = index
            button.setVoiceOverLabel(title)
            words = button
            open = button
        case .room:
            let label = NSTextField(labelWithAttributedString: attributed)
            label.lineBreakMode = .byTruncatingTail
            label.setVoiceOverLabel(title)
            words = label
            open = nil
        }
        let createNow: NSButton? =
            if case .room = item {
                Self.trailing(L10n.heldRoomCreateNow(), voiceOver: L10n.a11yHeldRoomCreateNow(), tag: index, target: self, action: #selector(createdNow(_:)))
            } else {
                nil
            }
        let deleteName: String =
            switch item {
            case .message(let names): L10n.a11yHeldMessageDelete(names: names)
            case .room: L10n.a11yHeldRoomDelete()
            }
        let delete = Self.trailing(L10n.heldCreationDelete(), voiceOver: deleteName, tag: index, target: self, action: #selector(deleted(_:)))
        addSubview(words)
        if let createNow {
            addSubview(createNow)
        }
        addSubview(delete)
        return Row(content: item, words: words, open: open, createNow: createNow, delete: delete)
    }

    /// A trailing control of a row: the timeline's inline fix's look, words in `link` in the failure line's font.
    private static func trailing(_ title: String, voiceOver: String, tag: Int, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.isBordered = false
        button.tag = tag
        button.attributedTitle = NSAttributedString(
            string: title, attributes: [.font: RowLineStyle.failure.font, .foregroundColor: FabricColor.color(.link)])
        button.setVoiceOverLabel(voiceOver)
        return button
    }

    /// Lays the rows out top first: the trailing controls at the trailing inset, the words in what is left.
    package override func layout() {
        super.layout()
        for (index, row) in rows.enumerated() {
            let y = bounds.height - CGFloat(index + 1) * Self.rowHeight
            var trailing = bounds.width - Self.inset
            for control in [row.delete, row.createNow].compactMap({ $0 }) {
                let width = ceil(control.intrinsicContentSize.width)
                trailing -= width
                control.frame = NSRect(x: trailing, y: y, width: width, height: Self.rowHeight)
                trailing -= Self.gap
            }
            let height = row.words is NSTextField ? ceil(row.words.intrinsicContentSize.height) : Self.rowHeight
            row.words.frame = NSRect(
                x: Self.inset, y: y + (Self.rowHeight - height) / 2, width: max(trailing - Self.inset, 0), height: height)
        }
    }

    /// A held message's words were pressed.
    @objc private func opened(_ sender: NSButton) {
        onOpen(sender.tag)
    }

    /// Create Now was pressed.
    @objc private func createdNow(_ sender: NSButton) {
        onCreateNow(sender.tag)
    }

    /// Delete was pressed.
    @objc private func deleted(_ sender: NSButton) {
        onDelete(sender.tag)
    }
}
