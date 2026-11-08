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

    /// Writes an export of unique sessions claimed by `sender`, 1,000 at a time, until the file holds at least
    /// `bytes`.
    static func writeExport(to url: URL, bytes: UInt64, sender: DeviceKeyPair, passphrase: Passphrase) throws -> WrittenExport {
        var generator = SystemRandomNumberGenerator()
        var writer = try KeyExportWriter(passphrase: passphrase, rounds: 1_000, using: &generator)
        let file = try KeyFileWriter(creating: url)
        var written: UInt64 = 0
        var sessions = 0
        while written < bytes {
            let chunk = try appendSessions(1_000, sender: sender, to: &writer)
            try file.append(chunk)
            written += UInt64(chunk.count)
            sessions += 1_000
        }
        let trailer = try writer.finish()
        try file.append(trailer)
        try file.close()
        return WrittenExport(sessions: sessions, bytes: written + UInt64(trailer.count))
    }

    /// Writes an export of exactly `sessions` unique sessions claimed by `sender`.
    static func writeExport(to url: URL, sessions: Int, sender: DeviceKeyPair, passphrase: Passphrase) throws -> WrittenExport {
        var generator = SystemRandomNumberGenerator()
        var writer = try KeyExportWriter(passphrase: passphrase, rounds: 1_000, using: &generator)
        let file = try KeyFileWriter(creating: url)
        let body = try appendSessions(sessions, sender: sender, to: &writer)
        try file.append(body)
        let trailer = try writer.finish()
        try file.append(trailer)
        try file.close()
        return WrittenExport(sessions: sessions, bytes: UInt64(body.count + trailer.count))
    }

    /// Replaces the Base64 character at `offset` of the armoured file at `url` with another one, in place, so a
    /// reader that has the file open sees the change; throws when `offset` holds no Base64.
    static func alterCharacter(of url: URL, at offset: UInt64) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)
        guard let found = try handle.read(upToCount: 1)?.first, let replacement = otherBase64(than: found) else {
            throw ImportFixtureError.notBase64(offset: offset)
        }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: [replacement])
        try handle.synchronize()
    }

    /// The offset of a Base64 character inside the ciphertext, about the middle of the armoured file at `url`.
    static func ciphertextOffset(of url: URL) throws -> UInt64 {
        let text = try Data(contentsOf: url)
        guard let offset = text.indices.dropFirst(text.count / 2).first(where: { otherBase64(than: text[$0]) != nil }) else {
            throw ImportFixtureError.noBase64
        }
        return UInt64(offset)
    }

    /// The offset of a Base64 character encoding the HMAC trailer of the armoured file at `url`: the eighth Base64
    /// character before the footer (the trailer's 32 bytes take the last 43), so changing it changes the trailer
    /// and never the ciphertext.
    static func trailerOffset(of url: URL) throws -> UInt64 {
        let text = try Data(contentsOf: url)
        guard let footer = text.range(of: Data("-----END".utf8)) else {
            throw ImportFixtureError.noBase64
        }
        let base64 = text.indices[..<footer.lowerBound].filter { otherBase64(than: text[$0]) != nil }
        guard base64.count >= 8 else {
            throw ImportFixtureError.noBase64
        }
        return UInt64(base64[base64.count - 8])
    }

    /// A Base64 alphabet character other than `byte`, or nil when `byte` is not one.
    private static func otherBase64(than byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "A"): UInt8(ascii: "B")
        case UInt8(ascii: "B")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
            UInt8(ascii: "+"), UInt8(ascii: "/"):
            UInt8(ascii: "A")
        default: nil
        }
    }

    /// Encrypts `count` unique sessions claimed by `sender`; returns the armoured text they took.
    private static func appendSessions(_ count: Int, sender: DeviceKeyPair, to writer: inout KeyExportWriter) throws -> [UInt8] {
        var text: [UInt8] = []
        for _ in 0..<count {
            let state = Megolm.inbound(fromOutbound: try Megolm.newOutbound())
            let exported = try Megolm.export(state, at: state.firstKnownIndex)
            let element: JSONValue = [
                "algorithm": "m.megolm.v1.aes-sha2", "room_id": .string(room), "session_id": .string(state.sessionId.value),
                "sender_key": .string(sender.curve25519.base64), "sender_claimed_keys": ["ed25519": .string(sender.ed25519.base64)],
                "session_key": .string(exported.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }), "forwarding_curve25519_key_chain": [],
            ]
            text += try writer.write(session: SecretBytes(element.encoded()))
        }
        return text
    }

    /// How many sessions `store` holds.
    static func heldCount(in store: E2EEStore) async throws -> Int64 {
        try await store.read { txn throws(StoreFailure) in try txn.query(InboundSessionCount.all, NoBindings()).first ?? 0 }
    }

    /// How many sessions `store` holds with provenance `imported(.keyExport)`: each held session is read back
    /// through `InboundMegolmStore`, so it suits the few sessions of a test export.
    static func keyExportCopies(in store: E2EEStore) async throws -> Int {
        try await store.read { txn throws(StoreFailure) in
            var matching = 0
            for text in try txn.query(InboundSessionIds.all, NoBindings()) {
                guard let key = try? Ed25519PublicKey(base64: text),
                    case .found(let stored) = try InboundMegolmStore.session(FabricCrypto.MegolmSessionId(signingKey: key), in: txn),
                    try SessionProvenance(stored: stored.provenance) == .imported(.keyExport)
                else {
                    continue
                }
                matching += 1
            }
            return matching
        }
    }
}

/// Why a fixture file could not be altered.
enum ImportFixtureError: Error {
    /// The byte at this offset is not a Base64 character.
    case notBase64(offset: UInt64)
    /// The file holds no Base64 where one was looked for.
    case noBase64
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

/// `ImportKeysJob` as the drain runs it, recording how many sessions each of its committed transactions added to
/// the store: the count of inbound sessions is read inside the job's own transaction before and after its commit,
/// and the difference is recorded only when that transaction committed, so the record is exactly what each
/// committed transaction merged. `interference` can fail chosen transactions after the job's commit returned and
/// act after a committed one; every other requirement forwards unchanged.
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
    /// The transactions to fail and the action after a commit.
    var interference = ImportInterference()

    /// Forwards.
    func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<KeyImportPlan> {
        try job.prepareChunk(snapshot)
    }

    /// Forwards.
    func compute(_ plan: KeyImportPlan) async throws(JobFailure) -> KeyImportChunk {
        try await job.compute(plan)
    }

    /// Commits through the real job and keeps the sessions its transaction added; fails the transaction after the
    /// real job's commit returned when `interference` says so, as a writer whose commit fails would.
    func commit(_ output: KeyImportChunk, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let before = try txn.query(InboundSessionCount.all, NoBindings()).first ?? 0
        let outcome = try job.commit(output, in: &txn)
        let after = try txn.query(InboundSessionCount.all, NoBindings()).first ?? 0
        merges.stage(after - before)
        if interference.failsNextTransaction() {
            throw .io(code: 5)
        }
        return outcome
    }

    /// Records the committed transaction's additions, forwards, then runs the interference's action.
    func committed(_ output: KeyImportChunk) {
        merges.confirm()
        job.committed(output)
        interference.transactionCommitted()
    }
}

/// What a test does to an import's transactions: which of them fail after the job's commit returned (by their
/// zero-based position among every transaction the job ran), and what runs once the first one committed.
final class ImportInterference: Sendable {
    /// The positions of the transactions to fail.
    private let failing: Set<Int>
    /// Runs once, after the first transaction that committed.
    private let afterFirstCommit: @Sendable () -> Void
    /// Transactions run so far, and whether a commit happened.
    private let progress = Mutex(InterferenceProgress())

    /// Fails the transactions at `failing` and runs `afterFirstCommit` after the first commit.
    init(failing: Set<Int> = [], afterFirstCommit: @escaping @Sendable () -> Void = {}) {
        self.failing = failing
        self.afterFirstCommit = afterFirstCommit
    }

    /// Whether the transaction running now fails.
    func failsNextTransaction() -> Bool {
        progress.withLock { progress in
            defer { progress.transactions += 1 }
            return failing.contains(progress.transactions)
        }
    }

    /// Runs the action when this is the first committed transaction.
    func transactionCommitted() {
        let first = progress.withLock { progress in
            defer { progress.committed = true }
            return !progress.committed
        }
        if first {
            afterFirstCommit()
        }
    }
}

/// The transactions an `ImportInterference` has seen.
private struct InterferenceProgress: Sendable {
    /// Transactions run, committed or not.
    var transactions = 0
    /// Whether one committed.
    var committed = false
}

/// The sessions each committed import transaction added.
final class MergeRecord: Sendable {
    /// The additions of committed transactions, in commit order, and those of the transaction running now.
    private let additions = Mutex(MergeAdditions())

    /// An empty record.
    init() {}

    /// Keeps the additions of the transaction running now until it commits.
    func stage(_ added: Int64) {
        additions.withLock { $0.running = added }
    }

    /// Records the running transaction's additions: it committed.
    func confirm() {
        additions.withLock { additions in
            if let running = additions.running {
                additions.committed.append(running)
            }
            additions.running = nil
        }
    }

    /// Every committed transaction's additions, in commit order.
    var all: [Int64] { additions.withLock { $0.committed } }
}

/// The additions a `MergeRecord` holds.
private struct MergeAdditions: Sendable {
    /// Committed transactions' additions.
    var committed: [Int64] = []
    /// The running transaction's additions, until it commits.
    var running: Int64?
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

/// The session IDs of every inbound Megolm session, for the provenance count of a test export.
enum InboundSessionIds: StoreQuery {
    /// Every ID.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One session ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT session_id FROM inbound_megolm" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
