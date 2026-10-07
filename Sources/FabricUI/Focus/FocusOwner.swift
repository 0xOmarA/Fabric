package import FabricCore

/// The field that owns keyboard focus in a window (ES 1.8.7, DESKTOP-05).
nonisolated package enum FocusOwner: Sendable, Hashable {
    /// A room's main composer.
    case mainComposer(RoomId)
    /// A thread composer in the inspector.
    case threadComposer(RoomId, root: EventId)
    /// The inline edit composer.
    case editComposer(RoomId, EventId)
    /// The room list filter.
    case roomFilter
    /// The quick switcher.
    case quickSwitcher
    /// The search field.
    case searchField
    /// A sheet or popover.
    case transient(TransientSurface)
    /// The timeline (selection mode).
    case timeline(RoomId)
    /// The room list itself (keyboard navigation of its rows).
    case roomList

    /// Whether this owner is a composer, which typing in the timeline is forwarded to.
    package var isComposer: Bool {
        switch self {
        case .mainComposer, .threadComposer, .editComposer: true
        case .roomFilter, .quickSwitcher, .searchField, .transient, .timeline, .roomList: false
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
    /// The quick switcher: focus moves to the room's composer.
    case quickSwitcher
    /// A link or a notification: focus moves to the room's composer.
    case link
}
