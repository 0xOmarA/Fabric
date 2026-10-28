import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import FabricUI
import Testing

/// Inline pictures and received custom emotes in the composed window (ES 1.7.4, 1.8.1, `image_packs.md`): the timeline's
/// message text asks the shown account's media repository for each emote's thumbnail, through the same repository,
/// cache pools and authenticated-media path as image rows, and never fetches an `img` whose source is not `mxc`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InlineImageCompositionTests {
    /// A received message holding a custom emote.
    static let emoteContent =
        #"{"msgtype":"m.text","body":"hi :cat_wave:","format":"org.matrix.custom.html","formatted_body":"hi <img data-mx-emoticon src=\"mxc://fabric.test/cat\" alt=\"cat\" title=\"cat_wave\" height=\"32\">"}"#
    /// A received message holding an `img` whose source is a web URL.
    static let webContent =
        #"{"msgtype":"m.text","body":"look","format":"org.matrix.custom.html","formatted_body":"look <img src=\"https://evil.test/x.png\" alt=\"x\">"}"#
    /// The path of the emote's thumbnail on the homeserver.
    static let catThumbnail = "/media/thumbnail/fabric.test/cat"
    /// The host of the web image.
    static let webHost = "evil.test"

    /// Lays the window out, as a display pass would, and counts the timeline's row views that show prepared text.
    static func rowsShowingText(in open: OpenWindow) -> Int {
        open.window.window?.layoutIfNeeded()
        open.window.timeline.view.layoutSubtreeIfNeeded()
        var shown = 0
        open.window.timeline.table.enumerateAvailableRowViews { view, _ in
            if let row = view as? TimelineRowView, row.textView.text != nil {
                shown += 1
            }
        }
        return shown
    }

    /// A shown room's received custom emote is asked for once through the window's inline images, which reach the
    /// account's repository: the homeserver is asked for the emote's thumbnail, and nothing is asked of the web image's
    /// host.
    @Test func receivedCustomEmoteAsksTheAccountsRepositoryForItsThumbnail() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let messages = [
            SceneMessage(room: room, id: "$emote:fabric.test", type: "m.room.message", content: Self.emoteContent, timestamp: 1_700_000_100_000),
            SceneMessage(room: room, id: "$web:fabric.test", type: "m.room.message", content: Self.webContent, timestamp: 1_700_000_101_000),
        ]
        let open = try await OpenWindow.launch(rooms: 1, extra: messages)

        // Act
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { Self.rowsShowingText(in: open) >= 2 }
        let asked = open.window.inlineImages.held
        await open.scene.settle { asked == 0 || open.scene.transport.paths.contains { $0.contains(Self.catThumbnail) } }
        let urls = open.scene.transport.urls
        await open.close()

        // Assert
        #expect(asked == 1)
        #expect(urls.contains { $0.contains(Self.catThumbnail) })
        #expect(!urls.contains { $0.contains(Self.webHost) })
    }
}
