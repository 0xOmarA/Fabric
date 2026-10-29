import AppKit
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// An incoming sticker in the production timeline (`stickers.md` 24 to 25: clients display the image from the event URL
/// in the timeline): its row reserves the box its declared size gives before the image arrives, and the timeline's
/// media interest asks for its image as it does for a photo.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct StickerMediaInterestTests {
    /// The room.
    static let room = try! RoomId("!stickers:example.org")

    /// A synced `m.sticker` of 200 × 100 pixels is a media row whose reserved box is 200 × 100 points, and the viewport
    /// reaching it subscribes its image with its own mxc source.
    @Test func stickerRowReservesItsBoxAndRequestsItsImage() async throws {
        // Arrange
        let store = try await ListsStore.make(named: "sticker")
        try await store.join(Self.room, name: "Stickers", members: [ListsStore.alice])
        try await store.sync([
            ListsMessage(
                "$sticker", in: Self.room, from: ListsStore.alice, type: "m.sticker",
                content: Hoisted.literal1, at: 1_700_000_100_000)
        ])
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let row = window.timeline.displayed.first { $0.id == .item(.event(try! EventId("$sticker"))) }
        window.close()
        await store.release()
        let media = TimelineMediaInterestTests.RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let sticker = try #require(row)

        // Act
        let kind = TimelineRowMetrics.kind(of: sticker)
        interest.viewportChanged(
            frames: [RowFrame(item: sticker, rect: NSRect(x: 0, y: 0, width: 600, height: 136))], viewport: NSRect(x: 0, y: 0, width: 600, height: 600))
        let subscribed = media.subscribed
        interest.releaseAll()

        // Assert
        guard case .media(let box) = kind else {
            Issue.record("the sticker row reserves no media box: \(kind)")
            return
        }
        #expect(box.width == 200)
        #expect(box.height == 100)
        #expect(subscribed == [sticker.id])
        if case .media(let item) = sticker.content {
            #expect(item.kind == .sticker)
            #expect(item.media.source == .plain(try MxcUri("mxc://example.org/cat")))
        } else {
            Issue.record("the sticker is not a media row: \(sticker.content)")
        }
    }
}

/// The JSON texts of this file's tests whose URLs hold `//`, kept outside the test bodies.
private enum Hoisted {
    /// A fixture text.
    static let literal1 = #"{"body":"waving cat","url":"mxc://example.org/cat","info":{"w":200,"h":100,"mimetype":"image/png"}}"#
}
