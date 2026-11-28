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
import FabricTestServer
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The production backings of agent access's command side (agent access 2.4, 6.3; CR-W12-106, CR-W12-109) over a real
/// account store and inbox in a composed host: `ProcessOperationsSource` and its account operations through
/// `ProcessAccess`, `AccountChangeRelays` and `AccessDemand` over them. A submitted command reads `queued` with its
/// client's origin and demands its account while it waits in the inbox; once the owner imported its withdrawal, the
/// command reads `cancelled` with the same origin although its inbox row is gone, and the import's commit wakes the
/// demand, which lets the account go. An imported command reads its intent's registered status, and the commit that
/// finishes it wakes the account's operations (the gateway's follow-up) and the demand. An import that lands right after
/// the lookup's first read still leaves the command named, since the lookup reads the inbox first. `ProcessAccessKeys`
/// derives an account's keys under its `agentAccessServer` key for the store's identity, and answers
/// `account_unavailable(locked)` once the custody check finds the Keychain locked.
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
        let quiescence = try host.quiescence

        // Act
        _ = try await operations.submit(command)
        let queued = try await operations.operation(command.id)
        let queuedStatuses = try await source.statuses(of: account)
        await demand.follow([account])
        try await quiescence.settle(untilExchanges: nil)
        let demandedWhileQueued = sink.last
        _ = try await operations.submit(withdrawal)
        let running = manual.activity.root("test.runtime") { await runtime.run() }
        try await quiescence.settle(untilExchanges: nil)
        let ended = try await operations.operation(command.id)
        let endedStatuses = try await source.statuses(of: account)
        let demandedAfter = sink.last
        await demand.stop()
        relaying.cancel()
        await runtime.quit(.terminating)
        await running.value
        await relaying.value
        await host.settleAfterQuit()

        // Assert
        guard case .found(let waiting) = queued, case .found(let finished) = ended else {
            Issue.record("the command was not found: \(queued), \(ended)")
            return
        }
        #expect(waiting.status == .queued)
        #expect(waiting.kind == MembershipCommand.kind)
        #expect(waiting.origin == Self.clientA)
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

extension AgentAccessBackingTests {
    /// A command the owner imported reads the registered status of its intent (running while its request waits at the
    /// server) with its client's origin and demands its account; the server's 403 and then the account's member event
    /// showing its leave settle the leave, whose commit wakes the account's operations and the demand: the command then
    /// reads the kind's success and the account is let go. The read-back shows the leave rather than no member event:
    /// after a refusal a missing event of the account's own does not prove it left, since a server answers 404 for a
    /// room it holds the account only invited to (N28L-9).
    @Test func importedCommandReadsItsIntentsStatusAndItsSettlementByTheShownLeaveWakesTheFollowUpAndTheDemand() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "backing-imported", HostSettleTests.manualApp)
        let manual = try host.manual
        let world = try await BackingWorld.provisioned(host)
        let relays = AccountChangeRelays()
        let source = ProcessOperationsSource(access: world.access, kinds: try AgentAccessKinds.table(), relays: relays)
        let operations = try await source.operations(for: world.account)
        let room = try RoomId("!joined:fabric.test")
        let command = try Command(MembershipCommand(room: room, action: .leave), lane: .serial(.room(room)), origin: Self.clientA)
        let sink = PublishedDemand()
        let demand = AccessDemand(time: manual.timeSource, operations: source, sink: sink)
        let wakeups = WakeupCount()
        let relaying = manual.activity.root("test.relays") { await relays.run(access: world.access, activity: manual.activity) { _ in } }
        let changes = operations.changes()
        let following = manual.activity.root("test.followUp") {
            for await _ in changes {
                wakeups.add()
            }
        }
        let running = manual.activity.root("test.runtime") { await world.runtime.run() }
        let quiescence = try host.quiescence

        // Act
        _ = try await operations.submit(command)
        try await quiescence.settle(untilExchanges: nil)
        await demand.follow([world.account])
        try await quiescence.settle(untilExchanges: nil)
        let imported = try await operations.operation(command.id)
        let demandedWhileRunning = sink.last
        let wakeupsBefore = wakeups.count
        let refused = host.server.answer(
            RequestPattern(.post, "/_matrix/client/v3/rooms/%21joined%3Afabric.test/leave"), with: .matrixError(status: 403, errcode: "M_FORBIDDEN", message: "not in room"))
        try await quiescence.settle(untilExchanges: nil)
        let checked = host.server.answer(
            RequestPattern(.get, "/_matrix/client/v3/rooms/%21joined%3Afabric.test/state/m.room.member/%40alice%3Afabric.test"),
            with: .ok(["membership": "leave"]))
        try await quiescence.settle(untilExchanges: nil)
        let finished = try await operations.operation(command.id)
        let wakeupsAfter = wakeups.count
        let demandedAfter = sink.last
        await demand.stop()
        following.cancel()
        relaying.cancel()
        await world.runtime.quit(.terminating)
        await running.value
        await relaying.value
        await following.value
        await host.settleAfterQuit()

        // Assert
        guard case .found(let live) = imported, case .found(let ended) = finished else {
            Issue.record("the command was not found: \(imported), \(finished)")
            return
        }
        #expect(refused != nil)
        #expect(checked != nil)
        #expect(live.status == .running(.unmeasured))
        #expect(live.origin == Self.clientA)
        #expect(demandedWhileRunning == [world.account])
        #expect(wakeupsAfter > wakeupsBefore)
        guard case .succeeded(let success) = ended.status else {
            Issue.record("the leave did not finish as succeeded: \(ended.status)")
            return
        }
        #expect(success.kind == MembershipCommand.kind)
        #expect(ended.origin == Self.clientA)
        #expect(demandedAfter == [])
    }

    /// The owner imports a command right after the production lookup's first read: its importer commits the intent and
    /// the kept payload, then deletes the inbox row. The lookup still names the command with its client's origin and
    /// reads the imported intent's status, because the inbox is read first (`CommandNaming`). Read the other way round,
    /// the store read would come before the import and the inbox read after it, and the lookup would answer `unknown`.
    @Test func importRightAfterTheLookupsFirstReadStillNamesTheCommand() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "backing-lookup", HostSettleTests.manualApp)
        let manual = try host.manual
        let quiescence = try host.quiescence
        let world = try await BackingWorld.provisioned(host)
        let owner = OwnerAfterFirstRead(runtime: world.runtime, activity: manual.activity, quiescence: quiescence)
        let source = ProcessOperationsSource(
            access: world.access, kinds: try AgentAccessKinds.table(), relays: AccountChangeRelays(),
            naming: CommandNaming(afterFirstRead: { await owner.firstRead() }))
        let operations = try await source.operations(for: world.account)
        let room = try RoomId("!joined:fabric.test")
        let command = try Command(MembershipCommand(room: room, action: .leave), lane: .serial(.room(room)), origin: Self.clientA)
        _ = try await operations.submit(command)

        // Act
        let looked = try await operations.operation(command.id)
        let firstReads = owner.firstReads
        await world.runtime.quit(.terminating)
        await owner.stopped()
        await host.settleAfterQuit()

        // Assert
        #expect(firstReads == 1)
        guard case .found(let record) = looked else {
            Issue.record("the command was not found: \(looked)")
            return
        }
        #expect(record.kind == MembershipCommand.kind)
        #expect(record.origin == Self.clientA)
        #expect(record.status == .running(.unmeasured))
    }

    /// An account's keys are derived from the HMAC of `fabric.agentAccess.server|<store ID>` under its sealing key's
    /// `agentAccessServer` derivation, for the store whose identity the store's meta names.
    @Test func accessKeysDeriveFromTheAgentAccessServerKeyOverTheStoresIdentity() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "backing-keys", HostSettleTests.manualApp)
        let world = try await BackingWorld.provisioned(host)
        let keys = ProcessAccessKeys(access: world.access)
        guard case .readers(let readers) = await world.access.readers(for: world.account) else {
            Issue.record("the account's store could not be read")
            return
        }
        let store = try await readers.read { snapshot throws(StoreFailure) in try snapshot.storeMeta().storeID }.value
        let code = try world.access.sealing(for: world.account).derivedKey(.agentAccessServer)
            .authenticationCode(for: Array("fabric.agentAccess.server|".utf8) + store.bytes)
        let expected = AccountAccessKeys(derivingFrom: SecretBytes(code), store: store)

        // Act
        let derived = try await keys.keys(for: world.account)

        // Assert
        #expect(derived.store == store)
        #expect(derived.token.withSecretBytes { $0 } == expected.token.withSecretBytes { $0 })
        #expect(derived.command.withSecretBytes { $0 } == expected.command.withSecretBytes { $0 })
        #expect(derived.step.withSecretBytes { $0 } == expected.step.withSecretBytes { $0 })
    }

    /// Once the custody check finds the Keychain locked, the account's keys answer `account_unavailable(locked)`, and an
    /// account the process holds no store of answers `account_unavailable(storage)`.
    @Test func lockedSealingKeyAnswersAccountUnavailableLocked() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "backing-locked", HostSettleTests.manualApp)
        let world = try await BackingWorld.provisioned(host)
        let keys = ProcessAccessKeys(access: world.access)
        let runtime = host.environment.runtime
        let custody = StoreCustody(custodian: runtime.custodian, host: runtime.host, bindings: runtime.bindings, root: runtime.paths)
        let stranger = try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        host.environment.keychain.set(.locked)
        _ = await custody.check(world.account, deadline: .background)

        // Act
        let locked = await Self.failure { () async throws(ToolError) in _ = try await keys.keys(for: world.account) }
        let unknown = await Self.failure { () async throws(ToolError) in _ = try await keys.keys(for: stranger) }

        // Assert
        #expect(locked == .accountUnavailable(.locked))
        #expect(unknown == .accountUnavailable(.storage))
    }

    /// The tool error `body` throws, `nil` when it returns.
    private static func failure(_ body: () async throws(ToolError) -> Void) async -> ToolError? {
        do {
            try await body()
            return nil
        } catch {
            return error
        }
    }
}

/// A composed host's process runtime, its `ProcessAccess` and one provisioned account (Alice's), nothing running.
private struct BackingWorld {
    /// The runtime.
    let runtime: ProcessRuntime
    /// The process's accounts.
    let access: ProcessAccess
    /// Alice's account.
    let account: AccountKey

    /// The world of `host`, with Alice provisioned.
    static func provisioned(_ host: ComposedHost) async throws -> BackingWorld {
        let runtime = try ProcessRuntime(environment: host.environment.runtime, agentStatus: host.environment.agentStatus, logouts: host.environment.logouts)
        let access = ProcessAccess(initial: runtime)
        await access.switchTo(ProcessAccess.Episode(runtime: runtime))
        let account = try await HostProvisioner(environment: host.environment).provision(
            ProvisionRequest(
                user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEV"),
                tokens: IssuedTokens(access: AccessToken("token-a"), refresh: .notIssued, lifetime: TokenLifetime(milliseconds: nil), issuedAt: .unknown(.notReportedByServer)),
                homeserver: try HomeserverURL(validating: ComposedHost.homeserver), policy: try ProvisionedSharingPolicy(member: nil)))
        return BackingWorld(runtime: runtime, access: access, account: account)
    }
}

/// The account's owner, started at a lookup's first read: the first call runs the process runtime, which acquires the
/// account and imports what its inbox holds, and returns once the host settled, so the import has landed before the
/// lookup goes on. Later calls only count.
private final class OwnerAfterFirstRead: Sendable {
    /// The runtime that owns the account once started.
    private let runtime: ProcessRuntime
    /// The activity the runtime's task is tracked in.
    private let activity: Activity
    /// The host's settle, held to the rest rule.
    private let quiescence: ComposedQuiescence
    /// The calls so far and the runtime's task.
    private let state = Mutex(OwnerRun())

    /// An owner of `runtime`, tracked in `activity`, settled by `quiescence`.
    init(runtime: ProcessRuntime, activity: Activity, quiescence: ComposedQuiescence) {
        self.runtime = runtime
        self.activity = activity
        self.quiescence = quiescence
    }

    /// The lookups' first reads so far.
    var firstReads: Int {
        state.withLock { $0.calls }
    }

    /// Starts the runtime and waits for the host to settle on the first call; counts every call.
    func firstRead() async {
        let first = state.withLock { state in
            state.calls += 1
            return state.calls == 1
        }
        guard first else {
            return
        }
        let runtime = runtime
        let running = activity.root("test.runtime") { await runtime.run() }
        state.withLock { $0.running = running }
        do {
            try await quiescence.settle(untilExchanges: nil)
        } catch {
            Issue.record("the host did not settle after the owner started: \(error)")
        }
    }

    /// Returns once the runtime's task ended, at once when it never started.
    func stopped() async {
        await state.withLock { $0.running }?.value
    }
}

/// The calls of `OwnerAfterFirstRead` and its runtime's task.
private struct OwnerRun: Sendable {
    /// The calls so far.
    var calls = 0
    /// The runtime's task once started.
    var running: Task<Void, Never>?
}

/// How many wakeups a follow-up heard.
private final class WakeupCount: Sendable {
    /// The count.
    private let value = Mutex(0)

    /// The wakeups so far.
    var count: Int {
        value.withLock { $0 }
    }

    /// Counts one wakeup.
    func add() {
        value.withLock { $0 += 1 }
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
