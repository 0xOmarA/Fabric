import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A server search result names its sender as their profile does, also a person known only from older history (owner
/// report R14: such a person showed as their Matrix ID), on tuwunel and on Synapse. Synapse gives the senders' profiles
/// with the results (`include_profile`); tuwunel gives none, so the app asks for the member event of a sender it still
/// cannot name before it lists the page.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchSenderNamesCapabilityTests {
    /// Messages Carol sends after Bob's, so his lies before the history the app stores and his member event never
    /// reaches it with a sync.
    static let fillers = 24

    /// Bob, named "Robert Ross", wrote an old message with "ferry" in Harbour, and Carol a new one the app holds (the
    /// results card opens on it); Alice signs in on a new Mac and searches the server: Bob's result's card reads "Robert
    /// Ross", not his Matrix ID.
    @Test(arguments: HomeserverKind.allCases) func aServerResultOfASenderKnownOnlyFromHistoryReadsTheirName(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await bob.setDisplayName("Robert Ross")
            let room = try await carol.createRoom(named: "Harbour", members: [alice, bob.account])
            let bobs = try await bob.sendText("the ferry leaves at nine", to: room)
            for number in 1...Self.fillers {
                _ = try await carol.sendText("Note \(number)", to: room)
            }
            _ = try await carol.sendText("the ferry is back on time", to: room)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.settle("the room in the list, never opened") { session.listModel.content.items.contains { $0.id == room } }

            // Act
            try await app.searchMessages(for: "ferry")
            let window = try app.window
            await app.act { window.search?.results.serverButton.performClick(nil) }
            try await app.settle("Bob's message on the server's page, described") {
                window.search?.results.content?.cards.contains { $0.hit.event == bobs } == true
            }
            let card = window.search?.results.content?.cards.first { $0.hit.event == bobs }

            // Assert
            #expect(card?.sender.name == "Robert Ross")
        }
    }
}
