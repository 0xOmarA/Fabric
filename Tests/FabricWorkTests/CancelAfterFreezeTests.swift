import FabricCore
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

    /// The longest first retry delay of the test send's profile.
    static let firstRetry = RetryPolicy.backoff(profile: .userVisible, attempt: .first, jitter: .none) + .seconds(1)
}
