package import FabricCore

/// The status of the account's call (DESIGN.md 3.25.2): the call the main window follows and its label. The toolbar
/// draws nothing for a call, as Slack's title bar draws nothing for a huddle; the docked call bar reads the call and its
/// label, and the header's call button follows the same call.
///
/// The coordinator computes it from the account's calls as a pure function of their facts, the room's answering fact
/// and the time since the call connected, so the rules are checked without a window.
///
/// ```swift
/// if let item = coordinator.inCallItem { bar.title.stringValue = item.title }
/// ```
nonisolated package struct InCallItemContent: Sendable, Equatable {
    /// The room of the call the item follows.
    package let room: RoomId
    package let label: InCallLabel
    package let peer: UserText

    /// The item of the call in `room` reading `label`, naming `peer`.
    package init(room: RoomId, label: InCallLabel, peer: UserText) {
        self.room = room
        self.label = label
        self.peer = peer
    }

    /// The label's text: "Join", "Calling…", "Connecting…", the duration ("0:42", "1:02:09") or "On Hold".
    package var title: String {
        switch label {
        case .join: CallStrings.inCallJoin
        case .calling: CallStrings.inCallCalling
        case .connecting: CallStrings.inCallConnecting
        case .duration(let duration): CallDurationText.text(duration)
        case .onHold: CallStrings.inCallOnHold
        }
    }
}

/// What the in-call item reads.
nonisolated package enum InCallLabel: Sendable, Equatable {
    /// The call rings for the user and the room lets the user answer.
    case join
    /// The call rings for the peer.
    case calling
    /// From the answer until the connection is made.
    case connecting
    /// The time since the call connected, updated each second.
    case duration(Duration)
    /// Either side holds the call.
    case onHold
}

/// The docked call and the local media still active while its window is hidden.
nonisolated package struct CallCapsuleContent: Sendable, Equatable {
    package let room: RoomId
    /// Only the call's own account shows the peer's name.
    package let name: UserText?
    /// The duration or connection state in the accessible announcement.
    package let duration: String
    package let status: String
    package let sharing: Bool

    package init(room: RoomId, name: UserText?, duration: String, status: String, sharing: Bool) {
        self.room = room
        self.name = name
        self.duration = duration
        self.status = status
        self.sharing = sharing
    }
}
