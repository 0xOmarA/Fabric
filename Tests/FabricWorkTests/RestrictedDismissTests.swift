import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// `IntentControl.dismiss` (CR-W12-72): an intent parked `accountRestricted` at a remote step, whose frozen bytes keep
/// `cancel` from removing it, is removed once its owner showed the refusal, as a failed intent is, so its lane is free;
/// any other intent is cancelled by `cancel`'s own rules.
///
/// The engine runs on a manual clock and the park is read from a watch registered before it started, once it is
/// quiescent; nothing polls and nothing reads the wall clock.
@Suite(.scratchDirectory) struct RestrictedDismissTests {
    /// A send refused with the restriction parks at its remote step: `cancel` leaves it (its bytes are frozen), and
    /// `dismiss` removes it; a send of another room, still pending behind nothing, is cancelled by `dismiss` as `cancel`
    /// would.
    @Test func dismissRemovesARestrictedParkWhoseBytesAreFrozen() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        await server.script(.send, [.needUser(.accountRestricted)])
        let harness = try EngineHarness(
            owner: try await fixture.owner(), server: server, time: ManualTimeSource().timeSource)
        let refused = newIntent(SendKind.self, SendPayload(room: try TestRooms.r(), body: "refused", txnId: .generate()))
        _ = try await harness.insert(refused)
        let engine = harness.engine()
        let watch = await engine.watch(refused.id)
        _ = try await engine.runUntilQuiescent()
        let parked = watch.settled
        await engine.stop()
        let waiting = newIntent(SendKind.self, SendPayload(room: try TestRooms.s(), body: "waiting", txnId: .generate()))
        _ = try await harness.insert(waiting)
        let control = IntentControl(kinds: harness.kinds)

        // Act
        let cancelled = try await harness.owner.write { txn throws(StoreFailure) in try control.cancel(refused.id, in: &txn) }
        let dismissed = try await harness.owner.write { txn throws(StoreFailure) in try control.dismiss(refused.id, in: &txn) }
        let dismissedPending = try await harness.owner.write { txn throws(StoreFailure) in try control.dismiss(waiting.id, in: &txn) }

        // Assert
        #expect(parked == .parked(.accountRestricted))
        #expect(cancelled == .bytesFrozen)
        #expect(dismissed == .cancelled)
        #expect(dismissedPending == .cancelled)
        #expect(try await harness.owner.header(refused.id) == .noRow)
        #expect(try await harness.owner.header(waiting.id) == .noRow)
    }
}
