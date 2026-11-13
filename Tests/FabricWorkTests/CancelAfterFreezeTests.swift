import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// A cancel of a send whose bytes are frozen (backbone 4.4, `IntentTransmission`): it removes the send while nothing of
/// it can have left this Mac, every attempt having ended before a byte of its request was written, and is refused
/// (`bytesFrozen`) once an attempt may have reached the server. Unit variant with the fake server; the agent's
/// cancel against tuwunel is `CancelOperationToolTests`.
@Suite(.scratchDirectory) struct CancelAfterFreezeTests {
    /// A frozen send whose only attempt met a refused connection is cancelled: the engine leaves it, and once the
    /// path comes back the server never receives it.
    @Test func aSendWhoseOnlyAttemptWasRefusedIsCancelledAndNeverDelivered() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.refuseConnection])
        let time = ManualTimeSource()
        let conditions = TestConditions()
        await server.whenRefused { conditions.setPath(.unsatisfied) }
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, conditions: conditions, time: time.timeSource)
        let item = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "withdrawn", txnId: .generate()))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let frozenStep = try await harness.owner.header(item.id).step

        // Act
        let cancel = try await engine.cancel(item.id)
        conditions.setPath(.satisfied)
        await time.settle()
        let row = try await harness.owner.header(item.id)
        await engine.stop()

        // Assert
        #expect(frozenStep == SendStep.transmit.rawValue)
        #expect(cancel == .cancelled)
        #expect(row == .noRow)
        #expect(await server.requests(of: .send).count == 1)
        #expect(await server.timeline.isEmpty)
    }

    /// A frozen send whose request was written and whose answer was lost may have been delivered: the cancel is
    /// refused, the send stays, and its retry reaches the server once (the same transaction ID).
    @Test func aSendWrittenThenCutIsNotCancelledAndIsDeliveredOnce() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.deliverAndDropResponse])
        let time = ManualTimeSource()
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let item = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "kept", txnId: .generate()))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()

        // Act
        let cancel = try await engine.cancel(item.id)
        await time.advance(by: Self.firstRetry)
        await time.settle()
        let row = try await harness.owner.header(item.id)
        await engine.stop()

        // Assert
        #expect(cancel == .bytesFrozen)
        #expect(row == .noRow)
        #expect(await server.timeline == ["kept"])
        #expect(await server.requests(of: .send).map(\.key) == [item.payload.txnId.rawValue, item.payload.txnId.rawValue])
    }

    /// One attempt that may have left is enough: a send written and cut, then refused on its retry, is not cancelled,
    /// although its latest attempt never left; the send is delivered once.
    @Test func aRefusalAfterAnAttemptThatMayHaveLeftDoesNotMakeTheSendCancellable() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.deliverAndDropResponse, .refuseConnection])
        let time = ManualTimeSource()
        let conditions = TestConditions()
        await server.whenRefused { conditions.setPath(.unsatisfied) }
        let harness = try EngineHarness(owner: try await fixture.owner(), server: server, conditions: conditions, time: time.timeSource)
        let item = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "once", txnId: .generate()))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        await time.advance(by: Self.firstRetry)
        await time.settle()
        let requestsBeforeTheCancel = await server.requests(of: .send).count

        // Act
        let cancel = try await engine.cancel(item.id)
        conditions.setPath(.satisfied)
        await time.settle()
        await engine.stop()

        // Assert
        #expect(requestsBeforeTheCancel == 2)
        #expect(cancel == .bytesFrozen)
        #expect(await server.timeline == ["once"])
    }

    /// A send whose path drops between its freeze and its request never sends it: it waits for the path with nothing
    /// of it left, so a cancel removes it and the server never receives it.
    @Test func aSendFrozenWhoseRequestNeverWentOutIsCancelled() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let conditions = TestConditions()
        var kinds = IntentKindRegistry()
        try kinds.register(HookedSendKind(send: SendKind(server: server), drop: { conditions.setPath(.unsatisfied) }))
        let harness = EngineHarness(owner: try await fixture.owner(), kinds: kinds, conditions: conditions, time: time.timeSource)
        let item = newIntent(HookedSendKind.self, SendPayload(room: try TestRooms.r(), body: "never out", txnId: .generate()))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let frozenStep = try await harness.owner.header(item.id).step

        // Act
        let cancel = try await engine.cancel(item.id)
        conditions.setPath(.satisfied)
        await time.settle()
        await engine.stop()

        // Assert
        #expect(frozenStep == SendStep.transmit.rawValue)
        #expect(cancel == .cancelled)
        #expect(await server.requests(of: .send).isEmpty)
    }

    /// A send whose request is held before it starts (as FabricNet's admission holds one offline) has nothing of it
    /// left: a cancel removes it, its held request never starts, and the server never receives it.
    @Test func aSendHeldBeforeItsRequestStartsIsCancelled() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let admission = ReadinessGate()
        var kinds = IntentKindRegistry()
        try kinds.register(HookedSendKind(send: SendKind(server: server), admission: admission))
        let harness = EngineHarness(owner: try await fixture.owner(), kinds: kinds, conditions: TestConditions(), time: time.timeSource)
        let item = newIntent(HookedSendKind.self, SendPayload(room: try TestRooms.r(), body: "held", txnId: .generate()))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()
        let heldAt = admission.waiterCount

        // Act
        let cancel = try await engine.cancel(item.id)
        await time.settle()
        admission.open()
        await time.settle()
        await engine.stop()

        // Assert
        #expect(heldAt == 1)
        #expect(cancel == .cancelled)
        #expect(await server.requests(of: .send).isEmpty)
    }

    /// A cancel that arrives while a request of the send is on the wire, nothing of it having left before, answers
    /// `attemptInFlight` and leaves the send; once that request ended refused, a cancel removes it.
    @Test func aCancelDuringARequestOnTheWireIsAskedAgainAfterItEnds() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let conditions = TestConditions()
        let wire = ReadinessGate()
        var kinds = IntentKindRegistry()
        try kinds.register(HookedSendKind(send: SendKind(server: server), onWire: wire, refused: { conditions.setPath(.unsatisfied) }))
        let harness = EngineHarness(owner: try await fixture.owner(), kinds: kinds, conditions: conditions, time: time.timeSource)
        let item = newIntent(HookedSendKind.self, SendPayload(room: try TestRooms.r(), body: "on the wire", txnId: .generate()))
        _ = try await harness.insert(item)
        let engine = harness.engine()
        _ = try await engine.runUntilQuiescent()

        // Act
        let duringTheRequest = try await engine.cancel(item.id)
        wire.open()
        await time.settle()
        let afterTheRequest = try await engine.cancel(item.id)
        conditions.setPath(.satisfied)
        await time.settle()
        await engine.stop()

        // Assert
        #expect(duringTheRequest == .attemptInFlight)
        #expect(afterTheRequest == .cancelled)
        #expect(try await harness.owner.header(item.id) == .noRow)
        #expect(await server.requests(of: .send).isEmpty)
    }

    /// The longest first retry delay of the test send's profile.
    static let firstRetry = RetryPolicy.backoff(profile: .userVisible, attempt: .first, jitter: .none) + .seconds(1)
}

/// `SendKind` with two hooks: its freeze can drop the client's path (`drop`), so the freeze's request finds no path,
/// and its request can be held before it starts (`admission`), as FabricNet's admission holds a request offline.
struct HookedSendKind: IntentKind {
    /// `test.hookedSend`.
    static let id = IntentKindID("test.hookedSend")
    /// Room sends are user-visible.
    static let profile = RetryProfile.userVisible
    /// The first step.
    static let initialStep = SendStep.compose
    /// It never parks on the user.
    static let userParking = UserParking.never
    /// Room lanes only.
    static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload version.
    static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The send whose steps this kind runs.
    let send: SendKind
    /// Drops the path at the freeze.
    var drop: @Sendable () -> Void = {}
    /// Holds the request before it starts, until opened; `nil` holds nothing.
    var admission: ReadinessGate? = nil
    /// Holds the request after it started (it passed the task's `RequestStartGate`), until opened, then fails it as a
    /// refused connection and runs `refused`; `nil` sends it to the server.
    var onWire: ReadinessGate? = nil
    /// What a refusal on the wire also does (the client's path drops).
    var refused: @Sendable () -> Void = {}

    /// As `SendKind`.
    func placement(of step: SendStep) -> StepPlacement {
        send.placement(of: step)
    }

    /// As `SendKind`.
    func lane(for payload: SendPayload) -> Lane {
        send.lane(for: payload)
    }

    /// As `SendKind`, dropping the path at the freeze.
    func runLocal(_ step: SendStep, _ payload: SendPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<SendStep, SendPayload>
    {
        if case .freeze = step {
            drop()
        }
        return try send.runLocal(step, payload, in: &txn)
    }

    /// As `SendKind`, held at `admission` first.
    func runRemote(_ step: SendStep, _ payload: SendPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        if let admission {
            await admission.pass()
            guard !Task.isCancelled else {
                throw .classified(.outcomeUnknown)
            }
        }
        if let onWire {
            if let gate = RequestStartGate.current, await !gate() {
                throw .classified(.outcomeUnknown)
            }
            await onWire.pass()
            refused()
            throw .notSent(.connectivity)
        }
        return try await send.runRemote(step, payload, trace: trace)
    }

    /// As `SendKind`.
    func record(_ step: SendStep, _ response: String, _ payload: SendPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SendStep, SendPayload>
    {
        try send.record(step, response, payload, in: &txn)
    }

    /// As `SendKind`.
    func interpret(_ rejection: ErrorCode, at step: SendStep) -> RejectionMeaning {
        send.interpret(rejection, at: step)
    }

    /// As `SendKind`.
    func verify(_ step: SendStep, _ payload: SendPayload, trace: TraceID) async -> VerificationOutcome<String> {
        await send.verify(step, payload, trace: trace)
    }

    /// As `SendKind`.
    func isObserved(_ step: SendStep, _ payload: SendPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try send.isObserved(step, payload, in: snapshot)
    }

    /// As `SendKind`.
    func resumption(of step: SendStep) -> Resumption<SendStep> {
        send.resumption(of: step)
    }
}
