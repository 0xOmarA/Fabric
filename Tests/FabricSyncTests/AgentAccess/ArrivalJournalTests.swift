import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// The arrival journal's store rules (agent access 8.2, CR-W12-53 (1), (5)): its bounds, its to-device source as EI's
/// ingest feeds it, and compaction's deletion of the rows of evicted events. The ledger's writes are
/// `ArrivalJournalLedgerTests`' (FabricNotifyTests).
@Suite(.scratchDirectory)
struct ArrivalJournalTests {
    /// 25,000 arrivals in one store: the prune at every 512th sequence keeps the newest 19,489, so the journal peaks at
    /// 20,000 rows right before a prune (at sequence 24,575) and never holds more; after the last prune (at 24,576) 424
    /// more arrive, leaving 19,913 rows from sequence 5,088, which the epoch's oldest sequence names.
    @Test func arrivalJournalKeepsAtMostTwentyThousandRows() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let journal = ArrivalJournal(recording: ArrivalRecording(.recording), clock: SettableServerClock(milliseconds: 1_000))
        let room = SendHarness.room

        // Act
        let peak = try await harness.write { txn throws(StoreFailure) -> Int64 in
            let nid = try txn.intern(room)
            var peak: Int64 = 0
            for index in 1...25_000 {
                try journal.recordGap(room: nid, in: &txn)
                if index == 24_575 {
                    peak = try txn.query(ArrivalCountProbe.rows, NoBindings()).first ?? 0
                }
            }
            return peak
        }
        let state = try await harness.read { snapshot throws(StoreFailure) in
            (count: try ArrivalJournalRead.count(in: snapshot), epoch: try ArrivalJournalRead.epoch(in: snapshot))
        }

        // Assert
        #expect(peak == ArrivalJournal.rowBound)
        #expect(state.count == 19_913)
        guard case .open(_, let oldest) = state.epoch else {
            Issue.record("the journal has no epoch")
            return
        }
        #expect(oldest == 5_088)
    }

    /// Rows older than the newest by more than 14 days of the homeserver's time are pruned at the next 512th sequence;
    /// rows within 14 days stay.
    @Test func arrivalJournalKeepsFourteenDays() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let clock = SettableServerClock(milliseconds: 1_000)
        let journal = ArrivalJournal(recording: ArrivalRecording(.recording), clock: clock)
        let room = SendHarness.room

        // Act
        let count = try await harness.write { txn throws(StoreFailure) -> Int64 in
            let nid = try txn.intern(room)
            for index in 0..<512 {
                if index == 100 {
                    clock.set(1_000 + ArrivalJournal.ageBound - 1)
                }
                if index == 200 {
                    clock.set(1_000 + ArrivalJournal.ageBound + 1)
                }
                try journal.recordGap(room: nid, in: &txn)
            }
            return try txn.query(ArrivalCountProbe.rows, NoBindings()).first ?? 0
        }

        // Assert
        #expect(count == 412)
    }

    /// EI's to-device ingest records every type outside its key-material list, type and sender only, and only while
    /// the account has a grant: a plaintext verification request is recorded without `encrypted`; a key request, a
    /// withheld notice and plaintext key material are never recorded; an event that came over Olm is `encrypted`.
    @Test func toDeviceArrivalsSkipKeyMaterialAndFlagEncryption() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let recording = ArrivalRecording(.recording)
        let journal = ArrivalJournal(recording: recording, clock: SettableServerClock(milliseconds: 1_000))
        let own = OwnDevice(user: SendHarness.me, device: try DeviceId("SENDDEVICE"), account: harness.schema.store.account)
        let ingest = CryptoIngest(
            device: own, creator: IntentCreator(kinds: harness.kinds), sources: .detached, consumers: [], keyBackup: .ignored, arrivals: journal)
        let bob = try UserId("@bob:example.org")
        let events: [JSONValue] = [
            ["sender": bob.jsonValue(), "type": "m.key.verification.request", "content": ["from_device": "BOB", "methods": ["m.sas.v1"], "transaction_id": "t1", "timestamp": 1]],
            ["sender": SendHarness.me.jsonValue(), "type": "m.room_key_request", "content": ["action": "request_cancellation", "requesting_device_id": "OTHER", "request_id": "r1"]],
            ["sender": bob.jsonValue(), "type": "m.room_key.withheld", "content": ["algorithm": "m.megolm.v1.aes-sha2", "code": "m.unverified", "sender_key": "k"]],
            ["sender": bob.jsonValue(), "type": "m.room_key", "content": ["algorithm": "m.megolm.v1.aes-sha2"]],
            ["sender": bob.jsonValue(), "type": "m.secret.request", "content": ["action": "request", "name": "m.megolm_backup.v1", "requesting_device_id": "B", "request_id": "s"]],
        ]
        let batch = try events.map { Decoded<ToDeviceEvent>.decode(from: try JSONDocument.parse($0.encoded()).root) }
        let context = IngestContext(
            continuity: .incremental(since: try SyncToken("s1")), nextBatch: try SyncToken("s2"), issuedAtCommit: try CommitSeq(0),
            serverTime: .known(ServerInstant(milliseconds: 1_760_000_000_000)), toDeviceCount: batch.count)
        try await harness.createOlmAccount()
        let evidence = SenderEvidence.pendingDevice(curve25519: try Curve25519PrivateKey.generate().publicKey, claimedEd25519: try Ed25519PrivateKey.generate().publicKey)

        // Act
        _ = try await harness.write { txn throws(StoreFailure) in try ingest.applyToDevice(batch, context: context, in: &txn) }
        try await harness.write { txn throws(StoreFailure) in
            try journal.record(type: "m.key.verification.start", sender: bob, encryption: ToDeviceArrivalChannel(.olm(evidence)), in: &txn)
        }
        recording.set(.off)
        _ = try await harness.write { txn throws(StoreFailure) in try ingest.applyToDevice(batch, context: context, in: &txn) }
        let rows = try await harness.read { snapshot throws(StoreFailure) in try ArrivalJournalRead.rows(after: 0, upTo: Int64.max, limit: 100, in: snapshot) }

        // Assert
        #expect(rows.map(\.source) == [.toDevice, .toDevice])
        #expect(rows.map(\.type) == ["m.key.verification.request", "m.key.verification.start"])
        #expect(rows.map(\.sender) == [bob, bob])
        #expect(rows.map { $0.flags.contains(.encrypted) } == [false, true])
        #expect(ToDeviceKeyMaterial.covers("m.secret.send"))
    }

    /// Compaction deletes an evicted event's journal rows (its settle row included) in its own chunk, so no journal
    /// row keeps the event's `event_ref` row alive; another event's rows stay.
    @Test func compactionDeletesTheJournalRowsOfEvictedEvents() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let room = SendHarness.room
        try await AgentReadModelTests.place(room, [UnreadEvent.message("$evicted"), UnreadEvent.message("$kept")], in: harness)
        let journal = ArrivalJournal(recording: ArrivalRecording(.recording), clock: SettableServerClock(milliseconds: 1_000))
        let evicted = try await harness.write { txn throws(StoreFailure) -> EventNid in
            let roomNid = try txn.intern(room)
            var nids: [EventNid] = []
            for id in ["$evicted", "$kept"] {
                guard case .interned(let reference) = try txn.lookup(try! EventId(id)) else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "placed event not interned"))
                }
                nids.append(reference.nid)
                try journal.recordPlaced(
                    ArrivalPlacement(
                        room: roomNid, event: reference.nid, type: "m.room.message", sender: try txn.intern(UnreadFixture.alice), stateKey: nil,
                        ownMembership: false, flags: ArrivalFlags([.decryptionPending]), mention: .decided(false), serverTimestamp: nil),
                    in: &txn)
            }
            try journal.recordSettle(of: nids[0], mention: .decided(false), in: &txn)
            return nids[0]
        }

        // Act
        let report = try await harness.write { txn throws(StoreFailure) in
            try EventPurge(room: room, roomNid: try txn.intern(room), cause: .forgottenRoom, participants: []).delete([evicted], in: &txn)
        }
        let after = try await harness.read { snapshot throws(StoreFailure) in
            (rows: try ArrivalJournalRead.rows(after: 0, upTo: Int64.max, limit: 100, in: snapshot), interned: try snapshot.lookup(try! EventId("$evicted")))
        }

        // Assert
        #expect(report.deleted == [evicted])
        #expect(after.rows.compactMap(\.event) == [try EventId("$kept")])
        guard case .notInterned = after.interned else {
            Issue.record("a journal row kept the evicted event's event_ref row")
            return
        }
    }
}

/// A homeserver clock the test sets.
final class SettableServerClock: HomeserverClock {
    /// The time.
    private let milliseconds: Mutex<Int64>

    /// A clock at `milliseconds`.
    init(milliseconds: Int64) {
        self.milliseconds = Mutex(milliseconds)
    }

    /// Moves the clock to `milliseconds`.
    func set(_ new: Int64) {
        milliseconds.withLock { $0 = new }
    }

    /// The time set.
    func now() -> Knowledge<ServerInstant> {
        .known(ServerInstant(milliseconds: milliseconds.withLock { $0 }))
    }
}

/// The journal's row count inside a write.
enum ArrivalCountProbe: StoreQuery {
    /// Every row.
    case rows

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM access_arrival" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
