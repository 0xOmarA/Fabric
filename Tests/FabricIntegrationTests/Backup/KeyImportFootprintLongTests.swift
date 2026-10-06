import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A key import of a 300 MB export file (C72; EI 1.31, 1.33 "Key import of a 300 MB export: resident memory under
/// 150 MB above baseline, constant over the file"). Long: generating and importing about 700,000 sessions takes
/// minutes, so it runs in `scripts/test.sh long`.
@Suite(.scratchDirectory, .serialized)
struct KeyImportFootprintLongTests {
    /// The size of the export file.
    static let fileBytes: UInt64 = 300 * 1024 * 1024
    /// The largest footprint growth allowed (EI 1.33).
    static let footprintBudget: UInt64 = 150 << 20

    /// A 300 MB key export of unique sessions, written by `KeyExportWriter` with a small round count, is imported
    /// by `e2ee.importKeys`: every session is imported, and the test process's physical footprint, sampled every
    /// half second, never grows by 150 MB or more over its value before the import (both passes stream the file
    /// in 256 KiB pieces and merge 500 sessions per transaction). Weaker oracle: the file is Fabric's own writer's;
    /// the format itself is checked against nio and the spec by W1.3's export interop tests.
    @Test(.timeLimit(.minutes(120)))
    func importOf300MBStaysUnderMemoryCeiling() async throws {
        // Arrange
        let store = try await E2EEStore.create(account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let own = OwnDevice(user: try UserId("@alice:fabric.test"), device: try DeviceId("ALICEDEVICE"), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let keys = try await ImportFixture.prepare(store, own: own)
        let file = try TestScratch.newFolder(named: "export").appending(path: "keys.txt", directoryHint: .notDirectory)
        let written = try ImportFixture.writeExport(to: file, bytes: Self.fileBytes, sender: keys, passphrase: Passphrase("long import"))
        let imports = KeyTransfers<KeyImportRequest, KeyImportOutcome>()
        let decryption = DecryptionService(device: own, creator: IntentCreator(kinds: IntentKindRegistry()), sources: .detached)
        var jobs = DeferredJobRegistry()
        try jobs.register(ImportKeysJob(imports: imports, decryption: decryption))
        let drain = JobDrain(writer: store.writer, readers: store.readers, jobs: jobs, role: .app, jitter: .none)
        let ticket = imports.submit(KeyImportRequest(source: file, passphrase: Passphrase("long import")))
        let probe = FootprintSampler()
        let baseline = try probe.physicalFootprint()

        // Act
        let peak = try await probe.peak(during: { try await drain.drainAvailable() })

        // Assert
        let held = try await store.read { txn throws(StoreFailure) in try txn.query(InboundCount.all, NoBindings()).first ?? 0 }
        let outcome = imports.status(of: ticket)
        guard case .finished(.imported(let counts)) = outcome else {
            Issue.record("the import did not finish: \(outcome)")
            return
        }
        #expect(counts.imported == written.sessions)
        #expect(counts.rejected + counts.undecodable + counts.unattributable == 0)
        #expect(held == Int64(written.sessions))
        #expect(written.bytes >= Self.fileBytes)
        #expect(peak.footprint < baseline + Self.footprintBudget)
    }
}

/// What the generated export holds.
private struct WrittenExport: Sendable {
    /// Sessions in the file.
    let sessions: Int
    /// The file's size.
    let bytes: UInt64
}

/// The store and file of the long import.
private enum ImportFixture {
    /// Creates the Olm account and stores this device's own device row, the creator every exported session
    /// claims; returns its keys.
    static func prepare(_ store: E2EEStore, own: OwnDevice) async throws -> DeviceKeyPair {
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: RefusingSender(), custody: ImmediateCustody()))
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
        let room = "!import:fabric.test"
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
}

/// A sender for kinds that never send in this test.
private struct RefusingSender: RequestSender {
    /// Refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .rejected(.notFound, status: 404)
    }

    /// Refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        throw .rejected(.notFound, status: 404)
    }
}

/// Counts every inbound session.
private enum InboundCount: StoreQuery {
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
