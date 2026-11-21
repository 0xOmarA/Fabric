import AppKit
import FabricComponents
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing
import UniformTypeIdentifiers

@testable import FabricUI

/// What reaches the system under a picture's name (the owner's report of 2026-11-16, row C8 of 2026-11-17): a picture
/// sent as "IMG_<id>" with `image/png` is shown under the name it was sent with, in its row and in the viewer, and every
/// path that hands it to the system (Save, the viewer's Share, a drag out of the Files tab, the opened file's title) names
/// it "IMG_<id>.png" with the PNG type.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HandedFileNameTests {
    /// A picture sent without an extension is shown under its sent name and handed to the system named with its type.
    @Test func aPictureSentWithoutAnExtensionReachesTheSystemNamedWithItsType() throws {
        // Arrange
        let media = MediaMessage(
            url: try ImageLoadingRig.uri("photo"),
            info: MediaInfo(byteCount: .valid(try ByteCount(3_000)), mimeType: .hint(try MIMEType("image/png"))))
        let entry = GalleryEntry(try ImageLoadingRig.item(media, name: "IMG_31be47"))

        // Act
        let promise = FilesFilePromise(entry: entry) { _, _, finished in finished(.failed) }

        // Assert
        #expect(entry.fileName.value == "IMG_31be47")
        #expect(entry.shownName == "IMG_31be47")
        #expect(entry.saveName == "IMG_31be47.png")
        #expect(entry.suggestedSaveName == "IMG_31be47.png")
        #expect(promise.fileName == "IMG_31be47.png")
        #expect(promise.fileType == UTType.png.identifier)
    }

    /// A picture sent as "IMG_31be47" with `image/png` in `room`.
    static func picture(in room: RoomId) -> ListsMessage {
        ListsMessage(
            "$img", in: room, from: ListsStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.image","body":"IMG_31be47","url":"mxc://example.org/img","info":{"mimetype":"image/png","w":64,"h":48,"size":3000}}"#,
            at: 1_700_000_100_000)
    }

    /// The same picture is labelled by the name it was sent with in all five places that show it: its message row's file
    /// name line, the viewer's title, the Files tab's row, the gallery cell and search's preview title; only what is handed
    /// to the system carries the type.
    @Test func everyLabelShowsTheNameAsSent() async throws {
        // Arrange
        let room = try RoomId("!labels:example.org")
        let store = try await ListsStore.make(named: "labels")
        try await store.join(room, name: "Labels", members: [ListsStore.alice])
        try await store.sync([Self.picture(in: room)])
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        window.layout()
        let rig = try ImageLoadingRig(named: "labels-files")

        // Act
        let row = try #require(PictureTileTests.row("$img", in: window))
        let rowLine = row.drawnLines.first { $0.style == .fileName }?.text
        let item = try #require(window.timeline.displayed.compactMap { item -> MediaItem? in
            if case .media(let media) = item.content { media } else { nil }
        }.first)
        let entry = GalleryEntry(item)
        let viewer = MediaViewerView()
        viewer.show(try #require(MediaViewerItem(item)), preview: nil, position: 1, count: 1, hasPrevious: false, hasNext: false)
        let document = FilesDocumentItem()
        document.configure(entry, day: "Today", files: rig.repository, limit: 0, onOpen: {})
        let cell = GalleryItem()
        cell.configure(entry, files: rig.repository, limit: 0, onOpen: { _ in })
        let series = try #require(QuickLookSeries(entries: [entry], index: 0))
        let preview = try #require(QuickLookSeriesWindowController(series: series, open: { _ in .failure(.interrupted) }, onClose: { _ in }))
        let previewTitle = preview.window?.title
        preview.window?.close()

        // Assert
        #expect(rowLine == "IMG_31be47")
        #expect(viewer.title.stringValue == "IMG_31be47")
        #expect(document.nameLabel.stringValue == "IMG_31be47")
        #expect(cell.nameLabel.stringValue == "IMG_31be47")
        #expect(previewTitle == "IMG_31be47")
        #expect(entry.saveName == "IMG_31be47.png")
        window.close()
        await store.release()
        try await rig.end()
    }
}
