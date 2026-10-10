import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricWork
import Foundation
import Synchronization

/// What a generated export holds.
struct WrittenExport: Sendable {
    /// Sessions in the file.
    let sessions: Int
    /// The file's size.
    let bytes: UInt64
}

/// The store and file of a key import: the 300 MB `long` run and the scaled integration run share them, so both
/// import the same kind of file into the same kind of store.
enum ImportFixture {
    /// The room every exported session belongs to.
    static let room = "!import:fabric.test"

    /// Creates the Olm account and stores this device's own device row, the creator every exported session
    /// claims; returns its keys.
    static func prepare(_ store: E2EEStore, own: OwnDevice) async throws -> DeviceKeyPair {
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: KeyImportRefusingSender(), custody: ImmediateCustody()))
        let maintenance = KeyMaintenance(creator: IntentCreator(kinds: kinds))
        try await store.write { txn throws(StoreFailure) in
            _ = try maintenance.createAccount(for: own, in: &txn)
            guard case .found(let account) = try OlmAccountStore.account(in: txn), let document = try? JSONDocument.parse(account.deviceKeys),
                let object = try? DeviceKeysObject(json: document.root),
                case .success(let validated) = DeviceKeysValidation.validate(object, listedAs: own.user, device: own.device)
            else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "own device keys do not validate"))
            }
            _ = try DeviceStore.upsertListed(validated, user: try txn.intern(own.user), in: &txn)
        }
        return try await SessionSeeds.ownKeys(in: store)
    }

    /// Writes an export of unique sessions claimed by `sender` until the file holds at least `bytes`.
    static func writeExport(to url: URL, bytes: UInt64, sender: DeviceKeyPair, passphrase: Passphrase) throws -> WrittenExport {
        var generator = SystemRandomNumberGenerator()
        var writer = try KeyExportWriter(passphrase: passphrase, rounds: 1_000, using: &generator)
        let file = try KeyFileWriter(creating: url)
        var written: UInt64 = 0
        var sessions = 0
        while written < bytes {
            var chunk: [UInt8] = []
            for _ in 0..<1_000 {
                let state = Megolm.inbound(fromOutbound: try Megolm.newOutbound())
                let exported = try Megolm.export(state, at: state.firstKnownIndex)
                let element: JSONValue = [
                    "algorithm": "m.megolm.v1.aes-sha2", "room_id": .string(room), "session_id": .string(state.sessionId.value),
                    "sender_key": .string(sender.curve25519.base64), "sender_claimed_keys": ["ed25519": .string(sender.ed25519.base64)],
                    "session_key": .string(exported.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }), "forwarding_curve25519_key_chain": [],
                ]
                chunk += try writer.write(session: SecretBytes(element.encoded()))
                sessions += 1
            }
            try file.append(chunk)
            written += UInt64(chunk.count)
        }
        let trailer = try writer.finish()
        try file.append(trailer)
        try file.close()
        return WrittenExport(sessions: sessions, bytes: written + UInt64(trailer.count))
    }

    /// How many sessions `store` holds.
    static func heldCount(in store: E2EEStore) async throws -> Int64 {
        try await store.read { txn throws(StoreFailure) in try txn.query(InboundSessionCount.all, NoBindings()).first ?? 0 }
    }
}

/// A sender for kinds that never send in the import tests.
struct KeyImportRefusingSender: RequestSender {
    /// Refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .rejected(.notFound, status: 404)
    }

    /// Refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .rejected(.notFound, status: 404)
    }
}

/// `ImportKeysJob` as the drain runs it, recording how many sessions each of its transactions added to the
/// store: the count of inbound sessions is read inside the job's own transaction before and after its commit, so
/// the record is exactly what one transaction merged. Every other requirement forwards unchanged.
struct MergeCountingImportJob: DeferredJob {
    /// The real job's name, so the drain treats this job as `e2ee.importKeys`.
    static let name = ImportKeysJob.name
    /// The real job's policy.
    static let drainPolicy = ImportKeysJob.drainPolicy
    /// The real job's priority.
    static let priority = ImportKeysJob.priority

    /// The job under test.
    let job: ImportKeysJob
    /// Sessions added per committed transaction, in commit order.
    let merges: MergeRecord

    /// Forwards.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<KeyImportPlan> {
        try job.prepareChunk(snapshot)
    }

    /// Forwards.
    func compute(_ plan: KeyImportPlan) async throws(JobFailure) -> KeyImportChunk {
        try await job.compute(plan)
    }

    /// Commits through the real job and records the sessions its transaction added.
    func commit(_ output: KeyImportChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let before = try txn.query(InboundSessionCount.all, NoBindings()).first ?? 0
        let outcome = try job.commit(output, in: &txn)
        let after = try txn.query(InboundSessionCount.all, NoBindings()).first ?? 0
        merges.append(after - before)
        return outcome
    }
}

/// The sessions each import transaction added. A transaction that rolls back after its commit call would still be
/// recorded, which only makes the record stricter: no test here rolls one back.
final class MergeRecord: Sendable {
    /// The additions, in commit order.
    private let additions = Mutex<[Int64]>([])

    /// An empty record.
    init() {}

    /// Records one transaction's additions.
    func append(_ added: Int64) {
        additions.withLock { $0.append(added) }
    }

    /// Every transaction's additions, in commit order.
    var all: [Int64] { additions.withLock { $0 } }
}

/// Counts every inbound session.
enum InboundSessionCount: StoreQuery {
    /// The count.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM inbound_megolm" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Every inbound session's ID, to read each one's provenance.
enum InboundSessionIds: StoreQuery {
    /// The IDs.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT session_id FROM inbound_megolm" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
