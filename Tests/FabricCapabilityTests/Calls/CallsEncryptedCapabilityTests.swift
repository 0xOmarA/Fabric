import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// Calls in an encrypted room through the app as it ships (PLAN W15.2; trace row CAP-calls-signalling, encrypted): a
/// direct conversation is encrypted by default, so every `m.call.*` event of its calls travels as `m.room.encrypted`
/// (spec `voip_events.md`: call events are encrypted like any room event). Alice's app is composed from its composition
/// root over `AnsweringCallMedia`, and Bob is a nio client in a room he created with encryption on, which encrypts what
/// it sends and decrypts what it receives with nio's own Megolm. Bob publishes a cross-signing identity and signs his
/// device before Alice signs in, as a client with cross-signing does: Fabric shares room keys only with devices their
/// owner cross-signed (its default sharing policy), and a plain nio device gets an `m.unverified` withheld notice.
///
/// What Alice sends is read twice: at tuwunel as Bob, where only the encrypted envelope is served, and at nio after
/// decryption, where the plaintext is the call event under the same event ID. What Bob sends reaches Alice's engine
/// only once her app decrypted it.
///
/// Breakage (recorded 2026-11-10): with the call intake reading no `m.room.encrypted` event (`CallIntake` treats it as
/// no call event), both tests fail at rest: Bob's encrypted answer and Bob's encrypted invite never reach a session.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallsEncryptedCapabilityTests {
    /// Alice places a voice call from the conversation menu in the encrypted room: tuwunel serves her invite and her
    /// answer selection only as Megolm envelopes and holds no call event in the clear, nio decrypts them into her
    /// `m.call.invite` (version 1, her call and party, her engine's offer, Bob invited) and her `m.call.select_answer`
    /// of his party, and Bob's encrypted answer reaches her engine.
    @Test func callPlaceInAnEncryptedRoomReachesNioDecryptedAndTakesItsEncryptedAnswer() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", encryption: .encrypted, members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(room)

            // Act
            try await app.choose(.startVoiceCall)
            let placed = try await app.settleCall(in: room, "Alice's encrypted invite sent") { phase in
                if case .inviting(let invite) = phase, case .delivered = invite.delivery { true } else { false }
            }
            let answer = try await bob.sendCallAnswer(
                call: placed.call.call.rawValue, party: CallsSignallingCapabilityTests.bobParty, sdp: CallsSignallingCapabilityTests.bobAnswer, to: room)
            _ = try await app.settleCall(in: room, "Bob's encrypted answer taken") { phase in
                if case .connecting = phase { true } else { false }
            }

            // Assert
            let atTuwunel = try await scenario.server.contentHistory(of: room, as: bob.account)
            let sealed = atTuwunel.filter { $0.sender == alice.userID && $0.type == "m.room.encrypted" }
            let atNio = try await bob.roomEvents(in: room).filter { $0.sender == alice.userID && $0.type.hasPrefix("m.call.") }
            let invites = atNio.filter { $0.type == "m.call.invite" }
            let selections = atNio.filter { $0.type == "m.call.select_answer" }
            #expect(atTuwunel.filter { $0.type.hasPrefix("m.call.") }.isEmpty)
            #expect(atTuwunel.contains { $0.event == answer && $0.type == "m.room.encrypted" })
            #expect(sealed.allSatisfy { $0.content["algorithm"] == "m.megolm.v1.aes-sha2" })
            #expect(atNio.map(\.type) == ["m.call.invite", "m.call.select_answer"])
            #expect(atNio.map(\.decrypted) == [true, true])
            #expect(atNio.map(\.event) == sealed.map(\.event))
            #expect(invites.map(\.content["call_id"]) == [placed.call.call.rawValue])
            #expect(invites.map(\.content["party_id"]) == [placed.party.rawValue])
            #expect(invites.map(\.content["version"]) == ["1"])
            #expect(invites.map(\.content["invitee"]) == [bob.user.rawValue])
            #expect(invites.map(\.content["offer.sdp"]) == [AnsweringCallEngine.offerSDP])
            #expect(selections.map(\.content["call_id"]) == [placed.call.call.rawValue])
            #expect(selections.map(\.content["selected_party_id"]) == [CallsSignallingCapabilityTests.bobParty])
            #expect(media.engine.acceptedAnswers == [CallsSignallingCapabilityTests.bobAnswer])
        }
    }

    /// Bob calls from nio in the encrypted room and Alice presses Accept in the ring mirror: her app decrypted his
    /// invite (her engine answers his offer), tuwunel serves her answer only as a Megolm envelope, and nio decrypts it
    /// into her `m.call.answer` to his call, version 1, with her party and her engine's answer.
    @Test func callAnswerInAnEncryptedRoomReachesNioDecrypted() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob", extensions: CapabilityServer.crossSigningExtensions)
            try await bob.crossSignOwnDevice()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Bob and Alice", encryption: .encrypted, members: [alice])
            let media = AnsweringCallMedia()
            let app = try await scenario.launchApp(calls: media)
            _ = try await app.signIn(alice)
            try await app.settleKeys(of: alice, knownTo: bob)
            try await app.open(room)
            let invite = try await bob.sendCallInvite(
                CapabilityCallInvite(
                    call: CallsSignallingCapabilityTests.bobCall, party: CallsSignallingCapabilityTests.bobParty, invitee: alice.userID,
                    sdp: CallsSignallingCapabilityTests.bobOffer), to: room)

            // Act
            try await app.pressInRing(.answer, of: room)
            let answered = try await app.settleCall(in: room, "Alice's encrypted answer sent") { phase in
                if case .connecting = phase { true } else { false }
            }

            // Assert
            let atTuwunel = try await scenario.server.contentHistory(of: room, as: bob.account)
            let sealed = atTuwunel.filter { $0.sender == alice.userID && $0.type == "m.room.encrypted" }
            let atNio = try await bob.roomEvents(in: room).filter { $0.sender == alice.userID && $0.type.hasPrefix("m.call.") }
            #expect(atTuwunel.filter { $0.type.hasPrefix("m.call.") }.isEmpty)
            #expect(atTuwunel.contains { $0.event == invite && $0.type == "m.room.encrypted" })
            #expect(sealed.map { $0.content["algorithm"] } == ["m.megolm.v1.aes-sha2"])
            #expect(media.engine.answeredOffers == [CallsSignallingCapabilityTests.bobOffer])
            #expect(atNio.map(\.type) == ["m.call.answer"])
            #expect(atNio.map(\.decrypted) == [true])
            #expect(atNio.map(\.event) == sealed.map(\.event))
            #expect(atNio.map(\.content["call_id"]) == [CallsSignallingCapabilityTests.bobCall])
            #expect(atNio.map(\.content["party_id"]) == [answered.party.rawValue])
            #expect(atNio.map(\.content["version"]) == ["1"])
            #expect(atNio.map(\.content["answer.type"]) == ["answer"])
            #expect(atNio.map(\.content["answer.sdp"]) == [AnsweringCallEngine.answerSDP])
        }
    }
}
