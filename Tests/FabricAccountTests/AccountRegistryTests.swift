import FabricAPI
import FabricAccount
import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// `registry.sqlite` (EI 1.8, backbone 3.1, 3.8): the transition table per writer, compare-and-set, and the
/// additive decoding of stages a newer build wrote.
@Suite(.scratchDirectory)
struct AccountRegistryTests {
    /// Walking one account through its whole life, the agent is refused every transition EI 1.8 reserves for
    /// the app (creating the row, finishing creation, re-authentication, the continuity-check retirement and the
    /// user's logout confirmation) and leaves the row and its sequence unchanged each time, while the agent's own
    /// transitions (`active → softLoggedOut`, `active → retired`, the journal steps after `stoppingOwners`, the
    /// final removal) apply and post `accountsChanged`.
    @Test func registryRejectsAgentOnlyForbiddenTransitions() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let signals = RecordedSignals()
        let app = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let agent = try await AccountRegistry.open(paths, writer: .agent, profile: .host, signals: signals)
        let key = try AccountKey("00112233445566778899aabbccddeeff")
        let registration = NewRegistration(
            key: key, userId: try UserId("@bob:example.org"), deviceId: try DeviceId("BOBDEVICE"),
            homeserver: try HomeserverURL(validating: "https://example.org/"))
        let walk = RegistryWalk(app: app, agent: agent, key: key)

        // Act
        let agentCreate = await captured { () async throws(RegistryFailure) in try await agent.create(registration) }
        _ = try await app.create(registration)
        try await walk.refused(.creating(.creatingStore))
        try await walk.byApp(.creating(.creatingStore))
        try await walk.refused(.active)
        try await walk.byApp(.active)
        try await walk.refused(.loggingOut(.stoppingOwners))
        try await walk.byAgent(.softLoggedOut(.serverRequested))
        try await walk.refused(.active)
        try await walk.refused(.retired(.deviceRevoked(.keysMissingAfterReauth)))
        try await walk.byApp(.active)
        try await walk.byAgent(.retired(.copiedFromAnotherMac))
        try await walk.refused(.loggingOut(.stoppingOwners))
        try await walk.byApp(.loggingOut(.stoppingOwners))
        try await walk.byAgent(.loggingOut(.savingServerLogout))
        try await walk.byAgent(.loggingOut(.wipingLocal))
        try await walk.byAgent(.loggingOut(.serverLogout))
        let removal = try await agent.remove(key, expected: try await walk.current().sequence)
        let afterRemoval = try await app.account(key)

        // Assert
        #expect(throws: RegistryFailure.creationForbidden(.agent)) { try agentCreate.get() }
        let refusals = await walk.refusals
        let applied = await walk.applied
        #expect(refusals.count == 6)
        for refusal in refusals {
            #expect(refusal.rowAfter == refusal.rowBefore, "\(refusal.target)")
            #expect(refusal.failure == .forbidden(StageChange(from: refusal.rowBefore.stage, to: refusal.target, writer: .agent)))
        }
        #expect(applied.map(\.stage) == RegistryWalk.expectedStages)
        #expect(applied.map(\.sequence.value) == Array(1...9))
        #expect(removal == .removed)
        #expect(afterRemoval == .confirmedAbsent)
        #expect(signals.posted == Array(repeating: ProcessSignal.accountsChanged, count: 11))
    }

    /// A transition naming a sequence another process already moved past loses the race: it writes nothing and
    /// returns the row's current state for the caller to re-decide (EI 1.8).
    @Test func staleSequenceLosesTheRaceAndWritesNothing() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let app = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let key = try AccountKey("ffeeddccbbaa99887766554433221100")
        let created = try await app.create(
            NewRegistration(
                key: key, userId: try UserId("@carol:example.org"), deviceId: try DeviceId("CAROL"),
                homeserver: try HomeserverURL(validating: "https://example.org")))
        _ = try await app.transition(key, from: created.sequence, to: .creating(.creatingStore))

        // Act
        let outcome = try await app.transition(key, from: created.sequence, to: .creating(.creatingStore))
        let row = try await app.account(key)

        // Assert
        guard case .lostRace(let current) = outcome, case .found(let stored) = row else {
            Issue.record("expected a lost race, got \(outcome)")
            return
        }
        #expect(current.stage == .creating(.creatingStore))
        try #expect(current.sequence == StageSequence(1))
        #expect(stored == current)
    }

    /// A stage code or stage payload written by a newer build reads as `AccountStage.unknown` with its stored
    /// bytes, never as corruption, the other rows stay readable, and no writer may move the account (backbone
    /// 3.8: "not loadable by this build").
    @Test func stageWrittenByANewerBuildReadsAsUnknown() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let app = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let newer = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let newerReason = try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        try RawRegistry.insert(newer, stage: 9, detail: [7, 7], into: paths.registry)
        try RawRegistry.insert(newerReason, stage: 4, detail: [42], into: paths.registry)
        let initial = try StageSequence(0)

        // Act
        let rows = try await app.accounts()
        let move = await captured { () async throws(RegistryFailure) in
            try await app.transition(newer, from: initial, to: .active)
        }

        // Assert
        #expect(rows.map(\.stage) == [
            .unknown(UnrecognizedStage(code: 9, detail: [7, 7])), .unknown(UnrecognizedStage(code: 4, detail: [42])),
        ])
        #expect(
            throws: RegistryFailure.invalidTransition(
                StageChange(from: .unknown(UnrecognizedStage(code: 9, detail: [7, 7])), to: .active, writer: .app))
        ) { try move.get() }
    }

    /// Every stage this build writes, with every retirement reason and revocation evidence, reads back as the
    /// same case after a round trip through the registry file.
    @Test func everyStageRoundTripsThroughTheRegistry() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let stages: [AccountStage] = [
            .creating(.creatingKey), .creating(.creatingStore), .active, .softLoggedOut(.serverRequested),
            .softLoggedOut(.refreshTokenExpired), .softLoggedOut(.upgradeInterrupted), .retired(.copiedFromAnotherMac),
            .retired(.rolledBack(.keychainAhead)),
            .retired(.rolledBack(.serverAhead)), .retired(.deviceRevoked(.hardLogout)),
            .retired(.deviceRevoked(.invalidGrant)), .retired(.deviceRevoked(.refreshTokenReuse)),
            .retired(.deviceRevoked(.deviceMissing)), .retired(.deviceRevoked(.keysMissingAfterReauth)),
            .retired(.sealingKeyLost), .retired(.storeMissing), .retired(.storeIdentityConflict), .retired(.replacedAtUpgrade),
            .loggingOut(.stoppingOwners), .loggingOut(.savingServerLogout), .loggingOut(.wipingLocal),
            .loggingOut(.serverLogout),
        ]
        let app = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals())
        let keys = try stages.indices.map { try AccountKey(String(repeating: "0", count: 30) + ($0 < 10 ? "0" : "") + String($0)) }
        for (key, stage) in zip(keys, stages) {
            try RawRegistry.insert(key, stage: RawRegistry.code(of: stage), detail: RawRegistry.detail(of: stage), into: paths.registry)
        }

        // Act
        let rows = try await app.accounts()

        // Assert
        #expect(rows.map(\.stage) == stages)
    }

    /// A process's registry and its pending logouts each count their `registry.sqlite` connection in the census they
    /// were opened with; closing both, as the end of a simulated process does (CR-W13-112), leaves none open while both
    /// are still referenced, and a later read of either fails.
    @Test func closingTheRegistryAndThePendingLogoutsLeavesNoRegistryConnectionOpen() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "account"))
        let census = ResourceCensus.standalone()
        let connections = CensusMeasure.live(CensusName("sqlite.connections"))
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: RecordedSignals(), census: census)
        let logouts = try await PendingServerLogouts.open(paths, profile: .host, census: census)
        let key = try AccountKey("00112233445566778899aabbccddeeff")
        let opened = census.snapshot()[connections]

        // Act
        await registry.close()
        await logouts.close()
        let closed = census.snapshot()[connections]
        let rows = await captured { () async throws(RegistryFailure) in try await registry.accounts() }
        let owed = await captured { () async throws(StoreFailure) in try await logouts.lookup(key) }

        // Assert
        #expect(opened == 2)
        #expect(closed == 0)
        #expect((try? rows.get()) == nil)
        #expect((try? owed.get()) == nil)
    }
}

/// One account's walk through the registry, recording each refusal of the agent and each applied stage.
actor RegistryWalk {
    /// The app's registry.
    let app: AccountRegistry
    /// The agent's registry.
    let agent: AccountRegistry
    /// The account.
    let key: AccountKey
    /// The agent's refusals.
    private(set) var refusals: [Refusal] = []
    /// The rows after each applied transition.
    private(set) var applied: [RegisteredAccount] = []

    /// The stages the walk applies, in order.
    static let expectedStages: [AccountStage] = [
        .creating(.creatingStore), .active, .softLoggedOut(.serverRequested), .active, .retired(.copiedFromAnotherMac),
        .loggingOut(.stoppingOwners), .loggingOut(.savingServerLogout), .loggingOut(.wipingLocal),
        .loggingOut(.serverLogout),
    ]

    /// A walk of `key`.
    init(app: AccountRegistry, agent: AccountRegistry, key: AccountKey) {
        self.app = app
        self.agent = agent
        self.key = key
    }

    /// The current row.
    func current() async throws -> RegisteredAccount {
        guard case .found(let row) = try await app.account(key) else {
            throw FixtureError.registrySetup
        }
        return row
    }

    /// The agent tries `target` and must be refused.
    func refused(_ target: AccountStage) async throws {
        let before = try await current()
        let outcome = await captured { () async throws(RegistryFailure) in
            try await agent.transition(key, from: before.sequence, to: target)
        }
        guard case .failure(let failure) = outcome else {
            throw FixtureError.registrySetup
        }
        refusals.append(Refusal(target: target, rowBefore: before, rowAfter: try await current(), failure: failure))
    }

    /// The app applies `target`.
    func byApp(_ target: AccountStage) async throws {
        try await apply(target, by: app)
    }

    /// The agent applies `target`.
    func byAgent(_ target: AccountStage) async throws {
        try await apply(target, by: agent)
    }

    /// `registry` applies `target` from the current sequence.
    private func apply(_ target: AccountStage, by registry: AccountRegistry) async throws {
        let before = try await current()
        guard case .applied(let row) = try await registry.transition(key, from: before.sequence, to: target) else {
            throw FixtureError.registrySetup
        }
        applied.append(row)
    }
}

/// One refused transition.
struct Refusal {
    /// The stage asked for.
    let target: AccountStage
    /// The row before.
    let rowBefore: RegisteredAccount
    /// The row after.
    let rowAfter: RegisteredAccount
    /// The failure.
    let failure: RegistryFailure
}

/// Rows written straight into `registry.sqlite`, as another build would write them.
enum RawRegistry {
    /// Inserts a row with the given stage columns.
    static func insert(_ key: AccountKey, stage: Int64, detail: [UInt8]?, into url: URL) throws {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let blob = detail.map { "X'" + $0.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined() + "'" } ?? "NULL"
        try connection.execute(
            """
            INSERT INTO account (account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal)
            VALUES ('\(key.rawValue)', '@raw:example.org', 'RAW', 'https://example.org', \(stage), \(blob), 0,
                    (SELECT coalesce(max(ordinal), 0) + 1 FROM account))
            """)
    }

    /// EI 1.5's documented stage code of `stage`.
    static func code(of stage: AccountStage) -> Int64 {
        switch stage {
        case .creating: 1
        case .active: 2
        case .softLoggedOut: 3
        case .retired: 4
        case .loggingOut: 5
        case .unknown(let unrecognized): unrecognized.code
        }
    }

    /// The payload bytes of `stage`, written out case by case.
    static func detail(of stage: AccountStage) -> [UInt8]? {
        switch stage {
        case .creating(.creatingKey): [1]
        case .creating(.creatingStore): [2]
        case .active: nil
        case .softLoggedOut(.serverRequested): [1]
        case .softLoggedOut(.refreshTokenExpired): [2]
        case .softLoggedOut(.upgradeInterrupted): [3]
        case .retired(.copiedFromAnotherMac): [1]
        case .retired(.rolledBack(.keychainAhead)): [2, 1]
        case .retired(.rolledBack(.serverAhead)): [2, 2]
        case .retired(.deviceRevoked(.hardLogout)): [3, 1]
        case .retired(.deviceRevoked(.invalidGrant)): [3, 2]
        case .retired(.deviceRevoked(.refreshTokenReuse)): [3, 3]
        case .retired(.deviceRevoked(.deviceMissing)): [3, 4]
        case .retired(.deviceRevoked(.keysMissingAfterReauth)): [3, 5]
        case .retired(.sealingKeyLost): [4]
        case .retired(.storeMissing): [5]
        case .retired(.storeIdentityConflict): [6]
        case .retired(.replacedAtUpgrade): [7]
        case .loggingOut(.stoppingOwners): [1]
        case .loggingOut(.savingServerLogout): [2]
        case .loggingOut(.wipingLocal): [3]
        case .loggingOut(.serverLogout): [4]
        case .unknown(let unrecognized): unrecognized.detail
        }
    }
}
