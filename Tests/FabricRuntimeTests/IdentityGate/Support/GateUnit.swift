import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestTime
import FabricWork
import Foundation

/// A bound crypto store with an Olm account, `e2ee.confirmIdentity` registered over a marker held in memory,
/// and the identity gate, for the unit tests of the gate (EI 1.7). The binding is written as `RawBinding`
/// leaves it: watermark 0, a confirmed gate and an all-zero boot session.
struct GateUnit {
    /// The store files.
    let fixture: CryptoStore
    /// The writer.
    let writer: FencedWriter
    /// The writer's change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The gate under test.
    let gate: IdentityGate
    /// The marker.
    let marker: MemoryMarkerDocument
    /// The retirements the kind asked for.
    let retirements: RecordingRetirements

    /// A fresh store for `@alice:fabric.test` on `ALICEDEVICE`.
    static func make() async throws -> GateUnit {
        let fixture = try await CryptoStore.fresh()
        let feed = ChangeFeed()
        let lease = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: .empty, sealing: fixture.keys, feed: feed)
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: fixture.store.account)
        let marker = MemoryMarkerDocument(device: own.device)
        let retirements = RecordingRetirements()
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: UnreachableServer(), custody: OpenCustody()))
        try kinds.register(ConfirmIdentityKind(marker: marker, retirements: retirements))
        let creator = IntentCreator(kinds: kinds)
        let keys = KeyMaintenance(creator: creator)
        try await CryptoStore.write(writer) { txn throws(StoreFailure) in
            try RawBinding.insert(in: &txn)
            _ = try keys.createAccount(for: own, in: &txn)
            try txn.execute(GateIntentWipe.all, NoBindings(), effect: .bookkeeping)
        }
        return GateUnit(
            fixture: fixture, writer: writer, feed: feed, kinds: kinds, gate: IdentityGate(creator: creator), marker: marker,
            retirements: retirements)
    }

    /// A boot session whose 16 bytes are all `byte`.
    static func boot(_ byte: UInt8) throws -> BootSessionID {
        try BootSessionID(bytes: Array(repeating: byte, count: 16))
    }

    /// Runs `body` in one write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.write(writer, body).value
    }

    /// Runs `body` on a fresh snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.read(try fixture.readers(), body)
    }

    /// The gate's step of an acquisition in boot session `boot`, in its own transaction.
    func acquire(in boot: BootSessionID) async throws -> GateAcquisition {
        let gate = self.gate
        return try await write { txn throws(StoreFailure) in try gate.onAcquire(bootSession: boot, evidence: .serverMarker, in: &txn) }
    }

    /// Runs an intent engine over the store on a manual clock that nothing advances until it is quiescent, then stops
    /// it and returns the outcome of the intent `id`, as `CoreUnitStore.runEngine(until:)` does. The marker and the
    /// retirements answer in memory, so a quiescent engine has settled `id` unless a retry or observation timer holds
    /// it; either case throws, because a test here expects the intent to settle at once and no timer to be left armed.
    func runEngine(until id: IntentID) async throws -> IntentOutcome {
        let time = ManualTimeSource()
        let engine = IntentEngine(
            writer: writer, readers: try fixture.readers(), feed: feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)
        let watch = await engine.watch(id)
        _ = try await engine.runUntilQuiescent()
        let settled = watch.settled
        let armed = time.sleepers
        await engine.stop()
        guard let outcome = settled else {
            throw CoreUnitError.unsettled(id, armed: armed)
        }
        guard armed.isEmpty else {
            throw CoreUnitError.timerArmed(armed)
        }
        return outcome
    }

    /// The binding's crypto columns.
    func binding() async throws -> CryptoBinding {
        try await read { txn throws(StoreFailure) in
            guard case .bound(let binding) = try IdentityBindingStore.binding(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no binding"))
            }
            return binding
        }
    }

    /// The one-time-key counter.
    func keyCounter() async throws -> KeyCounter {
        try await read { txn throws(StoreFailure) in
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no account"))
            }
            return account.nextKeyCounter
        }
    }

    /// The store's identity as the marker names it.
    func storeIdentity() async throws -> MarkerStoreIdentity {
        try await write { txn throws(StoreFailure) in MarkerStoreIdentity(try txn.storeMeta().storeID) }
    }

    /// The retirement marks of the outbound sessions of `rooms`, in order.
    func retirements(of rooms: [RoomId]) async throws -> [SessionRetirement] {
        try await read { txn throws(StoreFailure) in
            try rooms.map { room throws(StoreFailure) -> SessionRetirement in
                guard case .interned(let nid) = try txn.lookup(room), case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn)
                else {
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no session"))
                }
                return stored.retirement
            }
        }
    }

    /// The intents of `e2ee.confirmIdentity` in each state, as `state: count`.
    func confirmations() async throws -> [IntentState: Int64] {
        let rows = try await read { txn throws(StoreFailure) in try txn.query(ConfirmationStates.byState, ConfirmIdentityKind.id.rawValue) }
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.state, $0.count) })
    }
}

/// A marker document's content from JSON text.
enum MarkerText {
    /// The content object `text` spells.
    static func copy(_ text: String) throws -> MarkerCopy {
        .present(try JSONObject(json: try JSONDocument.parse(Array(text.utf8)).root))
    }
}

/// Deletes every intent, so a test starts from the account alone.
private enum GateIntentWipe: StoreStatement {
    /// The delete.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Counts one kind's intents per state.
private enum ConfirmationStates: StoreQuery {
    /// Grouped by state.
    case byState

    /// The kind.
    typealias Bindings = String
    /// One state's count.
    typealias Row = StateCount

    /// The SQL.
    var sql: StaticString { "SELECT state, COUNT(*) FROM intent WHERE kind = ? GROUP BY state" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One state and its count.
private struct StateCount: SQLRowDecodable, Sendable {
    /// The state.
    let state: IntentState
    /// The count.
    let count: Int64

    /// Decodes `state, count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.code(IntentState.self, 0)
        count = try row.int64(1)
    }
}

extension GateConfirmation {
    /// The confirmation intent of a member's boot-session change, `nil` for a guest's local confirmation.
    var intent: IntentID? {
        guard case .intent(let id) = self else {
            return nil
        }
        return id
    }
}
