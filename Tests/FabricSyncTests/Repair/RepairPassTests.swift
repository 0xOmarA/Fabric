import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// DC 6.9's count of unsuccessful repairs: only consecutive repairs that ended with the same anomaly stop
/// automatic repair, the way `RoomAnomalies.report` restarts the count for a new reason. The scripted `/state`
/// is a weaker oracle; `RepairIntegrationTests` checks the restored state against tuwunel.
@Suite(.serialized, .scratchDirectory)
struct RepairPassTests {
    /// A first pass that ends `degraded(quarantined)` (the room was quarantined again while it ran) and a second
    /// pass that finds an encryption downgrade record the downgrade with one repair, not two: its next report
    /// still queues a repair, and only after that repair also ends with the downgrade does the following report
    /// stop automatic repair.
    @Test func anomalyChangedBetweenPassesCountsOneRepairAndQueuesTheNext() async throws {
        // Arrange
        let room = try ServerRoom(tag: "ac", head: 11)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 20, epoch: 1))
        await fixture.server.setState(ScriptedState.room(room, members: 3, name: "Changed"))
        let quarantine = QuarantineWrite(account: PaginationFixture.me, anomalies: fixture.anomalies)
        let delta = try QuarantineFixture.joinedDelta(room.room)
        let roomID = room.room
        let anomalies = fixture.anomalies
        let failure = StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "test hook"))
        let edges = [try SyncToken("t11"), try SyncToken("t12"), try SyncToken("t13")]
        _ = try await fixture.write { txn throws(StoreFailure) in
            try quarantine.write(
                QuarantinedDelta(
                    delta: delta, failure: failure, raw: .plain(Array("{}".utf8)),
                    stream: QuarantineStreamEdges(since: edges[0], nextBatch: edges[1], epoch: 1), batch: .incremental(.unobserved)),
                trace: .random(), in: &txn)
        }
        var driver = RepairDriver(fixture, reason: .quarantined)

        // Act
        try await driver.advance()
        try await driver.advance()
        _ = try await fixture.write { txn throws(StoreFailure) in
            try quarantine.write(
                QuarantinedDelta(
                    delta: delta, failure: failure, raw: .plain(Array("{}".utf8)),
                    stream: QuarantineStreamEdges(since: edges[1], nextBatch: edges[2], epoch: 1), batch: .incremental(.unobserved)),
                trace: .random(), in: &txn)
        }
        while driver.transactions.filter({ $0.step == .capture }).count < 2 {
            try await driver.advance()
        }
        let firstPass = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
        try await fixture.write { txn throws(StoreFailure) in
            try txn.execute(DowngradedEncryption.insert, roomID.rawValue, effect: .changes([.roomState: [.room(roomID)]]))
        }
        try await driver.finish()
        let secondPass = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
        let next = try await fixture.write { txn throws(StoreFailure) in
            try anomalies.report(.encryptionDowngrade, room: roomID, trace: .random(), in: &txn)
        }
        if case .repairQueued(let intent) = next {
            _ = try await fixture.run(intent)
        }
        let afterNext = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
        let last = try await fixture.write { txn throws(StoreFailure) in
            try anomalies.report(.encryptionDowngrade, room: roomID, trace: .random(), in: &txn)
        }

        // Assert
        #expect(driver.state == .succeeded)
        #expect(RepairHealthSummary(firstPass) == RepairHealthSummary(state: .repairing, reason: .quarantined, repairs: 1))
        #expect(RepairHealthSummary(secondPass) == RepairHealthSummary(state: .degraded, reason: .encryptionDowngrade, repairs: 1))
        #expect(next.isRepairQueued)
        #expect(RepairHealthSummary(afterNext) == RepairHealthSummary(state: .degraded, reason: .encryptionDowngrade, repairs: 2))
        #expect(last == .automaticRepairStopped)
    }
}

/// A room's health without the detecting commit, which tests cannot predict.
struct RepairHealthSummary: Equatable {
    /// Degraded or repairing; `nil` for a healthy room.
    let state: RepairHealthState?
    /// The recorded anomaly.
    let reason: RoomAnomaly?
    /// The consecutive unsuccessful repairs.
    let repairs: Int64?

    /// A summary from its parts.
    init(state: RepairHealthState?, reason: RoomAnomaly?, repairs: Int64?) {
        self.state = state
        self.reason = reason
        self.repairs = repairs
    }

    /// The summary of `health`.
    init(_ health: RoomHealth) {
        switch health {
        case .healthy: self.init(state: nil, reason: nil, repairs: nil)
        case .degraded(let record): self.init(state: .degraded, reason: record.reason, repairs: record.repairs)
        case .repairing(let record): self.init(state: .repairing, reason: record.reason, repairs: record.repairs)
        }
    }
}

/// The two recorded health states.
enum RepairHealthState: Equatable {
    /// No repair runs.
    case degraded
    /// A repair runs.
    case repairing
}

extension AnomalyOutcome {
    /// Whether a repair was queued.
    var isRepairQueued: Bool {
        switch self {
        case .repairQueued: true
        case .repairRunning, .automaticRepairStopped, .alreadyDegraded: false
        }
    }
}
