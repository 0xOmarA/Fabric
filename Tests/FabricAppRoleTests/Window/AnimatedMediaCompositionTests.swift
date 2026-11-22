import AppKit
import CoreImage
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricMedia
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

/// A GIF follows the account's ordinary timeline media path and advances in its row without being opened.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AnimatedMediaCompositionTests {
    /// A thumbnail that the server flattened must not be the last source of a GIF the client can download.
    @Test func receivedGIFLoadsAndMovesWithoutOpening() async throws {
        // Arrange
        let gif = try Self.picture(animated: true)
        let thumbnail = try Self.picture(animated: false)
        let message = SceneMessage(
            room: try RoomId("!room0:fabric.test"), id: "$dance:fabric.test", type: "m.room.message",
            content: Self.messageContent(size: gif.count),
            timestamp: 1_700_000_100_000)
        let open = try await OpenWindow.launch(rooms: 1, extra: [message]) { scene, account in
            try await scene.recordFacts(versions: ["v1.11"], of: account.key)
        }
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/thumbnail/fabric.test/dance", status: 200, bytes: Array(thumbnail))
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/dance", status: 200, bytes: Array(gif))

        // Act
        open.window.timeline.tileAnimations = TileAnimationContext(
            time: open.scene.time.timeSource, options: .fixed(.standard), surroundings: .fixed(window: .visible))
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let row = try #require(Self.mediaRow(in: open))
        // The flattened thumbnail has the same pixels as the animation's first frame.
        await open.scene.settle { row.mediaBox.player != nil }
        await open.scene.time.settle()
        let initial = row.mediaBox.drawnImage
        await open.scene.time.advance(by: .milliseconds(110))
        let later = row.mediaBox.drawnImage
        let paths = open.scene.transport.paths
        await open.close()

        // Assert
        #expect(paths.contains { $0.contains("/media/download/fabric.test/dance") })
        #expect(initial != nil)
        #expect(later != nil && later !== initial)
        #expect(initial?.dataProvider?.data.map { $0 as Data } != later?.dataProvider?.data.map { $0 as Data })
    }

    /// A GIF from history plays even when its row is created in the thread card instead of the main transcript.
    @Test func aGIFThreadRootAnimatesInTheCard() async throws {
        // Arrange
        let root = try EventId("$dance:fabric.test")
        let room = try RoomId("!room0:fabric.test")
        let gif = try Self.picture(animated: true)
        let message = SceneMessage(
            room: room, id: root.rawValue, type: "m.room.message", content: Self.messageContent(size: gif.count),
            timestamp: 1_700_000_100_000)
        let open = try await OpenWindow.launch(rooms: 1, extra: [message])
        open.scene.transport.answer(
            .get, pathPrefix: "/_matrix/client/v1/media/thumbnail/fabric.test/dance", status: 200, bytes: Array(gif))
        open.scene.transport.answer(
            .get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/dance", status: 200, bytes: Array(gif))
        let card = open.window.threadCard.timeline
        card.tileAnimations = TileAnimationContext(
            time: open.scene.time.timeSource, options: .fixed(.standard), surroundings: .fixed(window: .visible))

        // Act
        try await open.showRoomWithRows(room)
        await open.scene.settled { open.window.openThread(root, in: open.timelineKey) }
        await open.scene.settle { Self.mediaRow(in: open, timeline: card)?.mediaBox.player != nil }
        let box = Self.mediaRow(in: open, timeline: card)?.mediaBox
        await open.scene.time.settle()
        let firstFrame = box?.drawnImage
        await open.scene.time.advance(by: .milliseconds(110))
        let nextFrame = box?.drawnImage
        await open.close()

        // Assert
        #expect(firstFrame != nil)
        #expect(nextFrame != nil && nextFrame !== firstFrame)
    }

    /// The image event body shared by the conversation and the thread fixture.
    private static func messageContent(size: Int) -> String {
        #"{"msgtype":"m.image","body":"dance.gif","url":"mxc://fabric.test/dance","info":{"mimetype":"image/gif","w":64,"h":48,"size":\#(size)}}"#
    }

    /// The media row placed by AppKit in the composed window.
    private static func mediaRow(in open: OpenWindow, timeline: TimelineViewController? = nil) -> TimelineRowView? {
        let timeline = timeline ?? open.window.timeline
        open.window.window?.layoutIfNeeded()
        timeline.view.layoutSubtreeIfNeeded()
        var media: TimelineRowView?
        timeline.table.enumerateAvailableRowViews { view, _ in
            if let row = view as? TimelineRowView, !row.mediaBox.isHidden {
                media = row
            }
        }
        return media
    }

    /// A 64 × 48 still thumbnail or two opaque GIF frames with a tenth of a second per frame.
    private static func picture(animated: Bool) throws -> Data {
        let data = NSMutableData()
        let type = animated ? UTType.gif : UTType.png
        let count = animated ? 2 : 1
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, count, nil))
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 48)
        let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
        let colors = [CIColor(red: 1, green: 0, blue: 0), CIColor(red: 0, green: 0, blue: 1)]
        for color in colors.prefix(count) {
            let frame = CIImage(color: color).cropped(to: bounds)
            CGImageDestinationAddImage(destination, try #require(context.createCGImage(frame, from: bounds)), properties)
        }
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
