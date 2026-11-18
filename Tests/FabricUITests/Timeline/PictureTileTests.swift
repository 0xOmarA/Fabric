import AppKit
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// What a picture row's tile shows from its first moment (the owner's report of 2026-11-16: pictures "sometimes appear
/// as nothing in the messages"): the message's blurred preview when it carries one, else a tile a person can see, with
/// the file's name; Load with the size for a picture that waits for the person; why not, with Try Again where it can
/// help; and the row's height the same in every one of them. The timeline's real window and rows, with the image
/// source played by the test.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PictureTileTests {
    /// The room.
    static let room = try! RoomId("!tiles:example.org")
    /// A BlurHash of a 4 × 3 component preview, as clients send it in `info["xyz.amorgan.blurhash"]`.
    static let blurHash = "LEHV6nWB2yk8pyo0adR*.7kCMdnj"

    /// Alice's picture messages: one carrying a blurred preview, one without.
    static func messages() -> [ListsMessage] {
        [
            ListsMessage(
                "$plain-tile", in: room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"harbour.jpg","url":"mxc://example.org/harbour","info":{"w":800,"h":600,"size":300000}}"#,
                at: 1_700_000_100_000),
            ListsMessage(
                "$blur-tile", in: room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"sunset.jpg","url":"mxc://example.org/sunset","info":{"w":800,"h":600,"size":300000,"xyz.amorgan.blurhash":"\#(blurHash)"}}"#,
                at: 1_700_000_101_000),
        ]
    }

    /// Before anything arrives, a picture row shows its file's name on the tile, and one whose message carries a blurred
    /// preview shows that preview; neither is ever an empty box.
    @Test func aPictureRowShowsItsNameOrItsBlurredPreviewAtOnce() async throws {
        // Arrange
        let (window, store, _) = try await Self.window(named: "first-paint")

        // Act
        let plain = try #require(Self.row("$plain-tile", in: window))
        let blurred = try #require(Self.row("$blur-tile", in: window))

        // Assert
        #expect(plain.mediaBox.shown == .placeholder)
        #expect(plain.mediaBox.words == "harbour.jpg")
        guard case .preview(let preview) = blurred.mediaBox.shown else {
            Issue.record("the row with a blurred preview shows \(blurred.mediaBox.shown)")
            return
        }
        #expect(preview.width == BlurPreview.side)
        #expect(blurred.mediaBox.words.isEmpty)
        window.close()
        await store.release()
    }

    /// A tile whose picture could not be had says why in the row, with Try Again that reaches the source; one waiting for
    /// Load names the size and offers Load; and the row keeps its height through every state.
    @Test func aFailedOrWaitingTileSaysSoInTheRowAndKeepsItsHeight() async throws {
        // Arrange
        let (window, store, media) = try await Self.window(named: "failure")
        let row = TimelineRowID.item(.event(try EventId("$plain-tile")))
        let index = try #require(window.timeline.displayed.firstIndex { $0.id == row })
        let height = window.timeline.table.rect(ofRow: index).height
        let deliver = try #require(media.deliveries[row])

        // Act
        deliver(.failed(.connection))
        let failedRow = try #require(Self.row("$plain-tile", in: window))
        let failedWords = failedRow.mediaBox.words
        let tryAgainShown = !failedRow.mediaBox.action.isHidden
        let label = failedRow.accessibilityLabel() ?? ""
        failedRow.mediaBox.action.performClick(nil)
        deliver(.needsLoad(.valid(try ByteCount(4_500_000))))
        let loadTitle = failedRow.mediaBox.action.title
        let loadShown = !failedRow.mediaBox.action.isHidden
        deliver(.failed(.damaged))
        let damagedButton = !failedRow.mediaBox.action.isHidden

        // Assert
        #expect(failedWords == MediaTileFailure.connection.words)
        #expect(tryAgainShown)
        #expect(label.hasSuffix(MediaTileFailure.connection.words), "the row is read as \(label)")
        #expect(media.retried == [try #require(media.tokens[row])])
        #expect(loadTitle == L10n.mediaTileLoad())
        #expect(loadShown)
        #expect(!damagedButton, "Try Again offered for damaged bytes")
        #expect(window.timeline.table.rect(ofRow: index).height == height)
        window.close()
        await store.release()
    }

    /// A window over a store holding Alice's picture messages, its timeline's image source played by the test.
    static func window(named name: String) async throws -> (TimelineWindow, ListsStore, TimelineMediaInterestTests.RecordingMedia) {
        let media = TimelineMediaInterestTests.RecordingMedia()
        let store = try await ListsStore.make(named: name)
        try await store.join(room, name: "Tiles", members: [ListsStore.alice])
        try await store.sync(messages())
        let window = TimelineWindow(store: store, media: TimelineMediaInterest(source: media))
        _ = await window.show(room)
        window.layout()
        return (window, store, media)
    }

    /// The row view of `event`.
    static func row(_ event: String, in window: TimelineWindow) -> TimelineRowView? {
        guard let id = try? EventId(event), let index = window.timeline.displayed.firstIndex(where: { $0.id == .item(.event(id)) }) else {
            return nil
        }
        return window.timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView
    }
}
