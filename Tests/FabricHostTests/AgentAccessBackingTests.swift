import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The production backings of agent access's command side (agent access 2.4, 6.3; CR-W12-106, CR-W12-109) over a real
/// account store and inbox in a composed host: `ProcessOperationsSource` and its account operations through
/// `ProcessAccess`, `AccountChangeRelays` and `AccessDemand` over them. A submitted command reads `queued` with its
/// client's origin and demands its account while it waits in the inbox; once the owner imported its withdrawal, the
/// command reads `cancelled` with the same origin although its inbox row is gone, and the import's commit wakes the
/// demand, which lets the account go.
@Suite(.scratchDirectory)
struct AgentAccessBackingTests {
    /// The origin of client A's call.
    private static let clientA = CommandOrigin.agentAccess(
        AgentAccessOrigin(
            client: try! ClientKey(bytes: Array(repeating: 0xA1, count: 16)), tool: try! CommandTag("respond_to_invite"),
            arguments: try! ArgumentDigest(bytes: Array(repeating: 1, count: 32))))
    /// The origin of client B's call.
    private static let clientB = CommandOrigin.agentAccess(
        AgentAccessOrigin(
            client: try! ClientKey(bytes: Array(repeating: 0xB2, count: 16)), tool: try! CommandTag("respond_to_invite"),
            arguments: try! ArgumentDigest(bytes: Array(repeating: 1, count: 32))))

    /// A command submitted through the production backing reads `queued` with its own client's origin and demands its
    /// account; after the owner imported its withdrawal it reads `cancelled` with that origin, the commit woke the
    /// demand, and the demand let the account go.
    @Test func submittedCommandReadsQueuedThenItsWithdrawalCancelsItAndReleasesTheDemand() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "backing", HostSettleTests.manualApp)
        let manual = try host.manual
        let runtime = try ProcessRuntime(environment: host.environment.runtime, agentStatus: host.environment.agentStatus, logouts: host.environment.logouts)
        let access = ProcessAccess(initial: runtime)
        await access.switchTo(ProcessAccess.Episode(runtime: runtime))
        let account = try await HostProvisioner(environment: host.environment).provision(
            ProvisionRequest(
                user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"),
                tokens: IssuedTokens(access: AccessToken("token-a"), refresh: .notIssued, lifetime: TokenLifetime(milliseconds: nil), issuedAt: .unknown(.notReportedByServer)),
                homeserver: try HomeserverURL(validating: ComposedHost.homeserver), policy: try ProvisionedSharingPolicy(member: nil)))
        let relays = AccountChangeRelays()
        let source = ProcessOperationsSource(access: access, kinds: try AgentAccessKinds.table(), relays: relays)
        let operations = try await source.operations(for: account)
        let room = try RoomId("!invited:fabric.test")
        let command = try Command(MembershipCommand(room: room, action: .leave), lane: .serial(.room(room)), origin: Self.clientA)
        let withdrawal = try Command(WithdrawCommand(target: command.id), lane: .independent, origin: Self.clientA)
        let sink = PublishedDemand()
        let demand = AccessDemand(time: manual.timeSource, operations: source, sink: sink)
        let relaying = manual.activity.root("test.relays") { await relays.run(access: access, activity: manual.activity) { _ in } }

        // Act
        _ = try await operations.submit(command)
        let queued = try await operations.operation(command.id)
        let queuedStatuses = try await source.statuses(of: account)
        await demand.follow([account])
        await manual.settle()
        let demandedWhileQueued = sink.last
        _ = try await operations.submit(withdrawal)
        let running = manual.activity.root("test.runtime") { await runtime.run() }
        try await #require(host.environment.quiescence).settle(untilExchanges: nil)
        let ended = try await operations.operation(command.id)
        let endedStatuses = try await source.statuses(of: account)
        let demandedAfter = sink.last
        await demand.stop()
        relaying.cancel()
        await runtime.quit(.terminating)
        await running.value
        await relaying.value
        await manual.settle()

        // Assert
        guard case .found(let waiting) = queued, case .found(let finished) = ended else {
            Issue.record("the command was not found: \(queued), \(ended)")
            return
        }
        #expect(waiting.status == .queued)
        #expect(waiting.kind == MembershipCommand.kind)
        #expect(waiting.origin == Self.clientA)
        #expect(waiting.origin != Self.clientB)
        #expect(queuedStatuses == [.queued])
        #expect(demandedWhileQueued == [account])
        #expect(finished.status == .cancelled)
        #expect(finished.origin == Self.clientA)
        #expect(endedStatuses.isEmpty)
        #expect(demandedAfter == [])
    }

    /// A command of the user's own (not of agent access) waiting in the inbox demands nothing: the operation rule of 2.4
    /// counts agent commands only.
    @Test func userCommandInTheInboxDemandsNothing() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "backing-user", HostSettleTests.manualApp)
        let runtime = try ProcessRuntime(environment: host.environment.runtime, agentStatus: host.environment.agentStatus, logouts: host.environment.logouts)
        let access = ProcessAccess(initial: runtime)
        await access.switchTo(ProcessAccess.Episode(runtime: runtime))
        let account = try await HostProvisioner(environment: host.environment).provision(
            ProvisionRequest(
                user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"),
                tokens: IssuedTokens(access: AccessToken("token-a"), refresh: .notIssued, lifetime: TokenLifetime(milliseconds: nil), issuedAt: .unknown(.notReportedByServer)),
                homeserver: try HomeserverURL(validating: ComposedHost.homeserver), policy: try ProvisionedSharingPolicy(member: nil)))
        let source = ProcessOperationsSource(access: access, kinds: try AgentAccessKinds.table(), relays: AccountChangeRelays())
        let room = try RoomId("!invited:fabric.test")
        let command = try Command(MembershipCommand(room: room, action: .leave), lane: .serial(.room(room)), origin: .ui)

        // Act
        _ = try await source.operations(for: account).submit(command)
        let statuses = try await source.statuses(of: account)

        // Assert
        #expect(statuses.isEmpty)
    }
}

/// The demanded sets agent access published, newest last.
private final class PublishedDemand: AccessDemandSink {
    /// The sets.
    private let sets = Mutex<[Set<AccountKey>]>([])

    /// The newest set, `nil` before any.
    var last: Set<AccountKey>? {
        sets.withLock { $0.last }
    }

    /// Records `demanded`.
    func publish(_ demanded: Set<AccountKey>) async {
        sets.withLock { $0.append(demanded) }
    }
}
