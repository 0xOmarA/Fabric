import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// `sync.repairRoom` against a scripted `/state` (DC 6.9): it never touches the timeline, refetches a missing
/// snapshot, leaves no spill file, restores state and quarantine, and stops after two unsuccessful repairs. The
/// scripted server is a weaker oracle; `RepairIntegrationTests` checks the restored state against tuwunel.
@Suite(.scratchDirectory)
struct RoomRepairTests {
    /// R3-INTEGRITY-02 (property): repairs run step by step with sync batches and `/context` islands committed
    /// between their steps; no repair step changes a timeline row, and the final order of every sequence equals
    /// the order the same batches and islands produce without any repair (weaker oracle: the merge itself is
    /// checked against the reference model by `MergePropertyTests`). Each of the twelve seeds is its own case with its
    /// own two stores.
    @Test(arguments: Array(UInt64(1)...12))
    func repairNeverMergesTimelineAtLiveEnd(seed: UInt64) async throws {
        // Arrange
        let run = { () async throws -> RepairPropertyOutcome in try await RepairProperty.run(seed: seed) }

        // Act
        let outcome = try await run()

        // Assert
        #expect(outcome.repairStepsThatChangedTimeline == 0)
        #expect(outcome.withRepair == outcome.withoutRepair)
        #expect(outcome.repairsCompleted >= 1)
        #expect(outcome.withRepair.main.contains { $0.event != nil })
    }

    /// R3-INTEGRITY-06: a spill file deleted between `fetchState` and `applyState` (an ownership acquisition
    /// empties `staging/spill/`) makes the repair fetch the snapshot again; the repair succeeds, its state is the
    /// snapshot's, and no spill file is left.
    @Test func missingSpillFileRefetchesSnapshotAndSucceededRepairLeavesNoSpillFile() async throws {
        // Arrange
        let room = try ServerRoom(tag: "sp", head: 11)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 30, name: "Spilled"))
        var driver = RepairDriver(fixture)

        // Act
        try await driver.advance()
        try await driver.advance()
        let spilledAfterFetch = FileManager.default.fileExists(atPath: driver.spillFile.path(percentEncoded: false))
        try FileManager.default.removeItem(at: driver.spillFile)
        try await driver.advance()
        let stepAfterMissing = driver.step
        try await driver.finish()
        let spillLeft = FileManager.default.fileExists(atPath: driver.spillFile.path(percentEncoded: false))
        let keys = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StateKeyCount.of, NoBindings()).first ?? 0 }

        // Assert
        #expect(spilledAfterFetch)
        #expect(stepAfterMissing == .fetchState)
        #expect(driver.state == .succeeded)
        #expect(await fixture.server.requests(.state).count == 2)
        #expect(!spillLeft)
        #expect(keys == 32)
    }

    /// DC 6.9: a quarantined room's repair replaces its state from the snapshot, replays nothing it does not
    /// hold, rebuilds, finds no anomaly, deletes the room's quarantine rows and leaves the room healthy, without
    /// a single timeline write.
    @Test func repairRestoresStateAndClearsQuarantine() async throws {
        // Arrange
        let room = try ServerRoom(tag: "rq", head: 11)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 3, name: "Restored"))
        let quarantine = QuarantineWrite(account: PaginationFixture.me, anomalies: fixture.anomalies)
        let delta = try QuarantineFixture.joinedDelta(room.room)
        _ = try await fixture.write { txn throws(StoreFailure) in
            try quarantine.write(
                QuarantinedDelta(
                    delta: delta, failure: .constraint(ConstraintName(kind: .storeInvariant, detail: "test hook")), raw: .plain(Array("{}".utf8)),
                    stream: QuarantineStreamEdges(since: try! SyncToken("t11"), nextBatch: try! SyncToken("t12"), epoch: 1),
                    batch: .incremental(.unobserved)), trace: .random(), in: &txn)
        }
        let before = try await TimelineRows.read(fixture)
        var driver = RepairDriver(fixture, reason: .quarantined)

        // Act
        try await driver.finish()
        let after = try await TimelineRows.read(fixture)
        let roomID = room.room
        let health = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
        let quarantined = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.quarantine(of: .room(roomID)) }
        let name = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StateEventQuery.ofType, "m.room.name").first }

        // Assert
        #expect(driver.state == .succeeded)
        #expect(before == after)
        #expect(health == .healthy)
        #expect(quarantined == .clear)
        #expect(name == "$rqname")
        #expect(driver.transactions.map(\.step) == [.capture, .fetchState, .applyState, .replay, .rebuild, .verify])
    }

    /// DC 18 "terminal intents block successors" (backbone 4.2): the first repair's `GET /state` is refused for good
    /// (403 `M_FORBIDDEN`), so it fails with that rejection and leaves the room degraded after one repair; the next
    /// report queues a new repair under the same key, which reads the snapshot, succeeds and leaves the room healthy
    /// with the snapshot's state. The server is asked for the state twice in all.
    @Test func refusedSnapshotFailsTheRepairAndTheNextReportQueuesOneThatRestoresTheState() async throws {
        // Arrange
        let room = try ServerRoom(tag: "rf", head: 11)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 3, name: "Restored"))
        await fixture.server.script(.state, .failure(.rejected(.forbidden, status: 403)))
        let anomalies = fixture.anomalies
        let roomID = room.room

        // Act
        let firstReport = try await fixture.write { txn throws(StoreFailure) in
            try anomalies.report(.userRequested, room: roomID, trace: .random(), in: &txn)
        }
        guard case .repairQueued(let firstRepair) = firstReport else {
            Issue.record("no repair queued: \(firstReport)")
            return
        }
        let first = try await fixture.run(firstRepair)
        let degraded = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
        let secondReport = try await fixture.write { txn throws(StoreFailure) in
            try anomalies.report(.userRequested, room: roomID, trace: .random(), in: &txn)
        }
        guard case .repairQueued(let secondRepair) = secondReport else {
            Issue.record("the failed repair blocked the next one: \(secondReport)")
            return
        }
        let second = try await fixture.run(secondRepair)
        let health = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
        let name = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(StateEventQuery.ofType, "m.room.name").first }
        let snapshotReads = await fixture.server.requests(.state).count

        // Assert
        #expect(first == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        guard case .degraded(let record) = degraded else {
            Issue.record("the failed repair left the room \(degraded)")
            return
        }
        #expect(record.repairs == 1)
        #expect(secondRepair != firstRepair)
        #expect(second == .succeeded)
        #expect(health == .healthy)
        #expect(name == "$rfname")
        #expect(snapshotReads == 2)
    }

    /// DC 6.9 "no repair loop": an anomaly no snapshot cures (a redacted `m.room.encryption`) degrades the room
    /// again after each repair; the repair it queued repairs once more after its first unsuccessful verify and
    /// ends after the second, after which the anomaly no longer queues an automatic repair, while the user's
    /// "Repair room" still does.
    @Test func secondUnsuccessfulRepairStopsAutomaticRepair() async throws {
        // Arrange
        let room = try ServerRoom(tag: "sl", head: 11)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 2))
        let roomID = room.room
        try await fixture.write { txn throws(StoreFailure) in
            try txn.execute(DowngradedEncryption.insert, roomID.rawValue, effect: .changes([.roomState: [.room(roomID)]]))
        }
        let anomalies = fixture.anomalies

        // Act
        var outcomes: [AnomalyOutcome] = []
        var repairs: [Int64] = []
        for _ in 0..<2 {
            let outcome = try await fixture.write { txn throws(StoreFailure) in
                try anomalies.report(.encryptionDowngrade, room: roomID, trace: .random(), in: &txn)
            }
            outcomes.append(outcome)
            if case .repairQueued(let intent) = outcome {
                _ = try await fixture.run(intent)
            }
            let health = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
            if case .degraded(let record) = health {
                repairs.append(record.repairs)
            }
        }
        let snapshotReads = await fixture.server.requests(.state).count
        let manual = try await fixture.write { txn throws(StoreFailure) in
            try anomalies.report(.userRequested, room: roomID, trace: .random(), in: &txn)
        }

        // Assert
        #expect(repairs == [2, 2])
        #expect(snapshotReads == 2)
        #expect(outcomes.first.map { if case .repairQueued = $0 { true } else { false } } == true)
        #expect(outcomes.last == .automaticRepairStopped)
        guard case .repairQueued = manual else {
            Issue.record("the user's repair was not queued: \(manual)")
            return
        }
    }

    /// DC 6.9: a room quarantined again between the repair's `fetchState` and its `verify` (the report finds the
    /// repair running and queues nothing, and its residue faulted into `quarantine_item`) is repaired once more by
    /// the same intent from `capture`, whose `replay` restores the new item; the room ends healthy with its
    /// quarantine rows deleted.
    @Test func quarantineDuringRepairIsRepairedAgainAndItsItemsReplayed() async throws {
        // Arrange
        let room = try ServerRoom(tag: "qa", head: 11)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 3, name: "Again"))
        let quarantine = QuarantineWrite(account: PaginationFixture.me, anomalies: fixture.anomalies)
        let delta = try QuarantineFixture.joinedDelta(room.room)
        let roomID = room.room
        let failure = StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "test hook"))
        let note: JSONValue = ["type": "org.fabric.test.note", "content": ["kept": true]]
        _ = try await fixture.write { txn throws(StoreFailure) in
            try quarantine.write(
                QuarantinedDelta(
                    delta: delta, failure: failure, raw: .plain(Array("{}".utf8)),
                    stream: QuarantineStreamEdges(since: try! SyncToken("t11"), nextBatch: try! SyncToken("t12"), epoch: 1),
                    batch: .incremental(.unobserved)), trace: .random(), in: &txn)
        }
        var driver = RepairDriver(fixture, reason: .quarantined)

        // Act
        try await driver.advance()
        try await driver.advance()
        let during = try await fixture.write { txn throws(StoreFailure) in
            let outcome = try quarantine.write(
                QuarantinedDelta(
                    delta: delta, failure: failure, raw: .plain(Array("{}".utf8)),
                    stream: QuarantineStreamEdges(since: try! SyncToken("t12"), nextBatch: try! SyncToken("t13"), epoch: 1),
                    batch: .incremental(.unobserved)), trace: .random(), in: &txn)
            try txn.upsertQuarantineItem(.room(roomID), key: QuarantineItemKey("accountData:org.fabric.test.note"), raw: .plain(note.encoded()))
            return outcome.repair
        }
        try await driver.finish()
        let health = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
        let quarantined = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.quarantine(of: .room(roomID)) }
        let items = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(QuarantineItemCount.all, NoBindings()).first }
        let replayed = try await fixture.read { snapshot throws(StoreFailure) in
            try snapshot.query(RoomAccountDataQuery.content, "org.fabric.test.note")
        }

        // Assert
        let pass: [RepairStep] = [.capture, .fetchState, .applyState, .replay, .rebuild, .verify]
        #expect(during == .repairRunning)
        #expect(driver.state == .succeeded)
        #expect(driver.transactions.map(\.step) == pass + pass)
        #expect(await fixture.server.requests(.state).count == 2)
        #expect(replayed == [#"{"kept":true}"#])
        #expect(health == .healthy)
        #expect(quarantined == .clear)
        #expect(items == 0)
    }
}

/// One run of the repair property.
struct RepairPropertyOutcome: Equatable {
    /// The final shape with repairs interleaved.
    let withRepair: TimelineShape
    /// The final shape of the same batches without repairs.
    let withoutRepair: TimelineShape
    /// Repair steps after which a timeline row differed from before the step.
    let repairStepsThatChangedTimeline: Int
    /// Repairs that ran to their end.
    let repairsCompleted: Int
}

/// The repair property: random batches and islands, the same on two stores, with repair steps between them on
/// one.
enum RepairProperty {
    /// One seed's run.
    static func run(seed: UInt64) async throws -> RepairPropertyOutcome {
        var random = SplitMix64(seed: seed)
        var room = try ServerRoom(tag: "pr\(seed)", head: 1)
        let repaired = try await PaginationFixture.make(room)
        let plain = try await PaginationFixture.make(room)
        await repaired.server.setState(ScriptedState.room(room, members: 5, name: "Property"))
        try await repaired.createRoom()
        try await plain.createRoom()
        var since: Int?
        var driver = RepairDriver(repaired)
        var changed = 0
        var completed = 0
        for _ in 0..<40 {
            switch random.below(3) {
            case 0:
                room.head += 1 + random.below(12)
                let response = try room.sync(since: since, limit: 5 + random.below(10), epoch: 1)
                since = response.nextBatch
                try await repaired.applySync(response)
                try await plain.applySync(response)
            case 1 where room.head > 2:
                let context = try room.context(around: random.below(room.head), before: 1 + random.below(4), after: 1 + random.below(4))
                for fixture in [repaired, plain] {
                    _ = try await fixture.write { txn throws(StoreFailure) in try TimelineFixture.applyContext(context, &txn) }
                }
            default:
                let before = try await TimelineRows.read(repaired)
                try await driver.advance()
                if try await TimelineRows.read(repaired) != before {
                    changed += 1
                }
                if driver.state != .running {
                    completed += 1
                    driver = RepairDriver(repaired)
                }
            }
        }
        while driver.state == .running {
            try await driver.advance()
        }
        completed += 1
        return RepairPropertyOutcome(
            withRepair: try await repaired.shape().shape, withoutRepair: try await plain.shape().shape, repairStepsThatChangedTimeline: changed,
            repairsCompleted: completed)
    }
}

/// Every timeline row of a store, for comparing before and after a step.
enum TimelineRows {
    /// The rows of `timeline_item` and `timeline_gap`, as text.
    static func read(_ fixture: PaginationFixture) async throws -> [String] {
        try await fixture.read { snapshot throws(StoreFailure) in
            try snapshot.query(TimelineRowsQuery.items, NoBindings()) + snapshot.query(TimelineRowsQuery.gaps, NoBindings())
        }
    }
}

/// Reads timeline rows as text.
enum TimelineRowsQuery: StoreQuery {
    /// `timeline_item`.
    case items
    /// `timeline_gap`.
    case gaps

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row as text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .items:
            """
            SELECT sequence_id || '|' || hex(order_key) || '|' || kind || '|' || ifnull(event_nid, '') || '|' || ifnull(gap_id, '')
              || '|' || ifnull(boundary, '') FROM timeline_item ORDER BY sequence_id, order_key
            """
        case .gaps:
            """
            SELECT gap_id || '|' || sequence_id || '|' || ifnull(backward_token, '') || '|' || ifnull(forward_token, '') || '|' || cause
              || '|' || fill FROM timeline_gap ORDER BY gap_id
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts state keys.
enum StateKeyCount: StoreQuery {
    /// Every key.
    case of

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM room_state" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The event ID behind a state type's empty key.
enum StateEventQuery: StoreQuery {
    /// By type.
    case ofType

    /// The type.
    typealias Bindings = String
    /// The event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT r.event_id FROM room_state s JOIN event_ref r ON r.event_nid = s.event_nid WHERE s.type = ?1 AND s.state_key = ''"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records an encrypted room whose encryption state went missing (a redacted `m.room.encryption`).
enum DowngradedEncryption: StoreStatement {
    /// The insert.
    case insert

    /// The room ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_encryption (room_nid, state, confirmed_by, confirmed_commit, algorithm, settings_event_nid, downgrade)
        VALUES ((SELECT room_nid FROM room_ref WHERE room_id = ?1), 2, 5, 1, 'm.megolm.v1.aes-sha2', 1, 2)
        ON CONFLICT (room_nid) DO UPDATE SET
          state = excluded.state, confirmed_by = excluded.confirmed_by, confirmed_commit = excluded.confirmed_commit,
          algorithm = excluded.algorithm, settings_event_nid = excluded.settings_event_nid, downgrade = excluded.downgrade
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads a room account-data document as text.
enum RoomAccountDataQuery: StoreQuery {
    /// By type.
    case content

    /// The type.
    typealias Bindings = String
    /// The content.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT CAST(content AS TEXT) FROM account_data WHERE scope = 2 AND type = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts `quarantine_item` rows.
enum QuarantineItemCount: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM quarantine_item" }
    /// `core`.
    var module: SchemaModuleID { .core }
}
