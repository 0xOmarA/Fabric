import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Add menu's Stickers through the production window (DESIGN.md C57): the room's `m.room.image_pack` offers two
/// stickers; Stickers opens the picker from the + circle with that pack's tab, and nothing is recorded until a sticker
/// is clicked. The click records one `m.sticker` with the image's body, info and url, the picker closes, the sticker's
/// row shows at once as an outgoing row, and Recents gains it.
///
/// Breakage (recorded 2026-11-16): without the window's `chooseSticker`, the Add menu holds no Stickers and the first
/// expectation fails; with a picker whose click sends nothing, no sticker is recorded.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct StickerPickerCompositionTests {
    /// The room's pack: one sticker with a body and info, one with neither.
    nonisolated static let pack = #"{"pack":{"display_name":"Party","usage":["sticker"]},"images":{"wave":{"url":"mxc://fabric.test/wave","body":"Waving hand","info":{"w":256,"h":256,"mimetype":"image/png"}},"cat":{"url":"mxc://fabric.test/cat"}}}"#

    /// Opens Stickers from the supplied composer's + menu, or the room's by default, and waits for the picker.
    static func openStickers(in open: OpenWindow, from composer: ComposerSurfaceView? = nil) async throws -> StickerPickerController {
        let surface = composer ?? open.window.pane.composerSurface
        let menu = try #require(surface.plusButton.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        let index = try #require(menu.items.firstIndex { $0.title == "Stickers" }, "the Add menu's Stickers (\(menu.items.map(\.title)))")
        await open.scene.settled { menu.performActionForItem(at: index) }
        await open.scene.settle { open.window.stickerPicker != nil }
        return try #require(open.window.stickerPicker)
    }

    /// The shown timeline's row of a sticker on its way: the echo the window draws, dimmed with "Sending…", until the
    /// server's event is placed.
    static func stickerEcho(in open: OpenWindow) -> OutgoingEchoItem? {
        for item in open.window.timeline.displayed {
            if case .outgoing(let echo) = item.content, echo.kind == .sticker {
                return echo
            }
        }
        return nil
    }

    /// Stickers opens the picker over the room's pack, and nothing is recorded until a sticker is clicked; the click
    /// records the `m.sticker`, closes the picker, shows the outgoing row, and Recents gains the sticker.
    @Test func clickedStickerIsSentAsAStickerAndShownAtOnce() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [SceneState(type: "m.room.image_pack", content: Self.pack, stateKey: "party")]])
        await open.waitUntilOwned()
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)

        let picker = try await Self.openStickers(in: open)
        let labels = picker.pickerView.grid.cells.map { $0.accessibilityLabel() ?? "" }
        let beforeClick = try await open.session.surface.echoes.echoes(in: room)
        let wave = try #require(picker.pickerView.grid.cells.first { $0.sticker.image.shortcode == "wave" })
        await open.scene.settled { wave.performClick(nil) }
        await open.scene.settle { open.window.statistics.stickersSent == 1 }
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: room) { $0.kind == .sticker }
        await open.scene.settle { Self.stickerEcho(in: open) != nil }
        let echo = Self.stickerEcho(in: open)
        let recents = open.window.parts.recentStickers.keys
        let stillOpen = open.window.stickerPicker
        await open.close()

        #expect(labels.sorted() == ["Waving hand", "cat"])
        #expect(beforeClick.isEmpty)
        #expect(sent?.content["body"] == "Waving hand")
        #expect(sent?.content["url"] == "mxc://fabric.test/wave")
        #expect(sent?.content["info"] == ["w": 256, "h": 256, "mimetype": "image/png"])
        #expect(echo?.body == UserText("Waving hand"))
        #expect(echo?.media == .visual(.valid(try PixelSize(width: 256, height: 256))))
        #expect(recents == [StickerKey(pack: ImagePackID(room: room, stateKey: "party"), shortcode: "wave")])
        #expect(stillOpen == nil)
    }

    @Test func aStickerFromAnEarlierRoomCannotSendAfterNavigation() async throws {
        let pack = SceneState(type: "m.room.image_pack", content: Self.pack, stateKey: "party")
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, state: [0: [pack]])
        try await open.showRoomWithRows(open.rooms[0])
        let picker = try await Self.openStickers(in: open)
        let wave = try #require(picker.pickerView.grid.cells.first { $0.sticker.image.shortcode == "wave" })
        await open.openRoom(open.rooms[1])
        await open.scene.settled { wave.performClick(nil) }
        let dismissed = open.window.stickerPicker == nil
        let sent = open.window.statistics.stickersSent
        await open.close()

        #expect(dismissed && !picker.isShown && sent == 0)
    }

    /// Both composers offer Stickers for the same room. The thread picker stays in its own pane and sends into its thread.
    @Test func threadAddMenuOpensStickersAndOnlyActivationSendsToTheThread() async throws {
        let pack = SceneState(type: "m.room.image_pack", content: Self.pack, stateKey: "party")
        let open = try await ThreadCardCompositionTests.launch(state: [0: [pack]])
        await open.waitUntilOwned()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let room = open.rooms[0]
        let window = open.window
        let thread = window.threadCard
        await open.scene.settle { !thread.composerSurface.isHidden }

        let menuTitles = [window.pane.composerSurface, thread.composerSurface].map { $0.addMenu().items.map(\.title) }
        let picker = try await Self.openStickers(in: open, from: thread.composerSurface)
        let frame = try #require(picker.placedFrame)
        let pane = thread.view.convert(thread.view.bounds, to: nil)
        let beforeClick = try await open.session.surface.echoes.echoes(in: room)
        let wave = try #require(picker.pickerView.grid.cells.first { $0.sticker.image.shortcode == "wave" })
        await open.scene.settled { wave.performClick(nil) }
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: room) { $0.kind == .sticker }
        let stillOpen = window.stickerPicker
        await open.close()

        #expect(menuTitles.allSatisfy { $0.filter { $0 == "Stickers" }.count == 1 })
        #expect(!frame.isEmpty && pane.contains(frame))
        #expect(beforeClick.isEmpty)
        #expect(sent?.thread == .thread(root: ThreadCardCompositionTests.root))
        #expect(sent?.content["body"] == "Waving hand")
        #expect(stillOpen == nil)
    }

    /// A sticker without a body is sent with its shortcode as the body and an empty info object (`image_packs.md`
    /// "Sending stickers").
    @Test func stickerWithoutBodyIsSentWithItsShortcodeAndEmptyInfo() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [SceneState(type: "m.room.image_pack", content: Self.pack, stateKey: "party")]])
        await open.waitUntilOwned()
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)

        let picker = try await Self.openStickers(in: open)
        let cat = try #require(picker.pickerView.grid.cells.first { $0.sticker.image.shortcode == "cat" })
        await open.scene.settled { cat.performClick(nil) }
        await open.scene.settle { open.window.statistics.stickersSent == 1 }
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: room) { $0.kind == .sticker }
        await open.close()

        #expect(sent?.content["body"] == "cat")
        #expect(sent?.content["info"] == [:])
    }

    /// A room with no pack opens the picker saying so; nothing is sent.
    @Test func roomWithoutPacksSaysSoAndSendsNothing() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        await open.waitUntilOwned()
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)

        let picker = try await Self.openStickers(in: open)
        let empty = picker.pickerView.emptyTitle.stringValue
        let recorded = try await open.session.surface.echoes.echoes(in: room)
        await open.close()

        #expect(empty == "No Sticker Packs")
        #expect(picker.pickerView.grid.cells.isEmpty)
        #expect(recorded.isEmpty)
    }

    /// At the window's usual width and at its minimum width, the picker lies inside the conversation's own pane, above
    /// its button: where centring it on the + would cross the pane's leading edge, it is clamped there with the inset.
    @Test func pickerStaysInsideTheConversationPane() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [SceneState(type: "m.room.image_pack", content: Self.pack, stateKey: "party")]])
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let minimum = window.minSize

        var placements: [(picker: CGRect, pane: CGRect, button: CGRect)] = []
        for width in [CGFloat(1440), minimum.width] {
            window.setContentSize(CGSize(width: width, height: 900))
            window.contentView?.layoutSubtreeIfNeeded()
            let picker = try await Self.openStickers(in: open)
            let pane = open.window.pane.view
            let plus = open.window.pane.composerSurface.plusButton
            placements.append((try #require(picker.placedFrame), pane.convert(pane.bounds, to: nil), plus.convert(plus.bounds, to: nil)))
            picker.close()
        }
        await open.close()

        #expect(placements.count == 2)
        for placement in placements {
            #expect(placement.pane.contains(placement.picker), "picker \(placement.picker), pane \(placement.pane)")
            #expect(placement.picker.minX >= placement.pane.minX + StickerPickerPlacement.inset)
            #expect(placement.picker.minY >= placement.button.maxY)
            #expect(placement.picker.minX <= placement.button.midX && placement.picker.maxX >= placement.button.midX)
        }
    }
}

