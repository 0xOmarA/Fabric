import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Forwarding through the app as it ships (PLAN W15.2; trace row CAP-forward): Alice forwards Bob's message from one
/// conversation to another, and tuwunel and Bob's nio client hold her copy in the conversation she chose. The pattern is
/// `SendReceiveCapabilityTests`'. A message another client forwards is an ordinary message to Fabric (Matrix has no
/// forwarding relation), which `SendReceiveCapabilityTests` receives. The second test forwards a reply out of an encrypted
/// conversation, whose relation only its cleartext envelope carries.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ForwardCapabilityTests {
    /// Bob's message in Plans was edited; Alice takes Forward… on its row and picks Design Review in the chooser, which
    /// offers both conversations: tuwunel holds in Design Review her `m.room.message` with the edited text and no
    /// `m.relates_to`, nio delivers it to Bob, Plans gets nothing from her, and her copy shows in Design Review.
    @Test func forwardFromTheRowReachesNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plans = try await bob.createRoom(named: "Plans", members: [alice])
            let review = try await bob.createRoom(named: "Design Review", members: [alice])
            let message = try await bob.sendText("Agenda: budget", to: plans)
            _ = try await bob.edit(message, to: "Agenda: budget, venue", in: plans)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(plans)
            try await app.settle("Bob's edited message in Alice's timeline") {
                (try? app.shownMessages().contains { $0.event == message && $0.text == "Agenda: budget, venue" }) == true
            }
            app.prompts.conversation = review

            // Act
            try await app.perform(.forward, on: message)
            try await app.open(review)
            try await app.settle("Alice's copy placed in Design Review") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == "Agenda: budget, venue" }) == true
            }

            // Assert
            let copy = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            let atTuwunel = try await scenario.server.messageEvents(of: review, as: bob.account).messages(from: alice.userID)
            let atNio = try await bob.messageEvents(in: review).messages(from: alice.userID)
            #expect(app.prompts.conversationChoices.map { $0.map(\.room) } == [[review, plans]])
            #expect(atTuwunel.map(\.event) == [copy])
            #expect(atTuwunel.map(\.body) == ["Agenda: budget, venue"])
            #expect(atTuwunel.map(\.relation) == [nil])
            #expect(atNio.map(\.event) == [copy])
            #expect(atNio.map(\.body) == ["Agenda: budget, venue"])
            #expect(try await scenario.server.messageEvents(of: plans, as: bob.account).messages(from: alice.userID).isEmpty)
        }
    }

    /// In the encrypted Plans, Bob answers his own question with a reply that carries the legacy fallback (his question
    /// and his user ID quoted in both bodies), which Alice's row shows as "I will" with its quote card; she forwards it to
    /// Design Review, which is not encrypted. The relation of an encrypted reply is in its cleartext envelope only, so the
    /// copy must still lose the fallback: tuwunel and nio hold in Design Review "I will" in both bodies with no
    /// `m.relates_to`, and none of Bob's encrypted question reaches the clear conversation.
    @Test func forwardOfAnEncryptedReplyLeavesItsFallbackBehind() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let plans = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let review = try await bob.createRoom(named: "Design Review", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            let server = scenario.server
            try await app.settle("Alice's new device's keys at tuwunel", untilAsync: {
                (try? await server.devicesWithKeys(of: alice.userID, as: bob.account))?.isEmpty == false
            })
            try await bob.nio.syncOnce()
            let question = try await bob.sendText("Who brings the projector?", to: plans)
            let answer = try await bob.reply(to: question, of: bob.user, quoting: "Who brings the projector?", with: "I will", in: plans)
            try await app.open(plans)
            try await app.settle("Bob's decrypted reply in Alice's timeline") {
                (try? app.shownMessages().contains { $0.event == answer && $0.text == "I will" }) == true
                    && ReplyCapabilityTests.quoted(by: answer, in: app) == question
            }
            app.prompts.conversation = review

            // Act
            try await app.perform(.forward, on: answer)
            try await app.open(review)
            try await app.settle("Alice's copy placed in Design Review") {
                (try? app.shownMessages().contains { $0.sender == alice.userID }) == true
            }

            // Assert
            let copy = try #require(try app.shownMessages().first { $0.sender == alice.userID })
            let atTuwunel = try await scenario.server.messageEvents(of: review, as: bob.account).messages(from: alice.userID)
            let atNio = try await bob.messageEvents(in: review).messages(from: alice.userID)
            #expect(copy.text == "I will")
            #expect(atTuwunel.map(\.event) == [copy.event])
            #expect(atTuwunel.map(\.body) == ["I will"])
            #expect(atTuwunel.map(\.formattedBody) == ["I will"])
            #expect(atTuwunel.map(\.relation) == [nil])
            #expect(atNio.map(\.event) == [copy.event])
            #expect(atNio.map(\.body) == ["I will"])
            #expect(atNio.map(\.formattedBody) == ["I will"])
        }
    }
}
