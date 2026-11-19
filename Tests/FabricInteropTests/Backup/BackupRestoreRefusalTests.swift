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

/// A room fetch of the full restore that the server refuses (EI 1.27; the audit's C-7): only `M_FORBIDDEN` marks the
/// room's restore failed for good; any other refusal fails the chunk, the room stays pending, and the drain fetches it
/// again after its pause. Before, any refusal marked the room failed, so its messages kept waiting for a backup that
/// was never asked again.
@Suite(.scratchDirectory, .serialized)
struct BackupRestoreRefusalTests {
    /// The server forbids the room's fetch: the room's restore is failed.
    @Test func aForbiddenRoomFetchFailsTheRoom() async throws {
        // Arrange
        let setUp = try await Self.restore(refusing: .rejected(.forbidden, status: 403))

        // Act
        let seeded = try await setUp.chunks.run(.commits)
        let fetched = try await setUp.chunks.run(.commits)
        let summary = try await setUp.summary()

        // Assert
        #expect(seeded == .committed(.progressed(processed: 0)))
        #expect(fetched == .committed(.progressed(processed: 0)))
        #expect(summary == RestoreSummary(pending: 0, done: 0, failed: 1, imported: 0, rejected: 0))
    }

    /// The server refuses the room's fetch in another way: the chunk fails and the room stays pending, to be fetched again.
    @Test func anotherRefusalLeavesTheRoomPending() async throws {
        // Arrange
        let setUp = try await Self.restore(refusing: .rejected(.unrecognized, status: 400))

        // Act
        _ = try await setUp.chunks.run(.commits)
        var failed = false
        do {
            _ = try await setUp.chunks.run(.commits)
        } catch is JobFailure {
            failed = true
        }
        let summary = try await setUp.summary()

        // Assert
        #expect(failed)
        #expect(summary == RestoreSummary(pending: 1, done: 0, failed: 0, imported: 0, rejected: 0))
    }

    /// A device with a backup version and its key, one room, and a server whose room fetch fails with `failure`.
    static func restore(refusing failure: NetworkFailure) async throws -> RefusedRestore {
        let key = try BackupPrivateKey.generate()
        let core = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 0)
        let version = try BackupVersion("1")
        try await RestoreFixture.prepare(core, room: try RoomId("!refused:fabric.test"), version: version, key: key)
        var kinds = IntentKindRegistry()
        let server = RefusingRoomFetch(failure: failure)
        try kinds.register(ReadBackupVersionKind(device: core.own, sender: server))
        let job = BackupRestoreJob(device: core.own, sender: server, decryption: core.ingest.decryption, creator: IntentCreator(kinds: kinds))
        return RefusedRestore(core: core, version: version, chunks: ManualRestoreChunks(job: job, core: core))
    }
}

/// The device, the version and the chunk runner of one refusal test.
struct RefusedRestore {
    /// The device.
    let core: CoreDevice
    /// The version.
    let version: BackupVersion
    /// Runs the restore's chunks.
    let chunks: ManualRestoreChunks

    /// The restore's totals now.
    func summary() async throws -> RestoreSummary {
        let version = version
        return try await core.read { txn throws(StoreFailure) in try RestoreProgressStore.summary(version, in: txn) }
    }
}

/// A server whose room fetch fails with `failure`; anything else is not found.
struct RefusingRoomFetch: RequestSender {
    /// The failure.
    let failure: NetworkFailure

    /// Fails the room fetch.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        guard E.operation == .getRoomKeysByRoomId else {
            throw .rejected(.notFound, status: 404)
        }
        throw failure
    }

    /// Reads go through `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
