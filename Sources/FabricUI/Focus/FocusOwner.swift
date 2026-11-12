package import FabricCore

/// The field that owns keyboard focus in a window (ES 1.8.7 as CR-W14-5 changes it, DESIGN.md 3.6, DESKTOP-05).
///
/// The quick switcher and the room filter are gone: the sidebar's search field replaces both. The thread composer of
/// the inspector is the overlay composer of the reply overlay [C27]; edit in place [C26] has a field of its own.
nonisolated package enum FocusOwner: Sendable, Hashable {
    /// A room's main composer.
    case mainComposer(RoomId)
    /// The composer of the reply overlay, replying to `root` or in its thread.
    case overlayComposer(RoomId, root: EventId)
    /// The field of a message being edited in place.
    case editField(RoomId, EventId)
    /// The sidebar's search field.
    case searchField
    /// A sheet or popover.
    case transient(TransientSurface)
    /// The timeline (selection mode).
    case timeline(RoomId)
    /// The room list itself (keyboard navigation of its rows).
    case roomList
    /// The right card, which F6 gave focus to: Escape closes it and focus returns to the owner before it.
    case rightCard

    /// Whether this owner is a composer, which typing in the timeline is forwarded to.
    package var isComposer: Bool {
        switch self {
        case .mainComposer, .overlayComposer, .editField: true
        case .searchField, .transient, .timeline, .roomList, .rightCard: false
        }
    }
}

/// The sheets and popovers that take focus while they show and give it back when dismissed.
nonisolated package enum TransientSurface: Sendable, Hashable {
    /// The emoji picker.
    case emojiPicker
    /// The reaction picker of a message.
    case reactionPicker
    /// A sheet of the window (settings pane, verification, create room, invite, report).
    case sheet
    /// A prompt of the composer (unknown command, send as file, link).
    case composerPrompt
}

/// How a room was opened, which decides where focus goes (ES 1.8.7).
nonisolated package enum RoomOpening: Sendable, Equatable {
    /// A pointer click in the room list: focus moves to the room's composer.
    case pointerInList
    /// Return or Space on a focused row of the list: focus stays in the list so the user can keep navigating.
    case keyboardInList
    /// A result of the sidebar's search: focus moves to the room's composer.
    case search
    /// A link or a notification: focus moves to the room's composer.
    case link
}
