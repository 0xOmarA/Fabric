package import AppKit

/// The sidebar and the rail act on the first click while another app is active, as Slack's do: AppKit swallows that click
/// unless the view under it answers `acceptsFirstMouse(for:)` with true. A row's and a section header's labels, glyphs and
/// badges, and a rail tile's avatar and letter, are decorative, so a click anywhere on them lands on the row or tile
/// itself, which accepts it. A rail tile is a button and handles the click itself. A table drops a click on a window that
/// is not the key window, so there the row and the header act on it themselves (`SidebarFirstClick`), on the mouse-down,
/// as the table selects on the mouse-down; in the key window the table handles it as before (selection, drags, Command
/// and Shift, the context menu).
@MainActor
package enum SidebarFirstClick {
    /// Whether `view` acts on `event` itself: a plain left mouse-down while `view`'s window is not the key window.
    package static func takes(_ event: NSEvent, in view: NSView) -> Bool {
        guard event.type == .leftMouseDown, event.modifierFlags.isDisjoint(with: [.control, .command, .shift, .option]) else {
            return false
        }
        guard let key = NSApplication.shared.keyWindow?.contentView else {
            return true
        }
        return !view.isDescendant(of: key)
    }
}

extension RoomListRowView {
    /// Conversation rows handle the click through the full row, but for the swipe's actions and the actions bar, which
    /// take their own. Mentions leaves its hit to the table.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if isMention {
            return hit === self ? nil : hit
        }
        if let hit, let actions = swipeActionsView, hit !== actions, hit.isDescendant(of: actions) {
            return hit
        }
        if let hit, hit.identifier == Self.actionsIdentifier {
            return hit
        }
        return hit == nil ? nil : self
    }

    /// Conversation rows take a first click to switch the conversation.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// A click while the window is not the key window opens the row's conversation, as the table's selection does;
    /// otherwise the table handles it.
    override package func mouseDown(with event: NSEvent) {
        guard !isMention, SidebarFirstClick.takes(event, in: self) else {
            super.mouseDown(with: event)
            return
        }
        _ = onPress()
    }
}

extension SidebarSectionHeaderView {
    /// The header itself under any point of it but its buttons, which take their own clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else {
            return nil
        }
        return takesOwnClick(hit) ? hit : self
    }

    /// The first click on an inactive window collapses or expands the section.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// A click while the window is not the key window collapses or expands the section, as the table's click does;
    /// otherwise the table handles it.
    override package func mouseDown(with event: NSEvent) {
        guard SidebarFirstClick.takes(event, in: self) else {
            super.mouseDown(with: event)
            return
        }
        _ = toggle()
    }
}

extension SidebarAddRowView {
    /// The row itself under any point of it: its tile and words are decoration.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The first click on an inactive window opens the row's menu.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// A click while the window is not the key window opens the row's menu, as the table's click does; otherwise the
    /// table handles it.
    override package func mouseDown(with event: NSEvent) {
        guard SidebarFirstClick.takes(event, in: self) else {
            super.mouseDown(with: event)
            return
        }
        _ = onPress()
    }
}

extension SidebarLinkRowView {
    /// The row itself under any point of it: its icon and words are decoration.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The first click on an inactive window opens the link's page.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// A click while the window is not the key window opens the link's page, as the table's click does; otherwise the
    /// table handles it.
    override package func mouseDown(with event: NSEvent) {
        guard SidebarFirstClick.takes(event, in: self) else {
            super.mouseDown(with: event)
            return
        }
        _ = onPress()
    }
}

extension RailTileButton {
    /// The tile itself under any point of it: its avatar and letter are drawn, not clicked.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The first click on an inactive window chooses the rail's item.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
