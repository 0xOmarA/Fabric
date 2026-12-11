internal import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// Moves the user's read position in one timeline to an event (DC 11.5 `markRead`): the receipt gate of the
/// app (an event seen by an attentive user) and PN's "Mark as Read" submit it.
///
/// The initialiser takes a `ReadEvidence`, which only allowlisted files can build (lint L12), so a receipt is
/// never sent without a reason (C5); the payload keeps only what the evidence rested on, for logs, and never
/// rebuilds the evidence when it is decoded.
///
/// ```swift
/// let command = try Command(MarkReadCommand(room: room, event: event, thread: .unthreaded, receipt: .read, evidence: evidence),
///                           lane: .independent, origin: .ui)
/// ```
package struct MarkReadCommand: CommandPayload {
    /// `sync.markRead`.
    package static let kind = CommandKindID("sync.markRead")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId
    /// The event read up to.
    package let event: EventId
    /// The timeline the receipt applies to.
    package let thread: MarkerThread
    /// Public or private receipt.
    package let receipt: OwnReceiptKind
    /// What the evidence rested on.
    package let reason: ReadReason

    /// A command backed by `evidence`.
    package init(room: RoomId, event: EventId, thread: MarkerThread, receipt: OwnReceiptKind, evidence: ReadEvidence) {
        self.init(room: room, event: event, thread: thread, receipt: receipt, reason: ReadReason(evidence))
    }

    /// Decodes `{room, event, thread, receipt, reason}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(
            room: try json.decode(RoomId.self, at: "room"), event: try json.decode(EventId.self, at: "event"),
            thread: try json.decode(MarkerThread.self, at: "thread"), receipt: try json.decode(OwnReceiptKind.self, at: "receipt"),
            reason: try json.decode(ReadReason.self, at: "reason"))
    }

    /// Encodes `{room, event, thread, receipt, reason}`.
    package func jsonValue() -> JSONValue {
        [
            "room": room.jsonValue(), "event": event.jsonValue(), "thread": thread.jsonValue(), "receipt": receipt.jsonValue(),
            "reason": reason.jsonValue(),
        ]
    }

    /// A command from its parts.
    private init(room: RoomId, event: EventId, thread: MarkerThread, receipt: OwnReceiptKind, reason: ReadReason) {
        self.room = room
        self.event = event
        self.thread = thread
        self.receipt = receipt
        self.reason = reason
    }
}

/// Marks a whole room read: one unthreaded receipt at the newest placed event of any type (DC 11.5
/// `markRoomRead`, U4).
package struct MarkRoomReadCommand: CommandPayload {
    /// `sync.markRoomRead`.
    package static let kind = CommandKindID("sync.markRoomRead")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId
    /// Public or private receipt.
    package let receipt: OwnReceiptKind
    /// What the evidence rested on.
    package let reason: ReadReason
    /// A conversation opening only reads events already stored in the list snapshot it was chosen from.
    package let through: CommitSeq?

    /// A command backed by `evidence`.
    package init(room: RoomId, receipt: OwnReceiptKind, evidence: ReadEvidence, through: CommitSeq? = nil) {
        self.room = room
        self.receipt = receipt
        reason = ReadReason(evidence)
        self.through = through
    }

    /// Decodes `{room, receipt, reason}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        receipt = try json.decode(OwnReceiptKind.self, at: "receipt")
        reason = try json.decode(ReadReason.self, at: "reason")
        if let value = try json.decodeOptional(Int64.self, at: "through") {
            guard let commit = try? CommitSeq(value) else {
                throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.markRoomRead.through")))
            }
            through = commit
        } else {
            through = nil
        }
    }

    /// Encodes `{room, receipt, reason}`.
    package func jsonValue() -> JSONValue {
        if let through {
            return ["room": room.jsonValue(), "receipt": receipt.jsonValue(), "reason": reason.jsonValue(),
                    "through": .number(JSONNumber(through.value))]
        }
        return ["room": room.jsonValue(), "receipt": receipt.jsonValue(), "reason": reason.jsonValue()]
    }
}

/// Moves the user's `m.fully_read` marker (DC 11.5 `setFullyRead`).
package struct SetFullyReadCommand: CommandPayload {
    /// `sync.setFullyRead`.
    package static let kind = CommandKindID("sync.setFullyRead")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId
    /// The event the marker moves to.
    package let event: EventId

    /// A command from its parts.
    package init(room: RoomId, event: EventId) {
        self.room = room
        self.event = event
    }

    /// Decodes `{room, event}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        event = try json.decode(EventId.self, at: "event")
    }

    /// Encodes `{room, event}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "event": event.jsonValue()]
    }
}

/// Sets or clears the room's `m.marked_unread` flag (DC 11.5 `setMarkedUnread`, U13). Set with `from`, the room is unread
/// from that message of its main timeline (Mark Unread from Here): the New line moves above it and the room counts it and
/// every later message, until the person reads the room again; the boundary is published inside the flag's own document
/// (`MarkedUnreadContent.unreadFromKey`), which only the account can read.
package struct SetMarkedUnreadCommand: CommandPayload {
    /// `sync.setMarkedUnread`.
    package static let kind = CommandKindID("sync.setMarkedUnread")
    /// One encoding so far; `from` is optional in it, so a command stored before it existed decodes unchanged.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId
    /// The flag.
    package let flag: MarkedUnread
    /// The message the room is unread from, for a flag set from a message; nil for the room-level flag.
    package let from: EventId?

    /// A command from its parts; `from` is read only with `flag` `.yes`.
    package init(room: RoomId, flag: MarkedUnread, from: EventId? = nil) {
        self.room = room
        self.flag = flag
        self.from = flag == .yes ? from : nil
    }

    /// Decodes `{room, unread, from?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        flag = try json.decode(Bool.self, at: "unread") ? .yes : .no
        let boundary = try json.decodeIfPresent(EventId.self, at: "from")
        from = flag == .yes ? boundary : nil
    }

    /// Encodes `{room, unread, from?}`.
    package func jsonValue() -> JSONValue {
        guard let from else {
            return ["room": room.jsonValue(), "unread": .bool(flag == .yes)]
        }
        return ["room": room.jsonValue(), "unread": .bool(flag == .yes), "from": from.jsonValue()]
    }
}

/// The timeline of an own marker as commands name it: by event ID, because commands cross processes before the
/// owner interns anything (backbone 4.2).
package enum MarkerThread: Sendable, Hashable, JSONCodable {
    /// Unthreaded: the main timeline and every thread.
    case unthreaded
    /// The main timeline (`thread_id: main`).
    case main
    /// One thread, by its root.
    case thread(root: EventId)

    /// Decodes `"unthreaded"`, `"main"` or `{"thread": root}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch json.kind {
        case .string:
            switch try json.string() {
            case "unthreaded": self = .unthreaded
            case "main": self = .main
            default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.markerThread.unknown")))
            }
        default:
            self = .thread(root: try json.decode(EventId.self, at: "thread"))
        }
    }

    /// Encodes `"unthreaded"`, `"main"` or `{"thread": root}`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .unthreaded: "unthreaded"
        case .main: "main"
        case .thread(let root): ["thread": root.jsonValue()]
        }
    }

    /// The `thread_id` sent with a receipt: absent for unthreaded, `main`, or the root.
    var wireThreadID: String? {
        switch self {
        case .unthreaded: nil
        case .main: "main"
        case .thread(let root): root.rawValue
        }
    }
}

/// What a read position move rested on, kept on the command for logs (PN 1.11.3).
package enum ReadReason: Sendable, Hashable, JSONCodable {
    /// The receipt gate saw the event displayed.
    case seen
    /// "Mark as Read" on a notification.
    case notificationAction
    /// "Mark room as read" in the room list.
    case markRoomRead
    /// The user opened a conversation from its list.
    case openConversation
    /// An approved agent-access client's `mark_as_read` (agent access 6.6); the client is the command's origin.
    case agentAccess
    /// A reply sent from a Threads tab card (DESIGN.md C54).
    case threadReply

    /// The reason of `evidence`.
    init(_ evidence: ReadEvidence) {
        switch evidence.basis {
        case .seen: self = .seen
        case .userAction(.notificationAction): self = .notificationAction
        case .userAction(.markRoomRead): self = .markRoomRead
        case .userAction(.openConversation): self = .openConversation
        case .userAction(.agentAccess): self = .agentAccess
        case .userAction(.threadReply): self = .threadReply
        }
    }

    /// Decodes the name.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.string() {
        case "seen": self = .seen
        case "notificationAction": self = .notificationAction
        case "markRoomRead": self = .markRoomRead
        case "openConversation": self = .openConversation
        case "agentAccess": self = .agentAccess
        case "threadReply": self = .threadReply
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.readReason.unknown")))
        }
    }

    /// Encodes the name.
    package func jsonValue() -> JSONValue {
        switch self {
        case .seen: "seen"
        case .notificationAction: "notificationAction"
        case .markRoomRead: "markRoomRead"
        case .openConversation: "openConversation"
        case .agentAccess: "agentAccess"
        case .threadReply: "threadReply"
        }
    }
}

/// Own receipt kinds encode as their wire type.
extension OwnReceiptKind: JSONCodable {
    /// Decodes `m.read` or `m.read.private`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.string() {
        case "m.read": self = .read
        case "m.read.private": self = .readPrivate
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.ownReceiptKind.unknown")))
        }
    }

    /// Encodes the wire type.
    package func jsonValue() -> JSONValue {
        .string(wireType)
    }

    /// The receipt type on the wire.
    var wireType: String { stored.raw }

    /// The outbox kind.
    var markerKind: OwnMarkerKind {
        switch self {
        case .read: .read
        case .readPrivate: .readPrivate
        }
    }
}
