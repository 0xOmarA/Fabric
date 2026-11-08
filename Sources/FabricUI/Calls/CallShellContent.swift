package import FabricCore
package import Foundation
package import FabricVoIP

/// What the [In-call item] reads (DESIGN.md 3.25.2): the call it follows, its label, its glyph and what a press does.
///
/// The coordinator computes it from the account's calls as a pure function of their facts, the room's answering fact
/// and the time since the call connected, so the toolbar only draws it and the rules are checked without a window.
///
/// ```swift
/// if let item = coordinator.inCallItem { toolbar.apply(.shown(call: .shown(item))) }
/// ```
nonisolated package struct InCallItemContent: Sendable, Equatable {
    /// The room of the call the item follows.
    package let room: RoomId
    /// What the item reads.
    package let label: InCallLabel
    /// Whether the call has negotiated video (the video window): `video.fill`, else `phone.fill`.
    package let picture: CallPicture
    /// The peer's name, for the tooltip and the accessibility label.
    package let peer: UserText
    /// Whether a press does something: Join answers nothing offline, since no answer can be sent; every other label
    /// sends nothing, so it stays enabled offline (3.25.1, 3.25.2).
    package private(set) var isEnabled = true

    /// The item of the call in `room` reading `label`, with `picture`'s glyph, naming `peer`.
    package init(room: RoomId, label: InCallLabel, picture: CallPicture, peer: UserText) {
        self.room = room
        self.label = label
        self.picture = picture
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

    /// The glyph: `video.fill` while the call has negotiated video, `phone.fill` otherwise.
    package var symbol: SymbolName {
        switch picture {
        case .video: .videoFill
        case .audioOnly: .phoneFill
        }
    }

    /// What a press does: Join answers the ringing call; every other label shows the call window.
    package var press: InCallPress {
        switch label {
        case .join: .answer
        case .calling, .connecting, .duration, .onHold: .showWindow
        }
    }

    /// The tooltip: "Answer the Call from Ava Chen" for Join, "Show Call Window" otherwise.
    package var toolTip: String {
        switch press {
        case .answer: CallStrings.inCallAnswer(peer)
        case .showWindow: CallStrings.showCallWindow
        }
    }

    /// The accessibility label, "Call with Ava Chen".
    package var accessibilityLabel: String {
        CallStrings.inCallLabel(peer)
    }

    /// The accessibility value: "Join", "Calling", "Connecting", the duration in words ("12 minutes, 4 seconds") or "On
    /// hold". It changes each second and is never announced.
    package func accessibilityValue(locale: Locale = .current) -> String {
        switch label {
        case .join: CallStrings.inCallJoin
        case .calling: CallStrings.inCallValueCalling
        case .connecting: CallStrings.inCallValueConnecting
        case .duration(let duration): CallDurationText.spoken(duration, locale: locale)
        case .onHold: CallStrings.onHold
        }
    }

    /// This item with Join disabled while `offline`.
    package func offline(_ offline: Bool) -> InCallItemContent {
        var item = self
        item.isEnabled = !(offline && press == .answer)
        return item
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

/// What pressing the in-call item asks for.
nonisolated package enum InCallPress: Sendable, Equatable {
    /// Answer the ringing call, as the ring mirror's Accept does.
    case answer
    /// Show the call window, as Window › Call Window does.
    case showWindow
}

/// What the [Call capsule] shows (DESIGN.md 3.25.2): the call whose window is hidden, the peer, the microphone, whether
/// the call is held and how long it has been connected.
///
/// ```swift
/// if let content = coordinator.capsule { capsule.show(name: content.name, face: content.face, …) }
/// ```
nonisolated package struct CallCapsuleContent: Sendable, Equatable {
    /// The room of the call.
    package let room: RoomId
    /// The peer's name.
    package let name: UserText
    /// The peer's avatar.
    package let face: AvatarContent
    /// The microphone's state.
    package let microphone: MuteState
    /// Whether either side holds the call, which disables mute.
    package let held: Bool
    /// The duration's text, or the status before the call connects, for the avatar's accessibility label.
    package let duration: String

    /// The capsule of the call in `room` with the peer `name` and `face`.
    package init(room: RoomId, name: UserText, face: AvatarContent, microphone: MuteState, held: Bool, duration: String) {
        self.room = room
        self.name = name
        self.face = face
        self.microphone = microphone
        self.held = held
        self.duration = duration
    }
}
