import AppKit
import FabricComponents
import FabricAPI
import FabricAppRole
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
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
    /// The viewer shows the row's picture before the original, even if the click beat the thumbnail to the row.
    /// When the server answers, the original replaces it. No Quick Look or separate window opens.
    @Test(arguments: [false, true])
    func aClickOnAPictureOpensTheViewerWithThePreviewBeforeTheOriginal(earlyClick: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        let thumbnail = "/_matrix/client/v1/media/thumbnail/fabric.test/beach"
        if !earlyClick { open.scene.transport.answer(.get, pathPrefix: thumbnail, status: 200, bytes: Self.png) }
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        if !earlyClick { await open.scene.settle { Self.drawsPicture(at: index, in: open.window) } }

        try await open.scene.settled(throwing: {
            _ = try Self.click(at: index, in: open.window)
        })
        await open.scene.settle { MediaViewer.showing(in: window)?.view.phase == .loading(.waiting) || MediaViewer.showing(in: window)?.view.phase == .loading(.downloading(nil)) }
        let viewer = try #require(MediaViewer.showing(in: window))
        if earlyClick {
            #expect(!viewer.view.showsPicture)
            open.scene.transport.answer(.get, pathPrefix: thumbnail, status: 200, bytes: Self.png)
            await open.scene.settle { viewer.view.showsPicture }
        }
        let beforeOriginal = (viewer.view.showsPicture, viewer.view.showsOriginal, viewer.view.shownName)
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/beach", status: 200, bytes: Self.png)
        await open.scene.settle { viewer.view.showsOriginal }
        let afterOriginal = viewer.view.phase
        let quickLooks = open.session.viewing.quickLookWindows + open.session.viewing.playerWindows
        viewer.close()
        await open.close()

        #expect(beforeOriginal == (true, false, "beach.png"))
        #expect(afterOriginal == .shown)
        #expect(quickLooks == 0)
    }

    /// More's Open in Preview hands Preview a copy of the original named as Save… names it, with the received-file mark,
    /// `0600` in a `0700` folder of the account's private temporary area; the copy stays while Fabric runs, since Preview reads it, and is deleted
    /// when the account's media close at quit. No app of this Mac starts: the window's opener is the scene's stand-in.
    @Test func openInPreviewHandsPreviewAMarkedCopyThatGoesAtQuit() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/thumbnail/fabric.test/beach", status: 200, bytes: Self.png)
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/beach", status: 200, bytes: Self.png)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        await open.scene.settle { Self.drawsPicture(at: index, in: open.window) }
        try await open.scene.settled(throwing: {
            _ = try Self.click(at: index, in: open.window)
        })
        await open.scene.settle { MediaViewer.showing(in: window)?.view.showsOriginal == true }
        let viewer = try #require(MediaViewer.showing(in: window))

        let menu = viewer.moreMenu()
        let item = try #require(menu.items.firstIndex { $0.title == L10n.mediaViewerOpenInPreview() }, "More offers Open in Preview: \(menu.items.map(\.title))")
        let enabled = menu.items[item].isEnabled
        menu.performActionForItem(at: item)
        await open.scene.settle { !open.scene.links.files.isEmpty }
        let handed = open.scene.links.files
        let file = try #require(handed.first?.file)
        let bytes = try Data(contentsOf: file)
        let agent = ReceivedFileSafetyCompositionTests.quarantineAgent(of: file)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions] as? Int
        let folderMode = try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path(percentEncoded: false))[.posixPermissions] as? Int
        let temporary = open.session.surface.media.temporary.directory.path(percentEncoded: false)
        viewer.close()
        let keptAfterClosing = FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        await open.close()
        let keptAfterQuit = FileManager.default.fileExists(atPath: file.path(percentEncoded: false))

        #expect(enabled)
        #expect(handed.map(\.application) == [ViewerApplication.preview])
        #expect(file.lastPathComponent == "beach.png")
        #expect(Array(bytes) == Self.png)
        #expect(agent == "Fabric", "the copy carries the received-file mark")
        #expect(mode == 0o600 && folderMode == 0o700, "only this user reads the copy: file \(String(describing: mode)), folder \(String(describing: folderMode))")
        #expect(file.path(percentEncoded: false).hasPrefix(temporary), "\(file.path) is in the account's temporary area \(temporary)")
        #expect(open.scene.links.links.isEmpty)
        #expect(keptAfterClosing, "Preview reads the copy while it shows it")
        #expect(!keptAfterQuit, "the copy goes when the account's media close")
    }

    /// While the viewer shows a message's picture, the conversation keeps the row's picture however far the transcript
    /// moves (here a viewport with no row in range, which gives every other picture back); once the viewer closes, the
    /// row's picture is given back as any row out of range is.
    @Test func theViewerKeepsTheRowsPictureWhileItShowsIt() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/thumbnail/fabric.test/beach", status: 200, bytes: Self.png)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        await open.scene.settle { Self.drawsPicture(at: index, in: open.window) }
        let media = try #require(open.window.timeline.environment.media)
        let row = TimelineRowID.item(.event(try EventId("$beach:fabric.test")))
        let farAway = NSRect(x: 0, y: 1_000_000, width: 600, height: 400)

        try await open.scene.settled(throwing: {
            _ = try Self.click(at: index, in: open.window)
        })
        await open.scene.settle { MediaViewer.showing(in: window) != nil }
        media.viewportChanged(frames: [], viewport: farAway)
        let keptWhileShown = media.image(for: row) != nil
        MediaViewer.showing(in: window)?.close()
        let afterClose = media.image(for: row) != nil
        await open.close()

        #expect(keptWhileShown, "the row's picture is kept while the viewer shows it")
        #expect(!afterClose, "closing lets it go: the row is out of range")
    }

    /// Return and Space on a selected picture open the viewer; closing it with Escape gives the keyboard back to the
    /// transcript, the arrows' selection kept.
    @Test func returnAndSpaceOpenTheViewerAndEscapeGivesTheTranscriptBack() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let table = open.window.timeline.table
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        var opened: [Bool] = []
        var gaveBack: [Bool] = []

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

        #expect(opened == [true, true])
        #expect(gaveBack == [true, true])
    }

    /// A room or search command receives the main window after the viewer closes.
    @Test(arguments: [MenuCommand.search, .newRoom, .joinRoom, .jumpToDate])
    func aRoomDestinationTakesTheWindowFromTheViewer(_ command: MenuCommand) async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")]) { scene, account in
            try await scene.recordFacts(versions: ["v1.12"], capabilities: nil, of: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { open.window.canPerform(command) }
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        _ = try Self.click(at: index, in: open.window)
        let viewer = try #require(MediaViewer.showing(in: window))
        let available = open.window.canPerform(command)

        open.window.perform(.bigger)
        let afterZoom = MediaViewer.showing(in: window) === viewer
        open.window.perform(command)
        let afterCommand = MediaViewer.showing(in: window)
        let viewerDetached = window.contentView.map { !viewer.view.isDescendant(of: $0) } == true
        await open.close()

        #expect(available && afterZoom)
        #expect(afterCommand == nil && viewerDetached)
    }

    /// While the media viewer shows, the toolbar rests under it (B-120): the search field, Back, Forward and Help take
    /// no click, so a click there neither opens search over the picture nor closes the picture, and they work again
    /// once the viewer closes. Fails if the search field still takes a click while the picture shows (the 11-28 look:
    /// a click on the field closed the viewer) or if the toolbar stays resting after the viewer closed.
    @Test func theToolbarRestsWhileTheViewerShows() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        let toolbar = open.window.toolbar
        let before = (toolbar.searchField.isEnabled, toolbar.band.help.isEnabled)

        _ = try Self.click(at: index, in: open.window)
        _ = try #require(MediaViewer.showing(in: window))
        let resting = (toolbar.searchField.isEnabled, toolbar.band.back.isEnabled, toolbar.band.forward.isEnabled, toolbar.band.help.isEnabled)
        MediaViewer.showing(in: window)?.close()
        await open.scene.settle { toolbar.searchField.isEnabled }
        let after = (toolbar.searchField.isEnabled, toolbar.band.help.isEnabled, MediaViewer.showing(in: window) == nil)
        await open.close()

        #expect(before.0 && before.1)
        #expect(!resting.0 && !resting.1 && !resting.2 && !resting.3)
        #expect(after.0 && after.1 && after.2)
    }

    /// While the viewer shows, VoiceOver reaches only the viewer in the window's field, never the conversation behind it.
    @Test func voiceOverReachesOnlyTheViewer() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))

        try Self.click(at: index, in: open.window)
        let viewer = try #require(MediaViewer.showing(in: window))
        let reached = window.contentView?.accessibilityChildren() ?? []
        viewer.close()
        let afterwards = window.contentView?.accessibilityChildren() ?? []
        await open.close()

        #expect(reached.count == 1 && (reached.first as? NSView) === viewer.view)
        #expect(!afterwards.contains { ($0 as? NSView) === viewer.view })
    }

    /// A sticker never opens the viewer or Quick Look: a click on it and Space on it open nothing.
    @Test func aStickerOpensNothing() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$cat:fabric.test", name: "cat", type: "m.sticker")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$cat:fabric.test", in: open.window))
        let row = open.window.timeline.displayed[index]

        _ = try? Self.click(at: index, in: open.window)
        open.window.pane.openRow(row, in: open.timelineKey)
        await open.commandsSettled()
        let viewers = (MediaViewer.showing(in: window), open.session.viewing.quickLookWindows, open.window.statistics.mediaOpens)
        await open.close()

        #expect(viewers.0 == nil)
        #expect(viewers.1 == 0 && viewers.2 == 0)
    }

    /// A file that is not an image or a video still opens Quick Look, never the viewer.
    @Test func aFileStillOpensQuickLook() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$notes:fabric.test", name: "notes", type: "m.file")])
        open.scene.transport.answer(.get, pathPrefix: "/_matrix/client/v1/media/download/fabric.test/notes", status: 200, bytes: Array("notes".utf8))
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$notes:fabric.test", in: open.window))

        open.window.pane.openRow(open.window.timeline.displayed[index], in: open.timelineKey)
        await open.scene.settle { open.window.statistics.mediaFilesOpened + open.window.statistics.mediaOpenFailures == 1 }
        let shown = (MediaViewer.showing(in: window), open.window.statistics.mediaFilesOpened, open.session.viewing.quickLookWindows)
        await open.close()

        #expect(shown.0 == nil)
        #expect(shown.1 == 1 && shown.2 == 1)
    }

    /// The click that only brings Fabric forward from another app opens nothing: the view the window finds under the
    /// picture is the picture's box, which refuses that click, so AppKit spends it on the window and the box never gets
    /// it; the next click, pressed and released on the box, opens the picture in the viewer on its release. The content
    /// view fills the window, so the window's coordinates are the ones its `hitTest` takes.
    @Test func theFirstClickOnAPictureOpensNothingAndTheNextOpensIt() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$beach:fabric.test", in: open.window))
        let point = try Self.pictureMiddle(at: index, in: open.window)
        let hit = window.contentView?.hitTest(point)
        let first = try #require(Self.press(at: point, in: window, number: 1))

        let takes = hit?.acceptsFirstMouse(for: first)
        let afterFirst = MediaViewer.showing(in: window)
        let pressed = try Self.click(at: index, in: open.window, releasing: false)
        let onPress = MediaViewer.showing(in: window)
        try Self.release(on: pressed, in: open.window)
        let onRelease = MediaViewer.showing(in: window)
        onRelease?.close()
        await open.close()

        #expect(hit is MediaBoxView, "\(String(describing: hit))")
        #expect(takes == false)
        #expect(afterFirst == nil)
        #expect(onPress == nil)
        #expect(onRelease != nil)
    }

    /// A picture opened from a search result starts alone and then pages through its conversation's pictures as the
    /// room's gallery reads them, oldest first, still showing the one opened.
    @Test func aPictureFromSearchPagesThroughItsConversationsPictures() async throws {
        let ids = ["$one:fabric.test", "$two:fabric.test", "$three:fabric.test"]
        let open = try await OpenWindow.launch(
            rooms: 1, extra: ids.enumerated().map { Self.media($0.element, name: "p\($0.offset)", type: "m.image", at: Int64($0.offset)) })
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let index = try #require(Self.row("$two:fabric.test", in: open.window))
        guard case .media(let item) = open.window.timeline.displayed[index].content else {
            throw MediaViewerWindowFixtureError.notMedia
        }

        let opened = open.window.openSearchResult(item, room: open.rooms[0], account: open.account.key)
        let viewer = try #require(MediaViewer.showing(in: window))
        let first = viewer.sequence.items.count
        await open.scene.settle { viewer.sequence.items.count == 3 }
        let paged = (viewer.sequence.items.map(\.id.rawValue), viewer.sequence.current.id.rawValue, viewer.view.previousButton.isHidden, viewer.view.nextButton.isHidden)
        viewer.close()
        await open.close()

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
        let open = try await OpenWindow.launch(
            rooms: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image"), Self.media("$clip:fabric.test", name: "clip", type: "m.video", at: 5)])
        try await open.showRoomWithRows(open.rooms[0])
        let controller = open.window
        let window = try #require(controller.window)
        let bigger = MenuBarItem.action(.makeTextBigger)
        let textSize = controller.textLayout.style.textSize
        let before = controller.appearance(of: bigger)

        try Self.click(at: try #require(Self.row("$beach:fabric.test", in: controller)), in: controller)
        let viewer = try #require(MediaViewer.showing(in: window))
        let onImage = (controller.appearance(of: bigger), controller.appearance(of: .action(.makeTextSmaller)), controller.appearance(of: .action(.makeTextActualSize)))
        let scale = viewer.view.picture.zoom?.scale
        controller.perform(.bigger)
        let zoomed = viewer.view.picture.zoom?.scale
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        controller.pane.pasteboard = pasteboard
        let menu = viewer.moreMenu()
        let more = menu.items.map(\.title)
        let share = try #require(menu.item(withTitle: L10n.mediaViewerShare())?.submenu)
        let copy = try #require(share.items.firstIndex { $0.title == L10n.actionCopyLink() })
        #expect(share.item(withTitle: L10n.mediaViewerShareViaSystem())?.submenu?.items.first?.title == "Stand-in Service")
        let shareShown = !viewer.view.shareButton.isHidden
        viewer.perform(.next)
        let onVideo = controller.appearance(of: bigger)
        share.performActionForItem(at: copy)
        _ = await open.scene.rest()
        #expect(pasteboard.string(forType: .string) == nil)
        let videoShare = try #require(viewer.moreMenu().item(withTitle: L10n.mediaViewerShare())?.submenu)
        let copyVideo = try #require(videoShare.items.firstIndex { $0.title == L10n.actionCopyLink() })
        videoShare.performActionForItem(at: copyVideo)
        await open.scene.settle { pasteboard.string(forType: .string) != nil }
        let target = MentionTarget.fromLink(pasteboard.string(forType: .string) ?? "")
        #expect(target == .event(.id(open.rooms[0]), viewer.sequence.current.id, via: [try ServerName("fabric.test")]))
        let windowStays = controller.router.windowShouldClose(window)
        let closed = MediaViewer.showing(in: window) == nil
        let after = controller.appearance(of: bigger)
        await open.close()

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

    /// A link preview's picture opens alone in the viewer, named by the page's title, with no arrows and no gallery behind
    /// it, though the conversation holds a picture of its own; the rest of the conversation's pictures never join it.
    @Test func aLinksPictureOpensAlone() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, extra: [Self.media("$beach:fabric.test", name: "beach", type: "m.image")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let text = try #require(open.window.timeline.displayed.first { if case .message = $0.content { true } else { false } })
        guard case .message(let message) = text.content else {
            throw MediaViewerWindowFixtureError.notMedia
        }
        let picture = MediaItem.linkPicture(of: message.header, uri: try Self.pageImage(), size: .absent, title: "A page")

        open.window.pane.interact(.openLinkPicture(picture), on: text, in: open.timelineKey, anchor: nil)
        let viewer = try #require(MediaViewer.showing(in: window))
        _ = await open.scene.rest()
        let shown = (viewer.sequence.items.count, viewer.view.shownName, viewer.view.previousButton.isHidden, viewer.view.nextButton.isHidden)
        viewer.close()
        await open.close()

        #expect(shown.0 == 1)
        #expect(shown.1 == "A page")
        #expect(shown.2 && shown.3)
    }

    /// Return on a thread picture opens at that reply and pages through the room's pictures.
    @Test func returnOnAThreadsPictureOpensAmongTheRoomsPictures() async throws {
        let (open, reply) = try await Self.openThreadWithPicture()
        let window = try #require(open.window.window)
        let card = open.window.threadCard.timeline
        let index = try #require(card.displayed.firstIndex { $0.id == .item(.event(reply)) })
        window.makeFirstResponder(card.table)
        card.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)

        let handled = card.table.onSelectionKey(.return)
        let viewer = try #require(MediaViewer.showing(in: window))
        let placed = viewer.sequence.hasPrevious
        _ = await open.scene.rest()
        let shown = (viewer.sequence.current.id, viewer.view.shownName)
        viewer.perform(.previous)
        let older = viewer.view.shownName
        viewer.perform(.next)
        let returned = viewer.sequence.current.id
        viewer.close()
        let gaveBack = window.firstResponder === card.table
        await open.close()

        #expect(handled && placed)
        #expect(shown.0 == reply && shown.1 == "map.png")
        #expect(older == "beach.png" && returned == reply)
        #expect(gaveBack)
    }

    /// Choosing a picture adds a link, leaves the draft editable and does not send.
    @Test func aPictureLinkCanGoStraightIntoTheOpenReply() async throws {
        let (open, event) = try await Self.openThreadWithPicture()
        let controller = open.window
        let window = try #require(controller.window)
        let card = controller.threadCard.timeline
        let reply = try #require(controller.threadCard.composer)
        let editor = reply.textView
        let index = try #require(card.displayed.firstIndex { $0.id == .item(.event(event)) })
        await open.scene.settle { reply.draftRestored }
        editor.insertText("Here it is.", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 0, length: 4))
        window.makeFirstResponder(card.table)
        card.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        try #require(card.table.onSelectionKey(.return))
        let viewer = try #require(MediaViewer.showing(in: window))
        let share = try #require(viewer.moreMenu().item(withTitle: L10n.mediaViewerShare())?.submenu)
        let link = try #require(share.items.firstIndex { $0.title == L10n.mediaViewerAddToReply() })
        share.performActionForItem(at: link)
        await open.scene.settle { MediaViewer.showing(in: window) == nil && window.firstResponder === editor }
        let target = MentionTarget.event(.id(open.rooms[0]), event, via: [try ServerName("fabric.test")])
        #expect(editor.string.hasPrefix("Here it is. "))
        #expect(editor.document.blocks.contains { block in
            guard case .paragraph(let runs) = block else { return false }
            return runs.contains { if case .link(let link, _) = $0 { link.url.rawValue == target.matrixToURL } else { false } }
        })
        await open.close()
    }

    // MARK: Fixtures

    static func openThreadWithPicture() async throws -> (OpenWindow, EventId) {
        let room = try RoomId("!room0:fabric.test")
        let root = ThreadCardCompositionTests.root
        let reply = try EventId("$pictureReply:fabric.test")
        let messages = [
            SceneMessage.text(root.rawValue, in: room, body: "the plan", at: 1_700_000_050_000),
            Self.media("$beach:fabric.test", name: "beach", type: "m.image"),
            Self.threadPicture(reply, root: root, in: room),
        ]
        let open = try await OpenWindow.launch(rooms: 2, extra: messages) { scene, account in
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive([ThreadLiveReply(event: reply, root: root)], batch: batch, in: &txn)
            }
        }
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        return (open, reply)
    }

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

    /// An image `map.png` replying in the thread of `root`, as event `id` of `room`.
    static func threadPicture(_ id: EventId, root: EventId, in room: RoomId) -> SceneMessage {
        SceneMessage(
            room: room, id: id.rawValue, type: "m.room.message",
            content: #"{"msgtype":"m.image","body":"map.png","url":"mxc://fabric.test/map","info":{"mimetype":"image/png","w":400,"h":300,"size":1234},"m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}"#,
            timestamp: 1_700_000_200_000)
    }

    /// Where the server stored a page's image.
    static func pageImage() throws -> MxcUri {
        try MxcUri("mxc://fabric.test/page")
    }

    /// The index of the media row of `event`.
    static func row(_ event: String, in window: MainWindowController) -> Int? {
        window.timeline.displayed.firstIndex { if case .media(let media) = $0.content { media.header.event.rawValue == event } else { false } }
    }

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

    /// One click on the picture of the row at `index`, delivered to the view the window finds there as AppKit delivers a
    /// click to an active window: the press, then, when `releasing`, the release; returns the box pressed. A box that
    /// opens nothing (a sticker's) is not pressed.
    @discardableResult
    static func click(at index: Int, in window: MainWindowController, releasing: Bool = true) throws -> MediaBoxView {
        let shell = try #require(window.window)
        let point = try pictureMiddle(at: index, in: window)
        let box = try #require(shell.contentView?.hitTest(point) as? MediaBoxView)
        // A box that opens nothing hands its press to the table, whose tracking loop a test never runs: it is not pressed.
        guard box.onOpen != nil else {
            return box
        }
        box.mouseDown(with: try #require(Self.press(at: point, in: shell, number: 1)))
        if releasing {
            try release(on: box, in: window)
        }
        return box
    }

    /// The release of a press on `box`, at its middle.
    static func release(on box: MediaBoxView, in window: MainWindowController) throws {
        let shell = try #require(window.window)
        let point = box.convert(CGPoint(x: box.bounds.midX, y: box.bounds.midY), to: nil)
        box.mouseUp(with: try #require(Self.press(at: point, in: shell, number: 1, type: .leftMouseUp)))
    }

    /// A left mouse event of `type` at `point` of `window`, numbered `number`.
    static func press(at point: CGPoint, in window: NSWindow, number: Int, type: NSEvent.EventType = .leftMouseDown) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: TimeInterval(number), windowNumber: window.windowNumber, context: nil,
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
