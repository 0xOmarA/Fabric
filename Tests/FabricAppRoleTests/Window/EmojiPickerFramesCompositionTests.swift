import AppKit
import FabricAppRole
import FabricTestScratchTesting
import FabricUI
import Testing

/// The message box's emoji picker, opened by its Emoji button in the production window, frames each emoji's
/// Accessibility element where the grid draws it now: VoiceOver's outline, Voice Control's numbered overlay and an
/// outside client's click at the element's middle land on that emoji. A frame handed over once in the grid's own
/// (flipped, scrolling) space was read from the grid's bottom, so they landed on another emoji (row A16 found the same
/// in the reaction picker).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EmojiPickerFramesCompositionTests {
    /// A key intended for this picker must never be delivered while its old grid covers a new destination.
    @Test(arguments: [false, true]) func leavingTheRoomDismissesTheWindowPicker(switchAccount: Bool) async throws {
        let open = try await WindowAccountSwitchTests.launch()
        let controller = open.window
        await open.openRoom(open.rooms[0])
        await open.openRoom(open.rooms[1])
        _ = await open.scene.rest()
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .onScreen)
        var selected: [String] = []
        picker.onChoose = { selected.append($0) }
        picker.show(from: controller.pane.composerSurface.emojiButton, placement: switchAccount ? .composer : .reaction(rect: nil))
        let shown = picker.isShown
        picker.pickerView.filter("wave")
        if switchAccount {
            try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        } else {
            controller.perform(.back)
        }
        let dismissed = !picker.isShown && EmojiPickerController.showing(in: controller.window) == nil
        picker.pickerView.grid.click(index: 0)
        picker.close()
        await open.close()

        #expect(shown && dismissed)
        #expect(selected.isEmpty)
    }

    @Test func savedReactionsStayWithTheMessageAndKeepTheirExactTone() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let host = try #require(open.window.window)
        let content = try #require(host.contentView)
        host.setContentSize(NSSize(width: 1150, height: 800))
        host.layoutIfNeeded()
        let anchor = NSView()
        content.addSubview(anchor)
        let keys = QuickReactions(["❤️", "👍🏽", "✨"])
        open.window.recentReactions.quick = keys
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .onScreen)
        var chosen: [String] = []
        picker.onChoose = { chosen.append($0) }
        for y in [CGFloat(130), 380, 650] {
            anchor.frame = CGRect(x: 965, y: y, width: 30, height: 54)
            picker.show(from: anchor, placement: .reaction(rect: nil))
            let card = picker.pickerView
            card.layoutSubtreeIfNeeded()
            #expect(!card.frame.intersects(anchor.frame))
            if y != 380 { #expect(card.frame.size == EmojiPickerController.size) }
            #expect(card.quickButtons.map(\.title) == keys.keys)
            let thumb = try #require(card.quickButtons.first { $0.title == "👍🏽" })
            let frame = thumb.convert(thumb.bounds, to: content)
            #expect(abs(frame.midY - anchor.frame.midY) < 70)
            thumb.performClick(nil)
            #expect(!picker.isShown)
        }
        picker.show(from: anchor, placement: .composer)
        #expect(picker.pickerView.quickButtons.isEmpty)
        picker.close()
        await open.close()
        #expect(chosen == ["👍🏽", "👍🏽", "👍🏽"])
    }

    /// Composer and reaction pickers stay clear of the toolbar while the window changes size.
    @Test(arguments: [false, true]) func emojiPickerStaysInsideTheContentArea(reaction: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let window = try #require(open.window.window)
        window.setContentSize(NSSize(width: 760, height: 480))
        window.layoutIfNeeded()
        let content = try #require(window.contentView)
        let search = open.window.toolbar.searchField
        let searchFrame = search.convert(search.bounds, to: content)
        let anchorY = content.isFlipped ? content.bounds.maxY - 80 : content.bounds.minY + 60
        let anchor = NSView(frame: CGRect(x: searchFrame.midX, y: anchorY, width: 20, height: 20))
        content.addSubview(anchor)

        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .onScreen, frequentlyUsed: [])
        picker.show(from: anchor, placement: reaction ? .reaction(rect: nil) : .composer)
        let pickerFrame = picker.pickerView.frame
        let shrunkSearch = picker.pickerView.search
        shrunkSearch.stringValue = "otter"
        window.setContentSize(NSSize(width: 1220, height: 870))
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        let expanded = picker.pickerView.frame
        window.setContentSize(NSSize(width: 480, height: 480))
        window.layoutIfNeeded()
        _ = await open.scene.rest()
        let compact = picker.pickerView.frame
        let visible = content.bounds.contains(compact) && !search.convert(search.bounds, to: content).intersects(compact)
        let query = picker.pickerView.search.stringValue
        picker.close()
        await open.close()

        #expect(searchFrame.width > 0 && searchFrame.height > 0)
        #expect(searchFrame.minX < pickerFrame.maxX && pickerFrame.minX < searchFrame.maxX)
        #expect(!searchFrame.intersects(pickerFrame))
        #expect(pickerFrame.width == EmojiPickerController.size.width && pickerFrame.height <= EmojiPickerController.size.height)
        // At the middle of a taller window neither side of this reaction
        // target quite fits a full grid. The editor's picker has no such row.
        if reaction {
            #expect(!expanded.intersects(anchor.frame))
            #expect(expanded.width == pickerFrame.width && expanded.height > pickerFrame.height)
        } else {
            #expect(expanded.size == EmojiPickerController.size)
        }
        #expect(visible && query == "otter")
    }

    /// After the grid scrolls to Travel & Places, every emoji's frame is where the grid draws it on the screen, and a
    /// click at the middle of each emoji on screen reaches the grid at that emoji.
    @Test func aClickAtEachEmojisFrameLandsOnThatEmojiAfterAScroll() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.pane.composerSurface.emojiButton.performClick(nil)
        let picker = try #require(open.window.pane.composer?.emojiPicker)
        let host = try #require(VoiceOverSweepTests.hosting(picker))
        host.setFrameOrigin(CGPoint(x: 120, y: 160))
        let view = picker.pickerView
        let grid = view.grid
        let content = try #require(host.contentView)

        view.scrollTo(.travelAndPlaces)
        host.layoutIfNeeded()
        let cells = (grid.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        let shown = grid.visibleRect
        var misplaced: [String] = []
        var missed: [String] = []
        var clicked = 0
        for (index, cell) in cells.enumerated() {
            let item = grid.layout.items[index]
            let frame = cell.accessibilityFrame()
            let drawn = host.convertToScreen(grid.convert(item.frame, to: nil))
            if frame != drawn {
                misplaced.append("\(item.entry.name): \(frame) drawn at \(drawn)")
            }
            guard shown.contains(item.frame) else {
                continue
            }
            clicked += 1
            let middle = host.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let hit = content.hitTest(middle)
            let landed = hit === grid ? grid.layout.index(at: grid.convert(middle, from: nil)) : nil
            if landed != index {
                missed.append("\(item.entry.name) → \(landed.map { grid.layout.items[$0].entry.name } ?? "\(hit.map { "\(type(of: $0))" } ?? "nothing")")")
            }
        }
        picker.close()
        host.close()
        await open.close()

        #expect(cells.count == grid.layout.items.count)
        #expect(clicked > 20, "only \(clicked) emoji on screen after the scroll")
        #expect(misplaced.isEmpty, "\(misplaced.prefix(5)) of \(misplaced.count)")
        #expect(missed.isEmpty, "\(missed.prefix(5)) of \(missed.count)")
    }
}
