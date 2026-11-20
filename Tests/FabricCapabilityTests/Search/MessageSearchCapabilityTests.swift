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
    /// "ferry". Alice never opens the room (an open room reads back to fill the window). She types "ferry" in the
    /// toolbar's search field and presses Return. The page lists the new message from the app's own index. The
    /// account's older-history service then adds the earlier message, which only the server knew about. The two
    /// returned messages are exactly the ones tuwunel's search finds for Alice, under the events nio sent.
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
            // Tuwunel dates sends with its wall clock. Start the test Mac after those sends so their search keys
            // keep their distinct dates instead of clamping both to its fixed test epoch.
            let mac = try CapabilityMac(wallStart: MacClock.system.now())
            let app = try await scenario.launchApp(on: mac)
            let session = try await app.signIn(alice)
            try await app.settle("the room in the list, never opened") { session.listModel.content.items.contains { $0.id == room } }

            // Act
            try await app.searchMessages(for: "ferry")
            let local = try app.searchResults()
            let model = try await app.startServerResults(for: "ferry")
            let first = try #require(CapabilityApp.shownServerResults(of: model))
            await app.act { model.searchServer() }
            try await app.settle("the server's page") {
                CapabilityApp.shownServerResults(of: model)?.hits.contains { $0.event == old } == true
            }
            let merged = try #require(CapabilityApp.shownServerResults(of: model))

            // Assert
            let atTuwunel = try await scenario.server.searchMessages(for: "ferry", as: alice)
            #expect(atTuwunel == [old, new])
            #expect(local.map(\.record.event) == [new])
            #expect(first.hits.map(first.source(of:)) == [.local])
            #expect(first.server == .offered)
            #expect(Set(merged.hits.map(\.event)) == atTuwunel)
            #expect(merged.hits.map(\.event) == [new, old])
            let latest = try #require(merged.hits.first { $0.event == new })
            let earlier = try #require(merged.hits.first { $0.event == old })
            #expect(latest.key.milliseconds > earlier.key.milliseconds)
            #expect(merged.hits.first { $0.event == old }.map(merged.source(of:)) == .server)
            #expect(merged.hits.first { $0.event == new }.map(merged.source(of:)) == .both)
            #expect(merged.hits.allSatisfy { $0.room == room })
        }
    }
}
