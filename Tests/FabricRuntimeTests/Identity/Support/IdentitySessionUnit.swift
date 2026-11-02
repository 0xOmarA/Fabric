import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Synchronization

/// One account store with every module `AccountRuntime` registers, its writer and readers, and the production
/// `IdentitySession` over them and an `IdentityServerDouble`, as the account's owner composes it (`OwnerAssembly`).
struct IdentitySessionUnit {
    /// The account's user.
    static let me = try! UserId("@me:fabric.test")
    /// The account.
    static let account = try! AccountKey("fedcba9876543210fedcba9876543210")

    /// The store.
    let store: StoreLocation
    /// The writer.
    let writer: FencedWriter
    /// The writer's change feed.
    let feed: ChangeFeed
    /// The readers.
    let readers: ReaderPool
    /// The servers.
    let server: IdentityServerDouble
    /// The edits' import, over the edit kinds.
    let documents: SharedDocumentImport
    /// The clocks.
    let time: ManualTimeSource
    /// The session under test.
    let session: IdentitySession

    /// A fresh store whose stream has `streaming` state.
    static func make(streaming: Bool = true) async throws -> IdentitySessionUnit {
        let time = ManualTimeSource()
        let store = StoreLocation(root: FabricPaths(root: try TestScratch.newFolder(named: "identity")), account: account)
        let modules = try CryptoStore.moduleSet()
        _ = try await StoreTemplates.createAccountStore(store, modules: modules, creator: .app)
        let keys = FixtureSealingKey()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: keys)
        let server = IdentityServerDouble(time: time)
        let editor = SharedDocumentEditor(account: me, accountKey: account, sender: server)
        var kinds = IntentKindRegistry()
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        let documents = SharedDocumentImport(kinds: kinds)
        let unit = IdentitySessionUnit(
            store: store, writer: writer, feed: feed, readers: readers, server: server, documents: documents, time: time,
            session: Self.session(readers: readers, writer: writer, server: server, documents: documents, time: time))
        if streaming {
            try await unit.startStreaming()
        }
        return unit
    }

    /// A new session over the same store and servers, as the next owner of the account builds it.
    func restarted() -> IdentitySessionUnit {
        IdentitySessionUnit(
            store: store, writer: writer, feed: feed, readers: readers, server: server, documents: documents, time: time,
            session: Self.session(readers: readers, writer: writer, server: server, documents: documents, time: time))
    }

    /// The production session over the parts.
    private static func session(
        readers: ReaderPool, writer: FencedWriter, server: IdentityServerDouble, documents: SharedDocumentImport, time: ManualTimeSource
    ) -> IdentitySession {
        IdentitySession(
            account: account, user: me, sender: server,
            storage: IdentitySessionStorage(
                readers: readers, writer: writer,
                context: {
                    let now = time.timeSource.continuousNow
                    return CommitContext(attention: .none, now: now, receivedAt: now)
                }, documents: documents),
            languages: ["fr", "en"])
    }

    /// Writes a streaming `sync_position`, as the skeleton's final segment leaves it.
    func startStreaming() async throws {
        try await write { txn throws(StoreFailure) in
            try txn.execute(IdentityUnitPosition.streaming, Parameters("s1", Int64(0), [UInt8](repeating: 0, count: 32)), effect: .bookkeeping)
        }
    }

    /// Writes global account data `type` as a sync head segment does.
    func setGlobal(_ type: String, content: String) async throws {
        let event = Decoded<AccountDataEvent>.decode(from: try JSONDocument.parse(Array(#"{"type":"\#(type)","content":\#(content)}"#.utf8)).root)
        try await write { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
    }

    /// The selection a fresh snapshot reads, the user's pending choice laid over.
    func selection() async throws -> IdentityServerSelection {
        try await readers.read { snapshot throws(StoreFailure) in try IdentityServerSelection.read(in: snapshot) }.value
    }

    /// The accepted URLs a fresh snapshot reads, the pending append laid over.
    func accepted() async throws -> [String] {
        try await readers.read { snapshot throws(StoreFailure) in try AcceptedTermsDocument.accepted(in: snapshot) }.value
    }

    /// The token the store holds for `server`.
    func token(at server: String) async throws -> StoredIdentityToken {
        let url = try IdentityServerURL(validating: server)
        return try await readers.read { snapshot throws(StoreFailure) in try IdentitySessionRecord.token(for: url, in: snapshot) }.value
    }

    /// How many shared-document edits are queued with their echo.
    func pendingEdits() async throws -> Int64 {
        try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(IdentityUnitPending.count, NoBindings()).first ?? 0 }.value
    }

    /// Queues `operation` as the owner's `account.administrativeContact` intent, as the `edge.threePid` import does, and
    /// runs an intent engine over every account-operation kind the owner registers (`AccountManagement.register`, with
    /// this unit's session as the context's identity) on the manual clock until it is quiescent.
    func runContactOperation(_ operation: AdministrativeContactOperation) async throws -> IntentID {
        var kinds = IntentKindRegistry()
        try AccountManagement.register(
            into: &kinds,
            context: OperationContext(
                sender: server, account: Self.account, user: Self.me, homeserver: try HomeserverURL(validating: "https://matrix.fabric.test"),
                facts: NoRecordedServerFacts(), identity: .session(session)))
        let id = IntentID.random()
        let intent = NewIntent<AccountOperationKind<AdministrativeContactOperation>>(
            id: id, payload: AccountOperationPayload(operation),
            key: IdempotencyKey(kind: AdministrativeContactOperation.kindID, natural: id.bytes), source: .command(.ui), dependencies: [],
            trace: TraceID.random())
        try await run(intent, kinds: kinds)
        return id
    }

    /// Queues `intent` and runs an intent engine over `kinds` on the manual clock until it is quiescent.
    func run<Kind: IntentKind>(_ intent: NewIntent<Kind>, kinds: IntentKindRegistry) async throws {
        let creator = IntentCreator(kinds: kinds)
        try await write { txn throws(StoreFailure) in _ = try creator.insert(intent, in: &txn) }
        let engine = IntentEngine(
            writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource, jitter: .none)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
    }

    /// The device of the unit's account.
    static var own: OwnDevice {
        OwnDevice(user: me, device: try! DeviceId("IDENTITYDEVICE"), account: account)
    }

    /// The terminal reason the intent `id` recorded, `nil` while it has none.
    func terminalReason(of id: IntentID) async throws -> TerminalReason? {
        let header = try await readers.read { snapshot throws(StoreFailure) in try IntentRecords.header(of: id, in: snapshot) }.value
        guard case .found(let row) = header, case .known(let reason) = row.terminalReason else {
            return nil
        }
        return reason
    }

    /// Runs `body` in one fenced write on the manual clock.
    private func write(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async throws {
        let now = time.timeSource.continuousNow
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body)
    }
}

/// A command submitter that records what it was given, for producers whose commands the test reads back.
final class RecordingCommands: CommandSubmitter, Sendable {
    /// The commands.
    private let log = Mutex<[Command]>([])

    /// No commands yet.
    init() {}

    /// The commands so far.
    var commands: [Command] {
        log.withLock { $0 }
    }

    /// Records `command`.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        log.withLock { $0.append(command) }
        return CommandReceipt(id: command.id, placement: .alreadyPresent)
    }
}

/// A terms presenter that answers with a fixed decision and records what it was asked.
final class RecordingTermsPresenter: IdentityTermsPresenter, Sendable {
    /// The decision.
    private let decision: IdentityTermsDecision
    /// The requests.
    private let log = Mutex<[IdentityTermsRequest]>([])

    /// A presenter answering `decision`.
    init(_ decision: IdentityTermsDecision) {
        self.decision = decision
    }

    /// The requests so far.
    var asked: [IdentityTermsRequest] {
        log.withLock { $0 }
    }

    /// Records and answers.
    func decide(_ request: IdentityTermsRequest) async -> IdentityTermsDecision {
        log.withLock { $0.append(request) }
        return decision
    }
}

/// Writes a streaming `sync_position` row.
private enum IdentityUnitPosition: StoreStatement {
    /// The row.
    case streaming

    /// Token, epoch, digest.
    typealias Bindings = Parameters<String, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest) VALUES (1, 2, ?1, ?2, ?3)"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts the live pending shared-document edits.
private enum IdentityUnitPending: StoreQuery {
    /// The count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM shared_document_pending" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
