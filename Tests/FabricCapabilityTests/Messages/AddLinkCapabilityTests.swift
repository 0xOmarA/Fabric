import AppKit
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Add Link through the app as it ships: Alice's app composed from its composition root, Bob a nio client of the same
/// server. The message box's Add Link cell is pressed as VoiceOver presses it, the window's Add link prompt answers
/// with an address (the prompt is the window's own, scripted as the user's typing), and tuwunel holds the message as
/// the spec's formatted body with its plain fallback.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AddLinkCapabilityTests {
    /// Alice types "see site", selects "site", presses Add Link and gives an address, then presses Return: tuwunel holds
    /// an `m.text` whose `formatted_body` links "site" in `org.matrix.custom.html` and whose `body` keeps the words, and
    /// the prompt was asked with the selected word.
    @Test func addLinkFromTheMessageBoxReachesTuwunelAsAFormattedLink() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Links", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            app.prompts.linkAddress = "https://example.org/x"
            let surface = try app.window.pane.composerSurface
            let composer = try #require(try app.window.pane.composer)
            await app.act { surface.setFormattingShown(true) }
            try await app.type("see site")
            await app.act { composer.textView.setSelectedRange(NSRange(location: 4, length: 4)) }
            let cell = try #require(surface.formattingRow.cells.first { $0.accessibilityLabel() == VoiceOverText.withoutKeys(ComposerFormat.link.label) })

            // Act
            await app.act { _ = cell.accessibilityPerformPress() }
            try await app.pressReturn()
            let server = scenario.server
            try await app.settle("Alice's message at tuwunel", untilAsync: {
                (try? await server.contentHistory(of: room, as: bob.account).contains { $0.type == "m.room.message" && $0.sender == alice.userID }) == true
            })
            let sent = try await server.contentHistory(of: room, as: bob.account).filter { $0.type == "m.room.message" && $0.sender == alice.userID }

            // Assert
            #expect(app.prompts.linkTexts == ["site"])
            #expect(sent.map(\.content["msgtype"]) == ["m.text"])
            #expect(sent.map(\.content["format"]) == ["org.matrix.custom.html"])
            #expect(sent.map(\.content["formatted_body"]) == ["see <a href=\"https://example.org/x\">site</a>"])
            let body = try #require(sent.first?.content["body"])
            #expect(body.hasPrefix("see site"))
        }
    }
}
