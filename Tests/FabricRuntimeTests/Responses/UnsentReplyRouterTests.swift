import FabricCore
import FabricE2EE
import FabricNotify
import FabricRuntime
import FabricStore
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricSync
import FabricWork
import Synchronization
import Testing

/// A notification's Reply that cannot be recorded is never dropped (PN 1.8.7, K3): when the store cannot name its
/// conversation, the account has no inbox here, or the inbox refuses the send, the UI role is handed the reply with its
/// text (`ActivationHandler.keep`) instead of only opening the conversation; a reply the inbox took is not.
@MainActor
@Suite(.scratchDirectory)
struct UnsentReplyRouterTests {
    /// The reply's account.
    static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The notified conversation and event, as interned in the store.
    static let destination = NotificationDestination(account: account, target: .event(room: try! RoomNid(3), event: try! EventNid(12), threadRoot: nil))
    /// The typed reply.
    static let reply = UnsentReply(destination: destination, text: UserText("see you at six"))

    /// A delivered Reply of "see you at six" to the message notification of `destination`.
    static func delivered() throws -> DeliveredResponse {
        DeliveredResponse(
            identifier: try NotificationIdentifier("fab1.\(account.rawValue).e.7"), category: .known(.message), action: .reply(UserText("see you at six")),
            activation: .present(ActivationURL(.notification(destination)).text))
    }

    /// The inbox refuses the send (a full disk): the reply goes to the UI with its text, and nothing else opens.
    @Test func aReplyTheInboxRefusesIsKept() async throws {
        // Arrange
        let handler = KeptReplies()
        let router = NotificationResponseRouter(routing: .ui(handler), resolver: OneRoom(), submitters: Inboxes(.refusing(.diskFull)))

        // Act
        let outcome = await router.handle(try Self.delivered())

        // Assert
        #expect(outcome == .replyKept(Self.reply.target))
        #expect(handler.kept == [Self.reply])
        #expect(handler.navigated.isEmpty)
    }

    /// The account has no inbox in this process: the reply is kept.
    @Test func aReplyWithNoInboxIsKept() async throws {
        // Arrange
        let handler = KeptReplies()
        let router = NotificationResponseRouter(routing: .ui(handler), resolver: OneRoom(), submitters: Inboxes(.none))

        // Act
        let outcome = await router.handle(try Self.delivered())

        // Assert
        #expect(outcome == .replyKept(Self.reply.target))
        #expect(handler.kept == [Self.reply])
    }

    /// The store cannot name the conversation (locked or unreadable): the reply is kept and no inbox is asked.
    @Test func aReplyWhoseConversationTheStoreCannotNameIsKept() async throws {
        // Arrange
        let handler = KeptReplies()
        let inboxes = Inboxes(.taking)
        let router = NotificationResponseRouter(routing: .ui(handler), resolver: NoRoom(), submitters: inboxes)

        // Act
        let outcome = await router.handle(try Self.delivered())

        // Assert
        #expect(outcome == .replyKept(Self.reply.target))
        #expect(handler.kept == [Self.reply])
        #expect(inboxes.recorded == 0)
    }

    /// A reply the inbox takes is recorded and kept nowhere.
    @Test func aRecordedReplyIsNotKept() async throws {
        // Arrange
        let handler = KeptReplies()
        let inboxes = Inboxes(.taking)
        let router = NotificationResponseRouter(routing: .ui(handler), resolver: OneRoom(), submitters: inboxes)

        // Act
        let outcome = await router.handle(try Self.delivered())

        // Assert
        guard case .submitted = outcome else {
            Issue.record("the reply was not recorded: \(outcome)")
            return
        }
        #expect(handler.kept.isEmpty)
        #expect(inboxes.recorded == 1)
    }

    /// In the background part, a reply whose conversation the store cannot name now is kept in the account's inbox as a
    /// `NotificationReplyCommand` with its conversation's store numbers and the text typed, and nothing opens.
    @Test func theBackgroundPartKeepsAReplyItCannotSendInTheInbox() async throws {
        // Arrange
        let background = try await BackgroundPart.make()
        let inboxes = Inboxes(.taking)
        let router = NotificationResponseRouter(routing: .headless(background.relay), resolver: NoRoom(), submitters: inboxes)

        // Act
        let outcome = await router.handle(try Self.delivered())
        let kept = try inboxes.commands.map { command in
            try NotificationReplyCommand(json: try JSONDocument.parse(command.payload.encoded()).root)
        }

        // Assert
        #expect(outcome == .submitted(NotificationReplyCommand.kind))
        #expect(kept.map(\.room) == [try RoomNid(3)])
        #expect(kept.map(\.event) == [try EventNid(12)])
        #expect(kept.map(\.text) == [UserText("see you at six")])
        #expect(inboxes.commands.map(\.kind) == [NotificationReplyCommand.kind])
        #expect(background.launches.launches.isEmpty)
    }

    /// In the background part with the inbox unavailable as well (the account's key locked away), nothing can hold the
    /// text sealed: the conversation opens, as before, and nothing is recorded.
    @Test func theBackgroundPartOpensTheConversationWhenNothingCanKeepTheReply() async throws {
        // Arrange
        let background = try await BackgroundPart.make()
        let locked = Inboxes(.refusing(.sealingKeyUnavailable(.locked)))
        let router = NotificationResponseRouter(routing: .headless(background.relay), resolver: NoRoom(), submitters: locked)

        // Act
        let outcome = await router.handle(try Self.delivered())

        // Assert
        #expect(outcome == .activated(Self.reply.target))
        #expect(locked.commands.isEmpty)
        #expect(background.launches.launches.count == 1)
    }
}

/// The UI role's handler, recording kept replies and navigations.
private final class KeptReplies: ActivationHandler {
    /// What was handed over.
    private let state = Mutex<(kept: [UnsentReply], navigated: [ActivationTarget])>(([], []))

    /// The kept replies, in order.
    var kept: [UnsentReply] {
        state.withLock { $0.kept }
    }

    /// The plain navigations, in order.
    var navigated: [ActivationTarget] {
        state.withLock { $0.navigated }
    }

    /// Records a navigation.
    func navigate(to target: ActivationTarget) async {
        state.withLock { $0.navigated.append(target) }
    }

    /// Records a kept reply.
    func keep(_ reply: UnsentReply) async {
        state.withLock { $0.kept.append(reply) }
    }
}

/// What the account's inbox does with a command.
private enum InboxBehaviour: Sendable {
    /// There is no inbox.
    case none
    /// It records every command.
    case taking
    /// It refuses every command.
    case refusing(CommandSubmitFailure)
}

/// The account's inbox as the router reaches it.
private final class Inboxes: ResponseSubmitters, CommandSubmitter {
    /// What the inbox does.
    private let behaviour: InboxBehaviour
    /// The commands recorded.
    private let count = Mutex(0)
    /// The commands recorded, in order.
    private let kept = Mutex<[Command]>([])

    /// The commands recorded so far.
    var commands: [Command] {
        kept.withLock { $0 }
    }

    /// Inboxes behaving as `behaviour`.
    init(_ behaviour: InboxBehaviour) {
        self.behaviour = behaviour
    }

    /// The number of commands recorded.
    var recorded: Int {
        count.withLock { $0 }
    }

    /// The inbox, unless there is none.
    func submitter(for account: AccountKey) async -> SubmitterLookup {
        if case .none = behaviour {
            return .unavailable
        }
        return .submitter(self)
    }

    /// Records or refuses the command.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        switch behaviour {
        case .refusing(let failure):
            throw failure
        case .none, .taking:
            count.withLock { $0 += 1 }
            kept.withLock { $0.append(command) }
            return CommandReceipt(id: command.id, placement: .alreadyPresent)
        }
    }
}

/// A store that knows the notified conversation and event.
private struct OneRoom: DestinationResolving {
    /// The room.
    func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId> { (try? RoomId("!room:fabric.test")).map { .found($0) } ?? .unresolvable }
    /// The event.
    func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId> { (try? EventId("$reply")).map { .found($0) } ?? .unresolvable }
    /// Public receipts.
    func receiptKind(of account: AccountKey) async -> OwnReceiptKind? { .read }
    /// Nothing.
    func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall> { .unresolvable }
    /// Nothing.
    func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID> { .unresolvable }
}

/// A store that names nothing (locked or unreadable).
private struct NoRoom: DestinationResolving {
    /// Nothing.
    func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId> { .unresolvable }
    /// Nothing.
    func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId> { .unresolvable }
    /// Public receipts.
    func receiptKind(of account: AccountKey) async -> OwnReceiptKind? { .read }
    /// Nothing.
    func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall> { .unresolvable }
    /// Nothing.
    func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID> { .unresolvable }
}

/// The background part's activation relay over a store of its own, its launches recorded instead of made.
private struct BackgroundPart {
    /// The relay.
    let relay: ActivationRelay
    /// The launches it asked for.
    let launches: RecordedLaunches

    /// A relay over a fresh store.
    static func make() async throws -> BackgroundPart {
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "background")), profile: .host)
        let launches = RecordedLaunches()
        let relay = ActivationRelay(store: store, signals: RecordedSignals(), launcher: launches, time: ManualTimeSource().timeSource)
        return BackgroundPart(relay: relay, launches: launches)
    }
}
