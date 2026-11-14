package import AppKit

// The controls that act on the first click from another app (the lead's decision 4 of 2026-11-13, batch B24): while
// Fabric's window is not the active one, AppKit spends a click on bringing the window forward unless the view the
// window's hit test finds under it answers `acceptsFirstMouse(for:)` with true. Slack acts on that click, so these do.
//
// AppKit's buttons already answer true (`NSControl`): the conversation header's tabs and buttons, the list header's
// Filter and New Message, the thread card's ⋮ and close, the profile panel's back and close and the shared link buttons
// take the first click as they are, and `FirstClickTests` keeps them so. The views below are plain views, which AppKit
// answers false for: the list header's scope name, links and pills in message text, the link preview card and the
// Settings pane list's rows. The sidebar rows, their section headers and the rail's tiles are `SidebarFirstClick.swift`'s.
//
// A view whose labels or padding would be the hit target is made its own hit target first, as AppKit asks the deepest
// view under the click.

extension ListScopeButton {
    /// The scope name's label is the button's, not a target of its own, so the button takes the click.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The first click opens the scope's menu.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

extension MessageTextView {
    /// The first click on a link, a mention pill or a room pill acts, exactly where the pointer shows the hand; on the
    /// words around it the click only brings the window forward, as AppKit does, so a selection is never started by it.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard let event else {
            return false
        }
        return cursor(at: event.locationInWindow) == .pointingHand
    }
}

extension LinkPreviewCardView {
    /// The first click on the card opens its link (the card is already its own hit target, Hide Preview apart).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

extension SettingsPaneRowView {
    /// A pane row's labels, symbol and badge are the row's, not targets of their own: the row takes the click, which
    /// reaches the pane list through the responder chain and selects the row, as a click on its padding does.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The first click chooses the pane.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
