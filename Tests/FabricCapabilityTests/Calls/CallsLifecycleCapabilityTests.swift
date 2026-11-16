import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// How calls end through the app as it ships (PLAN W15.2; trace row CAP-calls-signalling, endings): Alice's app composed
/// from its composition root over `AnsweringCallMedia`, and Bob a nio client in a room with the two of them. Each test
/// names its capability first: the other side hanging up a connected call, and an invite's lifetime running out on the
/// composition's manual clock, for an invite Alice sent and one Bob sent (spec `voip_events.md`: `lifetime`, and
/// `invite_timeout` for a caller whose invite nobody answered).
///
/// Time moves only when the test moves the server's time line (`CapabilityServer.timeline`), which moves the app's
/// clock with the listener's, so a lifetime is spent exactly when the test says.
///
/// Breakage (recorded 2026-11-10): with invite lifetimes ending an hour late (`CallSession.deadline` and
/// `CallSession.timersDue` alike, for the `inviting` and the `incoming` phase) both expiry tests fail at rest, the
/// outgoing one with no hangup and the incoming one with the ring still shown; with the other side's hangup of an
/// established call ignored (`CallSession.established`) the hangup test fails at rest with the call connected.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallsLifecycleCapabilityTests {
    /// Alice's call to Bob is answered from nio and connected; Bob hangs up from nio: Alice's call ends, her engine ends
    /// its session and its event stream, her call window stays open on the ended stage with Bob's `user_hangup`, and
    /// Alice sends no hangup of her own.
    @Test func callEndFromNioEndsAlicesConnectedCall() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.choose(.startVoiceCall)
            let placed = try await app.settleCall(in: room, "Alice's invite sent") { phase in
                if case .inviting(let invite) = phase, case .delivered = invite.delivery { true } else { false }
            }
            _ = try await bob.sendCallAnswer(
                call: placed.call.call.rawValue, party: CallsSignallingCapabilityTests.bobParty, sdp: CallsSignallingCapabilityTests.bobAnswer, to: room)
            let connecting = try await app.settleCall(in: room, "Bob's answer taken") { phase in
                if case .connecting = phase { true } else { false }
            }
            let session = try #require(connecting.phase.mediaSession)
            await app.act { media.engine.connect(session) }
            _ = try await app.settleCall(in: room, "the call connected") { phase in
                if case .connected = phase { true } else { false }
            }

            // Act
            let hangup = try await bob.sendCallHangup(call: placed.call.call.rawValue, party: CallsSignallingCapabilityTests.bobParty, to: room)
            let calls = try app.calls
            try await app.settle("Alice's call ended by Bob's hangup") { calls.live[room] == nil }

            // Assert
            let hangups = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.hangup" }
            #expect(hangups.map(\.event) == [hangup])
            #expect(hangups.map(\.sender) == [bob.user])
            #expect(media.engine.ended == [session])
            #expect(media.engine.openStreams == 0)
            #expect(try app.callWindowStage(of: room) == .ended(.remoteHangup(.hangup(.userHangup))))
        }
    }

    /// Alice calls Bob from her app and quits while it rings at Bob: the quit hangs the call up before the process ends,
    /// so nio holds Alice's `m.call.hangup` of the call with her party and `user_hangup` once the quit returned, well
    /// inside the invite's 90 s ring, and the quit took no longer on her clock than `AccountCalls.quitHangUpBound` and
    /// the teardown's final pass: Bob's phone stops ringing for a call nobody is on.
    @Test func quitDuringAliceRingingCallHangsItUpAtBob() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.choose(.startVoiceCall)
            let placed = try await app.settleCall(in: room, "Alice's invite sent") { phase in
                if case .inviting(let invite) = phase, case .delivered = invite.delivery { true } else { false }
            }
            let started = app.time.continuous.now.offset

            // Act
            try await app.quit()
            let took = app.time.continuous.now.offset - started
            let hangups = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.hangup" }
            let atNio = try await bob.roomEvents(in: room).filter { $0.type == "m.call.hangup" }

            // Assert
            #expect(hangups.map(\.content["call_id"]) == [placed.call.call.rawValue])
            #expect(hangups.map(\.content["party_id"]) == [placed.party.rawValue])
            #expect(hangups.map(\.content["reason"]) == ["user_hangup"])
            #expect(hangups.map(\.sender) == [alice.userID])
            #expect(atNio.map(\.event) == hangups.map(\.event))
            #expect(took <= AccountCalls.quitHangUpBound + .seconds(1), "\(took)")
        }
    }

    /// Alice calls Bob and nobody answers: a second before the invite's lifetime (90 s on the clock, as her invite
    /// declares) the call still rings for Bob with nothing more sent; at the lifetime her app hangs up with
    /// `invite_timeout`, which tuwunel and nio hold under her call and party, and her engine ends its session.
    @Test func callInviteExpiryHangsUpAliceUnansweredCallAtItsLifetime() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.choose(.startVoiceCall)
            let placed = try await app.settleCall(in: room, "Alice's invite sent") { phase in
                if case .inviting(let invite) = phase, case .delivered = invite.delivery { true } else { false }
            }
            guard case .inviting(let invite) = placed.phase else {
                Issue.record("the placed call is not inviting")
                return
            }
            let session = invite.session

            // Act
            try await scenario.server.timeline.advance(by: invite.lifetime - .seconds(1))
            let calls = try app.calls
            try await app.settle("Alice's call still ringing for Bob") { calls.live[room] != nil }
            let before = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID }
            try await scenario.server.timeline.advance(by: .seconds(1))
            try await app.settle("Alice's unanswered call ended") { calls.live[room] == nil }

            // Assert
            let after = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID }
            let hangups = after.filter { $0.type == "m.call.hangup" }
            let atNio = try await bob.roomEvents(in: room).filter { $0.type == "m.call.hangup" }
            #expect(invite.lifetime == .seconds(90))
            #expect(before.filter { $0.type.hasPrefix("m.call.") }.map(\.type) == ["m.call.invite"])
            #expect(before.first { $0.type == "m.call.invite" }?.content.integer("lifetime") == 90_000)
            #expect(hangups.map(\.content["call_id"]) == [placed.call.call.rawValue])
            #expect(hangups.map(\.content["party_id"]) == [placed.party.rawValue])
            #expect(hangups.map(\.content["reason"]) == ["invite_timeout"])
            #expect(atNio.map(\.event) == hangups.map(\.event))
            #expect(media.engine.ended == [session])
            #expect(media.engine.openStreams == 0)
            #expect(try app.callWindowStage(of: room) == .ended(.inviteTimeout))
        }
    }

    /// Bob calls from nio with a 30 s lifetime and Alice leaves the ring mirror alone: 19 s on, which no age the
    /// server reports can shorten the ring to (at most 10 s of it counts, `InviteLiveness`), it still rings with Accept;
    /// 30 s on the ring has ended without an answer, a reject or a hangup from Alice.
    @Test func callInviteExpiryEndsTheRingOfNiosInviteAtItsLifetime() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await bob.sendCallInvite(
                CapabilityCallInvite(
                    call: CallsSignallingCapabilityTests.bobCall, party: CallsSignallingCapabilityTests.bobParty, invitee: alice.userID,
                    sdp: CallsSignallingCapabilityTests.bobOffer, lifetimeMilliseconds: 30_000), to: room)
            let calls = try app.calls
            try await app.settle("Bob's call ringing in the ring mirror") { calls.coordinator.ringPanel(for: room)?.row.button(for: .answer) != nil }

            // Act
            try await scenario.server.timeline.advance(by: .seconds(19))
            try await app.settle("Bob's call still ringing") { calls.live[room] != nil }
            let ringing = calls.coordinator.ringRooms
            try await scenario.server.timeline.advance(by: .seconds(11))
            try await app.settle("the ring ended at the invite's lifetime") { calls.live[room] == nil && calls.coordinator.ringRooms.isEmpty }

            // Assert
            let fromAlice = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID && $0.type.hasPrefix("m.call.") }
            #expect(ringing == [room])
            #expect(fromAlice.isEmpty)
            #expect(media.engine.prepared.isEmpty)
            #expect(media.engine.answeredOffers.isEmpty)
        }
    }
}
