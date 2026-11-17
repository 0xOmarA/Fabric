import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import FabricWork
import Testing

/// N19 (PN 1.8.7, PN-S23's unit counterpart): the Reply action on a thread notification submits a send whose content
/// carries the `m.thread` relation to the root, because DC sends the content as given and the command's `thread`
/// only places the echo; on a main-timeline notification the reply carries no relation.
struct QuickReplyThreadTests {
    /// A reply to a notified thread event relates to the root with `rel_type: m.thread`, falls back to the notified
    /// event, and its echo sits in that thread.
    @Test func replyToThreadNotificationRelatesToTheRoot() async throws {
        // Arrange
        let resolver = try FixedDestinations()
        let destination = NotificationDestination(
            account: resolver.account, target: .event(room: resolver.roomNid, event: resolver.replyNid, threadRoot: resolver.rootNid))

        // Act
        let send = try await QuickReply.send(answering: destination, resolver: resolver)
        let relation = QuickReply.object(send.content["m.relates_to"])

        // Assert
        #expect(send.room == resolver.room)
        #expect(send.thread == .thread(root: resolver.root))
        #expect(send.content["body"] == "answer")
        #expect(relation?["rel_type"] == "m.thread")
        #expect(relation?["event_id"] == .string(resolver.root.rawValue))
        #expect(relation?["is_falling_back"] == true)
        #expect(QuickReply.object(relation?["m.in_reply_to"])?["event_id"] == .string(resolver.reply.rawValue))
    }

    /// A reply to a notified main-timeline event is a plain message in the main timeline.
    @Test func replyToMainTimelineNotificationCarriesNoRelation() async throws {
        // Arrange
        let resolver = try FixedDestinations()
        let destination = NotificationDestination(account: resolver.account, target: .event(room: resolver.roomNid, event: resolver.replyNid, threadRoot: nil))

        // Act
        let send = try await QuickReply.send(answering: destination, resolver: resolver)

        // Assert
        #expect(send.thread == .main)
        #expect(send.content["m.relates_to"] == nil)
        #expect(send.content["body"] == "answer")
    }

    /// A quick reply has no pills, and says so: both a main-timeline and a thread reply carry an empty `m.mentions`, so
    /// receivers never fall back to matching the body (`mentions.md` 51 to 54; R021).
    @Test func quickReplyCarriesEmptyMentions() async throws {
        // Arrange
        let resolver = try FixedDestinations()
        let main = NotificationDestination(account: resolver.account, target: .event(room: resolver.roomNid, event: resolver.replyNid, threadRoot: nil))
        let thread = NotificationDestination(
            account: resolver.account, target: .event(room: resolver.roomNid, event: resolver.replyNid, threadRoot: resolver.rootNid))

        // Act
        let mainSend = try await QuickReply.send(answering: main, resolver: resolver)
        let threadSend = try await QuickReply.send(answering: thread, resolver: resolver)

        // Assert
        #expect(mainSend.content["m.mentions"] == .object(JSONObject()))
        #expect(threadSend.content["m.mentions"] == .object(JSONObject()))
    }

    /// A reply to a thread notification whose notified event the store no longer resolves sends nothing without its
    /// fallback: the reply is kept, its text going back into the conversation's message box.
    @Test func replyToThreadNotificationWithUnresolvableEventIsKept() async throws {
        // Arrange
        let resolver = try FixedDestinations()
        let destination = NotificationDestination(
            account: resolver.account, target: .event(room: resolver.roomNid, event: try EventNid(99), threadRoot: resolver.rootNid))
        let identifier = try NotificationIdentifier("fab1.\(resolver.account.rawValue).e.7")

        // Act
        let effect = await NotificationResponseRouter.effect(of: .reply(destination, UserText("answer")), identifier: identifier, resolver: resolver)

        // Assert
        #expect(effect == .keepReply(UnsentReply(destination: destination, text: UserText("answer"))))
    }
}

/// Runs the router's Reply effect and decodes the send command it submits.
private enum QuickReply {
    /// The send submitted for the reply "answer" to `destination`.
    static func send(answering destination: NotificationDestination, resolver: FixedDestinations) async throws -> SendRoomEventCommand {
        let identifier = try NotificationIdentifier("fab1.\(resolver.account.rawValue).e.7")
        let effect = await NotificationResponseRouter.effect(of: .reply(destination, UserText("answer")), identifier: identifier, resolver: resolver)
        guard case .submitReply(let command, _) = effect else {
            throw QuickReplyFailure.notSubmitted
        }
        return try SendRoomEventCommand(json: try JSONDocument.parse(command.payload.encoded()).root)
    }

    /// The members of `value` when it is an object.
    static func object(_ value: JSONValue?) -> JSONObject? {
        guard case .object(let object) = value else {
            return nil
        }
        return object
    }
}

/// Why a quick reply produced no send.
private enum QuickReplyFailure: Error {
    /// The router opened the destination instead of submitting a command.
    case notSubmitted
}

/// A store that knows one room with a thread root and a reply in it.
private struct FixedDestinations: DestinationResolving {
    /// The account.
    let account: AccountKey
    /// The room's identifiers.
    let room: RoomId
    /// The room's interned identifier.
    let roomNid: RoomNid
    /// The thread root.
    let root: EventId
    /// The root's interned identifier.
    let rootNid: EventNid
    /// The notified thread reply.
    let reply: EventId
    /// The reply's interned identifier.
    let replyNid: EventNid

    /// The fixed room and events.
    init() throws {
        account = try AccountKey("0123456789abcdef0123456789abcdef")
        room = try RoomId("!room:fabric.test")
        roomNid = try RoomNid(3)
        root = try EventId("$root")
        rootNid = try EventNid(11)
        reply = try EventId("$reply")
        replyNid = try EventNid(12)
    }

    /// The room for its identifier.
    func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId> {
        nid == roomNid ? .found(room) : .unresolvable
    }

    /// The root or the reply for their identifiers.
    func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId> {
        switch nid {
        case rootNid: .found(root)
        case replyNid: .found(reply)
        default: .unresolvable
        }
    }

    /// Public receipts.
    func receiptKind(of account: AccountKey) async -> OwnReceiptKind? { .read }

    /// No calls.
    func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall> { .unresolvable }

    /// No verification flows.
    func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID> { .unresolvable }
}
