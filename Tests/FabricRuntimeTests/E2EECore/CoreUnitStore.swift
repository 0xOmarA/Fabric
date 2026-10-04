import FabricAPI
import FabricCore
import FabricE2EE
import FabricStore
import FabricWork
import Foundation

/// A bound crypto store with this package's intent kinds registered (their requests are never sent here) and
/// the ingest of one device, for the unit tests of the E2EE core.
struct CoreUnitStore {
    /// The store and its writer.
    let bound: BoundStore
    /// The device.
    let own: OwnDevice
    /// Creates intents.
    let creator: IntentCreator
    /// The ingest.
    let ingest: CryptoIngest

    /// A fresh bound store for `@alice:fabric.test` on `ALICEDEVICE`.
    static func make() async throws -> CoreUnitStore {
        let bound = try await CryptoStore.bound()
        let own = OwnDevice(
            user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: bound.fixture.store.account)
        let sender = UnreachableServer()
        let custody = OpenCustody()
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody))
        try kinds.register(
            RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let creator = IntentCreator(kinds: kinds)
        return CoreUnitStore(bound: bound, own: own, creator: creator, ingest: CryptoIngest(device: own, creator: creator))
    }

    /// Runs `body` in one write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.write(bound.writer, body).value
    }

    /// Runs `body` on a fresh snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await CryptoStore.read(try bound.fixture.readers(), body)
    }

    /// The live intents of `kind`, oldest first, with their payloads' JSON text.
    func intents(of kind: IntentKindID) async throws -> Int64 {
        try await read { txn throws(StoreFailure) in try txn.query(UnitIntentCount.ofKind, kind.rawValue).first ?? 0 }
    }
}

/// A request sender no test here reaches.
struct UnreachableServer: RequestSender {
    /// Refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .cancelled
    }

    /// Refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .cancelled
    }
}

/// Custody that never waits.
struct OpenCustody: OutboundCustody {
    /// Outbound crypto may run.
    func awaitOutboundAllowed() async {}

    /// Every watermark is mirrored.
    func awaitMirrored(_ watermark: CustodyWatermark) async -> MirrorReadiness {
        .mirrored
    }
}

/// Counts the live intents of one kind.
private enum UnitIntentCount: StoreQuery {
    /// Pending or awaiting observation.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = ? AND state IN (1, 2)" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
