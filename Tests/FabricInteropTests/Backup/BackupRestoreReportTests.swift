import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A full restore of 10,000 backed-up sessions, measured, not judged (the owner's account held 9,635): the restore job as
/// the app runs it (each chunk planned on a reader snapshot, decrypted off the writer, merged in one write of at most 250
/// copies), against a server whose backup answers the room's sessions at once, so the figures are this Mac's own work.
///
/// Two backups: every session created by a device the store lists (each copy is stored), and every session created by
/// a device it does not (each copy is held for its first message). For each it reports the restore's wall time, the
/// longest single write (the most any other write, a message being sent among them, waits behind the restore), how
/// late a main-actor tick every 4 ms ran while the restore went on (the window draws on the main actor; the restore
/// never runs there), and the store's growth on disk.
///
/// A report suite: it runs only in a report run (`FABRIC_REPORT=1`), never gates on a number, prints one line starting
/// `backup-restore:` per backup and writes its figures to `FABRIC_REPORT_DIR` when the run names one. It still fails when
/// a session is not stored or held.
@Suite(.serialized, .scratchDirectory, .reportRun)
struct BackupRestoreReportTests {
    /// Sessions in the backup.
    static let sessions = Int(ProcessInfo.processInfo.environment["FABRIC_RESTORE_SESSIONS"] ?? "") ?? 10_000

    @Test(arguments: [RestoreCreators.listedDevice, .unlistedDevices])
    func restoreOfTenThousandSessions(creators: RestoreCreators) async throws {
        // Arrange
        let key = try BackupPrivateKey.generate()
        let core = try await CoreDevice.create(sender: ToDeviceServer(), oneTimeKeys: 0)
        let own = try await core.keys()
        let made = try FabricBackedUpSessions.make(
            Self.sessions,
            senders: { _ in
                switch creators {
                case .listedDevice: return own
                case .unlistedDevices:
                    let secrets = try OlmAccountSecrets.generate()
                    return CoreKeys(curve25519: secrets.identityKey.publicKey, ed25519: secrets.signingKey.publicKey)
                }
            }, key: key)
        let room = try RoomId("!restore:fabric.test")
        let version = try BackupVersion("1")
        try await RestoreFixture.prepare(core, room: room, version: version, key: key)
        let server = CannedBackupServer(sessions: made.sessions)
        var kinds = IntentKindRegistry()
        try kinds.register(ReadBackupVersionKind(device: core.own, sender: server))
        let job = BackupRestoreJob(device: core.own, sender: server, decryption: core.ingest.decryption, creator: IntentCreator(kinds: kinds))
        let before = try Self.bytesOnDisk(core.writer.store.paths.directory)
        let ticks = MainActorTicks()
        await ticks.start()

        // Act
        let clock = ContinuousClock()
        let start = clock.now
        var writes: [Duration] = []
        var chunks = 0
        while case .chunk(let plan) = try await core.read({ snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }) {
            let output = try await job.compute(plan)
            let writeStart = clock.now
            _ = try await core.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
            writes.append(clock.now - writeStart)
            chunks += 1
        }
        let total = clock.now - start
        let lateness = await ticks.stop()
        let after = try Self.bytesOnDisk(core.writer.store.paths.directory)
        let summary = try await core.read { txn throws(StoreFailure) in try RestoreProgressStore.summary(version, in: txn) }
        let stored = try await FabricBackedUpSessions.heldFromBackup(made.ids, on: core)
        let held = try await core.read { txn throws(StoreFailure) in try txn.query(HeldCopyCount.all, NoBindings()).first ?? 0 }

        // Assert
        switch creators {
        case .listedDevice:
            #expect(stored == Self.sessions)
        case .unlistedDevices:
            #expect(held == Int64(Self.sessions))
        }
        #expect(summary.done == 1 && summary.pending == 0 && summary.failed == 0)
        let figures: [String: Any] = [
            "creators": creators.rawValue, "sessions": Self.sessions, "chunks": chunks, "total_ms": Self.milliseconds(total),
            "longest_write_ms": Self.milliseconds(writes.max() ?? .zero), "median_write_ms": Self.milliseconds(writes.sorted()[writes.count / 2]),
            "main_actor_ticks": lateness.count, "latest_main_actor_tick_ms": Self.milliseconds(lateness.max() ?? .zero),
            "store_bytes_before": before, "store_bytes_after": after, "store_growth_bytes": after - before, "stored": stored, "held": held,
        ]
        let line = try JSONSerialization.data(withJSONObject: figures, options: [.sortedKeys])
        print("backup-restore: \(String(decoding: line, as: UTF8.self))")
        let scenario = "e2ee.restore10000.\(creators.rawValue)"
        try ReportRun.record(try ReportFigure(scenario: "\(scenario).total", durations: [total]))
        try ReportRun.record(try ReportFigure(scenario: "\(scenario).write", durations: writes))
        try ReportRun.record(try ReportFigure(scenario: "\(scenario).mainActorLateness", durations: lateness))
        try ReportRun.record(try ReportFigure(scenario: "\(scenario).storeGrowth", unit: .bytes, samples: [after - before]))
    }

    /// The bytes of every file under `folder`.
    static func bytesOnDisk(_ folder: URL) throws -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in files {
            let values = try file.resourceValues(forKeys: keys)
            if values.isRegularFile == true {
                total += Int64(values.totalFileAllocatedSize ?? 0)
            }
        }
        return total
    }

    /// `duration` in whole milliseconds.
    static func milliseconds(_ duration: Duration) -> Int64 {
        duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000
    }
}

/// Which devices created the backed-up sessions.
enum RestoreCreators: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// This device, which the store lists: every copy is stored.
    case listedDevice
    /// A new device per session that the store does not list: every copy is held for its first message.
    case unlistedDevices

    /// The argument's name in test output.
    var testDescription: String { rawValue }
}

/// A main-actor task that wakes every 4 ms and records how late each wake was.
@MainActor
final class MainActorTicks {
    /// Each wake's lateness.
    private var lateness: [Duration] = []
    /// The ticking task.
    private var task: Task<Void, Never>?

    /// Starts ticking.
    func start() {
        task = Task { @MainActor in
            let clock = ContinuousClock()
            let interval = Duration.milliseconds(4)
            var deadline = clock.now + interval
            while !Task.isCancelled {
                try? await clock.sleep(until: deadline, tolerance: .zero)
                lateness.append(clock.now - deadline)
                deadline = clock.now + interval
            }
        }
    }

    /// Stops ticking and returns each wake's lateness.
    func stop() async -> [Duration] {
        task?.cancel()
        await task?.value
        return lateness
    }
}

/// Counts the held backup copies.
private enum HeldCopyCount: StoreQuery {
    /// All of them.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM backup_held_copy" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
