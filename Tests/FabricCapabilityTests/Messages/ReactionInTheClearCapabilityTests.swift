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

/// A reaction in an encrypted conversation (the owner's report R19, 2026-11-17; DC 9.4's named exceptions): Fabric sends
/// `m.reaction` in clear, as other clients do. Its target and its emoji are in the clear relation in any case
/// (`m.relates_to` "MUST be included in the cleartext portion of the event", client-server API, "Forming relationships
/// between events"), so encrypting it hid only its type, and cost two things other people saw: the default push rule
/// `.m.rule.encrypted` notifies for every encrypted event, where `.m.rule.reaction` silences `m.reaction`; and a reaction
/// taken back left a redacted `m.room.encrypted`, which another client cannot tell from a deleted message.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReactionInTheClearCapabilityTests {
    /// Alice reacts to Bob's message in an encrypted room and takes the reaction back. The server and Bob's nio hold one
    /// `m.reaction`, redacted, and nothing else of hers: no event another client would draw as a message or as a deleted
    /// one. Bob's notification count never rose.
    @Test func aReactionAddedAndTakenBackLeavesNoMessageAndNotifiesNobody() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let message = try await bob.sendText("Offsite on Friday", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(message)) != nil }
            let key = try #require(RecentReactions.list(of: []).first)
            app.prompts.reaction = key
            let before = try await scenario.server.served(room, as: bob.account).notifications

            // Act
            try await app.perform(.react, on: message)
            try await app.settle("Alice's reaction placed on Bob's message") {
                ReactCapabilityTests.reactions(on: message, in: app).contains { $0.key == key && ReactCapabilityTests.isPlaced($0.own) }
            }
            let added = try await scenario.server.messageEvents(of: room, as: bob.account).filter { $0.sender == alice.userID }
            let afterAdding = try await scenario.server.served(room, as: bob.account).notifications
            try await app.perform(.react, on: message)
            try await app.settle("Alice's reaction taken back") { ReactCapabilityTests.reactions(on: message, in: app).isEmpty }
            let atServer = try await scenario.server.messageEvents(of: room, as: bob.account).filter { $0.sender == alice.userID }
            let atNio = try await bob.messageEvents(in: room).filter { $0.sender == alice.userID }
            let afterRemoving = try await scenario.server.served(room, as: bob.account).notifications

            // Assert
            #expect(added.map(\.type) == ["m.reaction"], "sent as \(added.map(\.type))")
            #expect(added.map(\.relation) == [CapabilityRelation(type: "m.annotation", event: message, key: key)])
            #expect(afterAdding == before, "Bob's notifications rose from \(before) to \(afterAdding)")
            #expect(afterRemoving == before)
            let kept = atServer.filter { $0.redacts == nil }
            #expect(kept.map(\.type) == ["m.reaction"], "left at the server: \(kept.map(\.type))")
            #expect(kept.allSatisfy { $0.redacted })
            #expect(!atNio.contains { $0.type == "m.room.encrypted" || $0.type == "m.room.message" }, "at nio: \(atNio.map(\.type))")
        }
    }

    /// An encrypted reaction someone else's client sent (nio encrypts every event in an encrypted room) is still read:
    /// Alice's open room shows its pill on her message, counting one, not hers.
    @Test func anEncryptedReactionFromAnotherClientIsStillShown() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", encryption: .encrypted, members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Offsite on Friday")
            try await app.settle("the sent message placed in Alice's timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID }) == true
            }
            let message = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event

            // Act
            let reaction = try await bob.react(to: message, with: "🎉", in: room)
            try await app.settle("Bob's reaction on Alice's message") { !ReactCapabilityTests.reactions(on: message, in: app).isEmpty }
            let atServer = try await scenario.server.messageEvents(of: room, as: bob.account).filter { $0.event == reaction }

            // Assert
            #expect(atServer.map(\.type) == ["m.room.encrypted"], "nio sent it as \(atServer.map(\.type))")
            #expect(ReactCapabilityTests.reactions(on: message, in: app) == [ShownReaction(key: "🎉", count: 1, own: .none)])
        }
    }
}
