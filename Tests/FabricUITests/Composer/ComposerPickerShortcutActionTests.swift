import AppKit
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricUI
import Testing

/// Assigned keys dispatch through a hidden AppKit window and change the real composer pickers.
@MainActor
@Suite
struct ComposerPickerShortcutActionTests {
    /// A category assignment clears the search and selects the category's tab.
    @Test(arguments: EmojiSection.allCases)
    func assignedEmojiCategoryShowsItsTab(_ section: EmojiSection) throws {
        // Arrange
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .offscreen(SurfaceRecorder()))
        let view = picker.pickerView
        let keys = ComposerShortcutActionWindow(view: view, commands: ComposerShortcuts.pickerCommands, isInScope: { picker.isShown }, action: picker.action(for:))
        defer { keys.window.close() }
        picker.show(from: view)
        view.scrollTo(section == .flags ? .smileysAndPeople : .flags)
        view.search.stringValue = "tada"
        view.filter("tada")

        // Act
        let tookKey = try keys.press(section.shortcut)

        // Assert
        #expect(tookKey)
        #expect(view.activeSection == section)
        #expect(view.search.stringValue.isEmpty)
    }

    /// Each assigned tone changes the picker and saves the choice in its preferences.
    @Test(arguments: EmojiSkinTone.allCases)
    func assignedEmojiToneUpdatesThePreference(_ tone: EmojiSkinTone) throws {
        // Arrange
        var saved: [EmojiSkinTone] = []
        let preferences = ComposerFormattingPreference(keepSkinTone: { saved.append($0) })
        preferences.skinTone = tone == .none ? .dark : .none
        saved.removeAll()
        let picker = EmojiPickerController(preferences: preferences, presentation: .offscreen(SurfaceRecorder()))
        let keys = ComposerShortcutActionWindow(view: picker.pickerView, commands: ComposerShortcuts.pickerCommands, isInScope: { picker.isShown }, action: picker.action(for:))
        defer { keys.window.close() }
        picker.show(from: picker.pickerView)

        // Act
        let tookKey = try keys.press(tone.shortcut)

        // Assert
        #expect(tookKey)
        #expect(preferences.skinTone == tone)
        #expect(picker.pickerView.grid.tone == tone)
        #expect(saved == [tone])
    }

    /// The emoji keys move, focus search, show tones, insert the choice and close the picker.
    @Test func assignedEmojiControlsActOnThePicker() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        fixture.type("Draft ")
        fixture.controller.openEmojiPicker(from: NSView(), preferences: ComposerFormattingPreference())
        let picker = try #require(fixture.controller.emojiPicker)
        let view = picker.pickerView
        let grid = view.grid
        let keys = ComposerShortcutActionWindow(view: view, commands: ComposerShortcuts.pickerCommands, isInScope: { picker.isShown }, action: picker.action(for:))
        defer { keys.window.close() }
        let initial = EmojiGridLayout.columns + 1
        grid.choose(index: initial)
        let directions: [ComposerPickerCommand] = [.emojiUp, .emojiDown, .emojiLeft, .emojiRight]

        // Act
        let positions = try directions.map { direction in
            let moved = try keys.press(direction.shortcut)
            #expect(moved)
            return grid.chosen
        }
        let searched = try keys.press(ComposerPickerCommand.searchEmoji.shortcut)
        let searchHasFocus = keys.focuses(view.search)
        let openedTones = try keys.press(ComposerPickerCommand.emojiTones.shortcut)
        let tonesAreVisible = !view.toneChooser.isHidden
        let chosen = try #require(grid.chosenEntry?.emoji)
        let inserted = try keys.press(ComposerPickerCommand.chooseEmoji.shortcut)
        let closedAfterInsert = !picker.isShown
        picker.show(from: view)
        let closed = try keys.press(ComposerPickerCommand.closeEmoji.shortcut)

        // Assert
        #expect(positions == [1, initial, initial - 1, initial])
        #expect(searched && searchHasFocus && openedTones && tonesAreVisible)
        #expect(inserted && closedAfterInsert && fixture.controller.textView.string == "Draft \(chosen)")
        #expect(closed && !picker.isShown)
    }

    /// An emoji search field gives its native command callbacks back to AppKit while text is marked.
    @Test func emojiSearchLeavesMarkedTextToAppKit() throws {
        // Arrange
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .offscreen(SurfaceRecorder()))
        let view = picker.pickerView
        let keys = ComposerShortcutActionWindow(view: view, commands: [], isInScope: { picker.isShown }, action: picker.action(for:))
        defer { keys.window.close() }
        picker.show(from: view)
        let search = try Self.markedSearch(view.search, in: keys.window)

        // Act
        let escape = #selector(NSResponder.cancelOperation(_:))
        let intercepted = picker.control(view.search, textView: search, doCommandBy: escape)
        let stillShown = picker.isShown
        let stillMarked = search.hasMarkedText()
        search.unmarkText()
        let closed = picker.control(view.search, textView: search, doCommandBy: escape)

        // Assert
        #expect(!intercepted && stillShown && stillMarked)
        #expect(closed && !picker.isShown)
    }

    /// The sticker keys navigate the real grid and pack tabs, use pack controls, and choose or close.
    @Test func assignedStickerControlsActOnThePicker() throws {
        // Arrange
        let original = StickerPickerTests.packs()
        let first = try #require(original.first)
        let images = try (0..<(StickerGridView.columns * 2)).map { index in
            ImagePackImage(shortcode: "picker_\(index)", url: try MxcUri("mxc://fabric.test/picker\(index)"))
        }
        let wide = ImagePack(id: first.id, source: first.source, name: first.name, attribution: nil,
                             avatar: nil, usage: first.usage, images: images, roomName: first.roomName)
        let packs = [wide] + Array(original.dropFirst())
        let (picker, _) = StickerPickerTests.picker(encrypted: true, packs: packs)
        let view = picker.pickerView
        let grid = view.grid
        let keys = ComposerShortcutActionWindow(view: view, commands: ComposerShortcuts.pickerCommands, isInScope: { picker.ownsKeyboard }, action: picker.action(for:))
        defer { keys.window.close() }
        picker.show(from: view)
        view.show(.pack(0))
        keys.window.makeFirstResponder(grid)
        grid.moveSelection(by: 0)
        let initial = StickerGridView.columns + 1
        grid.moveSelection(by: initial)
        var useChoices: [Bool] = []
        var managementOpened = false
        var chosen: [StickerChoice] = []
        picker.onUseEverywhere = { _, use in useChoices.append(use) }
        picker.onManagePacks = { managementOpened = true }
        picker.onChoose = { chosen.append($0) }
        let directions: [ComposerPickerCommand] = [.stickerUp, .stickerDown, .stickerLeft, .stickerRight]

        // Act
        let positions = try directions.map { direction in
            let moved = try keys.press(direction.shortcut)
            #expect(moved)
            return grid.selected
        }
        #expect(try keys.press(ComposerPickerCommand.searchStickers.shortcut))
        let searchHasFocus = keys.focuses(view.search)
        #expect(try keys.press(ComposerPickerCommand.recentStickers.shortcut))
        let recents = view.activeTab
        #expect(try keys.press(ComposerPickerCommand.nextStickerPack.shortcut))
        let firstPack = view.activeTab
        #expect(try keys.press(ComposerPickerCommand.nextStickerPack.shortcut))
        let secondPack = view.activeTab
        #expect(try keys.press(ComposerPickerCommand.previousStickerPack.shortcut))
        let previousPack = view.activeTab
        #expect(try keys.press(ComposerPickerCommand.useStickerPackEverywhere.shortcut))
        #expect(try keys.press(ComposerPickerCommand.stickerEncryptionDetails.shortcut))
        let disclosureOpened = !view.encryptionDetail.isHidden
        #expect(try keys.press(ComposerPickerCommand.manageStickerPacks.shortcut))
        let closedForManagement = !picker.isShown
        picker.show(from: view)
        view.show(.pack(0))
        keys.window.makeFirstResponder(grid)
        grid.moveSelection(by: 0)
        let wanted = try #require(grid.selectedSticker)
        #expect(try keys.press(ComposerPickerCommand.chooseSticker.shortcut))
        let closedAfterChoice = !picker.isShown
        picker.show(from: view)
        #expect(try keys.press(ComposerPickerCommand.closeStickers.shortcut))

        // Assert
        #expect(positions == [1, initial, initial - 1, initial])
        #expect(searchHasFocus && recents == .recents)
        #expect(firstPack == .pack(0) && secondPack == .pack(1) && previousPack == .pack(0))
        #expect(useChoices == [true] && disclosureOpened && managementOpened && closedForManagement)
        #expect(chosen == [wanted] && closedAfterChoice && !picker.isShown)
    }

    /// A sticker search field gives its native command callbacks back to AppKit while text is marked.
    @Test func stickerSearchLeavesMarkedTextToAppKit() throws {
        // Arrange
        let (picker, _) = StickerPickerTests.picker(encrypted: false, packs: StickerPickerTests.packs())
        let view = picker.pickerView
        let keys = ComposerShortcutActionWindow(view: view, commands: [], isInScope: { picker.ownsKeyboard }, action: picker.action(for:))
        defer { keys.window.close() }
        picker.show(from: view)
        let search = try Self.markedSearch(view.search, in: keys.window)

        // Act
        let escape = #selector(NSResponder.cancelOperation(_:))
        let intercepted = picker.control(view.search, textView: search, doCommandBy: escape)
        let stillShown = picker.isShown
        let stillMarked = search.hasMarkedText()
        search.unmarkText()
        let closed = picker.control(view.search, textView: search, doCommandBy: escape)

        // Assert
        #expect(!intercepted && stillShown && stillMarked)
        #expect(closed && !picker.isShown)
    }

    /// Marks a character in a picker's actual field editor, without choosing an input source.
    private static func markedSearch(_ field: NSTextField, in window: NSWindow) throws -> NSTextView {
        try #require(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        return editor
    }
}
