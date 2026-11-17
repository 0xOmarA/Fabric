internal import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricStore
internal import FabricWork

/// The new conversations held for want of a connection (DESIGN 3.12.3): a direct chat or a group New Message created
/// offline with a first message, which waited an hour and was neither made nor sent. The conversation list's top shows
/// each ("Not sent: a message to Ava Chen"), and opening one gives New Message its people and its text back, whatever
/// became of the New Message pane that started it (closed, or the app quit).
///
/// ```swift
/// let held = try HeldConversations.all(in: snapshot)
/// ```
package enum HeldConversations {
    /// Every held new conversation with a first message, oldest first.
    package static func all(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [HeldConversation] {
        var held: [HeldConversation] = []
        for row in try snapshot.query(HeldCreationQuery.all, NoBindings()) {
            guard let id = try? IntentID(bytes: row.intent), case .found(let header) = try IntentRecords.header(of: id, in: snapshot),
                OutgoingHeld.isHeld(header), let payload = try payload(of: id, kind: header.kind, in: snapshot), let message = payload.firstMessage
            else {
                continue
            }
            let people: [UserId] =
                switch payload.purpose {
                case .direct(let user): [user]
                case .room, .roomInSpace, .verificationRequest: payload.request.invite ?? []
                }
            let body: String? = if case .string(let text)? = message.content["body"] { text } else { nil }
            held.append(HeldConversation(intent: id, people: people, body: body))
        }
        return held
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

    /// A held conversation from its parts.
    package init(intent: IntentID, people: [UserId], body: String?) {
        self.intent = intent
        self.people = people
        self.body = body
    }
}

/// The held creations (`state` 3, `noConnection`) of a new chat or room, oldest first.
enum HeldCreationQuery: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The intent ID.
    typealias Row = HeldActRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT intent_id FROM intent
        WHERE state = 3 AND park_reason = '["noConnection"]' AND kind IN ('sync.openDM', 'sync.createRoom')
        ORDER BY created_commit
        """
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
