package import AppKit

/// The sidebar and the rail act on the first click while another app is active, as Slack's do: AppKit swallows that click
/// unless the view under it answers `acceptsFirstMouse(for:)` with true. A row's and a section header's labels, glyphs and
/// badges, and a rail tile's avatar and letter, are decorative, so a click anywhere on them lands on the row or tile
/// itself, which accepts it and handles it as before (the table selects the row, the header collapses or expands its
/// section, the tile chooses its item).
extension RoomListRowView {
    /// The row itself under any point of it.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The first click on an inactive window opens the row's conversation.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

extension SidebarSectionHeaderView {
    /// The header itself under any point of it.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The first click on an inactive window collapses or expands the section.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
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
