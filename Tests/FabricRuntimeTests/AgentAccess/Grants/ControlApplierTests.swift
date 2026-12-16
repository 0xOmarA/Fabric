import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// The agent's applier of Clear History…, Forget All Apps… and Remove… (agent access 4.6, 11, CR-W12-108): a request
/// the app wrote is applied once, and only while it is genuine (every MAC it needs verifies), current (its generation
/// is the module's) and names this `agent.sqlite`; anything else erases nothing. A clear and a forget leave one entry
/// saying so, dated on a registered account's homeserver clock.
@Suite(.scratchDirectory)
struct ControlApplierTests {
    /// The client.
    private static let client = GrantWorld.claude.key
    /// A homeserver instant.
    private static let noon = ServerInstant(milliseconds: 20_000 * 86_400_000 + 43_200_000)

    /// A world, its `agent.sqlite` with one activity row of alice, one of bob and one account-less row, and an applier
    /// that knows `registered`.
    private static func world(_ name: String, registered: [AccountKey] = [GrantWorld.alice, GrantWorld.bob]) async throws -> ApplierWorld {
        let grants = try await GrantWorld.make(name)
        let store = try await AgentStatusStore.open(grants.paths, profile: .host)
        for account in [GrantWorld.alice, GrantWorld.bob] {
            _ = try await store.appendActivity(
                ActivityRecord(client: Self.client, account: account, tool: "send_message", outcome: .succeeded, operation: nil, at: Self.noon))
        }
        _ = try await store.appendActivity(
            ActivityRecord(client: Self.client, account: nil, tool: "send_message", outcome: .refused(code: "client_not_approved"), operation: nil, at: nil))
        let sealing = grants.sealing
        let signals = RecordedSignals()
        let applier = AccessControlApplier(
            registry: grants.registry, store: store, accounts: { registered.map { AccessKeyring(account: $0, source: sealing) } }, signals: signals,
            now: { Self.noon })
        return ApplierWorld(grants: grants, store: store, applier: applier, signals: signals)
    }

    /// Forget All Apps through the app's writer is applied by the agent: the request names the generation its own
    /// deletion moved the module to, so it is current when it lands, and every activity row goes but the entry that
    /// says so, dated on the homeserver clock.
    @Test func forgetAllFromTheWriterIsAppliedOnce() async throws {
        // Arrange
        let world = try await Self.world("forget")
        try await world.grants.approve(on: [GrantWorld.alice])
        let file = try await world.store.fileID()

        // Act
        try await world.grants.writer.forgetAll(of: file, accounts: [GrantWorld.alice, GrantWorld.bob])
        let request = try #require(try await world.grants.registry.controlRequests().first)
        let generation = try await world.grants.registry.generation()
        let first = await world.applier.applyPending()
        let second = await world.applier.applyPending()
        let rows = try await world.store.activity(after: 0, limit: 10)

        // Assert
        #expect(request.generation == generation)
        #expect(first.map(\.verdict) == [.applied])
        #expect(second.map(\.verdict) == [.alreadyApplied])
        #expect(rows.map(\.outcome) == [.appsForgotten])
        #expect(rows.map(\.at) == [Self.noon])
        #expect(rows.map(\.client) == [nil])
        #expect(world.signals.posted == [.agentStatusChanged])
    }

    /// A clear deletes the rows of the accounts whose MAC it carries below its bound, and the account-less rows with
    /// them; bob's row stays, and an entry dated on the homeserver clock says the history was cleared.
    @Test func clearDeletesOnlyTheCoveredAccountsRows() async throws {
        // Arrange
        let world = try await Self.world("clear")
        let file = try await world.store.fileID()

        // Act
        try await world.grants.writer.clearActivity(of: file, before: 100, accounts: [GrantWorld.alice])
        let decisions = await world.applier.applyPending()
        let rows = try await world.store.activity(after: 0, limit: 10)

        // Assert
        #expect(decisions.map(\.verdict) == [.applied])
        #expect(rows.map(\.account) == [GrantWorld.bob, nil])
        #expect(rows.last?.outcome == .historyCleared)
        #expect(rows.last?.at == Self.noon)
    }

    /// Remove… through the app's writer deletes the client's row and grants and, in the same write, asks the agent to
    /// forget its stored request: applied, the client's request rows go and another client's stay, and the client's
    /// activity is kept.
    @Test func removeForgetsOnlyThatClientsRequest() async throws {
        // Arrange
        let world = try await Self.world("remove")
        try await world.grants.approve(on: [GrantWorld.alice])
        let both = [GrantWorld.alice, GrantWorld.bob]
        for identity in [GrantWorld.claude, GrantWorld.script] {
            let request = try world.grants.request(for: identity, verifiedFor: both)
            let fields = AccessRequestFields(
                identity: identity, teamName: nil, declaredName: nil, code: request.code, activationHash: Array(repeating: 9, count: 32))
            try await world.store.recordAccessRequest(fields, macs: fields.macs(under: both.map { AccessKeyring(account: $0, source: world.grants.sealing) }))
        }
        let file = try await world.store.fileID()

        // Act
        try await world.grants.writer.remove(Self.client, forgetting: file, accounts: both)
        let snapshot = try await world.grants.registry.snapshot()
        let decisions = await world.applier.applyPending()
        let requests = try await world.store.accessRequests()
        let rows = try await world.store.activity(after: 0, limit: 10)

        // Assert
        #expect(snapshot.clients.isEmpty)
        #expect(decisions.map(\.verdict) == [.applied])
        #expect(decisions.map(\.action) == [.forgetClient(file: file, client: Self.client)])
        #expect(requests.map(\.fields.identity.key) == [GrantWorld.script.key])
        #expect(rows.count == 3)
    }

    /// Forgetting a client's request erases what every account signed, so it needs every registered account's MAC: a
    /// removal made with alice's alone leaves the request.
    @Test func removeNeedsTheMacOfEveryRegisteredAccount() async throws {
        // Arrange
        let world = try await Self.world("remove-every")
        try await world.grants.approve(on: [GrantWorld.alice])
        let request = try world.grants.request(for: GrantWorld.claude, verifiedFor: [GrantWorld.alice, GrantWorld.bob])
        let fields = AccessRequestFields(
            identity: GrantWorld.claude, teamName: nil, declaredName: nil, code: request.code, activationHash: Array(repeating: 9, count: 32))
        try await world.store.recordAccessRequest(
            fields, macs: fields.macs(under: [GrantWorld.alice, GrantWorld.bob].map { AccessKeyring(account: $0, source: world.grants.sealing) }))
        let file = try await world.store.fileID()

        // Act
        try await world.grants.writer.remove(Self.client, forgetting: file, accounts: [GrantWorld.alice])
        let decisions = await world.applier.applyPending()
        let requests = try await world.store.accessRequests()

        // Assert
        #expect(decisions.map(\.verdict) == [.macRefused])
        #expect(requests.count == 1)
    }

    /// An approval written after a forget request moves the generation past it: the agent then erases nothing.
    @Test func requestMadeStaleByALaterApprovalErasesNothing() async throws {
        // Arrange
        let world = try await Self.world("stale")
        let file = try await world.store.fileID()
        try await world.grants.writer.forgetAll(of: file, accounts: [GrantWorld.alice, GrantWorld.bob])

        // Act
        try await world.grants.approve(on: [GrantWorld.alice])
        let decisions = await world.applier.applyPending()
        let rows = try await world.store.activity(after: 0, limit: 10)

        // Assert
        #expect(decisions.map(\.verdict) == [.stale])
        #expect(rows.count == 3)
        #expect(world.signals.posted.isEmpty)
    }

    /// A forget erases every account's rows, so it needs the MAC of every registered account: one made with alice's
    /// alone erases nothing.
    @Test func forgetNeedsTheMacOfEveryRegisteredAccount() async throws {
        // Arrange
        let world = try await Self.world("every")
        let file = try await world.store.fileID()

        // Act
        try await world.grants.writer.forgetAll(of: file, accounts: [GrantWorld.alice])
        let decisions = await world.applier.applyPending()
        let rows = try await world.store.activity(after: 0, limit: 10)

        // Assert
        #expect(decisions.map(\.verdict) == [.macRefused])
        #expect(rows.count == 3)
    }

    /// A request whose MAC was made under another key (an edited row) erases nothing.
    @Test func requestWithAWrongMacErasesNothing() async throws {
        // Arrange
        let world = try await Self.world("forged")
        let file = try await world.store.fileID()
        world.grants.sealing.set(GrantWorld.alice, salt: 9)
        try await world.grants.writer.clearActivity(of: file, before: 100, accounts: [GrantWorld.alice])
        world.grants.sealing.set(GrantWorld.alice, salt: 0)

        // Act
        let decisions = await world.applier.applyPending()
        let rows = try await world.store.activity(after: 0, limit: 10)

        // Assert
        #expect(decisions.map(\.verdict) == [.macRefused])
        #expect(rows.count == 3)
    }

    /// A genuine, current request made against another `agent.sqlite` (the file before a recreate) erases nothing
    /// in this one, and is not recorded as applied here.
    @Test func requestForAnotherFileErasesNothing() async throws {
        // Arrange
        let world = try await Self.world("other-file")
        let older = AgentFileID(bytes: Array(repeating: 7, count: 16))
        try await world.grants.writer.forgetAll(of: older, accounts: [GrantWorld.alice, GrantWorld.bob])

        // Act
        let decisions = await world.applier.applyPending()
        let rows = try await world.store.activity(after: 0, limit: 10)
        let request = try #require(try await world.grants.registry.controlRequests().first)

        // Assert
        #expect(decisions.map(\.verdict) == [.otherFile])
        #expect(rows.count == 3)
        #expect(try await !world.store.controlApplied(request.id))
    }

    /// With no account registered nothing sealed is left to protect: a forget with no MAC is applied.
    @Test func forgetWithNoAccountRegisteredNeedsNoMac() async throws {
        // Arrange
        let world = try await Self.world("no-accounts", registered: [])
        let file = try await world.store.fileID()

        // Act
        try await world.grants.writer.forgetAll(of: file, accounts: [])
        let decisions = await world.applier.applyPending()
        let rows = try await world.store.activity(after: 0, limit: 10)

        // Assert
        #expect(decisions.map(\.verdict) == [.applied])
        #expect(rows.map(\.outcome) == [.appsForgotten])
    }
}

/// A grant world with its `agent.sqlite` and applier.
private struct ApplierWorld {
    /// The registry, anchor, keys and writer.
    let grants: GrantWorld
    /// `agent.sqlite`.
    let store: AgentStatusStore
    /// The applier.
    let applier: AccessControlApplier
    /// The applier's signals.
    let signals: RecordedSignals
}
