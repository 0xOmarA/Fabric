import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// A step in flight whose intent's row leaves the store is stopped (backbone 4.4, DC 12.7): the user's cancel of an item
/// whose upload is on the wire deletes the row in its own transaction, and the engine then cancels the step's task, so
/// the request ends at once instead of running to the server's answer for a result no transaction can record. A step
/// whose row stays runs on, and one that settles its own row keeps its outcome.
///
/// The "server" is a held request (`HeldRequest`): the remote step waits there until the test answers it or its task is
/// cancelled, and records which ended it. Everything runs on one manual clock nothing moves.
@Suite(.scratchDirectory) struct StoppedStepTests {
    /// The user cancels an intent while its remote step waits for the server: the request ends by cancellation, never
    /// answered, the row is gone and the engine has nothing left to do. Without the stop the request would still be
    /// held when the engine rests, as the cancelled upload of row C1 ran to the server's answer.
    @Test func cancellingTheRowStopsTheRequestInFlight() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let time = ManualTimeSource()
        let server = HeldRequest()
        var kinds = IntentKindRegistry()
        try kinds.register(HeldUploadKind(server: server))
        let harness = EngineHarness(owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: time.timeSource)
        let item = newIntent(HeldUploadKind.self, LaneRemotePayload(room: try TestRooms.r(), key: "upload"))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let heldBeforeTheCancel = server.held
        let control = IntentControl(kinds: harness.kinds)

        // Act
        let cancelled = try await harness.owner.write { txn throws(StoreFailure) in try control.cancel(item.id, in: &txn) }
        await time.settle()
        let heldAfterTheCancel = server.held
        let ends = server.ends
        let row = try await harness.owner.header(item.id)
        await engine.stop()

        // Assert
        #expect(heldBeforeTheCancel == 1)
        #expect(cancelled == .cancelled)
        #expect(heldAfterTheCancel == 0)
        #expect(ends == [.cancelled])
        #expect(row == .noRow)
    }

    /// The server answers the held request: the step records its answer and settles the row, and nothing stops it on
    /// the way (the row leaving the store with the step's own commit is no cancel).
    @Test func aStepThatSettlesItsOwnRowKeepsItsOutcome() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let time = ManualTimeSource()
        let server = HeldRequest()
        var kinds = IntentKindRegistry()
        try kinds.register(HeldUploadKind(server: server))
        let harness = EngineHarness(owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: time.timeSource)
        let item = newIntent(HeldUploadKind.self, LaneRemotePayload(room: try TestRooms.r(), key: "upload"))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        let watch = await engine.watch(item.id)
        _ = try await engine.runUntilQuiescent()

        // Act
        server.answer()
        await time.settle()
        let outcome = await watch.outcome()
        await engine.stop()

        // Assert
        #expect(server.ends == [.answered])
        #expect(outcome == .succeeded)
    }
}

/// A kind whose one step is a remote request held at `HeldRequest`, editable in place like an upload before its event's
/// bytes are frozen, so `IntentControl.cancel` deletes its row while the request is held.
struct HeldUploadKind: IntentKind {
    /// `test.heldUpload`.
    static let id = IntentKindID("test.heldUpload")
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

    /// Where the request waits.
    let server: HeldRequest

    /// An idempotent remote step.
    func placement(of step: LaneRemoteStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// Editable in place: the request carries no frozen bytes, as an attachment's upload carries none of its event's.
    func editability(at step: LaneRemoteStep) -> Editability {
        .inPlace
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

    /// Waits at the server until it answers; a cancelled wait is the request closed.
    func runRemote(_ step: LaneRemoteStep, _ payload: LaneRemotePayload, trace: TraceID) async throws(RemoteFailure) -> String {
        guard case .answered = await server.exchange() else {
            throw .classified(.outcomeUnknown)
        }
        return "stored"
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

/// A server that holds every request at a tracked wait until the test answers it, and records how each one ended: by
/// its answer, or by its caller's cancellation (the connection closed).
final class HeldRequest: Sendable {
    /// The waiting requests by ticket, the next ticket, and the ends so far.
    private let state = Mutex(HeldRequestState())

    /// The requests held now.
    var held: Int {
        state.withLock { $0.waiting.count }
    }

    /// How the requests ended, in order.
    var ends: [HeldRequestEnd] {
        state.withLock { $0.ends }
    }

    /// Waits until the test answers or the calling task is cancelled.
    func exchange() async -> HeldRequestEnd {
        let ticket = state.withLock { state -> Int in
            state.next += 1
            return state.next
        }
        let end = await withTaskCancellationHandler {
            await TrackedContinuation.wait { (resumer: TrackedResumer<HeldRequestEnd, Never>) in
                let cancelled = state.withLock { state -> Bool in
                    guard !Task.isCancelled else {
                        return true
                    }
                    state.waiting[ticket] = resumer
                    return false
                }
                if cancelled {
                    resumer.resume(returning: .cancelled)
                }
            }
        } onCancel: {
            state.withLock { $0.waiting.removeValue(forKey: ticket) }?.resume(returning: .cancelled)
        }
        state.withLock { $0.ends.append(end) }
        return end
    }

    /// Answers every held request.
    func answer() {
        let waiting = state.withLock { state in
            defer { state.waiting = [:] }
            return state.waiting.sorted { $0.key < $1.key }.map(\.value)
        }
        waiting.forEach { $0.resume(returning: .answered) }
    }
}

/// How a held request ended.
enum HeldRequestEnd: Sendable, Equatable {
    /// The server answered it.
    case answered
    /// Its caller's task was cancelled while it waited.
    case cancelled
}

/// The state of a `HeldRequest`.
private struct HeldRequestState {
    /// The requests waiting, by ticket.
    var waiting: [Int: TrackedResumer<HeldRequestEnd, Never>] = [:]
    /// The last ticket handed out.
    var next = 0
    /// How the requests ended, in order.
    var ends: [HeldRequestEnd] = []
}
