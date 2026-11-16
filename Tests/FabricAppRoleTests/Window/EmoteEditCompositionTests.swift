import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricRichText
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Editing a message that holds a custom emoji in place, through the production window (DESIGN.md C57 "Custom emotes in
/// the field", C61): the edit box shows the emoji as the pack's picture, read through the account's media repository as
/// the message box reads it, and keeps it in the edited message.
///
/// Breakage (recorded 2026-11-16, the app before this branch's fix): the edit box was given no image source, so the
/// emoji drew as an empty square; the picture was never asked for and the expectation on the drawn image failed.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EmoteEditCompositionTests {
    /// The emoji's content URI, used by no other test, so the shared emoji images hold it only once this edit drew it.
    nonisolated static let source = "mxc:" + "//fabric.test/editcat"
    /// The account's own message holding the emoji.
    nonisolated static let content =
        #"{"msgtype":"m.text","body":"hi :cat_wave:","format":"org.matrix.custom.html","formatted_body":"hi <img data-mx-emoticon src=\"\#(source)\" alt=\"a cat\" title=\"cat_wave\" height=\"32\">"}"#
    /// A one-pixel picture the homeserver serves for the emoji.
    nonisolated static let png = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!)

    /// Edit in place loads the message with its emoji as an emote attachment and draws the emoji's picture, which the
    /// homeserver served.
    @Test func editInPlaceDrawsTheMessagesCustomEmoji() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let own = SceneMessage(room: room, id: "$own:fabric.test", type: "m.room.message", content: Self.content, timestamp: 1_700_000_100_000, sender: AppScene.me)
        let open = try await OpenWindow.launch(rooms: 1, extra: [own])
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/thumbnail/fabric.test/editcat", status: 200, bytes: Self.png)
        try await open.showRoomWithRows(room)
        let window = open.window
        let index = try #require(window.timeline.displayed.firstIndex { TimelineActionsTests.isOwnMessage($0) })
        let source = try MxcUri(Self.source)

        // Act
        window.pane.perform(.edit, on: window.timeline.displayed[index], in: open.timelineKey)
        let editor = try #require(window.pane.inlineEditor)
        // The media repository's fetch waits on the scene's clock: its deadlines are passed in order until the picture arrives.
        await open.scene.run(until: { EmoteImageCache.shared.image(for: source) != nil }, passingAtMost: 10)
        let asked = open.scene.transport.urls.filter { $0.contains("editcat") }
        let loaded = editor.composer.textView.document
        let drawn = EmoteImageCache.shared.image(for: source)
        await open.close()

        // Assert
        #expect(loaded == RichDocument(blocks: [.paragraph([.text("hi "), .inlineImage(source, alt: UserText("a cat"), kind: .customEmote(title: UserText("cat_wave")))])]))
        #expect(drawn?.width == 1, "the picture's requests: \(asked)")
    }
}
