import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// Call signalling through the app as it ships (PLAN W15.2; trace row CAP-calls-signalling): Alice's app composed from
/// its composition root over an engine that stands where WebRTC answers (`AnsweringCallMedia`), and Bob a nio client of
/// the same server, in a room with the two of them, as calls are offered (ES 1.6.1). Each test names its capability
/// first: placing, answering, declining, ending and ringing.
///
/// Every `m.call.*` event the app sends is read where another client sees it: in tuwunel's `/messages` as Bob, and in
/// nio's own sync. Bob's events go straight to tuwunel through nio, written as version 1 with a party ID of nio's, and
/// their effect is read where Alice sees it: the ring mirror, the call window, the engine's descriptions and her
/// timeline's call rows.
///
/// Breakage (recorded 2026-11-09): with the account's call work unwired from the composition root
/// (`AccountHelpers.run()` no longer runs `calls.run()`), every test here fails: the app comes to rest before Alice's
/// invite is sent or Bob's call rings.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallsSignallingCapabilityTests {
    /// Bob's call, as nio places it.
    static let bobCall = "nio-call-1"
    /// Bob's party.
    static let bobParty = "NIOPARTY"
    /// Bob's offer: one audio section.
    static let bobOffer = "v=0\r\no=- 7 7 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
    /// Bob's answer: one audio section.
    static let bobAnswer = "v=0\r\no=- 8 8 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"

    /// Alice chooses Conversation › Start Voice Call: tuwunel holds her `m.call.invite` for Bob, version 1, under the
    /// call and party of her call, with the offer her engine made, and nio rings with the same event; Bob's answer from
    /// nio reaches her engine and she selects his party.
    @Test func callPlaceFromTheConversationMenuRingsAtNioAndTakesItsAnswer() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.choose(.startVoiceCall)
            let placed = try await app.settleCall(in: room, "Alice's invite sent") { phase in
                if case .inviting(let invite) = phase, case .delivered = invite.delivery { true } else { false }
            }
            let invites = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.invite" }
            let rung = try await bob.roomEvents(in: room).filter { $0.type == "m.call.invite" }
            _ = try await bob.sendCallAnswer(call: placed.call.call.rawValue, party: Self.bobParty, sdp: Self.bobAnswer, to: room)
            _ = try await app.settleCall(in: room, "Bob's answer taken") { phase in
                if case .connecting = phase { true } else { false }
            }

            // Assert
            #expect(invites.map(\.sender) == [alice.userID])
            #expect(invites.map(\.content["call_id"]) == [placed.call.call.rawValue])
            #expect(invites.map(\.content["party_id"]) == [placed.party.rawValue])
            #expect(invites.map(\.content["version"]) == ["1"])
            #expect(invites.map(\.content["invitee"]) == [bob.user.rawValue])
            #expect(invites.map(\.content["offer.type"]) == ["offer"])
            #expect(invites.map(\.content["offer.sdp"]) == [AnsweringCallEngine.offerSDP])
            #expect(rung.map(\.event) == invites.map(\.event))
            #expect(try app.calls.coordinator.windowRooms == [room])
            #expect(media.engine.acceptedAnswers == [Self.bobAnswer])
            let selections = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.select_answer" }
            #expect(selections.map(\.sender) == [alice.userID])
            #expect(selections.map(\.content["call_id"]) == [placed.call.call.rawValue])
            #expect(selections.map(\.content["selected_party_id"]) == [Self.bobParty])
        }
    }

    /// Bob calls from nio and Alice presses Accept in the ring mirror: her engine answers Bob's offer, and tuwunel and nio
    /// hold her `m.call.answer` to his call, version 1, with her party and the answer her engine made.
    @Test func callAnswerFromTheRingMirrorReachesNioAsTheAnswer() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await bob.sendCallInvite(CapabilityCallInvite(call: Self.bobCall, party: Self.bobParty, invitee: alice.userID, sdp: Self.bobOffer), to: room)

            // Act
            try await app.pressInRing(.answer, of: room)
            let answered = try await app.settleCall(in: room, "Alice's answer sent") { phase in
                if case .connecting = phase { true } else { false }
            }

            // Assert
            let answers = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.answer" }
            let received = try await bob.roomEvents(in: room).filter { $0.type == "m.call.answer" }
            #expect(media.engine.answeredOffers == [Self.bobOffer])
            #expect(answers.map(\.sender) == [alice.userID])
            #expect(answers.map(\.content["call_id"]) == [Self.bobCall])
            #expect(answers.map(\.content["party_id"]) == [answered.party.rawValue])
            #expect(answers.map(\.content["version"]) == ["1"])
            #expect(answers.map(\.content["answer.type"]) == ["answer"])
            #expect(answers.map(\.content["answer.sdp"]) == [AnsweringCallEngine.answerSDP])
            #expect(received.map(\.event) == answers.map(\.event))
            #expect(try app.calls.coordinator.ringRooms.isEmpty)
        }
    }

    /// Bob calls from nio and Alice presses Decline in the ring mirror: the ring ends, her engine never answered, and
    /// tuwunel and nio hold her `m.call.reject` of his call, version 1.
    @Test func callDeclineFromTheRingMirrorReachesNioAsAReject() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.open(room)
            _ = try await bob.sendCallInvite(CapabilityCallInvite(call: Self.bobCall, party: Self.bobParty, invitee: alice.userID, sdp: Self.bobOffer), to: room)

            // Act
            try await app.pressInRing(.decline, of: room)
            let calls = try app.calls
            try await app.settle("the declined call ended") { calls.live[room] == nil && calls.coordinator.ringRooms.isEmpty }

            // Assert
            let rejects = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.reject" }
            let received = try await bob.roomEvents(in: room).filter { $0.type == "m.call.reject" }
            #expect(rejects.map(\.sender) == [alice.userID])
            #expect(rejects.map(\.content["call_id"]) == [Self.bobCall])
            #expect(rejects.map(\.content["version"]) == ["1"])
            #expect(rejects.allSatisfy { $0.content["party_id"] != nil })
            #expect(received.map(\.event) == rejects.map(\.event))
            #expect(media.engine.answeredOffers.isEmpty)
            #expect(try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.answer" }.isEmpty)
        }
    }

    /// Alice's call to Bob is answered from nio and connected; she presses End in the call window: the call ends, her
    /// engine ends its session, and tuwunel and nio hold her `m.call.hangup` of the call with her party.
    @Test func callEndFromTheCallWindowReachesNioAsAHangup() async throws {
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
            _ = try await bob.sendCallAnswer(call: placed.call.call.rawValue, party: Self.bobParty, sdp: Self.bobAnswer, to: room)
            let connecting = try await app.settleCall(in: room, "Bob's answer taken") { phase in
                if case .connecting = phase { true } else { false }
            }
            guard let session = connecting.phase.mediaSession else {
                Issue.record("the connecting call has no media session")
                return
            }
            await app.act { media.engine.connect(session) }
            _ = try await app.settleCall(in: room, "the call connected") { phase in
                if case .connected = phase { true } else { false }
            }

            // Act
            try await app.pressInCallWindow(.hangUp, of: room)
            let calls = try app.calls
            try await app.settle("Alice's call ended") { calls.live[room] == nil }

            // Assert
            let hangups = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.hangup" }
            let received = try await bob.roomEvents(in: room).filter { $0.type == "m.call.hangup" }
            #expect(hangups.map(\.sender) == [alice.userID])
            #expect(hangups.map(\.content["call_id"]) == [placed.call.call.rawValue])
            #expect(hangups.map(\.content["party_id"]) == [placed.party.rawValue])
            #expect(hangups.map(\.content["version"]) == ["1"])
            #expect(received.map(\.event) == hangups.map(\.event))
            #expect(media.engine.ended == [session])
        }
    }

    /// Bob calls from nio: Alice's ring mirror rings with Accept and Decline for his call, her open timeline shows his
    /// invite under the event tuwunel gave it, and when Bob hangs up from nio the ring ends with no answer sent.
    @Test func callRingingFromNioShowsTheRingMirrorUntilNioHangsUp() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let invite = try await bob.sendCallInvite(
                CapabilityCallInvite(call: Self.bobCall, party: Self.bobParty, invitee: alice.userID, sdp: Self.bobOffer), to: room)
            let ringing = try await app.settleCall(in: room, "Bob's call ringing") { phase in
                if case .incoming = phase { true } else { false }
            }
            let calls = try app.calls
            try await app.settle("the ring mirror and the invite's row") {
                calls.coordinator.ringPanel(for: room)?.row.button(for: .answer) != nil
                    && (try? app.shownCallEvents().contains { $0.event == invite }) == true
            }
            let rang = calls.coordinator.ringRooms
            let declineShown = calls.coordinator.ringPanel(for: room)?.row.button(for: .decline) != nil
            let rows = try app.shownCallEvents()
            _ = try await bob.sendCallHangup(call: Self.bobCall, party: Self.bobParty, to: room)
            try await app.settle("the ring ended by Bob's hangup") { calls.live[room] == nil && calls.coordinator.ringRooms.isEmpty }

            // Assert
            #expect(ringing.call.call.rawValue == Self.bobCall)
            if case .incoming(let incoming) = ringing.phase {
                #expect(incoming.caller.user == bob.user)
                #expect(incoming.caller.party?.rawValue == Self.bobParty)
                #expect(incoming.media == .voice)
            }
            #expect(rang == [room])
            #expect(declineShown)
            #expect(rows.filter { $0.event == invite } == [ShownCallEvent(event: invite, sender: bob.user, call: Self.bobCall, kind: .invited(.voice))])
            #expect(media.engine.answeredOffers.isEmpty)
            #expect(media.engine.prepared.isEmpty)
            let fromAlice = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.sender == alice.userID && $0.type.hasPrefix("m.call.") }
            #expect(fromAlice.isEmpty)
        }
    }
}
