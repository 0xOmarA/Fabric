import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Mentions through the app as it ships (PLAN W15.2; trace row CAP-mentions; ES 1.7.6, 1.8.6 rule 4; spec "User and
/// room mentions"; DESIGN C6, C58): Alice mentions Bob by choosing him from the composer's suggestions, which tuwunel and
/// nio hold as the event's `m.mentions` and tuwunel counts as a highlight for Bob; Bob's mention of Alice from nio
/// highlights the message in her timeline and lists the room under the Dock's Mentions.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MentionCapabilityTests {
    /// Alice types "@bob" into the composer, accepts the suggestion and sends: the event tuwunel serves names Bob in its
    /// `m.mentions` (and no one else), nio received it with the same `m.mentions`, and tuwunel counts it as a highlight
    /// for Bob.
    @Test func mentionFromTheComposerReachesNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.type("@bob")
            try await app.acceptSuggestion()
            try await app.type("are you free?")
            try await app.pressSend()
            try await app.settle("Alice's mention placed") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text.hasSuffix("are you free?") }) == true
            }
            let sent = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            let atTuwunel = try await scenario.server.mentioned(by: sent, in: room, as: bob.account)
            let atNio = try await bob.mentions(in: room).filter { $0.event == sent }
            let highlights = try await scenario.server.served(room, as: bob.account).highlights

            // Assert
            #expect(atTuwunel == [bob.user])
            #expect(atNio.map(\.mentioned) == [[bob.user]])
            #expect(highlights == 1)
        }
    }

    /// Bob mentions Alice from nio (a pill and `m.mentions`): tuwunel counts a highlight for her, her timeline shows the
    /// message as mentioning her (its pill names her and the push rules highlighted it), and the Dock menu lists the
    /// room under her Mentions.
    @Test func mentionFromNioHighlightsTheMessageAndListsItUnderMentions() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let alicesName = try await scenario.server.displayName(of: alice.userID, as: alice)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            let sent = try await bob.sendMention(of: alice.userID, named: alicesName, saying: "are you free?", to: room)
            try await app.settle("Bob's mention shown and listed") {
                (try? app.shownMessage(sent)) != nil && app.dockMentions().contains(room)
            }
            let shown = try #require(try app.shownMessage(sent))
            let atTuwunel = try await scenario.server.served(room, as: alice)

            // Assert
            #expect(atTuwunel.highlights == 1)
            #expect(shown.mentionsOfYou.highlight == .highlighted)
            #expect(shown.mentionsOfYou.pills == .naming(alice.userID))
            #expect(app.dockMentions() == [room])
        }
    }
}
