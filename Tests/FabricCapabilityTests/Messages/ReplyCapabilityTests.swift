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

/// Reply through the app as it ships (PLAN W15.2; trace row CAP-reply): Alice replies to Bob's message from its row, and
/// Bob's nio client and tuwunel hold her rich reply; the reverse, Bob's reply from nio, shows the quote of Alice's
/// message in her timeline. The pattern is `SendReceiveCapabilityTests`'.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReplyCapabilityTests {
    /// Alice takes Reply on Bob's message's row, types her answer and presses Return: tuwunel holds her message with
    /// `m.in_reply_to` naming Bob's and no `rel_type` (a reply in the main timeline), nio delivers it to Bob, and her row
    /// shows it quoting Bob's message.
    @Test(arguments: HomeserverKind.allCases) func replyFromTheRowReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let question = try await bob.sendText("Who brings the projector?", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(question)) != nil }

            // Act
            try await app.perform(.reply, on: question)
            try await app.send("I will")
            try await app.settle("Alice's reply placed in her timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == "I will" }) == true
            }

            // Assert
            let answer = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            let atTuwunel = try await scenario.server.messageEvents(of: room, as: bob.account).messages(from: alice.userID)
            let atNio = try await bob.messageEvents(in: room).messages(from: alice.userID)
            #expect(atTuwunel.map(\.event) == [answer])
            #expect(atTuwunel.map(\.relation) == [CapabilityRelation(inReplyTo: question)])
            #expect(atTuwunel.map(\.body) == ["I will"])
            #expect(atNio.map(\.event) == [answer])
            #expect(atNio.map(\.relation) == [CapabilityRelation(inReplyTo: question)])
            #expect(Self.quoted(by: answer, in: app) == question)
        }
    }

    /// Bob replies to Alice's message from nio: her open room shows his message quoting hers.
    @Test(arguments: HomeserverKind.allCases) func replyFromNioShowsTheQuoteInTheOpenTimeline(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Who brings the projector?")
            try await app.settle("the sent message placed in Alice's timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID }) == true
            }
            let question = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event

            // Act
            let answer = try await bob.reply(to: question, with: "I will", in: room)
            try await app.settle("Bob's reply in Alice's timeline") { (try? app.shownItem(answer)) != nil }

            // Assert
            #expect(try app.shownMessages().filter { $0.sender == bob.user } == [ShownMessage(event: answer, sender: bob.user, text: "I will")])
            #expect(Self.quoted(by: answer, in: app) == question)
        }
    }

    /// The event the conversation's row of `event` quotes; nil while it quotes none.
    static func quoted(by event: EventId, in app: CapabilityApp) -> EventId? {
        guard case .to(let quote) = try? app.shownItem(event)?.content.reply else {
            return nil
        }
        return quote.event
    }
}
