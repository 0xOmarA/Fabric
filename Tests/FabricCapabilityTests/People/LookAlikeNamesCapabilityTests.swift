import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Look-alike names at tuwunel (hostile-input A8, the lead's rule of 2026-11-23): a second account of the same server takes
/// a display name that looks like a member's (a Cyrillic "А" for the Latin one) and writes in the same room; the window's
/// sender lines name both alone, with nothing beside either name: two people of the account's own server whose names
/// only look alike are two people with similar names.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LookAlikeNamesCapabilityTests {
    /// Alice ("Alice") and Mallory ("Аlice", its first letter Cyrillic), both on the account's server, each send a
    /// message to a room the account is in: both senders read as their names alone, with no aside.
    @Test func aSameServerLookAlikeIsNamedAloneWithNothingBeside() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let me = try await scenario.server.registerUser(prefix: "me")
            let alice = try await scenario.server.counterpart(prefix: "alice")
            let mallory = try await scenario.server.counterpart(prefix: "mallory")
            try await alice.setDisplayName("Alice")
            try await mallory.setDisplayName("\u{0410}lice")
            let room = try await scenario.server.createRoom(as: alice.account, CapabilityRoomSetup(name: "Plans", members: [me, mallory.account]))
            _ = try await alice.sendText("from alice", to: room)
            _ = try await mallory.sendText("from mallory", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(me)

            // Act
            try await app.open(room)
            try await app.settle("both messages under their senders' names") { (try? Self.senders(in: app))?.count == 2 }
            let senders = try Self.senders(in: app)

            // Assert
            #expect(senders == ["Alice", "\u{0410}lice"])
        }
    }

    /// The sender lines of the shown room's named messages from others, in order, each with what is drawn beside the
    /// name in brackets.
    static func senders(in app: CapabilityApp) throws -> [String] {
        try app.window.timeline.displayed.compactMap { item -> String? in
            guard case .message(let message) = item.content, message.header.authorship == .others else {
                return nil
            }
            let text = TimelineText.sender(message.header.senderLabel).revealForDisplay()
            guard !text.hasPrefix("@") else {
                return nil
            }
            return text + (message.header.senderAside.map { " [\($0.text)]" } ?? "")
        }
    }
}
