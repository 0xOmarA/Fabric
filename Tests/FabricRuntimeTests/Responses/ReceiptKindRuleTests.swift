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
    @Test func unavailableAccountDefaultsToPrivateAndOnlyAnUntouchedSwitchReadsIt() async {
        let absent = await ReceiptKindRule.kind(conversation: nil) { .unavailable }
        #expect(absent == .readPrivate)
        for enabled in [false, true] {
            let receipt = await ReceiptKindRule.kind(conversation: enabled) {
                Issue.record("An explicit conversation setting should settle the receipt kind")
                return .unavailable
            }
            #expect(receipt == (enabled ? .read : .readPrivate))
        }
    }

    /// Neither scope of Mark as Read in a notification has access to the conversation's settings.
    @Test func notificationMarkAsReadSendsAPrivateReceipt() async throws {
        let resolver = try OneRoom()
        let identifier = try NotificationIdentifier("fab1.\(resolver.account.rawValue).e.7")
        let message = NotificationDestination(account: resolver.account, target: .event(room: resolver.roomNid, event: resolver.eventNid, threadRoot: nil))
        let evidence = ReadEvidence(userAction: .notificationAction)
        let origin = CommandOrigin.notificationResponse(identifier)
        let expectedEvent = try Command(
            MarkReadCommand(room: resolver.room, event: resolver.event, thread: .main, receipt: .readPrivate, evidence: evidence), lane: .independent,
            origin: origin)
        let expectedRoom = try Command(MarkRoomReadCommand(room: resolver.room, receipt: .readPrivate, evidence: evidence), lane: .independent, origin: origin)

        let ofEvent = await NotificationResponseRouter.effect(of: .markRead(message, .event), identifier: identifier, resolver: resolver)
        let ofRoom = await NotificationResponseRouter.effect(of: .markRead(message, .room), identifier: identifier, resolver: resolver)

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

/// One room with one notified message.
private struct OneRoom: DestinationResolving {
    let account: AccountKey
    let room: RoomId
    /// The room's interned identifier.
    let roomNid: RoomNid
    /// The notified message.
    let event: EventId
    /// The message's interned identifier.
    let eventNid: EventNid
    init() throws {
        account = try AccountKey("0123456789abcdef0123456789abcdef")
        room = try RoomId("!room:fabric.test")
        roomNid = try RoomNid(3)
        event = try EventId("$message")
        eventNid = try EventNid(12)
    }

    /// The room for its identifier.
    func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId> {
        nid == roomNid ? .found(room) : .unresolvable
    }

    /// The message for its identifier.
    func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId> {
        nid == eventNid ? .found(event) : .unresolvable
    }

    /// No calls.
    func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall> { .unresolvable }

    /// No verification flows.
    func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID> { .unresolvable }
}
