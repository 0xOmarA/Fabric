import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// Video calls through the app as it ships (PLAN W15.2; trace row CAP-calls-signalling, video): Alice's app composed
/// from its composition root over `AnsweringCallMedia`, whose engine adds a video section to its descriptions when the
/// session's capture plan sends video, as WebRTC adds a transceiver for the camera; Bob a nio client in a room with the
/// two of them. A call is a video call because its offer sends video (spec `voip_events.md`: the invite's SDP decides
/// voice or video), so each test reads the SDP where the other side sees it and the camera the engine was asked for.
///
/// Breakage (recorded 2026-11-10): with Start Video Call placing a voice call (`MainWindowController.performCall` maps
/// it to `.voice`) the placing test fails at rest before her timeline shows a video call; with the ring's Accept
/// answering a video invite as a voice call (`RegistryCallActions` reads the ringing video invite as `.voice`, so the
/// answer captures no camera) the answering test fails on the capture and the answer's SDP.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallsVideoCapabilityTests {
    /// Bob's video offer: an audio and a video section.
    static let bobVideoOffer =
        "v=0\r\no=- 9 9 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
        + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
    /// Bob's video answer: an audio and a video section.
    static let bobVideoAnswer =
        "v=0\r\no=- 10 10 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
        + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"

    /// Alice chooses Conversation › Start Video Call: her engine is asked for the microphone and the chosen camera,
    /// tuwunel and nio hold her `m.call.invite` whose offer carries the video section, her timeline shows her video
    /// call, and once Bob answers with video from nio her call window is the video window.
    @Test func callVideoFromTheConversationMenuOffersVideoAtNio() async throws {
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
            try await app.choose(.startVideoCall)
            let placed = try await app.settleCall(in: room, "Alice's video invite sent") { phase in
                if case .inviting(let invite) = phase, case .delivered = invite.delivery { true } else { false }
            }
            let invites = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.invite" }
            let rung = try await bob.roomEvents(in: room).filter { $0.type == "m.call.invite" }
            try await app.settle("Alice's video call in her timeline") {
                (try? app.shownCallEvents().contains { $0.sender == alice.userID && $0.kind == .invited(.video) }) == true
            }
            _ = try await bob.sendCallAnswer(
                call: placed.call.call.rawValue, party: CallsSignallingCapabilityTests.bobParty, sdp: Self.bobVideoAnswer, to: room)
            _ = try await app.settleCall(in: room, "Bob's video answer taken") { phase in
                if case .connecting = phase { true } else { false }
            }

            // Assert
            let calls = try app.calls
            #expect(media.engine.preparedCaptures.map(\.audio) == [.microphone])
            #expect(media.engine.preparedCaptures.map(\.video) == [.camera(.systemDefault)])
            #expect(invites.map(\.sender) == [alice.userID])
            #expect(invites.map(\.content["call_id"]) == [placed.call.call.rawValue])
            #expect(invites.map(\.content["offer.sdp"]) == [AnsweringCallEngine.videoOfferSDP])
            #expect(rung.map(\.event) == invites.map(\.event))
            #expect(try app.shownCallEvents().filter { $0.sender == alice.userID }.map(\.kind) == [.invited(.video)])
            #expect(media.engine.acceptedAnswers == [Self.bobVideoAnswer])
            #expect(calls.coordinator.hasVideo(in: room) == true)
        }
    }

    /// Bob calls from nio with a video offer: Alice's ring mirror rings for a video call and her timeline shows it as
    /// one; she presses Accept, her engine is asked for the microphone and the camera, and tuwunel and nio hold her
    /// `m.call.answer` whose SDP carries the video section; her call window is the video window.
    @Test func callVideoFromNioRingsAsVideoAndIsAnsweredWithTheCamera() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.open(room)
            let invite = try await bob.sendCallInvite(
                CapabilityCallInvite(
                    call: CallsSignallingCapabilityTests.bobCall, party: CallsSignallingCapabilityTests.bobParty, invitee: alice.userID,
                    sdp: Self.bobVideoOffer), to: room)
            let ringing = try await app.settleCall(in: room, "Bob's video call ringing") { phase in
                if case .incoming = phase { true } else { false }
            }
            try await app.settle("Bob's video call in Alice's timeline") {
                (try? app.shownCallEvents().contains { $0.event == invite }) == true
            }

            // Act
            try await app.pressInRing(.answer, of: room)
            let answered = try await app.settleCall(in: room, "Alice's video answer sent") { phase in
                if case .connecting = phase { true } else { false }
            }

            // Assert
            let calls = try app.calls
            let answers = try await scenario.server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.call.answer" }
            let received = try await bob.roomEvents(in: room).filter { $0.type == "m.call.answer" }
            if case .incoming(let incoming) = ringing.phase {
                #expect(incoming.media == .video)
            }
            #expect(try app.shownCallEvents().filter { $0.event == invite }.map(\.kind) == [.invited(.video)])
            #expect(media.engine.answeredOffers == [Self.bobVideoOffer])
            #expect(media.engine.preparedCaptures.map(\.audio) == [.microphone])
            #expect(media.engine.preparedCaptures.map(\.video) == [.camera(.systemDefault)])
            #expect(answers.map(\.sender) == [alice.userID])
            #expect(answers.map(\.content["call_id"]) == [CallsSignallingCapabilityTests.bobCall])
            #expect(answers.map(\.content["party_id"]) == [answered.party.rawValue])
            #expect(answers.map(\.content["answer.sdp"]) == [AnsweringCallEngine.videoAnswerSDP])
            #expect(received.map(\.event) == answers.map(\.event))
            #expect(calls.coordinator.hasVideo(in: room) == true)
        }
    }
}
