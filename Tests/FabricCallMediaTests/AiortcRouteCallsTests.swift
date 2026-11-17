import FabricCallMedia
import FabricCore
import FabricProtocol
import FabricTestScratchTesting
import FabricVoIP
import Testing

/// A call between Fabric's session machine and WebRTC engine and the aiortc call peer survives the route between them
/// being cut and coming back twice (`calls` suite): each time WebRTC reports the connection lost, Fabric restarts ICE
/// 5 s later on its call clock, aiortc answers the restart, and when the route returns the call is connected again,
/// although each outage lasted longer on the call clock (21 s) than one restart used to be allowed.
///
/// The route is cut inside the peer (`cut_route`: every ICE datagram it sends or receives is dropped) while signalling
/// still flows through the pipe. aiortc 1.15 does not restart ICE itself, so the connection returns on the candidate
/// pair that worked before the cut. Every wait is on an event: WebRTC's own report of the lost and regained connection
/// and the peer's answers; the call deadlines run on the rig's manual clock. WebRTC's ICE runs with prompt timings
/// (`IceTiming.prompt`: a connection is lost after 1 s without a packet), so each loss shows within a second or two
/// instead of WebRTC's own several.
@Suite(.scratchDirectory)
struct AiortcRouteCallsTests {
    /// Two cuts in one call, each outlasting the old single restart's 15 s on the call clock, end nothing.
    @Test func callSurvivesTheRouteCutAndRestoredTwice() async throws {
        let outcome = try await NegotiationRig.run(timing: .prompt) { rig in
            // Arrange
            try await rig.connectedCall()

            // Act
            var rounds: [RouteRound] = []
            for _ in 0..<2 {
                _ = try await rig.peer.send("cut_route")
                _ = try await rig.session { phase in
                    guard case .connected(_, let media) = phase, case .interrupted = media.link else {
                        return false
                    }
                    return true
                }
                await rig.advance(.seconds(5))
                let restarting = await Self.restart(in: rig)
                guard restarting != nil else {
                    rounds.append(RouteRound(restarted: false, recovered: false))
                    break
                }
                _ = try await rig.session { Self.restartProgress(of: $0) == .applied }
                await rig.advance(.seconds(16))
                _ = try await rig.peer.send("restore_route")
                let back = try await rig.session { phase in
                    guard case .connected(_, let media) = phase else {
                        return false
                    }
                    return media.link == .stable
                }
                rounds.append(RouteRound(restarted: true, recovered: back.phase.mediaSession != nil))
            }
            let peer = try await rig.peerCall()
            let offers = rig.sender.sent.filter { $0.type == "m.call.negotiate" }.count
            return RouteOutcome(rounds: rounds, peer: peer, negotiations: offers, hungUp: rig.sender.sent.contains { $0.type == "m.call.hangup" })
        }

        // Assert
        #expect(outcome.rounds == [RouteRound(restarted: true, recovered: true), RouteRound(restarted: true, recovered: true)])
        #expect(outcome.peer.phase == "connected")
        #expect(outcome.peer.negotiationsAnswered == 2)
        #expect(outcome.negotiations == 2)
        #expect(!outcome.hungUp)
    }

    /// The ICE restart the room's session runs now, read at once so a call that did not restart fails instead of waiting.
    private static func restart(in rig: NegotiationRig) async -> NegotiationProgress? {
        let room = rig.room
        return restartProgress(of: await rig.registry.sessions().first { $0.call.room == room }?.phase)
    }

    /// How far the ICE restart of `phase` is, if it runs one.
    private static func restartProgress(of phase: CallSessionPhase?) -> NegotiationProgress? {
        guard case .renegotiating(_, let negotiation) = phase, negotiation.purpose == .iceRestart else {
            return nil
        }
        return negotiation.progress
    }
}

/// One cut of the route: whether Fabric restarted ICE 5 s after the loss and whether the call connected again.
private struct RouteRound: Sendable, Equatable {
    /// A restart offer was made.
    let restarted: Bool
    /// The call was connected with ICE connected once the route returned.
    let recovered: Bool
}

/// The rounds, the peer's call at the end, Fabric's negotiate events and whether Fabric hung up.
private struct RouteOutcome: Sendable {
    /// Each cut.
    let rounds: [RouteRound]
    /// The peer's call.
    let peer: PeerCall
    /// Fabric's `m.call.negotiate` events.
    let negotiations: Int
    /// Whether Fabric sent a hangup.
    let hungUp: Bool
}
