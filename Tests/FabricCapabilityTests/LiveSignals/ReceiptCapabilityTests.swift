import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Read receipts through the app as it ships (PLAN W15.2; trace row CAP-receipts; PN 1.11.3, `receipts.md`; the
/// message menu's Seen by row, DESIGN 3.12): a message Alice sees in the open timeline of the window she brought forward
/// is receipted to tuwunel and nio; a message of hers that Bob read in nio lists him under Seen by in its More actions
/// menu.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReceiptCapabilityTests {
    /// Bob's message is in the room Alice opens with the window brought forward: once it has been on screen for the
    /// receipt gate's dwell (`AttentionFacts.seenDwell`, the test's to advance), tuwunel serves Alice's public `m.read` receipt on it for the main timeline, and nio's sync
    /// applies the same receipt.
    @Test(arguments: HomeserverKind.allCases) func readReceiptFromTheOpenTimelineReachesNioAndTuwunel(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let sent = try await bob.sendText("Lunch at noon?", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)

            // Act
            try await app.attend()
            try await app.settle("the window brought forward with Bob's message on screen") { true }
            try await scenario.server.timeline.advance(by: AttentionFacts.seenDwell)
            try await app.settle("Alice's receipt at tuwunel", untilAsync: {
                (try? await scenario.server.served(room, as: bob.account).receipts.contains { $0.user == alice.userID }) == true
            })
            let atTuwunel = try await scenario.server.served(room, as: bob.account).receipts.filter { $0.user == alice.userID }
            let atNio = try await bob.signals(in: room).receipts.filter { $0.user == alice.userID }

            // Assert
            #expect(atTuwunel == [CapabilityReceipt(user: alice.userID, event: sent, thread: "main")])
            #expect(atNio == [CapabilityReceipt(user: alice.userID, event: sent, thread: "main")])
        }
    }

    /// Alice sends a message; its More actions menu says nobody has seen it yet. Bob reads it in nio (tuwunel serves
    /// his receipt), and the menu opened again lists Bob under Seen by.
    @Test(arguments: HomeserverKind.allCases) func seenByInTheMessageMenuListsANioReader(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Lunch at noon?")
            try await app.settle("Alice's message placed") {
                (try? app.shownMessages().contains { $0.sender == alice.userID }) == true
            }
            let message = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            let unseen = try await app.seenBy(message)

            // Act
            try await bob.markRead(message, in: room)
            try await app.settle("Bob's receipt consumed") { true }
            let seen = try await app.seenBy(message)
            let atTuwunel = try await scenario.server.served(room, as: alice).receipts.filter { $0.user == bob.user }

            // Assert
            #expect(unseen == [])
            #expect(atTuwunel.map(\.event) == [message])
            #expect(seen == [bob.user])
        }
    }
}
