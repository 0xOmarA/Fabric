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

/// React through the app as it ships (PLAN W15.2; trace row CAP-react): Alice reacts to Bob's message from its row, and
/// Bob's nio client and tuwunel hold her annotation; the reverse, Bob's reaction from nio, shows as a pill on Alice's
/// message. The pattern is `SendReceiveCapabilityTests`'.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReactCapabilityTests {
    /// Alice takes React on Bob's message's row and picks the first reaction the picker offers her (she has no recent
    /// emoji yet, so Slack's ✅ first): tuwunel holds her `m.reaction`, an `m.annotation` of Bob's message with that key,
    /// nio delivers it to Bob, and the row shows the key's pill counting one, hers, under the event tuwunel gave her
    /// reaction.
    @Test(arguments: HomeserverKind.allCases) func reactFromTheRowReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let message = try await bob.sendText("Offsite on Friday", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(message)) != nil }
            let key = try #require(RecentReactions.list(of: []).first)
            app.prompts.reaction = key

            // Act
            try await app.perform(.react, on: message)
            try await app.settle("Alice's reaction placed on Bob's message") {
                Self.reactions(on: message, in: app).contains { $0.key == key && Self.isPlaced($0.own) }
            }

            // Assert
            let atTuwunel = try await scenario.server.messageEvents(of: room, as: bob.account).filter { $0.type == "m.reaction" }
            let atNio = try await bob.messageEvents(in: room).filter { $0.type == "m.reaction" }
            #expect(app.prompts.reactionChoices == [RecentReactions.list(of: [])])
            #expect(atTuwunel.map(\.sender) == [alice.userID])
            #expect(atTuwunel.map(\.relation) == [CapabilityRelation(type: "m.annotation", event: message, key: key)])
            #expect(atNio.map(\.event) == atTuwunel.map(\.event))
            #expect(atNio.map(\.relation) == atTuwunel.map(\.relation))
            let reaction = try #require(atTuwunel.first).event
            #expect(Self.reactions(on: message, in: app) == [ShownReaction(key: key, count: 1, own: .reacted(reaction))])
        }
    }

    /// Bob reacts to Alice's message from nio: her open room shows the key's pill on her message, counting one, not hers.
    @Test(arguments: HomeserverKind.allCases) func reactFromNioShowsThePillInTheOpenTimeline(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Offsite on Friday")
            try await app.settle("the sent message placed in Alice's timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID }) == true
            }
            let message = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event

            // Act
            _ = try await bob.react(to: message, with: "🎉", in: room)
            try await app.settle("Bob's reaction on Alice's message") { !Self.reactions(on: message, in: app).isEmpty }

            // Assert
            #expect(Self.reactions(on: message, in: app) == [ShownReaction(key: "🎉", count: 1, own: .none)])
        }
    }

    /// The reaction pills the row of `event` shows, in order; none while the row is not a message.
    static func reactions(on event: EventId, in app: CapabilityApp) -> [ShownReaction] {
        guard case .message(let message) = try? app.shownItem(event)?.content else {
            return []
        }
        return message.header.reactions.map { ShownReaction(key: $0.key, count: $0.count, own: $0.own) }
    }

    /// Whether the account's reaction has the event the server gave it.
    static func isPlaced(_ own: OwnReactionMark) -> Bool {
        if case .reacted = own { true } else { false }
    }
}

/// One reaction pill as a row shows it: the key, how many reacted, and whether the account did.
struct ShownReaction: Equatable {
    /// The key.
    let key: String
    /// How many reacted.
    let count: Int64
    /// Whether the account reacted, and with which event.
    let own: OwnReactionMark
}
