package import FabricCore
package import FabricJSON

/// What kind of thing a command does to the world, as the user is told it (agent access 4.2, CR-W12-50). It lives
/// beside `RegisteredCommandPayload` so every payload value can declare its own, and the app's Settings > Agents reads
/// it without depending on agent access.
package enum ActionClass: String, Sendable, Hashable, CaseIterable, JSONCodable {
    /// Read conversations, messages, people and the directory; wait for events.
    case read
    /// Send, reply, react, edit or delete one's own messages, start chats, mark as read, send files.
    case converse
    /// Join, answer invitations, leave.
    case membership
    /// Change one's own name or picture.
    case profile
    /// Rename a conversation, change its topic or picture.
    case roomSettings
    /// Invite or remove people, change power levels, delete other people's messages.
    case moderation
    /// Verify devices, cross-signing, key backup, sign out devices.
    case security
    /// Password, email and phone, deactivation.
    case account

    /// Decodes the class's name; an unknown name is refused, never read as a default.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let value = ActionClass(rawValue: try json.string()) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.actionClass.unknown")))
        }
        self = value
    }

    /// Encodes the class's name.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// The class one payload value acts in (agent access 4.2 rule 1): declared by an exhaustive switch over the payload's
/// own cases, so a new case does not compile until it is classified. The class that counts is the command's, never
/// the calling tool's.
package enum PayloadActionClass: Sendable, Hashable {
    /// The value acts in this class.
    case `is`(ActionClass)
    /// The class depends on who sent an event the value acts on (a redaction: own messages `converse`, others'
    /// `moderation`); the gateway resolves it with one store read, an unknown sender resolving to `others`.
    case bySender(SenderClassRule)
    /// The value only stops one of the client's own operations (`work.withdrawCommand`, `sync.cancelOutgoing`, a
    /// kind's cancel value): accepted only through the gateway's cancel route, refused in any plan.
    case cancellation
}

/// A sender-dependent class: the event whose sender decides, and the class for each answer.
package struct SenderClassRule: Sendable, Hashable {
    /// The room of the event.
    package let room: RoomId
    /// The event whose sender decides.
    package let event: EventId
    /// The class when the user sent it.
    package let own: ActionClass
    /// The class when someone else sent it, or the sender is not known.
    package let others: ActionClass

    /// A rule from its parts.
    package init(room: RoomId, event: EventId, own: ActionClass, others: ActionClass) {
        self.room = room
        self.event = event
        self.own = own
        self.others = others
    }
}
