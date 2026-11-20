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
            let model = try await app.startServerResults(for: "ferry")
            await app.act { model.searchServer() }
            try await app.settle("the older sender's result") {
                CapabilityApp.shownServerResults(of: model)?.hits.contains { $0.event == bobs } == true
            }
            let shown = try #require(CapabilityApp.shownServerResults(of: model))
            let window = try app.window
            let describer = try #require(window.search?.describer)
            let previews = await describer.previews(of: shown.hits, query: "ferry", now: Date())
            let preview = previews.first { $0.event == bobs }

            // Assert
            #expect(preview?.sender.name == "Robert Ross")
        }
    }
}
