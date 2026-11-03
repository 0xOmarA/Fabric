import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Lanes, the L13 registration check and the live idempotency key (backbone 4.2, 4.3; C54; attacks R1-IC-02,
/// R3-INTEGRITY-06).
@Suite(.scratchDirectory) struct LaneTests {
    /// A kind that may park on the user cannot be registered with an automatic lane (the identity gate), so
    /// nothing every outbound operation waits for can sit behind a dismissed prompt (R1-IC-02 part, lint L13).
    @Test func mayParkKindOnAutomaticLaneFailsRegistration() throws {
        // Arrange
        var kinds = IntentKindRegistry()

        // Act
        let refusal = #expect(throws: IntentRegistrationError.self) {
            try kinds.register(ParkingIdentityGateKind())
        }

        // Assert
        #expect(refusal == .mayParkKindOnAutomaticLane(ParkingIdentityGateKind.id, .identityGate))
        #expect(kinds.registeredKinds.isEmpty)
    }

    /// A parking kind confined to user-interactive lanes registers: the check refuses only automatic lanes.
    @Test func mayParkKindOnUserInteractiveLaneRegisters() throws {
        // Arrange
        var kinds = IntentKindRegistry()

        // Act
        try kinds.register(PolicyKind())

        // Assert
        #expect(kinds.registeredKinds == [PolicyKind.id])
    }

    /// A parked head blocks its own room's lane only: the send queued behind it in room R never starts, while
    /// the send in room S goes out (C54).
    @Test func parkedHeadBlocksOnlyItsLane() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, time: ManualTimeSource().timeSource)
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        let policy = newIntent(PolicyKind.self, RoomPayload(room: roomR))
        let behind = newIntent(SendKind.self, SendPayload(room: roomR, body: "behind", txnId: .generate()))
        let other = newIntent(SendKind.self, SendPayload(room: roomS, body: "other room", txnId: .generate()))
        for insertion in [try await harness.insert(policy), try await harness.insert(behind), try await harness.insert(other)] {
            #expect(insertion.isInserted)
        }

        let engine = harness.engine()

        // Act
        let state = try await engine.runUntilQuiescent()
        await engine.stop()

        // Assert
        #expect(state == .waiting)
        let policyRow = try await harness.owner.header(policy.id)
        #expect(policyRow.state == .parked)
        #expect(policyRow.parkReason == .known(.blockedByPolicy))
        let behindRow = try await harness.owner.header(behind.id)
        #expect(behindRow.state == .pending)
        #expect(behindRow.step == SendStep.compose.rawValue)
        #expect(await server.requests(of: .send).map(\.body) == ["other room"])
        #expect(try await harness.owner.header(other.id) == .noRow)
    }

    /// A kind whose failures have another owner (EI owns DC's verification sends, CR-W7-9) leaves no failed head:
    /// the owner is told of the server's refusal, the failed intent and the queued one it discarded are gone, and
    /// the lane's next send goes out instead of waiting behind a failure nobody can retry (C54).
    @Test func failureHandledByItsOwnerLeavesTheLaneMoving() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.reject("M_FORBIDDEN")])
        let room = try TestRooms.r()
        let head = newIntent(OwnedSendKind.self, SendPayload(room: room, body: "head", txnId: .generate()))
        let stale = newIntent(SendKind.self, SendPayload(room: room, body: "stale", txnId: .generate()))
        let next = newIntent(SendKind.self, SendPayload(room: room, body: "next", txnId: .generate()))
        let owner = FailureOwner(discards: [stale.id])
        var kinds = try TestRegistry.kinds(server: server)
        try kinds.register(OwnedSendKind(send: SendKind(server: server), owner: owner))
        let harness = EngineHarness(
            owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: ManualTimeSource().timeSource)
        _ = try await harness.insert(head)
        _ = try await harness.insert(stale)
        _ = try await harness.insert(next)
        let engine = harness.engine()

        // Act
        _ = try await engine.runUntilQuiescent()
        let rows = try await harness.owner.allIntents()
        await engine.stop()

        // Assert
        #expect(rows.isEmpty)
        #expect(await server.timeline == ["next"])
        #expect(owner.reports == [FailureReport(body: "head", reason: .rejected(try ErrorCode("M_FORBIDDEN")))])
        #expect(try await harness.owner.header(head.id) == .noRow)
        #expect(try await harness.owner.header(stale.id) == .noRow)
        #expect(await server.requests(of: .send).map(\.body) == ["head", "next"])
    }

    /// A failed intent keeps its row for display but no longer holds its idempotency key: while it was live a
    /// duplicate was refused, and after it failed a successor with the same key is created and succeeds
    /// (`intent_live_key`, attack R3-INTEGRITY-06).
    @Test func failedIntentDoesNotBlockSuccessorWithSameKey() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.createRoom, [.reject("M_FORBIDDEN")])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let first = newIntent(CreateRoomKind.self, KeyPayload(key: "room-key"), key: "same")
        let duplicate = newIntent(CreateRoomKind.self, KeyPayload(key: "room-key"), key: "same")
        let successor = newIntent(CreateRoomKind.self, KeyPayload(key: "room-key"), key: "same")
        _ = try await harness.insert(first)
        let duplicateInsertion = try await harness.insert(duplicate)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let firstState = try await harness.owner.header(first.id).state

        // Act
        let successorInsertion = try await harness.insert(successor)
        await time.settle()
        let successorRow = try await harness.owner.header(successor.id)
        await engine.stop()

        // Assert
        #expect(firstState == .failed)
        #expect(successorRow == .noRow)
        #expect(duplicateInsertion == .alreadyLive(first.id))
        #expect(successorInsertion == .inserted(successor.id))
        let failed = try await harness.owner.header(first.id)
        #expect(failed.terminalReason == .known(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(await server.rooms == ["room-key"])
        #expect(await server.requests(of: .createRoom).count == 2)
    }

    /// Lane positions start at 1, and a lane whose tail already holds the largest position refuses the next
    /// intent as a corrupt row instead of wrapping or trapping, while other lanes still accept intents.
    @Test func laneAtTheLargestPositionRefusesTheNextIntentAsCorrupt() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: FakeServer(), time: ManualTimeSource().timeSource)
        let head = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "head", txnId: .generate()))
        let behind = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "behind", txnId: .generate()))
        let other = newIntent(SendKind.self, SendPayload(room: try TestRooms.s(), body: "other", txnId: .generate()))
        _ = try await harness.insert(head)
        let headPosition = try await harness.owner.header(head.id).lane?.position
        try await harness.owner.write { txn throws(StoreFailure) in
            try txn.execute(
                IntentCounterOverwrite.lanePosition, Parameters(Int64.max, head.id.bytes), effect: .bookkeeping)
        }

        // Act
        let refusal = await #expect(throws: StoreFailure.self) { try await harness.insert(behind) }
        let otherInsertion = try await harness.insert(other)

        // Assert
        #expect(headPosition == 1)
        #expect(refusal == .corruptRow(RowLocation(module: WorkModule.id, column: "lane_seq", defect: .outOfRange)))
        #expect(try await harness.owner.header(behind.id) == .noRow)
        #expect(otherInsertion == .inserted(other.id))
        #expect(try await harness.owner.header(other.id).lane?.position == 1)
    }

    /// A row behind the parked head of its serial lane reads `queued` (the engine never starts it), while the head and
    /// the head of another lane read `head` (EI 1.34 "Account departure" tells a queued operation that was never sent
    /// from one that may have been). The heads are parked by a statement, as the engine parks them
    /// (`parkedHeadBlocksOnlyItsLane`): the place is read from the stored rows alone.
    @Test func rowBehindAParkedHeadReadsQueuedAndHeadsReadHead() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: FakeServer(), time: ManualTimeSource().timeSource)
        let head = newIntent(PolicyKind.self, RoomPayload(room: try TestRooms.r()))
        let behind = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "behind", txnId: .generate()))
        let other = newIntent(PolicyKind.self, RoomPayload(room: try TestRooms.s()))
        for new in [try await harness.insert(head), try await harness.insert(behind), try await harness.insert(other)] {
            #expect(new.isInserted)
        }
        try await harness.owner.write { txn throws(StoreFailure) in
            for parked in [head.id, other.id] {
                try txn.execute(
                    IntentParkOverwrite.park, Parameters(IntentParkOverwrite.stored(.blockedByPolicy), parked.bytes),
                    effect: .bookkeeping)
            }
        }
        let heads = [try await harness.owner.header(head.id), try await harness.owner.header(other.id)]

        // Act
        let places = [try await harness.owner.lanePlace(head.id), try await harness.owner.lanePlace(behind.id)]
        let otherLane = try await harness.owner.lanePlace(other.id)

        // Assert
        #expect(heads.map(\.state) == [.parked, .parked])
        #expect(heads.map(\.parkReason) == [.known(.blockedByPolicy), .known(.blockedByPolicy)])
        #expect(places == [.head, .queued])
        #expect(otherLane == .head)
    }

    /// Once the row ahead is cancelled, the row behind it heads its lane: the place is read from the live rows, not
    /// from the position alone.
    @Test func rowBehindACancelledHeadReadsHead() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: FakeServer(), time: ManualTimeSource().timeSource)
        let head = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "head", txnId: .generate()))
        let behind = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "behind", txnId: .generate()))
        _ = try await harness.insert(head)
        _ = try await harness.insert(behind)
        let before = try await harness.owner.lanePlace(behind.id)
        let control = IntentControl(kinds: harness.kinds)

        // Act
        let cancelled = try await harness.owner.write { txn throws(StoreFailure) in try control.cancel(head.id, in: &txn) }
        let after = try await harness.owner.lanePlace(behind.id)

        // Assert
        #expect(before == .queued)
        #expect(cancelled == .cancelled)
        #expect(after == .head)
    }

    /// A snapshot names the live holder of an idempotency key as the write transaction does: the pending intent while it
    /// holds the key, nobody once it is cancelled, and nobody for a key no intent was created with (EI 1.12's device
    /// signature reads `e2ee.uploadKeys` this way).
    @Test func snapshotNamesTheLiveHolderOfAKey() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: FakeServer(), time: ManualTimeSource().timeSource)
        let held = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "held", txnId: .generate()))
        let unused = IdempotencyKey(kind: SendKind.id, naturalText: "nobody")
        _ = try await harness.insert(held)
        let control = IntentControl(kinds: harness.kinds)

        // Act
        let whileLive = try await harness.owner.holders(of: held.key)
        let nobody = try await harness.owner.holders(of: unused)
        _ = try await harness.owner.write { txn throws(StoreFailure) in try control.cancel(held.id, in: &txn) }
        let afterCancel = try await harness.owner.holders(of: held.key)

        // Assert
        #expect(whileLive == KeyHolders(snapshot: held.id, transaction: held.id))
        #expect(nobody == KeyHolders(snapshot: nil, transaction: nil))
        #expect(afterCancel == KeyHolders(snapshot: nil, transaction: nil))
    }
}

/// The live holder of a key as a snapshot and as a write transaction read it.
private struct KeyHolders: Sendable, Equatable {
    /// `IntentRecords.liveHolder(of:in:)` on a reader snapshot.
    let snapshot: IntentID?
    /// `IntentRecords.liveHolder(of:in:)` inside a write transaction.
    let transaction: IntentID?
}

/// The live holder of a key, read both ways.
extension Owner {
    /// Who holds `key`, on a snapshot and in a write.
    fileprivate func holders(of key: IdempotencyKey) async throws -> KeyHolders {
        let snapshot = try await readers.read { snapshot throws(StoreFailure) in try IntentRecords.liveHolder(of: key, in: snapshot) }.value
        let transaction = try await write { txn throws(StoreFailure) in try IntentRecords.liveHolder(of: key, in: txn) }
        return KeyHolders(snapshot: snapshot, transaction: transaction)
    }
}

/// The lane place of an intent, read with its header in one snapshot.
extension Owner {
    /// Where intent `id` stands in its lane.
    func lanePlace(_ id: IntentID) async throws -> LanePlace {
        try await readers.read { snapshot throws(StoreFailure) -> LanePlace in
            guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "no intent \(id)"))
            }
            return try IntentRecords.lanePlace(of: header, in: snapshot)
        }.value
    }
}
