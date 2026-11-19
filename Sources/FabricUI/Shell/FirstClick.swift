package import AppKit
internal import FabricStrings
internal import SwiftUI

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
// at once: it never sends, calls, joins, invites, creates or saves something others see. The controls that do so answer
// false, so that click only brings the window forward: Call on a profile (the details panel's and the details sheet's),
// Approve and Decline on a request to join, Join, Join All, Ask to Join and Send Request in the forms, Send Location,
// Send in the message box and the thread's reply box, Save in an edited message's editor (its Cancel takes the click:
// it changes nothing for others), an invitation's Accept and Decline, Ask Again and Join New Room in the bar in the
// composer's place, Room Settings' Save Changes and Allow Guests (every details checkbox refuses it), Add People's Add
// and its rows' Try Again, Create Room's Create and its Try Again, the confirming button of a prompt whose confirm others
// see (Leave, Remove, Forward, a role's or an address's Save Changes), a failed message's inline fix where it sends
// (Try Again, Send as File, and whatever else is not on `TimelineRowAction.takesFirstClick`'s list), Delete in Delete
// Message, a quick reaction on the bar over a message, a poll's answer (`PollOptionButton`, a vote), a details row that
// joins, verifies or places a conversation, and the ended call window's Call Back.
//
// Two exceptions, decided by the lead: the incoming call's Join and Not Now act on the first click, as AppKit's buttons
// do; and in a live call's window, Mute, Camera, Share Screen, More and Leave act on it too, as in Slack and FaceTime,
// because that window floats over other apps and is made to be used while another app is in front. Anything in a call
// window that starts a new call or invites someone refuses it. `FirstClickInventoryTests` lists every view type that may
// take the first click, so a new one is a decision, not an accident; a type with uses of both kinds decides per use.

/// Whom a control's act reaches, where one type of control serves acts of both kinds.
nonisolated package enum FirstClickReach: Sendable, Equatable {
    /// Only this person, on this Mac (a local choice, opening something): the control takes the first click.
    case onlyHere
    /// Other people see it at once: the control refuses the first click.
    case others
}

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
    /// reaches the pane list through the responder chain and selects the row, as a click on its padding does. A button
    /// in the row (a sign-out notice's Stop Trying or Dismiss) takes its own click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else {
            return nil
        }
        return hit is NSButton ? hit : self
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
    /// The titles of the form buttons that join a room, ask to, send or save a room's setting (the room preview's and the
    /// join sheet's footer button, the space browser's Join All and its rows', the directory's rows', the request popover's
    /// Send Request, the Location sheet's Send Location, Room Settings' and the role and address prompts' Save Changes).
    package static let refusingFirstClick: Set<String> = [
        FormsCopy.join, FormsCopy.joinAll, FormsCopy.askToJoin, FormsCopy.sendRequest, L10n.locationSend(), FormsCopy.saveChanges,
    ]

    /// A button that joins a room, asks to, sends, invites, creates a room or saves a setting others see does not act on
    /// the first click (`refusesFirstClick`, set where the button is made, or one of the titles above); Ask to Join where
    /// it only opens the request's popover refuses it too, so the same word never acts on a first click in one place and
    /// not in another.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        !refusesFirstClick && !Self.refusingFirstClick.contains(title)
    }
}

extension LinkButton {
    /// A Room Settings link that changes the room for others at once (Unblock) only brings the window forward on the
    /// first click; the other links (Edit, Copy, Set…, which open a question or copy) take it.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        !refusesFirstClick
    }
}

extension DetailsCheckbox {
    /// A details checkbox saves at once: Room Settings' Allow Guests writes the room's guest access, which every member
    /// sees, and the details' Send Read Receipts changes what others are told. Its first click only brings the window
    /// forward, wherever it is used (the quit dialog's "Don't ask again" too, which loses nothing by it), as DESIGN's
    /// checkbox says.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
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
    /// others, and Block… leads to a decline others see, so their first click only brings the window forward; Go To New
    /// Room only opens the room and takes it.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        title == L10n.standingGoToNewRoom()
    }
}

extension TimelineRowAction {
    /// Whether a failed message's inline fix doing this may act on the first click from another app: only the acts that
    /// open or show something, or touch only what never left this Mac. Every other act (Try Again, Send as File, Send
    /// Anyway, and any act added later, such as a held message's Send Now) sends something, and refuses it.
    package var takesFirstClick: Bool {
        switch self {
        case .learnMore, .contactAdministrator, .reviewDevices, .dismissNotice, .deleteUnsent, .showMessage, .openEncryptionSettings, .explainUnreadable, .restoreFromRecoveryKey, .importKeys,
            .setUpRecovery, .verifyThisMac:
            true
        default: false
        }
    }
}

/// A picture tile's Load and Try Again (DESIGN C42): each fetches the picture, so a click that only brings Fabric forward
/// from another app loads nothing; the next click does.
package final class MediaTileButton: KeyStopButton {
    /// Refuses the first click.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }
}

/// A failed message's inline fix in its row (DESIGN 3.12.2): its act decides the first click.
package final class RowFixButton: KeyStopButton {
    /// The act a press performs now, read as the press reads it; nil while the row offers none.
    package var act: () -> TimelineRowAction? = { nil }

    /// A fix that sends (Try Again, and Send Now on a held message) only brings the window forward on the first click;
    /// one that only opens something (Review Devices…, Learn More) takes it.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        act()?.takesFirstClick ?? false
    }
}

extension SlackModalButton {
    /// Delete in Delete Message removes the message for everyone: its first click only brings the window forward.
    /// Cancel changes nothing and takes it.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        style == .outlined
    }
}

extension HoverCellButton {
    /// A quick reaction on the bar over a message sends the reaction, which everyone in the room sees: its first click
    /// only brings the window forward, as a reaction pill's does. The bar's other cells only open something (the emoji
    /// picker, the reply, the thread, Forward's chooser, the message menu) and take it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        if case .emoji = barCell {
            return false
        }
        return true
    }
}

extension CallControlButton {
    /// The call window's controls (the lead's decision, written above): in a live call Mute, Camera, Share Screen, More
    /// and Leave act on the first click, the incoming call's Join and Not Now and the ended window's Close too; Call Back
    /// rings another person and refuses it, as does any control added later until it is decided here.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        switch control {
        case .microphone, .camera, .screenShare, .more, .hangUp, .answer, .decline, .close: true
        default: false
        }
    }
}

extension DetailsCommand {
    /// Whether a details row doing this may act on the first click from another app: the rows that open a page, a sheet,
    /// a prompt that asks first, a conversation the account is in or New Message, or change only this person's own list. Every other
    /// command (Join Earlier Conversation, Verify, placing a conversation in a space, and any command added later) does
    /// something others see, and refuses it.
    package var takesFirstClick: Bool {
        switch self {
        case .close, .back, .editName, .editTopic, .copyLink, .encryption, .notificationLevel, .favourite, .reportConversation, .leave, .forget,
            .removeFromList, .browseConversations, .message, .invitePeople, .addConversations, .leaveSpace, .sharedConversations, .serverAdministration, .member,
            .goToEarlierConversation, .openConversation, .showMore, .tryAgain, .openLink:
            true
        default: false
        }
    }
}

extension DetailsRowView {
    /// A pressable row's words, symbol and avatar are the row's, not targets of their own: a label is a text field, which
    /// would take the first click whatever the row answers and hand its mouse-down on to the row. The row's own controls
    /// (its link, button, checkbox and menu) stay their own targets.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else {
            return nil
        }
        guard rowCommand != nil else {
            return hit
        }
        let controls: [NSView?] = [link, button, checkbox, select]
        return controls.contains { $0.map { hit.isDescendant(of: $0) } ?? false } ? hit : self
    }

    /// A row that opens something takes the first click; one that does something others see only brings the window
    /// forward (`DetailsCommand.takesFirstClick`).
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        rowCommand?.takesFirstClick ?? false
    }
}

/// How a SwiftUI control of Fabric answers the first click from another app.
extension View {
    /// A SwiftUI control in Fabric's windows (Settings and its sheets, Report): AppKit's `NSHostingView` answers
    /// `acceptsFirstMouse(for:)` with true at a SwiftUI `Button`, so a button acts on the first click from another app as
    /// AppKit's buttons do, and with false at a tap gesture, a toggle and text (measured, `FirstClickReachesOthersTests`).
    /// A button whose action others see at once (Save of the profile photo, Send Report, Sign Out, a device's Sign Out,
    /// Create Identity and the other encryption actions, Allow for a connected program, Use of an identity server, Find
    /// Me's Continue) is marked `.others`, which turns the hosting view's answer to false there, so that click only brings
    /// the window forward. `FirstClickInventoryTests` counts these buttons per file, so a new one is a decision.
    func firstClick(_ reach: FirstClickReach) -> some View {
        allowsWindowActivationEvents(reach == .others ? false : nil)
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
