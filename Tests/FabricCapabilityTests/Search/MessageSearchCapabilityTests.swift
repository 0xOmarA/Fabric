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

/// Message search through the app as it ships (PLAN W15.2; trace row CAP-search): the toolbar's search field of the
/// composed window, its local index and its "Search Older Messages on the Server" row, against tuwunel and a nio Bob.
/// The oracle is tuwunel's own `POST /search` for the same words, made as Alice straight at the server.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageSearchCapabilityTests {
    /// How many messages Bob sends between the old and the new match: more than the app's first sync carries (20), so
    /// the old match lies before the history the app stores.
    static let fillers = 24

    /// Bob sends an old message with "ferry", enough messages to push it out of the app's first sync, then a new one with
    /// "ferry". Alice never opens the room (an open room reads back to fill the window). She types "ferry" in the
    /// toolbar's search field and presses Return: the card lists the new message from the app's own index; the server
    /// row offers older messages, and pressing it lists the old one as found on the server. The two listed messages are
    /// exactly the ones tuwunel's search finds for Alice, under the events nio sent.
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
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.settle("the room in the list, never opened") { session.listModel.content.items.contains { $0.id == room } }

            // Act
            try await app.searchMessages(for: "ferry")
            let local = try app.searchResults()
            let window = try app.window
            let offer = window.search?.results.serverOffer
            await app.act { window.search?.results.serverButton.performClick(nil) }
            try await app.settle("the server's page in the results") {
                (try? app.searchResults().contains { $0.event == old }) == true
            }
            let merged = try app.searchResults()

            // Assert
            let atTuwunel = try await scenario.server.searchMessages(for: "ferry", as: alice)
            #expect(atTuwunel == [old, new])
            #expect(local.map(\.event) == [new])
            #expect(local.map(\.source) == [.local])
            #expect(offer == .enabled)
            #expect(Set(merged.map(\.event)) == atTuwunel)
            #expect(merged.map(\.event) == [new, old])
            #expect(merged.first { $0.event == old }?.source == .server)
            #expect(merged.first { $0.event == new }?.source == .both)
            #expect(merged.allSatisfy { $0.room == room })
        }
    }
}
