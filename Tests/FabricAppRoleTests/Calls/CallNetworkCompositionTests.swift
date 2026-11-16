import AppKit
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import FabricVoIP
import Testing

/// The account's calls hear the process's own network epochs (the request coordinator's, which the sync loop follows
/// too; no second monitor): a path that comes back, and a wake, reach a connected call as network changes.
@MainActor
@Suite(.scratchDirectory)
struct CallNetworkCompositionTests {
    /// A connected call over the production composition: the Mac loses its path and gets it back; nothing restarts until
    /// the coordinator's epoch advances 2 s later, and then the call restarts ICE. A wake during that restart reaches it
    /// as well: the restart is marked to be made again once its answer is applied.
    @Test func pathBackAndWakeReachAConnectedCall() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await CallStatesCompositionTests.launchWithAlicesPanel(systemEvents: events)
        let calls = open.session.calls
        let room = open.rooms[0]
        await calls.registry.receive(
            try CallShellCompositionTests.aliceInvite(call: "network-call"), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero,
            joinRule: .notPublic)
        try await CallShellCompositionTests.answerAndConnect(in: open)

        // Act
        events.goOffline()
        events.goOnline()
        _ = await open.scene.rest()
        let beforeEpoch = calls.live[room]?.phase
        await open.scene.time.advance(by: Self.epochDebounce)
        await open.scene.settle { Self.restart(of: calls.live[room]?.phase) != nil }
        let afterEpoch = Self.restart(of: calls.live[room]?.phase)
        events.post(.didWake)
        await open.scene.settle { Self.restart(of: calls.live[room]?.phase)?.network == .changed }
        let afterWake = Self.restart(of: calls.live[room]?.phase)
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        guard case .connected = beforeEpoch else {
            Issue.record("the call changed before the epoch: \(String(describing: beforeEpoch))")
            return
        }
        #expect(afterEpoch?.progress == .awaitingAnswer)
        #expect(afterEpoch?.network == .unchanged)
        #expect(afterWake?.network == .changed)
    }

    /// The coordinator's debounce of a restored path.
    static let epochDebounce = Duration.seconds(2)

    /// The ICE restart `phase` runs, if any.
    private static func restart(of phase: CallSessionPhase?) -> Negotiation? {
        guard case .renegotiating(_, let negotiation) = phase, negotiation.purpose == .iceRestart else {
            return nil
        }
        return negotiation
    }
}
