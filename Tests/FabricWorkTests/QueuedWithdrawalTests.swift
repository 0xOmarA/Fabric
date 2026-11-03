import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// `IntentControl.withdraw` (CR-W5-21, BB 4.4): an intent whose first step is remote has frozen bytes for `cancel`, but
/// one that a live row of its serial lane is ahead of was never started (the engine starts only a lane's head), so
/// `withdraw` removes it; the head itself, which the engine may have started, is left as `cancel` leaves it.
///
/// No engine runs: the rows are as their inserts wrote them.
@Suite(.scratchDirectory) struct QueuedWithdrawalTests {
    /// Two remote-first intents in one room lane: `cancel` leaves the queued one (frozen bytes); `withdraw` leaves the head
    /// and removes the one queued behind it.
    @Test func withdrawRemovesARemoteIntentQueuedBehindItsLaneButNeverTheHead() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        var kinds = try TestRegistry.kinds(server: FakeServer())
        try kinds.register(LaneRemoteKind())
        let harness = EngineHarness(owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: ManualTimeSource().timeSource)
        let room = try TestRooms.r()
        let head = newIntent(LaneRemoteKind.self, LaneRemotePayload(room: room, key: "head"))
        let queued = newIntent(LaneRemoteKind.self, LaneRemotePayload(room: room, key: "queued"))
        _ = try await harness.insert(head)
        _ = try await harness.insert(queued)
        let control = IntentControl(kinds: harness.kinds)

        // Act
        let cancelledQueued = try await harness.owner.write { txn throws(StoreFailure) in try control.cancel(queued.id, in: &txn) }
        let withdrawnHead = try await harness.owner.write { txn throws(StoreFailure) in try control.withdraw(head.id, in: &txn) }
        let withdrawnQueued = try await harness.owner.write { txn throws(StoreFailure) in try control.withdraw(queued.id, in: &txn) }

        // Assert
        #expect(cancelledQueued == .bytesFrozen)
        #expect(withdrawnHead == .bytesFrozen)
        #expect(withdrawnQueued == .cancelled)
        #expect(try await harness.owner.header(queued.id) == .noRow)
        #expect(try await harness.owner.header(head.id) != .noRow)
    }
}

/// A kind whose only step is remote, in a room's serial lane, like an account operation's `send`.
struct LaneRemoteKind: IntentKind {
    /// `test.laneRemote`.
    static let id = IntentKindID("test.laneRemote")
    /// User-visible.
    static let profile = RetryProfile.userVisible
    /// The one step.
    static let initialStep = LaneRemoteStep.send
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Room lanes.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// An idempotent remote step.
    func placement(of step: LaneRemoteStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// The room's lane.
    func lane(for payload: LaneRemotePayload) -> Lane {
        .serial(.room(payload.room))
    }

    /// No local steps.
    func runLocal(_ step: LaneRemoteStep, _ payload: LaneRemotePayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<LaneRemoteStep, LaneRemotePayload>
    {
        .failed(.localFault)
    }

    /// Never run here: no engine starts.
    func runRemote(_ step: LaneRemoteStep, _ payload: LaneRemotePayload, trace: TraceID) async throws(RemoteFailure) -> String {
        throw .classified(.localFault)
    }

    /// Done.
    func record(_ step: LaneRemoteStep, _ response: String, _ payload: LaneRemotePayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<LaneRemoteStep, LaneRemotePayload>
    {
        .succeeded
    }

    /// Every rejection is a failure.
    func interpret(_ rejection: ErrorCode, at step: LaneRemoteStep) -> RejectionMeaning {
        .failure
    }

    /// Verified by the response only.
    func verify(_ step: LaneRemoteStep, _ payload: LaneRemotePayload, trace: TraceID) async -> VerificationOutcome<String> {
        .indeterminate(.localFault)
    }

    /// Not observed.
    func isObserved(_ step: LaneRemoteStep, _ payload: LaneRemotePayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Resent with its bytes.
    func resumption(of step: LaneRemoteStep) -> Resumption<LaneRemoteStep> {
        .resendCommittedBytes
    }
}

/// The step of `LaneRemoteKind`.
enum LaneRemoteStep: String, IntentStep {
    /// The request.
    case send
}

/// A room and a key.
struct LaneRemotePayload: IntentPayload {
    /// The room whose lane the intent waits in.
    let room: RoomId
    /// The key.
    let key: String

    /// A payload of its parts.
    init(room: RoomId, key: String) {
        self.room = room
        self.key = key
    }

    /// Decodes `{room, key}`.
    init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        key = try json.decode(String.self, at: "key")
    }

    /// Encodes `{room, key}`.
    func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "key": .string(key)]
    }
}
