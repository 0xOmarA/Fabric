import FabricAPI
import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestStore
import FabricWork
import Foundation

/// The store kinds that have a real-kill parity test (docs/TESTING.md rule 5, ES 1.13.5), each with the clock-free
/// workload both the killed child and the in-process halt run, and the state it starts from.
///
/// A workload writes one store kind through its production API, every value fixed (identities, traces, transaction
/// IDs), so two runs of it reach the same boundaries in the same order and leave the same rows. Its last write is the
/// one in flight at the kill: the test halts at that write's `shared.<kind>.beforeCommit`.
enum ParityStore: String, Sendable, CaseIterable {
    /// The account's command inbox: the app submits four sends (backbone 4.2, BB-A11).
    case inbox
    /// `registry.sqlite`: the creation journal of two accounts (EI 1.8).
    case registry
    /// `agent.sqlite`: the agent's ownership starts and yield liveness (PN 1.10.2).
    case agentStatus

    /// The store kind the workload writes.
    var kind: StoreFileKind {
        switch self {
        case .inbox: .inbox
        case .registry: .registry
        case .agentStatus: .agentStatus
        }
    }

    /// The generic boundary the test kills at: the workload's last commit of its store, just before `COMMIT`.
    var boundaryName: String {
        "shared.\(kind.boundaryName).beforeCommit"
    }

    /// The database file of the store under `root`.
    func file(in root: URL) throws -> URL {
        let paths = FabricPaths(root: root)
        switch self {
        case .inbox: return try ParityAccount.location(root).paths.inbox
        case .registry: return paths.registry
        case .agentStatus: return paths.agentStore
        }
    }

    /// The columns the digest reads through the store's own decoder instead of as bytes: sealed columns, whose nonce
    /// differs between two writes of the same value.
    var sealedColumns: Set<ParityColumn> {
        switch self {
        case .inbox: [ParityColumn(table: "command", column: "payload")]
        case .registry, .agentStatus: []
        }
    }

    /// Builds the state before the workload in the empty folder `root`, closing everything it opened: the inbox case
    /// has the account store and an empty inbox, the agent case a file identity; the registry case starts with no file.
    func seed(_ root: URL) async throws {
        switch self {
        case .inbox:
            let store = try ParityAccount.location(root)
            _ = try await StoreTemplates.createAccountStore(store, modules: try ParityAccount.accountModules(), creator: .app)
            _ = try await InboxWriter.open(store.paths, profile: .app, sealing: try ParityKeys(), modules: .inbox)
        case .registry:
            return
        case .agentStatus:
            _ = try await AgentStatusStore.open(FabricPaths(root: root), profile: .agent).fileID()
        }
    }

    /// The workload, on the store under `root`.
    func operate(_ root: URL) async throws {
        switch self {
        case .inbox: try await Self.submitFourSends(root)
        case .registry: try await Self.createTwoAccounts(root)
        case .agentStatus: try await Self.startOwnershipThreeTimes(root)
        }
    }

    /// The app submits the four sends of `ParityAccount.sends` through the production submitter, one inbox commit each.
    private static func submitFourSends(_ root: URL) async throws {
        let inbox = try await InboxWriter.open(
            try ParityAccount.location(root).paths, profile: .app, sealing: try ParityKeys(), modules: .inbox)
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: try ParityAccount.key(), role: .app, signals: ParitySignals(),
            localImports: ImportTrigger())
        for command in try ParityAccount.sends() {
            _ = try await submitter.submit(command)
        }
    }

    /// The app registers account A and moves it to `creatingStore`, registers account B, then finishes A's creation
    /// (`active`), the write in flight at the kill.
    private static func createTwoAccounts(_ root: URL) async throws {
        let registry = try await AccountRegistry.open(
            FabricPaths(root: root), writer: .app, profile: .app, signals: ParitySignals())
        let first = try await registry.create(try ParityAccount.registration(.first))
        let storing = try await registry.transition(first.key, from: first.sequence, to: .creating(.creatingStore))
        guard case .applied(let creatingStore) = storing else {
            throw ParityFailure.workloadRefused("creatingStore: \(storing)")
        }
        _ = try await registry.create(try ParityAccount.registration(.second))
        _ = try await registry.transition(first.key, from: creatingStore.sequence, to: .active)
    }

    /// The agent bumps account A's yield liveness once and records three ownership starts at one position and build;
    /// the third is in flight at the kill.
    private static func startOwnershipThreeTimes(_ root: URL) async throws {
        let store = try await AgentStatusStore.open(FabricPaths(root: root), profile: .agent)
        let account = try ParityAccount.key()
        try await store.bumpYieldLiveness(account)
        for _ in 0..<3 {
            _ = try await store.recordOwnershipStart(
                account, position: try ParityAccount.position(), build: ParityAccount.build)
        }
    }
}

/// One column of one table.
struct ParityColumn: Sendable, Hashable {
    /// The table.
    let table: String
    /// The column.
    let column: String
}

/// The fixed values every workload writes, the same in the child and in the test process.
enum ParityAccount {
    /// The one account of the inbox and agent cases, and account A of the registry case.
    static func key() throws -> AccountKey {
        try AccountKey("0123456789abcdef0123456789abcdef")
    }

    /// The account store and inbox location under `root`.
    static func location(_ root: URL) throws -> StoreLocation {
        StoreLocation(root: FabricPaths(root: root), account: try key())
    }

    /// The account-store modules of the inbox successor: core plus FabricWork's.
    static func accountModules() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore([WorkModule.self])
    }

    /// The room of the sends.
    static func room() throws -> RoomId {
        try RoomId("!parity:example.org")
    }

    /// The four sends the app submits: command IDs, traces and transaction IDs are fixed.
    static func sends() throws -> [Command] {
        let room = try room()
        let version = try PayloadVersionRange(ParitySendCommand.payloadVersions).current
        return try bodies.enumerated().map { index, body in
            let marker = UInt8(index + 1)
            let send = ParitySendCommand(room: room, body: body, txnId: try TransactionId("parity-txn-\(marker)"))
            return Command(
                id: try CommandID(bytes: Array(repeating: marker, count: 16)), kind: ParitySendCommand.kind,
                payloadVersion: version, lane: .serial(.room(room)), origin: .ui, payload: send.jsonValue(),
                trace: try TraceID(bytes: Array(repeating: 0xA0 + marker, count: 16)))
        }
    }

    /// The bodies of the four sends, in submission order.
    static let bodies = ["one", "two", "three", "four"]

    /// The registration of account A or B.
    static func registration(_ account: ParityRegistration) throws -> NewRegistration {
        switch account {
        case .first:
            NewRegistration(
                key: try key(), userId: try UserId("@parity-a:example.org"), deviceId: try DeviceId("PARITYA"),
                homeserver: try HomeserverURL(validating: "https://example.org/"))
        case .second:
            NewRegistration(
                key: try AccountKey("fedcba9876543210fedcba9876543210"), userId: try UserId("@parity-b:example.org"),
                deviceId: try DeviceId("PARITYB"), homeserver: try HomeserverURL(validating: "https://example.org/"))
        }
    }

    /// The sync position of every ownership start.
    static func position() throws -> SyncPositionDigest {
        try SyncPositionDigest(bytes: Array(repeating: 0x5A, count: 32))
    }

    /// The build of every ownership start.
    static let build = BuildStamp(bytes: [1, 2, 3])
}

/// Account A or B of the registry case.
enum ParityRegistration {
    /// Account A, whose creation the kill interrupts.
    case first
    /// Account B, registered between A's steps.
    case second
}

/// The sealing key of the inbox, the same in every process of a test.
final class ParityKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey

    /// The fixed key: 32 bytes of 0x42.
    init() throws {
        key = try SealingKey(SecretBytes(Array(repeating: 0x42, count: 32)))
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}

/// Signals that go nowhere: no other process listens in these tests.
struct ParitySignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: ProcessSignal) {}

    /// No signals arrive.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}

/// Why a parity workload or the test's set-up could not go on.
enum ParityFailure: Error {
    /// A production call refused a step the workload depends on.
    case workloadRefused(String)
    /// The dry run did not reach the boundary the test kills at.
    case boundaryNotReached(String)
    /// A file of the database could not be read as the digest expects.
    case unreadableDigest(String)
}
