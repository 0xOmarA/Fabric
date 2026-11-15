import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The restore job's chunks around transactions that fail (EI 1.27): a room's sessions are merged one batch per
/// transaction, and a transaction that rolls back must leave its sessions for the next chunk. The job runs with a
/// batch of two (`BackupRestoreJob(limits:)`), so eight or nine sessions cross every batch boundary;
/// `BatchLimitTests` pins the production batch of 250.
@Suite(.scratchDirectory, .serialized)
struct BackupRestoreChunkTests {
    /// A room with eight or nine backed-up sessions is restored with two chunks whose transactions roll back after
    /// the job's writes: the first, which fetched the room, and the third, which merges sessions held from that
    /// fetch; neither is the room's last batch, so nothing makes the job fetch the room again. The drain that
    /// follows still merges every session, the last batch partial for nine, records the room done with every
    /// session imported, and never fetches the room a second time.
    @Test(arguments: [8, 9])
    func chunkWhoseCommitFailsKeepsItsSessionsForTheNextChunk(sessions: Int) async throws {
        // Arrange
        let key = try BackupPrivateKey.generate()
        let core = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 0)
        let made = try FabricBackedUpSessions.make(sessions, sender: try await core.keys(), key: key)
        let room = try RoomId("!chunks:fabric.test")
        let version = try BackupVersion("1")
        try await RestoreFixture.prepare(core, room: room, version: version, key: key)
        let server = CannedBackupServer(sessions: made.sessions)
        var kinds = IntentKindRegistry()
        try kinds.register(ReadBackupVersionKind(device: core.own, sender: server))
        let job = BackupRestoreJob(
            device: core.own, sender: server, decryption: core.ingest.decryption, creator: IntentCreator(kinds: kinds),
            limits: BackupRestoreLimits(sessionsPerCommit: 2))
        var jobs = DeferredJobRegistry()
        try jobs.register(job)
        let drain = JobDrain(writer: core.writer, readers: core.readers, jobs: jobs, role: .app, time: ManualTimeSource().timeSource, jitter: .none)
        let chunks = ManualRestoreChunks(job: job, core: core)

        // Act
        var results: [ManualChunkResult] = []
        results.append(try await chunks.run(.commits))
        results.append(try await chunks.run(.rollsBackAfterTheJobsWrites))
        results.append(try await chunks.run(.commits))
        results.append(try await chunks.run(.rollsBackAfterTheJobsWrites))
        _ = try await drain.drainAvailable()

        // Assert
        let held = try await FabricBackedUpSessions.heldFromBackup(made.ids, on: core)
        let summary = try await core.read { txn throws(StoreFailure) in try RestoreProgressStore.summary(version, in: txn) }
        #expect(results == [.committed(.progressed(processed: 0)), .rolledBack, .committed(.progressed(processed: 2)), .rolledBack])
        #expect(held == sessions)
        #expect(summary == RestoreSummary(pending: 0, done: 1, failed: 0, imported: Int64(sessions), rejected: 0))
        #expect(server.fetchCount == 1)
    }
}

/// Backed-up sessions made by Fabric's own Megolm and backup cipher, claimed by one device: the job's
/// bookkeeping is under test here, the cipher's agreement with vodozemac is checked by
/// `BackupImportInteropTests`.
enum FabricBackedUpSessions {
    /// `count` new sessions encrypted for `key`, each claimed by `sender`.
    static func make(_ count: Int, sender: CoreKeys, key: BackupPrivateKey) throws -> MadeSessions {
        try make(count, senders: { _ in sender }, key: key)
    }

    /// `count` new sessions encrypted for `key`, the session at each index claimed by `senders(index)`.
    static func make(_ count: Int, senders: (Int) throws -> CoreKeys, key: BackupPrivateKey) throws -> MadeSessions {
        var sessions: [JSONObject.Member] = []
        var ids: [String] = []
        for index in 0..<count {
            let sender = try senders(index)
            let inbound = Megolm.inbound(fromOutbound: try Megolm.newOutbound())
            let exported = try Megolm.export(inbound, at: inbound.firstKnownIndex)
            let plaintext: JSONValue = [
                "algorithm": "m.megolm.v1.aes-sha2", "sender_key": .string(sender.curve25519.base64),
                "sender_claimed_keys": ["ed25519": .string(sender.ed25519.base64)],
                "session_key": .string(exported.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }),
                "forwarding_curve25519_key_chain": [],
            ]
            let encrypted = try BackupCipher.encrypt(SecretBytes(plaintext.encoded()), for: key.publicKey)
            let data: JSONValue = [
                "ephemeral": .string(encrypted.ephemeralBase64), "ciphertext": .string(encrypted.ciphertextBase64),
                "mac": .string(encrypted.macBase64),
            ]
            sessions.append(
                JSONObject.Member(
                    key: JSONKey(inbound.sessionId.value),
                    value: ["first_message_index": 0, "forwarded_count": 0, "is_verified": false, "session_data": data]))
            ids.append(inbound.sessionId.value)
        }
        return MadeSessions(sessions: JSONObject(members: sessions), ids: ids)
    }

    /// How many of `ids` the store holds with provenance `backup`.
    static func heldFromBackup(_ ids: [String], on core: CoreDevice) async throws -> Int {
        try await core.read { txn throws(StoreFailure) in
            var count = 0
            for text in ids {
                guard let signing = try? Ed25519PublicKey(base64: text),
                    case .found(let stored) = try InboundMegolmStore.session(FabricCrypto.MegolmSessionId(signingKey: signing), in: txn),
                    stored.provenance.kind == .backup
                else {
                    continue
                }
                count += 1
            }
            return count
        }
    }
}

/// The made sessions: the server's `sessions` object and their IDs.
struct MadeSessions: Sendable {
    /// The `sessions` object.
    let sessions: JSONObject
    /// The session IDs.
    let ids: [String]
}

/// Runs the restore job one chunk at a time as `JobBox` does (prepare on a snapshot, compute, commit in one
/// write), with a commit that can be made to roll back after the job's writes.
struct ManualRestoreChunks {
    /// The job.
    let job: BackupRestoreJob
    /// The device.
    let core: CoreDevice

    /// Runs one chunk whose transaction ends as `commit` says.
    func run(_ commit: ManualChunkCommit) async throws -> ManualChunkResult {
        let job = self.job
        let planning = try await core.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
        guard case .chunk(let plan) = planning else {
            throw ManualChunkError.nothingToRun
        }
        let output = try await job.compute(plan)
        do {
            let outcome = try await core.write { txn throws(StoreFailure) in
                let outcome = try job.commit(output, in: &txn)
                switch commit {
                case .commits: return outcome
                case .rollsBackAfterTheJobsWrites:
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "injected after the job's writes"))
                }
            }
            return .committed(outcome)
        } catch StoreFailure.constraint(let name) where name.detail == "injected after the job's writes" {
            return .rolledBack
        }
    }
}

/// How a manual chunk's transaction ends.
enum ManualChunkCommit {
    /// It commits.
    case commits
    /// It fails with a `StoreFailure` after the job's commit wrote, so everything rolls back.
    case rollsBackAfterTheJobsWrites
}

/// What a manual chunk did.
enum ManualChunkResult: Equatable {
    /// Its transaction committed with this outcome.
    case committed(JobOutcome)
    /// Its transaction rolled back.
    case rolledBack
}

/// Why a manual chunk could not run.
enum ManualChunkError: Error {
    /// The job had no chunk to run.
    case nothingToRun
}
