package import AppKit
internal import FabricComponents
internal import FabricStrings
internal import FabricTextLayout

/// One row at the top of the conversation list for something held for want of a connection (DESIGN 3.12.3).
nonisolated package enum HeldListRow: Sendable, Equatable {
    /// A new conversation with a first message, whose label names its recipients and opens the draft.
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
/// room's are plain words. A scrollable strip keeps the recovery actions reachable above the live list.
package final class HeldConversationsStrip: NSView {
    /// The kit's scrollable stack. It stays detached when the account has no held items.
    private let stack = SidebarHeldRows(frame: .zero)

    /// One row's views.
    package struct Row {
        /// The native row supplied by the kit.
        fileprivate let body: SidebarActionRow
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
        stack.idealHeight
    }

    /// Shows one row for each of `items`.
    package func show(_ items: [HeldListRow]) {
        let wasEmpty = rows.isEmpty
        rows = items.enumerated().map { index, item in makeRow(item, at: index) }
        stack.show(rows.map(\.body))
        if rows.isEmpty {
            stack.removeFromSuperview()
        } else if wasEmpty {
            addSubview(stack)
        }
        needsLayout = true
    }

    /// The views of `item`'s row at `index`.
    private func makeRow(_ item: HeldListRow, at index: Int) -> Row {
        let title = item.title
        let open: SidebarActionRow.Command?
        let create: SidebarActionRow.Command?
        let deleteName: String
        let compactTitle: String?
        switch item {
        case .message(let names):
            open = .init(title: title, spoken: title) { [weak self] in self?.onOpen(index) }
            create = nil
            deleteName = L10n.a11yHeldMessageDelete(names: names)
            compactTitle = names.isEmpty ? nil : names
        case .room(let name):
            open = nil
            create = .init(title: L10n.heldRoomCreateNow(), spoken: L10n.a11yHeldRoomCreateNow()) { [weak self] in self?.onCreateNow(index) }
            deleteName = L10n.a11yHeldRoomDelete()
            compactTitle = name.isEmpty ? nil : name
        }
        let delete = SidebarActionRow.Command(title: L10n.heldCreationDelete(), spoken: deleteName) { [weak self] in self?.onDelete(index) }
        let body = SidebarActionRow(
            caption: title, compactCaption: compactTitle,
            captionFont: FabricFont.font(size: 13, weight: .regular, design: .standard), captionInk: FabricColor.color(.failure),
            open: open, glyph: open == nil ? nil : FabricSymbol.image(SymbolUse(.exclamationmarkCircleFill, 13)), glyphInk: FabricColor.color(.destructive),
            trailing: delete, second: create, actionFont: RowLineStyle.failure.font, actionInk: FabricColor.color(.link))
        body.open?.tag = index
        body.secondButton?.tag = index
        body.trailingButton.tag = index
        return Row(body: body, content: item, words: body.title, open: body.open, createNow: body.secondButton, delete: body.trailingButton)
    }

    /// The pane's reserved height is the visible part of the stack, including any scroller.
    package override func layout() {
        super.layout()
        stack.frame = bounds
    }
}
