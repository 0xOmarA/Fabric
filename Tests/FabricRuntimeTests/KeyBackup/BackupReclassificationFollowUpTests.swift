import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Every event awaiting the backup is classified again once the backup's answer is known (EI 1.20, 1.27; the audit's
/// B-5): a call takes a hundred, and the restore job's chunks take the rest, a hundred at a time, from where the last one
/// stopped. Before, only the first hundred of a room or a session were taken, and the rest said "Restoring from backup"
/// for good and were never asked of other devices. Each test has 150 messages of one session of Bob's that arrived while
/// the room's restore was pending, so they wait for the backup; the backup holds no copy of the session.
@Suite(.scratchDirectory)
struct BackupReclassificationFollowUpTests {
    /// The messages waiting: more than one call takes.
    static let waiting = 150

    /// The room's restore finishes without the session, and the session was already asked of this backup version: the
    /// restore job's next chunk takes the fifty the first call left, and every message waits for its key from Bob's
    /// devices instead.
    @Test func everyMessageOfARoomIsClassifiedAgainOnceItsRestoreFinished() async throws {
        // Arrange
        let setUp = try await Self.waitingMessages(askedBefore: true)
        let unit = setUp.unit
        let room = unit.room
        let version = setUp.version
        let decryption = unit.decryption

        // Act
        try await unit.write { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try RestoreProgressStore.markRestored(nid, version: version, imported: 0, rejected: 0, in: &txn)
            try BackupReclassification.backupSettled(room: nid, decryption: decryption, in: &txn)
        }
        let chunks = try await Self.drain(on: unit)
        let after = try await Self.reasons(of: setUp.events, on: unit)

        // Assert
        #expect(setUp.before == [.awaitingBackup: Self.waiting])
        #expect(after == [.keyNotYetReceived: Self.waiting])
        #expect(chunks == 1)
    }

    /// The room's restore finished, and the on-demand fetch of the session answers that the backup holds no copy: the
    /// restore job's next chunk takes the fifty the fetch's own call left.
    @Test func everyMessageOfASessionIsClassifiedAgainOnceItsFetchFindsNoCopy() async throws {
        // Arrange
        let setUp = try await Self.waitingMessages(askedBefore: true)
        let unit = setUp.unit
        let room = unit.room
        let version = setUp.version
        try await unit.write { txn throws(StoreFailure) in
            try RestoreProgressStore.markRestored(try txn.intern(room), version: version, imported: 0, rejected: 0, in: &txn)
        }
        let kind = BackupFetchKind(device: unit.unit.own, sender: UnreachableServer(), decryption: unit.decryption, creator: IntentCreator(kinds: unit.unit.kinds))
        let payload = BackupFetchPayload(session: setUp.session, room: room, version: version, stage: .answered(.notInBackup))

        // Act
        _ = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.settle, payload, in: &txn) }
        let chunks = try await Self.drain(on: unit)
        let after = try await Self.reasons(of: setUp.events, on: unit)

        // Assert
        #expect(setUp.before == [.awaitingBackup: Self.waiting])
        #expect(after == [.keyNotYetReceived: Self.waiting])
        #expect(chunks == 1)
    }

    /// The room's restore finishes without the session, which was never asked of this backup version: the first message
    /// classified again starts the on-demand fetch, so every message waits for the backup again, as it should. The
    /// follow-up takes the fifty after the first hundred once and ends; it never takes the first hundred again, which
    /// would keep the restore job busy for as long as the fetch is out.
    @Test func messagesWaitingAgainForTheirFetchAreTakenOnce() async throws {
        // Arrange
        let setUp = try await Self.waitingMessages(askedBefore: false)
        let unit = setUp.unit
        let room = unit.room
        let version = setUp.version
        let decryption = unit.decryption

        // Act
        try await unit.write { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try RestoreProgressStore.markRestored(nid, version: version, imported: 0, rejected: 0, in: &txn)
            try BackupReclassification.backupSettled(room: nid, decryption: decryption, in: &txn)
        }
        let chunks = try await Self.drain(on: unit)
        let after = try await Self.reasons(of: setUp.events, on: unit)
        let fetches = try await unit.unit.intents(of: BackupFetchKind.id)

        // Assert
        #expect(after == [.awaitingBackup: Self.waiting])
        #expect(fetches == 1)
        #expect(chunks == 1)
    }

    /// A unit store with a backup whose restore is pending for the room, and `waiting` messages of one session of Bob's
    /// decrypted there, so they wait for the backup; with `askedBefore`, the session was already asked of this version.
    static func waitingMessages(askedBefore: Bool) async throws -> WaitingMessages {
        let unit = try await DecryptionUnit.make(backup: true)
        let backup = try await UnitBackup.make(on: unit)
        let bob = try UserId("@bob:fabric.test")
        let initial = try Megolm.newOutbound()
        var outbound = initial
        let session = try MegolmSessionIdText.of(initial)
        let events = try await unit.events((0..<Self.waiting).map { "$waiting\($0):fabric.test" }, from: bob, session: &outbound)
        let version = backup.version
        try await unit.write { txn throws(StoreFailure) in
            try RestoreProgressStore.seed(version, in: &txn)
            if askedBefore {
                try txn.execute(AskedRow.insert, Parameters(session.rawValue, version.rawValue), effect: .bookkeeping)
            }
        }
        _ = try await unit.decrypt(events)
        return WaitingMessages(
            unit: unit, version: version, session: session, events: events, before: try await reasons(of: events, on: unit))
    }

    /// How many of `events` show each reason; a decrypted event counts as none.
    static func reasons(of events: [EncryptedEventRef], on unit: DecryptionUnit) async throws -> [UndecryptableReason: Int] {
        var counts: [UndecryptableReason: Int] = [:]
        for event in events {
            if let reason = try await unit.reason(of: event) {
                counts[reason, default: 0] += 1
            }
        }
        return counts
    }

    /// Runs the restore job's chunks as `JobBox` does (prepare on a snapshot, compute, commit in one write) until it has
    /// nothing to do, at most ten; returns how many ran.
    static func drain(on unit: DecryptionUnit) async throws -> Int {
        let job = BackupRestoreJob(device: unit.unit.own, sender: UnreachableServer(), decryption: unit.decryption, creator: unit.creator)
        var chunks = 0
        while chunks < 10 {
            let planning = try await unit.read { snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }
            guard case .chunk(let plan) = planning else {
                return chunks
            }
            let output = try await job.compute(plan)
            _ = try await unit.write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
            chunks += 1
        }
        return chunks
    }
}

/// The messages of one test, waiting for the backup.
struct WaitingMessages {
    /// The unit store.
    let unit: DecryptionUnit
    /// The backup version.
    let version: BackupVersion
    /// Bob's session.
    let session: FabricCore.MegolmSessionId
    /// The messages.
    let events: [EncryptedEventRef]
    /// What they showed before the backup's answer.
    let before: [UndecryptableReason: Int]
}

/// Records that a session was asked of a backup version (`backup_fetch_asked`), as an earlier on-demand fetch leaves it.
private enum AskedRow: StoreStatement {
    /// The row.
    case insert

    /// The session and the version.
    typealias Bindings = Parameters<String, String>

    /// The SQL.
    var sql: StaticString { "INSERT INTO backup_fetch_asked (session_id, version) VALUES (?1, ?2)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
