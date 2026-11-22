import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Message search through the app's window and its account's older-history service (PLAN W15.2; trace row CAP-search).
/// The oracle is tuwunel's own `POST /search` for the same words, made as Alice straight at the server.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageSearchCapabilityTests {
    /// How many messages Bob sends between the old and the new match: more than the app's first sync carries (20), so
    /// the old match lies before the history the app stores.
    static let fillers = 24

    /// Bob sends an old message with "ferry", enough messages to push it out of the app's first sync, then a new one with
    /// "ferry". Alice never opens the room (an open room reads back to fill the window): Bob's newer Lobby is the
    /// conversation the first Home visit opens. She types "ferry" in the
    /// toolbar's search field and presses Return. The page lists the new message from the app's own index. The
    /// account's older-history service then adds the earlier message, which only the server knew about. The two
    /// returned messages are exactly the ones tuwunel's search finds for Alice, under the events nio sent.
    /// `ServerSearchCompositionTests` verifies their ordering with independently assigned server dates. This live
    /// server's second-resolution HTTP Date can clamp either event's indexed time within the same second.
    @Test func messageSearchFindsLocalAndServerHitsTuwunelFinds() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Harbour", members: [alice])
            let old = try await bob.sendText("The ferry leaves at nine", to: room)
            for number in 1...Self.fillers {
                _ = try await bob.sendText("Note \(number)", to: room)
            }
            let new = try await bob.sendText("Correction: the ferry leaves at ten", to: room)
            let lobby = try await bob.createRoom(named: "Lobby", members: [alice])
            _ = try await bob.sendText("Welcome", to: lobby)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.settle("the room in the list, never opened") { session.listModel.content.items.contains { $0.id == room } }

            // Act
            try await app.searchMessages(for: "ferry")
            let local = try app.searchResults()
            let server = try await app.searchOlderMessages(for: "ferry", in: room)
            try await app.searchMessages(for: "ferry")
            let listed = try app.searchResults()

            // Assert
            let atTuwunel = try await scenario.server.searchMessages(for: "ferry", as: alice)
            #expect(atTuwunel == [old, new])
            #expect(local.map(\.record.event) == [new])
            #expect(Set(server.results.map(\.event)) == atTuwunel)
            #expect(server.results.count == atTuwunel.count)
            #expect(Set(listed.map(\.record.event)) == atTuwunel)
            #expect(listed.count == atTuwunel.count)
            #expect(listed.allSatisfy { $0.record.room == room })
        }
    }
}
