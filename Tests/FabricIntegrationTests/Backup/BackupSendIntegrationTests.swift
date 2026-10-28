import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Backup uploads beside encrypted sends (C72; EI 1.27, backbone 6.6): the upload job holds no transaction
/// while its request is outstanding and takes one of the key pool's slots at maintenance priority, so a send
/// never waits for it.
@Suite(.scratchDirectory)
struct BackupSendIntegrationTests {
    /// 300 sessions wait for upload and the proxy swallows the upload's `PUT /room_keys/keys`, so the upload
    /// stays outstanding. An encrypted message sent meanwhile goes out (its key shares and its event) and nio
    /// decrypts it, while the upload request is still outstanding and nothing is recorded as backed up.
    /// Counts and data only: the send completing while the upload cannot finish is the property. Level L1
    /// (tuwunel, nio).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func uploadDoesNotDelaySends() async throws {
        try await EncryptionScenario.with { scenario in
            // Arrange
            let bob = try await scenario.register("bob")
            let nio = try await scenario.nio(bob)
            let room = try await scenario.encryptedRoom(createdBy: nio)
            let device = scenario.device
            let key = try BackupPrivateKey.generate()
            try await scenario.raw(
                .post, "/_matrix/client/v3/room_keys/version",
                body: ["algorithm": "m.megolm_backup.v1.curve25519-aes-sha2", "auth_data": ["public_key": .string(key.publicKey.base64)]],
                as: scenario.alice)
            var registry = IntentKindRegistry()
            try registry.register(ReadBackupVersionKind(device: device.own, sender: device.sender))
            let read = ReadBackupVersionKind(device: device.own, sender: device.sender)
            let answer = try await read.runRemote(.read, ReadBackupVersionPayload(), trace: TraceID.random())
            let own = device.own
            try await device.store.write { txn throws(StoreFailure) in
                _ = try read.record(.read, answer, ReadBackupVersionPayload(), in: &txn)
                _ = try BackupKeys.adopt(key, source: .userEntry, own: own, in: &txn)
            }
            try await SessionSeeds.plant(
                300, in: room, store: device.store, own: own, keys: try await SessionSeeds.ownKeys(in: device.store),
                decryption: device.ingest.decryption)
            _ = try await scenario.proxy.addRule(ProxyMatch(method: .put, path: "^/_matrix/client/v3/room_keys/keys"), .blackHole)
            var jobs = DeferredJobRegistry()
            try jobs.register(BackupUploadJob(device: own, sender: device.sender, creator: IntentCreator(kinds: registry)))
            let drain = JobDrain(writer: device.store.writer, readers: device.store.readers, jobs: jobs, role: .app, time: .system, jitter: .none)
            let uploading = Task { try await drain.drainAvailable() }
            try await eventually("the upload is outstanding") { try await scenario.proxy.pending().blackHoles == 1 }

            // Act
            let sent = try await device.withEngine { engine in
                try await SendDriver(device: device, engine: engine).send(try .text("while the backup uploads"), to: room).sent()
            }
            try await nio.syncOnce()
            let received = try await nio.waitForMessage(body: "while the backup uploads")

            // Assert
            let pending = try await scenario.proxy.pending()
            let backup = try await device.store.read { txn throws(StoreFailure) in
                let generation = try BackupStateStore.current(in: txn).generation
                return BackupProgressRead(
                    eligible: try BackupEligibility.count(generation: generation, in: txn),
                    held: try txn.query(HeldSessionCount.all, NoBindings()).first ?? 0)
            }
            uploading.cancel()
            _ = await uploading.result
            await nio.stop()
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
            #expect(try received.data.decode(String.self, at: "event_id") == sent.event.rawValue)
            #expect(pending.blackHoles == 1)
            #expect(backup.held == 301)
            #expect(backup.eligible == 301)
        }
    }
}

/// What the backup holds of a device's sessions.
private struct BackupProgressRead: Sendable {
    /// Sessions not held by the current backup generation.
    let eligible: Int64
    /// Every inbound session held.
    let held: Int64
}

/// Counts every inbound session.
private enum HeldSessionCount: StoreQuery {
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
