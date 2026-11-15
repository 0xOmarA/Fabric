package import AppKit
internal import FabricStrings

// The controls that act on the first click from another app (the lead's decision 4 of 2026-11-13, batch B24): while
// Fabric's window is not the active one, AppKit spends a click on bringing the window forward unless the view the
// window's hit test finds under it answers `acceptsFirstMouse(for:)` with true. Slack acts on that click, so these do.
//
// AppKit's buttons already answer true (`NSControl`): the conversation header's tabs and buttons, the list header's
// Filter and New Message, the thread card's ⋮ and close, the profile panel's back and close and the shared link buttons
// take the first click as they are, and `FirstClickTests` keeps them so. The views below are plain views, which AppKit
// answers false for: the list header's scope name, links and pills in message text and the Settings pane list's rows.
// The sidebar rows, their section headers and the rail's tiles are `SidebarFirstClick.swift`'s; the link preview card
// declares its own in its file.
//
// A view whose labels or padding would be the hit target is made its own hit target first, as AppKit asks the deepest
// view under the click.
//
// The other way round (the lead's decision of 2026-11-13 21:44): a first click never does something other people see
// at once. The controls that do so answer false, so that click only brings the window forward: Call on a profile (the
// details panel's and the details sheet's), Approve and Decline on a request to join, Join, Join All, Ask to Join and
// Send Request in the forms, Send Location, Send in the message box and the thread's reply box, Save in an edited
// message's editor (its Cancel takes the click: it changes nothing for others), and an invitation's Accept and Decline,
// Ask Again and Join New Room in the bar in the composer's place. The one exception is the incoming call's Join and Not
// Now (`CallFlatButton`), which act on the first click, as AppKit's buttons do. `FirstClickInventoryTests` lists every
// view type that may take the first click, so a new one is a decision, not an accident.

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

extension DetailsPillButton {
    /// The pill's symbol and title are the pill's, not targets of their own: the title is a text field, which would take
    /// the first click whatever the pill answers, and the symbol an image view, which would refuse it.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// A profile's Call segment starts a call the other person sees ring, and a request's Approve and Decline answer
    /// the person who asked: their first click only brings the window forward. The sheet's other pills (Favourite,
    /// Notifications, the profile's Message and ⋮, Revoke, a member's ⋮) take it, as AppKit's buttons do.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        !FirstClick.lies(self, inside: { $0 is DetailsCallSplitButton || $0 is DetailsRequestButtons })
    }
}

extension FormButton {
    /// The titles of the form buttons that join a room, ask to, or send (the room preview's and the join sheet's footer
    /// button, the space browser's Join All and its rows', the directory's rows', the request popover's Send Request, the
    /// Location sheet's Send Location).
    package static let refusingFirstClick: Set<String> = [
        FormsCopy.join, FormsCopy.joinAll, FormsCopy.askToJoin, FormsCopy.sendRequest, L10n.locationSend(),
    ]

    /// A button that joins a room, asks to or sends does not act on the first click; Ask to Join where it only opens
    /// the request's popover refuses it too, so the same word never acts on a first click in one place and not in another.
    /// A card's Try Again in Room Settings sends a refused change again, so it refuses it as well.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        !Self.refusingFirstClick.contains(title) && !(title == L10n.roomAdminTryAgain() && FirstClick.lies(self, inside: { $0 is FormWeatherLine }))
    }
}

extension DetailsCheckbox {
    /// A Room Settings switch (Allow guests, Visible in the Room Directory) writes its change at once, which other people
    /// see: its first click only brings the window forward. A details setting's checkbox takes it.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        !FirstClick.lies(self, inside: { $0 is SettingsCardView })
    }
}

extension ComposerSendButton {
    /// Send (the message box's and the thread's reply box's) sends what the box holds: its first click only brings the
    /// window forward.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }
}

extension InlineEditorButton {
    /// Save in an edited message's editor sends the edit, which everyone in the room sees: its first click only brings
    /// the window forward. Cancel leaves the message as it was and takes it.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        style == .outlined
    }
}

extension ComposerBarButton {
    /// The bar in the composer's place: Accept and Decline of an invitation, Ask Again and Join New Room are seen by
    /// others, so their first click only brings the window forward; Go To New Room only opens the room and takes it.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        title == L10n.standingGoToNewRoom()
    }
}

/// Where a control lies, read from its window down, as a view's `superview` is not safe to read here.
@MainActor
enum FirstClick {
    /// Whether `view` lies inside a view of its window that `holder` picks.
    static func lies(_ view: NSView, inside holder: (NSView) -> Bool) -> Bool {
        holders(under: FormKit.window(of: view)?.contentView, holder).contains { view.isDescendant(of: $0) }
    }

    /// The views under `root` (itself included) that `holder` picks, not looking inside one it picked.
    private static func holders(under root: NSView?, _ holder: (NSView) -> Bool) -> [NSView] {
        guard let root else {
            return []
        }
        return holder(root) ? [root] : root.subviews.flatMap { holders(under: $0, holder) }
    }
}
