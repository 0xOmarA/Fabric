import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Look-alike names at tuwunel (hostile-input A8): a second account takes a display name that looks like a member's
/// (a Cyrillic "А" for the Latin one) and writes in the same room; the window's sender lines name both with their user
/// IDs.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LookAlikeNamesCapabilityTests {
    /// Alice ("Alice") and Mallory ("Аlice", its first letter Cyrillic) each send a message to a room the account is in:
    /// both messages' senders read with their user IDs.
    @Test func aSecondAccountUnderALookAlikeNameIsShownWithItsID() async throws {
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
            try await app.settle("both messages with their senders' IDs") { (try? Self.senders(in: app))?.count == 2 }
            let senders = try Self.senders(in: app)

            // Assert
            #expect(senders == ["Alice (\(alice.user.rawValue))", "\u{0410}lice (\(mallory.user.rawValue))"])
        }
    }

    /// The sender lines of the shown room's messages from others, in order, once both carry an ID.
    static func senders(in app: CapabilityApp) throws -> [String] {
        try app.window.timeline.displayed.compactMap { item -> String? in
            guard case .message(let message) = item.content, message.header.authorship == .others else {
                return nil
            }
            let text = TimelineText.sender(message.header.senderLabel).revealForDisplay()
            return text.hasSuffix(")") ? text : nil
        }
    }
}
