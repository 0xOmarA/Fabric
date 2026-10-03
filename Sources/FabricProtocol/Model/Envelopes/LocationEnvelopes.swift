package import FabricCore
package import FabricJSON

/// A stripped state event: the reduced state a potential joiner sees in `invite_state`, `knock_state` and
/// `unsigned.invite_room_state` (spec "Stripped state"; PN-S21 builds invite notifications from it).
///
/// Only `type`, `state_key`, `sender` and `content` are read; servers before v1.16 sent more, which is
/// ignored. Unsigned and unverifiable: it is used only until real state is available (DC 9.2).
package struct StrippedStateEvent: Sendable, Equatable {
    /// The event type.
    package let type: EventType
    /// The state key.
    package let stateKey: StateKey
    /// The sender.
    package let sender: UserId
    /// The content object.
    package let content: EventContentView
}

/// Stripped state events decode their four required fields.
extension StrippedStateEvent: JSONDecodable {
    /// Decodes one stripped state event.
    package init(json: JSONView) throws(JSONDecodingError) {
        type = try json.decode(EventType.self, at: "type")
        stateKey = try json.decode(StateKey.self, at: "state_key")
        sender = try json.decode(UserId.self, at: "sender")
        content = try json.decode(EventContentView.self, at: "content")
    }
}

/// An ephemeral room event (`m.typing`, `m.receipt`): type and content, room from the container (spec
/// sync `ephemeral`).
package struct EphemeralEvent: Sendable, Equatable {
    /// The event type.
    package let type: EventType
    /// The content object.
    package let content: EventContentView
}

/// Ephemeral events decode type and content.
extension EphemeralEvent: JSONDecodable {
    /// Decodes one ephemeral event.
    package init(json: JSONView) throws(JSONDecodingError) {
        type = try json.decode(EventType.self, at: "type")
        content = try json.decode(EventContentView.self, at: "content")
    }
}

/// A global or room account data event: type and content (spec sync `account_data`; DC 6.4 step 4).
package struct AccountDataEvent: Sendable, Equatable {
    /// The event type (`m.push_rules`, `m.direct`, `m.fully_read`, ...).
    package let type: EventType
    /// The content object.
    package let content: EventContentView
}

/// Account data events decode type and content.
extension AccountDataEvent: JSONDecodable {
    /// Decodes one account data event.
    package init(json: JSONView) throws(JSONDecodingError) {
        type = try json.decode(EventType.self, at: "type")
        content = try json.decode(EventContentView.self, at: "content")
    }
}

/// A to-device event as delivered by sync: sender, type and content (spec `send_to_device.md`; EI 1.16
/// interprets the content through the crypto wire models).
package struct ToDeviceEvent: Sendable, Equatable {
    /// The sender.
    package let sender: UserId
    /// The event type.
    package let type: EventType
    /// The content object.
    package let content: EventContentView
}

/// To-device events decode their three required fields.
extension ToDeviceEvent: JSONDecodable {
    /// Decodes one to-device event.
    package init(json: JSONView) throws(JSONDecodingError) {
        sender = try json.decode(UserId.self, at: "sender")
        type = try json.decode(EventType.self, at: "type")
        content = try json.decode(EventContentView.self, at: "content")
    }
}

/// A presence event: sender, type and content (spec `presence.md`). Never written to the store; it feeds
/// the in-memory ephemeral state (DC 6.4).
package struct PresenceEvent: Sendable, Equatable {
    /// The user whose presence changed.
    package let sender: UserId
    /// The event type (`m.presence`).
    package let type: EventType
    /// The content object.
    package let content: EventContentView
}

/// Presence events decode their three required fields.
extension PresenceEvent: JSONDecodable {
    /// Decodes one presence event.
    package init(json: JSONView) throws(JSONDecodingError) {
        sender = try json.decode(UserId.self, at: "sender")
        type = try json.decode(EventType.self, at: "type")
        content = try json.decode(EventContentView.self, at: "content")
    }
}
