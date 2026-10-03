internal import FabricCore
internal import FabricJSON

/// The stripped state of an invite or knock (`room_invite.stripped`, DC 9.2): the exact JSON array the server
/// sent, read event by event so one malformed entry never hides the others (C47).
///
/// The summary reads the invited room's name, alias, avatar, type and the inviter's member event from it,
/// because an invited room has no `room_state` rows yet.
///
/// ```swift
/// let stripped = StrippedState(bytes: row.stripped)
/// let name = stripped.content(type: "m.room.name")
/// ```
struct StrippedState: Sendable {
    /// The readable events, in array order.
    private let events: [StrippedEntry]

    /// The events of `bytes`; bytes that are not a JSON array hold no events.
    init(bytes: [UInt8]) {
        guard let elements = try? JSONDocument.parse(bytes).root.elements() else {
            events = []
            return
        }
        events = elements.compactMap(StrippedEntry.init)
    }

    /// The content of the last event with this type and state key, when it is an object.
    func content(type: String, stateKey: String = "") -> JSONView? {
        events.last { $0.type == type && $0.stateKey == stateKey }?.content
    }

    /// The sender of the last event with this type and state key.
    func sender(type: String, stateKey: String) -> UserId? {
        events.last { $0.type == type && $0.stateKey == stateKey }?.sender
    }
}

/// One readable stripped event.
private struct StrippedEntry: Sendable {
    /// `type`.
    let type: String
    /// `state_key`.
    let stateKey: String
    /// `sender`, when it is a valid user ID.
    let sender: UserId?
    /// `content`, an object.
    let content: JSONView

    /// The entry of `view`, nil when its type, state key or content does not read.
    init?(_ view: JSONView) {
        guard let type = try? view.member("type").string(), let stateKey = try? view.member("state_key").string(),
            let content = view["content"], content.kind == .object
        else {
            return nil
        }
        self.type = type
        self.stateKey = stateKey
        sender = try? view.decode(UserId.self, at: "sender")
        self.content = content
    }
}
