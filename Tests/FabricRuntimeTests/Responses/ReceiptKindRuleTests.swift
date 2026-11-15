import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricRuntime
import FabricStore
import FabricSync
import FabricWork
import Testing

/// The one rule for a read receipt's type (`ReceiptKindRule`) and the paths that depend on it, apart from the app's: a
/// notification's Mark as Read cannot read the conversation's Send Read Receipts switch, so its receipt is private
/// whatever the account chose; and an account choice the store does not answer is never taken as public (audit rows 3
/// and 4, `.build/audits/what-reaches-others.md`).
///
/// Breakage (recorded 2026-11-15): a notification's Mark as Read sent the account's choice, public by default, in a
/// conversation whose switch was off; and a store that could not be read made both that receipt and the automatic one
/// public.
struct ReceiptKindRuleTests {
    /// Private where the switch is off or cannot be read, public where it is on, the account's choice where it was never
    /// turned, and private when that choice could not be read either.
    @Test func ruleIsPublicOnlyWhereTheSettingsSaySo() {
        // Arrange
        let switches: [ConversationReceiptSwitch] = [.on, .off, .untouched, .unreadable]
        let choices: [OwnReceiptKind?] = [.read, .readPrivate, nil]

        // Act
        let kinds = switches.map { conversation in choices.map { ReceiptKindRule.kind(conversation: conversation, account: $0) } }

        // Assert
        #expect(kinds[0] == [.read, .read, .read])
        #expect(kinds[1] == [.readPrivate, .readPrivate, .readPrivate])
        #expect(kinds[2] == [.read, .readPrivate, .readPrivate])
        #expect(kinds[3] == [.readPrivate, .readPrivate, .readPrivate])
    }

    /// A store the process cannot read answers no receipt choice: nil, never public.
    @Test func storeThatCannotBeReadAnswersNoReceiptChoice() async throws {
        // Arrange
        let resolver = StoreDestinationResolver(readers: NoReaders())

        // Act
        let kind = await resolver.receiptKind(of: try AccountKey("0123456789abcdef0123456789abcdef"))

        // Assert
        #expect(kind == nil)
    }

    /// A notification's Mark as Read, of the notified message or of the whole room, submits a private receipt though
    /// the account sends public ones, and also when the account's choice cannot be read.
    @Test(arguments: [OwnReceiptKind?.some(.read), nil])
    func notificationMarkAsReadSendsAPrivateReceipt(_ choice: OwnReceiptKind?) async throws {
        // Arrange
        let resolver = try OneRoom(choice: choice)
        let identifier = try NotificationIdentifier("fab1.\(resolver.account.rawValue).e.7")
        let message = NotificationDestination(account: resolver.account, target: .event(room: resolver.roomNid, event: resolver.eventNid, threadRoot: nil))
        let evidence = ReadEvidence(userAction: .notificationAction)
        let origin = CommandOrigin.notificationResponse(identifier)
        let expectedEvent = try Command(
            MarkReadCommand(room: resolver.room, event: resolver.event, thread: .main, receipt: .readPrivate, evidence: evidence), lane: .independent,
            origin: origin)
        let expectedRoom = try Command(MarkRoomReadCommand(room: resolver.room, receipt: .readPrivate, evidence: evidence), lane: .independent, origin: origin)

        // Act
        let ofEvent = await NotificationResponseRouter.effect(of: .markRead(message, .event), identifier: identifier, resolver: resolver)
        let ofRoom = await NotificationResponseRouter.effect(of: .markRead(message, .room), identifier: identifier, resolver: resolver)

        // Assert
        #expect(Self.payload(of: ofEvent) == expectedEvent.payload)
        #expect(Self.payload(of: ofRoom) == expectedRoom.payload)
    }

    /// The payload of the command `effect` submits, nil when it submits none.
    static func payload(of effect: ResponseEffect) -> JSONValue? {
        guard case .submit(let command) = effect else {
            return nil
        }
        return command.payload
    }
}

/// A process with no readable store for any account (no store, or its sealing key unavailable).
private struct NoReaders: AccountReaders {
    /// Unavailable.
    func readers(for account: AccountKey) async -> ReaderLookup { .unavailable }
}

/// One room with one notified message, in an account whose receipt choice is `choice`.
private struct OneRoom: DestinationResolving {
    /// The account.
    let account: AccountKey
    /// The room.
    let room: RoomId
    /// The room's interned identifier.
    let roomNid: RoomNid
    /// The notified message.
    let event: EventId
    /// The message's interned identifier.
    let eventNid: EventNid
    /// The account's receipt choice, nil when the store does not answer.
    let choice: OwnReceiptKind?

    /// The room and message, with `choice`.
    init(choice: OwnReceiptKind?) throws {
        account = try AccountKey("0123456789abcdef0123456789abcdef")
        room = try RoomId("!room:fabric.test")
        roomNid = try RoomNid(3)
        event = try EventId("$message")
        eventNid = try EventNid(12)
        self.choice = choice
    }

    /// The room for its identifier.
    func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId> {
        nid == roomNid ? .found(room) : .unresolvable
    }

    /// The message for its identifier.
    func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId> {
        nid == eventNid ? .found(event) : .unresolvable
    }

    /// The account's choice.
    func receiptKind(of account: AccountKey) async -> OwnReceiptKind? { choice }

    /// No calls.
    func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall> { .unresolvable }

    /// No verification flows.
    func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID> { .unresolvable }
}
