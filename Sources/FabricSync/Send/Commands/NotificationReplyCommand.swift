package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// A reply typed into a notification that the process which received it could not turn into a send, because it could
/// not read the conversation from the store at that moment (PN 1.8.7, K3): the notification's conversation by its
/// store numbers and the typed text, kept in the inbox, sealed with the account's key like every command, until the
/// account's own process imports it and sends it (`NotificationReplyHandler`).
///
/// The text is user content: it is never logged, and it leaves the Mac only as the message it becomes. A build that does
/// not know this kind holds the command where it is, as it holds every kind it does not know (backbone 4.2), and sends
/// nothing.
///
/// ```swift
/// let reply = NotificationReplyCommand(room: roomNid, event: eventNid, threadRoot: nil, text: typed, transaction: .generate())
/// _ = try await submitter.submit(try Command(reply, lane: .independent, origin: .notificationResponse(identifier)))
/// ```
package struct NotificationReplyCommand: CommandPayload {
    /// `sync.notificationReply`.
    package static let kind = CommandKindID("sync.notificationReply")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The notification's conversation.
    package let room: RoomNid
    /// The notified event; the fallback a thread reply names.
    package let event: EventNid?
    /// The thread the notified event belongs to, if any.
    package let threadRoot: EventNid?
    /// What the person typed.
    package let text: UserText
    /// The transaction of the send it becomes, fixed when the reply is recorded, so it is sent once.
    package let transaction: TransactionId

    /// A reply from its parts.
    package init(room: RoomNid, event: EventNid?, threadRoot: EventNid?, text: UserText, transaction: TransactionId) {
        self.room = room
        self.event = event
        self.threadRoot = threadRoot
        self.text = text
        self.transaction = transaction
    }

    /// Decodes `{"room", "event"?, "root"?, "body", "txn"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try Self.nid(try json.decode(Int64.self, at: "room"))
        event = try json["event"].map { member throws(JSONDecodingError) in try Self.nid(try Int64(json: member)) }
        threadRoot = try json["root"].map { member throws(JSONDecodingError) in try Self.nid(try Int64(json: member)) }
        text = try json.decode(UserText.self, at: "body")
        transaction = try json.decode(TransactionId.self, at: "txn")
    }

    /// Encodes the JSON form; the body goes only into the sealed payload.
    package func jsonValue() -> JSONValue {
        var members: [JSONObject.Member] = [
            JSONObject.Member(key: "room", value: room.value.jsonValue()),
            JSONObject.Member(key: "body", value: .string(text.revealForDisplay())),
            JSONObject.Member(key: "txn", value: transaction.jsonValue()),
        ]
        if let event {
            members.append(JSONObject.Member(key: "event", value: event.value.jsonValue()))
        }
        if let threadRoot {
            members.append(JSONObject.Member(key: "root", value: threadRoot.value.jsonValue()))
        }
        return .object(JSONObject(members: members))
    }

    /// A store number read from the payload.
    private static func nid<Kind: InternedKind>(_ value: Int64) throws(JSONDecodingError) -> InternedID<Kind> {
        do {
            return try InternedID<Kind>(value)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.notificationReply.nid")))
        }
    }
}

/// Imports `NotificationReplyCommand` in the account's own process, where the store is readable: the conversation and
/// the thread are read in the import transaction and the reply becomes one ordinary send (`SendRoomEventHandler`), on the
/// conversation's lane, with the transaction recorded with the reply. The send's intent takes the command's identity, so
/// importing the command again (another process that came up at the same time, a crash between the import and the
/// inbox's trim) records nothing more: the reply is sent once. Its echo, its held row and Send Now and Delete are the
/// send queue's, as for any message. A conversation the store no longer holds sends nothing, and that is logged without
/// the text.
struct NotificationReplyHandler: CommandHandler {
    /// The payload.
    typealias Payload = NotificationReplyCommand
    /// The ordinary send's import.
    let sends: SendRoomEventHandler

    /// Turns the reply into the send.
    func handle(_ command: ImportedCommand<NotificationReplyCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let reply = command.payload
        guard case .interned(let room) = try txn.identifier(of: reply.room), let type = try? EventType("m.room.message") else {
            Log.intents.error("a notification reply's conversation is not in the store; it is not sent")
            return
        }
        let relation: MessageRelation
        if let rootNid = reply.threadRoot {
            guard case .interned(let root) = try txn.identifier(of: rootNid) else {
                Log.intents.error("a notification reply's thread is not in the store; it is not sent")
                return
            }
            let notified: EventId =
                if let eventNid = reply.event, case .interned(let event) = try txn.identifier(of: eventNid) { event } else { root }
            relation = .thread(root: root, fallback: notified)
        } else {
            relation = .none
        }
        let content = relation.applied(
            to: JSONObject(members: [
                JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(reply.text.revealForDisplay())),
                JSONObject.Member(key: "m.mentions", value: .object(JSONObject())),
            ]))
        let send = SendRoomEventCommand(
            room: room, transaction: reply.transaction, eventType: type, content: content, thread: relation.sendThread)
        try sends.handle(ImportedCommand(context: command.context, payload: send), in: &txn)
    }
}
