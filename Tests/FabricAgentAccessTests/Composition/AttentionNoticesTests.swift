import FabricAgentAccess
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// `fab1.a.attention` (agent access 2.7, 4.7): an agent operation of a granted account that enters `needsUser` is
/// noticed once per operation and reason at the account's next change, naming the client's measured name; the same
/// reason never twice, also after the operation waited for another reason or ran in between, another reason again, an
/// account no longer granted not at all, and an operation whose client no verified record names (revoked) not at all.
struct AttentionNoticesTests {
    /// The account.
    private static let account = try! AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    /// The client.
    private static let client = try! ClientKey(bytes: Array(repeating: 7, count: 16))
    /// The operation.
    private static let command = CommandID.random()

    /// One notice per operation and reason: a second change with the same reason posts nothing, a new reason posts again.
    @Test func operationWaitingForTheUserIsNoticedOncePerReason() async throws {
        // Arrange
        let time = ManualTimeSource()
        let operations = WaitingOperations()
        let notices = RecordedNotices()
        let attention = AttentionNotices(
            time: time.timeSource, operations: operations, names: FixedNames(names: [Self.client: "Claude Code"]), notices: notices)
        await attention.follow([Self.account])
        await time.settle()

        // Act
        operations.set([WaitingForUser(command: Self.command, client: Self.client, reason: "for_you_in_fabric")], on: Self.account)
        await time.settle()
        operations.set([WaitingForUser(command: Self.command, client: Self.client, reason: "for_you_in_fabric")], on: Self.account)
        await time.settle()
        operations.set([WaitingForUser(command: Self.command, client: Self.client, reason: "for_your_other_device")], on: Self.account)
        await time.settle()
        await attention.stop()
        await time.settle()

        // Assert
        #expect(
            notices.posted == [
                .attention(AccessAttentionNotice(account: Self.account, command: Self.command, reason: "for_you_in_fabric", client: "Claude Code")),
                .attention(AccessAttentionNotice(account: Self.account, command: Self.command, reason: "for_your_other_device", client: "Claude Code")),
            ])
    }

    /// An operation that waits for one reason, then another, then runs, then waits for the first reason again posts one
    /// notice per reason: the first reason is remembered while the operation lives, not only while it waits for it.
    @Test func operationWaitingAgainForAnEarlierReasonIsNotNoticedTwice() async throws {
        // Arrange
        let time = ManualTimeSource()
        let operations = WaitingOperations()
        let notices = RecordedNotices()
        let attention = AttentionNotices(
            time: time.timeSource, operations: operations, names: FixedNames(names: [Self.client: "Claude Code"]), notices: notices)
        let first = WaitingForUser(command: Self.command, client: Self.client, reason: "for_you_in_fabric")
        let second = WaitingForUser(command: Self.command, client: Self.client, reason: "for_your_other_device")
        await attention.follow([Self.account])
        await time.settle()

        // Act
        operations.set([first], on: Self.account)
        await time.settle()
        operations.set([second], on: Self.account)
        await time.settle()
        operations.set([], live: [Self.command], on: Self.account)
        await time.settle()
        operations.set([first], on: Self.account)
        await time.settle()
        operations.set([second], on: Self.account)
        await time.settle()
        await attention.stop()
        await time.settle()

        // Assert
        #expect(
            notices.posted == [
                .attention(AccessAttentionNotice(account: Self.account, command: Self.command, reason: "for_you_in_fabric", client: "Claude Code")),
                .attention(AccessAttentionNotice(account: Self.account, command: Self.command, reason: "for_your_other_device", client: "Claude Code")),
            ])
    }

    /// A grant withdrawn and given again within the agent start does not notice an operation's reason a second time.
    @Test func accountGrantedAgainDoesNotNoticeTheSameReasonTwice() async throws {
        // Arrange
        let time = ManualTimeSource()
        let operations = WaitingOperations()
        let notices = RecordedNotices()
        let attention = AttentionNotices(
            time: time.timeSource, operations: operations, names: FixedNames(names: [Self.client: "Claude Code"]), notices: notices)
        let waiting = WaitingForUser(command: Self.command, client: Self.client, reason: "for_you_in_fabric")
        await attention.follow([Self.account])
        await time.settle()

        // Act
        operations.set([waiting], on: Self.account)
        await time.settle()
        await attention.follow([])
        await time.settle()
        await attention.follow([Self.account])
        await time.settle()
        operations.set([waiting], on: Self.account)
        await time.settle()
        await attention.stop()
        await time.settle()

        // Assert
        #expect(
            notices.posted == [
                .attention(AccessAttentionNotice(account: Self.account, command: Self.command, reason: "for_you_in_fabric", client: "Claude Code"))
            ])
    }

    /// An account that is no longer granted and a client no verified record names post nothing.
    @Test func ungrantedAccountsAndUnnamedClientsAreNotNoticed() async throws {
        // Arrange
        let time = ManualTimeSource()
        let operations = WaitingOperations()
        let notices = RecordedNotices()
        let stranger = try ClientKey(bytes: Array(repeating: 9, count: 16))
        let attention = AttentionNotices(
            time: time.timeSource, operations: operations, names: FixedNames(names: [Self.client: "Claude Code"]), notices: notices)
        await attention.follow([Self.account])
        await time.settle()

        // Act
        operations.set([WaitingForUser(command: Self.command, client: stranger, reason: "for_you_in_fabric")], on: Self.account)
        await time.settle()
        await attention.follow([])
        await time.settle()
        operations.set([WaitingForUser(command: Self.command, client: Self.client, reason: "for_you_in_fabric")], on: Self.account)
        await time.settle()
        await attention.stop()
        await time.settle()

        // Assert
        #expect(notices.posted.isEmpty)
    }
}

extension AttentionNoticesTests {
    /// The grant withdrawn while an operation's notice is prepared (its client's name is read): nothing is posted.
    /// Before, the read went on and posted for an account no longer granted.
    @Test func aGrantWithdrawnWhileANoticeIsPreparedPostsNothing() async throws {
        // Arrange
        let time = ManualTimeSource()
        let operations = WaitingOperations()
        let notices = RecordedNotices()
        let names = GrantChangingNames { attention in await attention.follow([]) }
        let attention = AttentionNotices(time: time.timeSource, operations: operations, names: names, notices: notices)
        names.act(on: attention)
        await attention.follow([Self.account])
        await time.settle()

        // Act
        operations.set([WaitingForUser(command: Self.command, client: Self.client, reason: "for_you_in_fabric")], on: Self.account)
        await time.settle()
        await attention.stop()
        await time.settle()

        // Assert
        #expect(notices.posted.isEmpty)
    }

    /// The grant withdrawn and given again while an operation's notice is prepared: the notice is posted once, never
    /// lost between the stopped watch and the new one.
    @Test func aGrantToggledWhileANoticeIsPreparedPostsItOnce() async throws {
        // Arrange
        let time = ManualTimeSource()
        let operations = WaitingOperations()
        let notices = RecordedNotices()
        let names = GrantChangingNames { attention in
            await attention.follow([])
            await attention.follow([AttentionNoticesTests.account])
        }
        let attention = AttentionNotices(time: time.timeSource, operations: operations, names: names, notices: notices)
        names.act(on: attention)
        await attention.follow([Self.account])
        await time.settle()

        // Act
        operations.set([WaitingForUser(command: Self.command, client: Self.client, reason: "for_you_in_fabric")], on: Self.account)
        await time.settle()
        await attention.stop()
        await time.settle()

        // Assert
        #expect(
            notices.posted == [
                .attention(AccessAttentionNotice(account: Self.account, command: Self.command, reason: "for_you_in_fabric", client: "Claude Code"))
            ])
    }
}

/// Client names whose first read changes the grants of `AttentionNotices` as `change` says, as the person does while
/// a notice is prepared; every read names the client Claude Code.
private final class GrantChangingNames: ClientNames {
    /// The change, run at the first read.
    private let change: @Sendable (AttentionNotices) async -> Void
    /// The notices whose grants it changes, and whether the change ran.
    private let state = Mutex<(target: AttentionNotices?, done: Bool)>((nil, false))

    /// Names that run `change` at their first read.
    init(_ change: @escaping @Sendable (AttentionNotices) async -> Void) {
        self.change = change
    }

    /// Changes `attention`'s grants at the first read.
    func act(on attention: AttentionNotices) {
        state.withLock { $0.target = attention }
    }

    /// Claude Code, after the change at the first read.
    func name(of client: ClientKey) async -> String? {
        let target = state.withLock { state -> AttentionNotices? in
            defer { state.done = true }
            return state.done ? nil : state.target
        }
        if let target {
            await change(target)
        }
        return "Claude Code"
    }
}

/// Operations waiting for the user, set by the test; each change wakes the account's listeners.
private final class WaitingOperations: NeedsUserOperationsSource {
    /// The state.
    private let state = Mutex(WaitingState())

    /// Replaces the waiting operations of `account`, among the live ones `live` names besides them, and wakes its
    /// listeners.
    func set(_ waiting: [WaitingForUser], live: Set<CommandID> = [], on account: AccountKey) {
        let listeners = state.withLock { state in
            state.waiting[account] = NeedsUserReading(live: live, waiting: waiting)
            return state.listeners[account, default: []]
        }
        for listener in listeners {
            listener.yield(())
        }
    }

    /// The live and waiting operations of `account`.
    func needingUser(of account: AccountKey) async throws(StoreFailure) -> NeedsUserReading {
        state.withLock { $0.waiting[account, default: NeedsUserReading(live: [], waiting: [])] }
    }

    /// A stream woken at every `set` of `account`.
    func changes(of account: AccountKey) -> TrackedStream<Void> {
        let pair = TrackedStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.listeners[account, default: []].append(pair.continuation) }
        return pair.stream
    }
}

/// The waiting operations and the listeners by account.
private struct WaitingState: Sendable {
    /// The operations.
    var waiting: [AccountKey: NeedsUserReading] = [:]
    /// The listeners.
    var listeners: [AccountKey: [TrackedStream<Void>.Continuation]] = [:]
}

/// Fixed client names.
private struct FixedNames: ClientNames {
    /// The names.
    let names: [ClientKey: String]

    /// The name of `client`.
    func name(of client: ClientKey) async -> String? {
        names[client]
    }
}
