internal import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricStore
internal import FabricWork

/// The new conversations held for want of a connection (DESIGN 3.12.3): a direct chat or a group New Message created
/// offline with a first message, or a room the Create Room form made offline, which waited an hour and was neither made
/// nor sent. The conversation list's top shows each: "Not sent: a message to Ava Chen", whose opening gives New Message
/// its people and its text back, whatever became of the New Message pane that started it (closed, or the app quit); or
/// "Not created: the room “Design”" with Create Now. Each has Delete.
///
/// ```swift
/// let held = try HeldConversations.all(in: snapshot)
/// ```
package enum HeldConversations {
    /// Every held new conversation, oldest first: one with a first message, and a room the person composed without
    /// one. A verification chat is not listed: the verification flow that asked for it answers for it.
    package static func all(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [HeldConversation] {
        var held: [HeldConversation] = []
        for row in try snapshot.query(HeldCreationQuery.all, NoBindings()) {
            guard let id = try? IntentID(bytes: row.intent), case .found(let header) = try IntentRecords.header(of: id, in: snapshot),
                OutgoingHeld.isHeld(header), let payload = try payload(of: id, kind: header.kind, in: snapshot)
            else {
                continue
            }
            let people: [UserId] =
                switch payload.purpose {
                case .direct(let user): [user]
                case .room, .roomInSpace, .verificationRequest: payload.request.invite ?? []
                }
            if let message = payload.firstMessage {
                let body: String? = if case .string(let text)? = message.content["body"] { text } else { nil }
                held.append(HeldConversation(intent: id, people: people, body: body))
                continue
            }
            switch payload.purpose {
            case .room, .roomInSpace:
                held.append(HeldConversation(intent: id, people: people, body: nil, room: payload.request.name ?? ""))
            case .direct, .verificationRequest:
                continue
            }
        }
        return held
    }

    /// The transactions of the first messages of every new conversation not made yet: a creation waiting, held or failed
    /// (`state` 1, 2, 3 or 5), oldest first. Its message is in no room's queue until the room exists, so Sign Out's count
    /// of what it discards reads it here; once the room exists the message's own row carries the same transaction.
    package static func unsentFirstMessages(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [TransactionId] {
        var messages: [TransactionId] = []
        for row in try snapshot.query(HeldCreationQuery.unfinished, NoBindings()) {
            guard let id = try? IntentID(bytes: row.intent), case .found(let header) = try IntentRecords.header(of: id, in: snapshot),
                let message = try payload(of: id, kind: header.kind, in: snapshot)?.firstMessage
            else {
                continue
            }
            messages.append(message.transaction)
        }
        return messages
    }

    /// The creation payload of the held intent `id` of `kind`.
    private static func payload(of id: IntentID, kind: IntentKindID, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> RoomCreationPayload?
    {
        switch kind {
        case OpenDMKind.id:
            guard case .found(let payload) = try IntentRecords.payload(of: id, as: OpenDMKind.self, in: snapshot) else {
                return nil
            }
            return payload
        case CreateRoomKind.id:
            guard case .found(let payload) = try IntentRecords.payload(of: id, as: CreateRoomKind.self, in: snapshot) else {
                return nil
            }
            return payload
        default:
            return nil
        }
    }
}

/// One held new conversation.
package struct HeldConversation: Sendable, Hashable {
    /// The creation's intent, which opening it removes (New Message then makes a new one).
    package let intent: IntentID
    /// The people it was written to.
    package let people: [UserId]
    /// The first message's text, when it has one.
    package let body: String?
    /// The name of a room the Create Room form made with no first message ("" when it has none); nil for a conversation
    /// written from New Message.
    package let room: String?

    /// A held conversation from its parts.
    package init(intent: IntentID, people: [UserId], body: String?, room: String? = nil) {
        self.intent = intent
        self.people = people
        self.body = body
        self.room = room
    }
}

/// The creations of a new chat or room, oldest first: the held ones (`state` 3, `noConnection`), or every unfinished one.
enum HeldCreationQuery: StoreQuery {
    /// Every held one.
    case all
    /// Every one not finished: waiting, held or failed.
    case unfinished

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID.
    typealias Row = HeldActRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .all:
            """
            SELECT intent_id FROM intent
            WHERE state = 3 AND park_reason = '["noConnection"]' AND kind IN ('sync.openDM', 'sync.createRoom')
            ORDER BY created_commit
            """
        case .unfinished:
            """
            SELECT intent_id FROM intent
            WHERE state IN (1, 2, 3, 5) AND kind IN ('sync.openDM', 'sync.createRoom')
            ORDER BY created_commit
            """
        }
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
