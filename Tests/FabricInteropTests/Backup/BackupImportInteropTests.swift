import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Fabric's restore against backed-up sessions made by vodozemac, well formed and malformed (EI 1.27 import
/// strictness, element-meta#2338; EI 4.1 level L2).
@Suite(.scratchDirectory, .serialized)
struct BackupImportInteropTests {
    /// Fifteen backed-up sessions, each made by vodozemac and broken in one way (MAC altered, cut or empty,
    /// ciphertext altered, a zero ephemeral key, padded Base64, a plaintext that is not JSON, another algorithm,
    /// another session's key, a truncated key, a missing member) or lenient in one way (no
    /// `sender_claimed_keys`, a forwarding chain written as a string), go through the full restore job. Fabric
    /// imports exactly the sessions vodozemac's `PkDecryption` and `import_session` accept and the spec's format
    /// admits, each refused session counts as refused without stopping the others, and the shared-history flag
    /// of the backup copy is kept.
    @Test func malformedBackupSessionsImportedOrRejectedLikeVodozemac() async throws {
        // Arrange
        let key = try BackupPrivateKey.generate()
        let core = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 0)
        let keys = try await core.keys()
        let built = try await EIPeer.with(.vodozemac) { oracle in
            let cases = try await BackupSessionCases.build(recipient: key.publicKey, sender: keys, oracle: oracle)
            return BuiltCases(cases: cases, expected: try await BackupSessionCases.expectations(cases, key: key, oracle: oracle))
        }
        let room = try RoomId("!backup:fabric.test")
        let version = try BackupVersion("1")
        try await RestoreFixture.prepare(core, room: room, version: version, key: key)
        let server = CannedBackupServer(sessions: RestoreFixture.sessions(built.cases))
        var kinds = IntentKindRegistry()
        try kinds.register(ReadBackupVersionKind(device: core.own, sender: server))
        var jobs = DeferredJobRegistry()
        try jobs.register(BackupRestoreJob(device: core.own, sender: server, decryption: core.ingest.decryption, creator: IntentCreator(kinds: kinds)))
        let drain = JobDrain(writer: core.writer, readers: core.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource, jitter: .none)

        // Act
        _ = try await drain.drainAvailable()

        // Assert
        let held = try await RestoreFixture.held(built.cases, on: core)
        let summary = try await core.read { txn throws(StoreFailure) in try RestoreProgressStore.summary(version, in: txn) }
        let expected = Set(built.expected.filter(\.value).map(\.key))
        #expect(Set(held.keys) == expected)
        #expect(expected == ["valid", "no sender_claimed_keys", "forwarding chain as a string", "shared_history true", "mac one byte", "padded base64"])
        #expect(held.values.allSatisfy { $0.provenance == .backup })
        #expect(held["shared_history true"]?.sharedHistory == .shared)
        #expect(held["valid"]?.sharedHistory == .notShared)
        #expect(summary == RestoreSummary(pending: 0, done: 1, failed: 0, imported: Int64(expected.count), rejected: Int64(built.cases.count - expected.count)))
        #expect(server.fetchCount == 1)
    }
}

/// The cases with vodozemac's verdicts.
private struct BuiltCases: Sendable {
    /// The cases.
    let cases: [BackupSessionCase]
    /// Whether each case, by label, is importable.
    let expected: [String: Bool]
}

/// The store side of the restore job tests of this target.
enum RestoreFixture {
    /// Stores the device's own device row (the sender every case claims), interns the room, records the backup
    /// version and hands the device the key.
    static func prepare(_ core: CoreDevice, room: RoomId, version: BackupVersion, key: BackupPrivateKey) async throws {
        let own = core.own
        let known = try KnownBackupVersion(version: version, rawAuthData: JSONValue.object(JSONObject(members: [JSONObject.Member(key: "public_key", value: .string(key.publicKey.base64))])).encoded())
        try await core.write { txn throws(StoreFailure) in
            guard case .found(let account) = try OlmAccountStore.account(in: txn), let document = try? JSONDocument.parse(account.deviceKeys),
                let object = try? DeviceKeysObject(json: document.root),
                case .success(let validated) = DeviceKeysValidation.validate(object, listedAs: own.user, device: own.device)
            else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "own device keys do not validate"))
            }
            _ = try DeviceStore.upsertListed(validated, user: try txn.intern(own.user), in: &txn)
            _ = try txn.intern(room)
            try BackupStateStore.recordRead(.known(known), trust: .untrusted, in: &txn)
            _ = try BackupKeys.adopt(key, source: .userEntry, own: own, in: &txn)
        }
    }

    /// The server's `sessions` object of the cases.
    static func sessions(_ cases: [BackupSessionCase]) -> JSONObject {
        JSONObject(
            members: cases.map {
                JSONObject.Member(
                    key: JSONKey($0.sessionId),
                    value: ["first_message_index": 0, "forwarded_count": 0, "is_verified": false, "session_data": $0.sessionData])
            })
    }

    /// The held copy of each case's session, by label; cases whose session is not held are left out.
    fileprivate static func held(_ cases: [BackupSessionCase], on core: CoreDevice) async throws -> [String: HeldCopy] {
        try await core.read { txn throws(StoreFailure) in
            var held: [String: HeldCopy] = [:]
            for item in cases {
                guard let signing = try? Ed25519PublicKey(base64: item.sessionId),
                    case .found(let stored) = try InboundMegolmStore.session(FabricCrypto.MegolmSessionId(signingKey: signing), in: txn)
                else {
                    continue
                }
                held[item.label] = HeldCopy(provenance: stored.provenance.kind, sharedHistory: stored.sharedHistory)
            }
            return held
        }
    }
}

/// What the store holds of one case's session.
private struct HeldCopy: Sendable, Equatable {
    /// Its provenance kind.
    let provenance: SessionProvenanceKind
    /// Its shared-history flag.
    let sharedHistory: SharedHistory
}
