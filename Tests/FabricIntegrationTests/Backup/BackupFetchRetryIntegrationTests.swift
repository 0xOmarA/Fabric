import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The retry of the on-demand backup fetch against tuwunel and vodozemac (EI 1.27 "On-demand fetch",
/// `BackupFetchRetries`): a session the backup held no key for when its message asked is asked again one step later, or
/// at once when a version read shows the backup's keys changed, and its key is then stored from the backup. The timer
/// runs over the device's own store and clock; tuwunel answers every fetch.
@Suite(.serialized, .scratchDirectory)
struct BackupFetchRetryIntegrationTests {
    /// A message waits for a session; its fetch finds nothing (404), and the key reaches the backup right after. The timer
    /// asks nothing for 59 seconds and asks once at 60; that fetch stores the session from the backup.
    @Test func aSessionTheBackupHeldNoKeyForIsAskedAgainOneStepLater() async throws {
        try await BackupScenario.with { scenario in
            // Arrange
            let fixture = try await RetryFixture.make(scenario)
            let timer = await RetryTimer.start(on: scenario.device)
            try await fixture.waitAndMiss()
            try await fixture.upload()

            // Act
            await scenario.device.time.advance(by: .seconds(59))
            try await scenario.device.settle()
            let before = try await DeviceRows.provenances(of: [fixture.session.sessionId], on: scenario.device)
            let asksBefore = timer.asks
            await scenario.device.time.advance(by: .seconds(1))
            try await scenario.device.settle()
            let after = try await DeviceRows.provenances(of: [fixture.session.sessionId], on: scenario.device)
            await timer.stop()

            // Assert
            #expect(before.isEmpty)
            #expect(asksBefore.isEmpty)
            #expect(timer.asks == [[fixture.session.sessionId]])
            #expect(after == [.backup])
        }
    }

    /// After the miss, a version read that answers the same etag and count asks nothing; once the key is in the backup, a
    /// version read answers another count and etag, and the timer asks for the session at once, with no time passing.
    @Test func aChangedBackupAsksForTheMissingSessionAtOnce() async throws {
        try await BackupScenario.with { scenario in
            // Arrange
            let fixture = try await RetryFixture.make(scenario)
            let timer = await RetryTimer.start(on: scenario.device)
            try await fixture.waitAndMiss()
            try await scenario.readVersion()
            await scenario.device.time.settle()
            let asksUnchanged = timer.asks
            try await fixture.upload()

            // Act
            try await scenario.readVersion()
            await scenario.device.time.settle()
            try await scenario.device.settle()
            let stored = try await DeviceRows.provenances(of: [fixture.session.sessionId], on: scenario.device)
            await timer.stop()

            // Assert
            #expect(asksUnchanged.isEmpty)
            #expect(timer.asks == [[fixture.session.sessionId]])
            #expect(stored == [.backup])
        }
    }
}

/// Bob's session that a message of Alice's device waits for, made by vodozemac and not yet in the backup, with the
/// backup's version read and its key held.
private struct RetryFixture: Sendable {
    /// The scenario.
    let scenario: BackupScenario
    /// The session, not uploaded yet.
    let session: ExportedVodozemacSession
    /// Its sealed backup entry.
    let entry: JSONValue
    /// The room it is filed under.
    let room: RoomId
    /// The backup version.
    let version: String

    /// Tracks Bob, creates a backup version, has the device read it and hold its key, and makes Bob's session.
    static func make(_ scenario: BackupScenario) async throws -> RetryFixture {
        let bob = try await scenario.register("bob")
        let nio = try await scenario.nio(bob)
        try await nio.syncOnce()
        await nio.stop()
        try await scenario.device.track([bob.userID])
        let bobKeys = try #require(try await DeviceRows.keys(of: bob.userID, device: bob.deviceID, on: scenario.device))
        let key = try BackupPrivateKey.generate()
        let version = try await scenario.createVersion(for: key, as: scenario.alice)
        try await scenario.readVersion()
        _ = try await scenario.adopt(key)
        let (session, entry) = try await VodozemacPeer.with { oracle in
            let session = try await oracle.exportedSession()
            let plaintext: JSONValue = [
                "algorithm": "m.megolm.v1.aes-sha2", "sender_key": .string(bobKeys.curve25519.base64),
                "sender_claimed_keys": ["ed25519": .string(bobKeys.ed25519.base64)], "session_key": .string(session.exported),
                "forwarding_curve25519_key_chain": [],
            ]
            let entry: JSONValue = [
                "first_message_index": 0, "forwarded_count": 0, "is_verified": false,
                "session_data": try await oracle.encrypt(plaintext.encoded(), for: key.publicKey),
            ]
            return (session, entry)
        }
        return RetryFixture(scenario: scenario, session: session, entry: entry, room: try RoomId("!retry:example.org"), version: version)
    }

    /// Records a message of Bob's undecryptable for the session, as the decryption service does, starts its fetch as the
    /// decryption does, and settles the fetch, which finds nothing.
    func waitAndMiss() async throws {
        let session = try FabricCore.MegolmSessionId(self.session.sessionId)
        let room = self.room
        let eventId = try EventId("$waiting:example.org")
        let fetches = BackupFetches(creator: scenario.device.creator)
        let started = try await scenario.device.store.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let event = try txn.intern(eventId, receivedIn: roomNid)
            try txn.execute(WaitingInsert.insert, Parameters(event.nid, roomNid, session.rawValue), effect: .changes([.decryption: [.account]]))
            return try fetches.ensureOnce(session, room: room, in: &txn)
        }
        try #require(started)
        try await scenario.device.settle()
        await scenario.device.time.settle()
    }

    /// Uploads the session to the backup, as Bob's device would a moment after it sent.
    func upload() async throws {
        let body: JSONValue = ["rooms": [JSONKey(room.rawValue): ["sessions": [JSONKey(session.sessionId): entry]]]]
        let path = "/_matrix/client/v3/room_keys/keys"
        _ = try await scenario.server.request(
            RawAdminRequest(method: .put, path: path, query: ["version": version], body: body), as: scenario.alice
        ).requiring(status: 200..<300, path: path)
    }
}

/// The retry timer over a device's store and clock, with the sessions of each ask.
private final class RetryTimer: Sendable {
    /// The task running it.
    private let task: Mutex<Task<Void, Never>?> = Mutex(nil)
    /// Each ask's sessions, in order.
    private let recorded = Mutex<[[String]]>([])

    /// Each ask's sessions so far.
    var asks: [[String]] { recorded.withLock { $0 } }

    /// Starts the timer on `device` as a tracked task and settles until it parked after its first pass, which finds
    /// nothing waiting: the lease has started before any message waits.
    static func start(on device: BackupDevice) async -> RetryTimer {
        let timer = RetryTimer()
        let retries = BackupFetchRetries(
            creator: device.creator, writer: device.store.writer, readers: device.store.readers, feed: device.store.feed,
            time: device.time.timeSource, observer: { sessions in timer.recorded.withLock { $0.append(sessions.map(\.rawValue)) } })
        let running = device.time.activity.root("test.backupFetchRetries") { () async -> Void in try? await retries.run() }
        timer.task.withLock { $0 = running }
        await device.time.settle()
        return timer
    }

    /// Stops the timer and waits for it.
    func stop() async {
        let running = task.withLock { $0 }
        running?.cancel()
        await running?.value
    }
}

/// Inserts an undecryptable row for a session, reason 1 (`keyNotYetReceived`), background priority, as the decryption
/// service records one.
private enum WaitingInsert: StoreStatement {
    /// The insert.
    case insert

    /// Event, room, session.
    typealias Bindings = Parameters<EventNid, RoomNid, String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO undecryptable (event_nid, room_nid, session_id, sender_nid, reason, reason_detail, priority, first_seq)
        VALUES (?1, ?2, ?3, 1, 1, NULL, 4, 1)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
