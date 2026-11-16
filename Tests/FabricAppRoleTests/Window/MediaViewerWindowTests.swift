import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTextLayout
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Images and video open in Fabric's own viewer inside the main window (DESIGN.md C71, the owner's order of 2026-11-16),
/// in the production window over a scripted homeserver: a click on a message's picture, Return and Space open it at once
/// with the row's picture while the original is fetched; closing gives the keyboard back to the transcript; a sticker
/// opens nothing; a file still opens Quick Look; the click that only brings Fabric forward opens nothing.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MediaViewerWindowTests {
    /// A click on a message's picture opens the viewer over the window with the row's picture before the original, whose
    /// download the server holds; when the server answers, the original replaces it. No Quick Look and no window of its
    /// own opens.
    @Test func aClickOnAPictureOpensTheViewerWithThePreviewBeforeTheOriginal() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/thumbnail/fabric.test/beach", status: 200, bytes: Self.png)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        await open.scene.settle { Self.drawsPicture(at: index, in: open.window) }

        // Act
        try Self.click(at: index, in: open.window)
        await open.scene.settle { MediaViewer.showing(in: window)?.view.phase == .loading(.waiting) || MediaViewer.showing(in: window)?.view.phase == .loading(.downloading(nil)) }
        let viewer = try #require(MediaViewer.showing(in: window))
        let beforeOriginal = (viewer.view.showsPicture, viewer.view.showsOriginal, viewer.view.title.stringValue)
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/beach", status: 200, bytes: Self.png)
        await open.scene.settle { viewer.view.showsOriginal }
        let afterOriginal = viewer.view.phase
        let quickLooks = open.session.viewing.quickLookWindows + open.session.viewing.playerWindows
        viewer.close()
        await open.close()

        // Assert
        #expect(beforeOriginal == (true, false, "beach.png"))
        #expect(afterOriginal == .shown)
        #expect(quickLooks == 0)
    }

    /// Return and Space on a selected picture open the viewer; closing it with Escape gives the keyboard back to the
    /// transcript, the arrows' selection kept.
    @Test func returnAndSpaceOpenTheViewerAndEscapeGivesTheTranscriptBack() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let table = open.window.timeline.table
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        var opened: [Bool] = []
        var gaveBack: [Bool] = []

        // Act
        for key in [TranscriptKey.return, .space] {
            window.makeFirstResponder(table)
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            _ = table.onSelectionKey(key)
            let viewer = MediaViewer.showing(in: window)
            opened.append(viewer != nil && window.firstResponder === viewer?.view)
            _ = viewer?.key(try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)))
            gaveBack.append(MediaViewer.showing(in: window) == nil && window.firstResponder === table && table.selectedRow == index)
        }
        await open.close()

        // Assert
        #expect(opened == [true, true])
        #expect(gaveBack == [true, true])
    }

    /// While the viewer shows, VoiceOver reaches only the viewer in the window's field, never the conversation behind it.
    @Test func voiceOverReachesOnlyTheViewer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))

        // Act
        try Self.click(at: index, in: open.window)
        let viewer = try #require(MediaViewer.showing(in: window))
        let reached = window.contentView?.accessibilityChildren() ?? []
        viewer.close()
        let afterwards = window.contentView?.accessibilityChildren() ?? []
        await open.close()

        // Assert
        #expect(reached.count == 1 && (reached.first as? NSView) === viewer.view)
        #expect(!afterwards.contains { ($0 as? NSView) === viewer.view })
    }

    /// A sticker never opens the viewer or Quick Look: a click on it and Space on it open nothing.
    @Test func aStickerOpensNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$cat:fabric.test", name: "cat", type: "m.sticker")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$cat:fabric.test", in: open.window))
        let row = open.window.timeline.displayed[index]

        // Act
        try? Self.click(at: index, in: open.window)
        open.window.pane.openRow(row, in: open.timelineKey)
        await open.commandsSettled()
        let viewers = (MediaViewer.showing(in: window), open.session.viewing.quickLookWindows, open.window.statistics.mediaOpens)
        await open.close()

        // Assert
        #expect(viewers.0 == nil)
        #expect(viewers.1 == 0 && viewers.2 == 0)
    }

    /// A file that is not an image or a video still opens Quick Look, never the viewer.
    @Test func aFileStillOpensQuickLook() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$notes:fabric.test", name: "notes", type: "m.file")])
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/notes", status: 200, bytes: Array("notes".utf8))
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$notes:fabric.test", in: open.window))

        // Act
        open.window.pane.openRow(open.window.timeline.displayed[index], in: open.timelineKey)
        await open.scene.settle { open.window.statistics.mediaFilesOpened + open.window.statistics.mediaOpenFailures == 1 }
        let shown = (MediaViewer.showing(in: window), open.window.statistics.mediaFilesOpened, open.session.viewing.quickLookWindows)
        await open.close()

        // Assert
        #expect(shown.0 == nil)
        #expect(shown.1 == 1 && shown.2 == 1)
    }

    /// The click that only brings Fabric forward from another app opens nothing: the picture's box under the pointer
    /// refuses that click, and a press the table itself took as a first click (AppKit asks the table about it, as on the
    /// row around the picture) opens no picture either; the next click on the same picture opens it. The content view fills
    /// the window, so the window's coordinates are the ones its `hitTest` takes.
    @Test func theFirstClickOnAPictureOpensNothingAndTheNextOpensIt() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let table = open.window.timeline.table
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        let point = try Self.pictureMiddle(at: index, in: open.window)
        let hit = window.contentView?.hitTest(point)
        let first = try #require(Self.press(at: point, in: window, number: 1))
        let second = try #require(Self.press(at: point, in: window, number: 2))

        // Act
        let takes = hit?.acceptsFirstMouse(for: first)
        _ = table.acceptsFirstMouse(for: first)
        table.pressEnded(first)
        let afterFirst = MediaViewer.showing(in: window)
        table.pressEnded(second)
        let afterSecond = MediaViewer.showing(in: window)
        afterSecond?.close()
        await open.close()

        // Assert
        #expect(hit is MediaBoxView, "\(String(describing: hit))")
        #expect(takes == false)
        #expect(afterFirst == nil)
        #expect(afterSecond != nil)
    }

    /// A picture opened from a search result starts alone and then pages through its conversation's pictures as the
    /// room's gallery reads them, oldest first, still showing the one opened.
    @Test func aPictureFromSearchPagesThroughItsConversationsPictures() async throws {
        // Arrange
        let ids = ["$one:fabric.test", "$two:fabric.test", "$three:fabric.test"]
        let open = try await OpenWindow.launch(
            rooms: 1, extra: ids.enumerated().map { Self.media($0.element, name: "p\($0.offset)", type: "m.image", at: Int64($0.offset)) })
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$two:fabric.test", in: open.window))
        guard case .media(let item) = open.window.timeline.displayed[index].content else {
            throw MediaViewerWindowFixtureError.notMedia
        }

        // Act
        let opened = open.window.openSearchResult(item, room: open.rooms[0], account: open.account.key)
        let viewer = try #require(MediaViewer.showing(in: window))
        let first = viewer.sequence.items.count
        await open.scene.settle { viewer.sequence.items.count == 3 }
        let paged = (viewer.sequence.items.map(\.id.rawValue), viewer.sequence.current.id.rawValue, viewer.view.previousButton.isHidden, viewer.view.nextButton.isHidden)
        viewer.close()
        await open.close()

        // Assert
        #expect(opened && first == 1)
        #expect(paged.0 == ids)
        #expect(paged.1 == "$two:fabric.test")
        #expect(!paged.2 && !paged.3)
    }

    /// While the viewer shows a picture, View's Bigger, Smaller and Actual Size read Zoom In, Zoom Out and Actual Size and
    /// zoom the picture, leaving the transcript's text size alone; for a video they are absent; before and after, they
    /// are the text size items. File › Close Viewer (the window's delegate asked to close) closes the viewer, not the
    /// window. The More menu holds the window's Share.
    @Test func viewerMenusOnlyWhileOpen() async throws {
        // Arrange
        let open = try await OpenWindow.launch(
            rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image"), Self.media("$clip:fabric.test", name: "clip", type: "m.video", at: 5)])
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        let window = try #require(controller.window)
        let bigger = MenuBarItem.action(.makeTextBigger)
        let textSize = controller.textLayout.style.textSize
        let before = controller.appearance(of: bigger)

        // Act
        try Self.click(at: try #require(Self.row("$beach:fabric.test", in: controller)), in: controller)
        let viewer = try #require(MediaViewer.showing(in: window))
        let onImage = (controller.appearance(of: bigger), controller.appearance(of: .action(.makeTextSmaller)), controller.appearance(of: .action(.makeTextActualSize)))
        let scale = viewer.view.picture.zoom?.scale
        controller.perform(.bigger)
        let zoomed = viewer.view.picture.zoom?.scale
        let more = viewer.moreMenu().items.map(\.title)
        let shareShown = !viewer.view.shareButton.isHidden
        viewer.perform(.next)
        let onVideo = controller.appearance(of: bigger)
        let windowStays = controller.router.windowShouldClose(window)
        let closed = MediaViewer.showing(in: window) == nil
        let after = controller.appearance(of: bigger)
        await open.close()

        // Assert
        #expect(before == after && before != .titled(L10n.mediaViewerZoomIn()))
        #expect(onImage.0 == .titled(L10n.mediaViewerZoomIn()))
        #expect(onImage.1 == .titled(L10n.mediaViewerZoomOut()))
        #expect(onImage.2 == .titled(L10n.mediaViewerActualSize()))
        #expect(scale != nil && zoomed.map { $0 > scale ?? 0 } == true)
        #expect(controller.textLayout.style.textSize == textSize)
        #expect(more.contains(StandInSharing.title) && shareShown, "\(more)")
        #expect(onVideo == .absent)
        #expect(!windowStays && closed)
    }

    // MARK: Fixtures

    /// A media message of the shown room, `name` on the homeserver, of message type `type` (`m.sticker` is an event
    /// type, the others message types).
    static func media(_ id: String, name: String, type: String, at offset: Int64 = 0) -> SceneMessage {
        let room = try! RoomId("!room0:fabric.test")
        let info = #""info":{"mimetype":"image/png","w":400,"h":300,"size":1234}"#
        if type == "m.sticker" {
            return SceneMessage(
                room: room, id: id, type: "m.sticker", content: #"{"body":"\#(name)","url":"mxc://fabric.test/\#(name)",\#(info)}"#,
                timestamp: 1_700_000_100_000 + offset * 1_000)
        }
        let file = type == "m.file" ? #","info":{"mimetype":"text/plain","size":5}"# : "," + info
        return SceneMessage(
            room: room, id: id, type: "m.room.message",
            content: #"{"msgtype":"\#(type)","body":"\#(name)\#(type == "m.file" ? ".txt" : ".png")","url":"mxc://fabric.test/\#(name)"\#(file)}"#,
            timestamp: 1_700_000_100_000 + offset * 1_000)
    }

    /// The index of the media row of `event`.
    static func row(_ event: String, in window: MainWindowController) -> Int? {
        window.timeline.displayed.firstIndex { if case .media(let media) = $0.content { media.header.event.rawValue == event } else { false } }
    }

    /// Whether the row at `index` draws its picture.
    static func drawsPicture(at index: Int, in window: MainWindowController) -> Bool {
        window.timeline.table.layoutSubtreeIfNeeded()
        return (window.timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView)?.mediaFrame != nil
            && window.timeline.environment.media?.image(for: window.timeline.displayed[index].id) != nil
    }

    /// The middle of the picture of the row at `index`, in window coordinates.
    static func pictureMiddle(at index: Int, in window: MainWindowController) throws -> CGPoint {
        let table = window.timeline.table
        table.scrollRowToVisible(index)
        table.layoutSubtreeIfNeeded()
        let row = try #require(table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView)
        let frame = try #require(row.mediaFrame)
        return row.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
    }

    /// A single click on the picture of the row at `index`, as the table hands it on.
    static func click(at index: Int, in window: MainWindowController) throws {
        let table = window.timeline.table
        let point = try pictureMiddle(at: index, in: window)
        table.clicked(at: table.convert(point, from: nil))
    }

    /// A left mouse-down at `point` of `window`, numbered `number`.
    static func press(at point: CGPoint, in window: NSWindow, number: Int) -> NSEvent? {
        NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: TimeInterval(number), windowNumber: window.windowNumber, context: nil,
            eventNumber: number, clickCount: 1, pressure: 1)
    }

    /// A 1 × 1 PNG.
    static let png: [UInt8] = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!)
}

/// A fixture that is not what the test built.
enum MediaViewerWindowFixtureError: Error {
    /// A media row was expected.
    case notMedia
}
