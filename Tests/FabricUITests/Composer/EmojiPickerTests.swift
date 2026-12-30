import AppKit
import FabricComponents
import FabricStrings
import FabricTestViews
import FabricUI
import Testing
import FabricTestScratchTesting

/// The emoji picker the message box's and the edit's Emoji open (DESIGN.md C50, 3.11.7; Slack's `composer/033`,
/// `message-actions/052`, `057`): its own popover, never the system's Character Viewer, with Slack's section tabs, search,
/// grid, preview footer and Skin Tone; a chosen emoji is inserted at the caret as text and the picker closes.
@MainActor
struct EmojiPickerTests {
    /// The index of `shortName`'s cell in `picker`'s grid.
    static func cell(_ shortName: String, in picker: EmojiPickerController) throws -> Int {
        try #require(picker.pickerView.grid.layout.items.firstIndex { $0.entry.shortNames.contains(shortName) })
    }

    /// The box's Emoji opens the picker from its cell (recorded off screen); a click on 🎉 inserts it at the caret,
    /// replacing nothing else, and the picker closes.
    @Test func emojiButtonInsertsFromPicker() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        fixture.type("party ")

        surface.emojiButton.performClick(nil)
        let picker = try #require(fixture.controller.emojiPicker)
        let opened = (shown: fixture.surfaces.isVisible(.emojiPicker), picker: picker.isShown)
        picker.pickerView.grid.click(index: try Self.cell("tada", in: picker))

        #expect(opened.shown && opened.picker)
        #expect(fixture.controller.textView.string == "party 🎉")
        #expect(!fixture.surfaces.isVisible(.emojiPicker) && !picker.isShown && fixture.controller.emojiPicker == nil)
    }

    /// A pointer press holds the emoji until release, and going outside cancels the choice.
    @Test func emojiPressCanBeCancelledBeforeRelease() throws {
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        fixture.type("party ")
        surface.emojiButton.performClick(nil)
        let picker = try #require(fixture.controller.emojiPicker)
        picker.pickerView.filter("tada")
        picker.pickerView.layoutSubtreeIfNeeded()
        let grid = picker.pickerView.grid
        let item = try #require(grid.layout.items.first { $0.entry.shortNames.contains("tada") })
        let inside = grid.convert(CGPoint(x: item.frame.midX, y: item.frame.midY), to: nil)
        let outside = grid.convert(CGPoint(x: item.frame.midX, y: grid.bounds.minY - 1), to: nil)
        let down = try Self.emojiPointer(.leftMouseDown, point: inside)
        let drag = try Self.emojiPointer(.leftMouseDragged, point: outside)
        let cancelled = try Self.emojiPointer(.leftMouseUp, point: outside)
        let accepted = try Self.emojiPointer(.leftMouseUp, point: inside)

        grid.mouseDown(with: down)
        let held = (fixture.controller.textView.string, picker.isShown)
        grid.mouseDragged(with: drag)
        grid.mouseUp(with: cancelled)
        let afterCancel = (fixture.controller.textView.string, picker.isShown)
        grid.mouseUp(with: accepted)
        let unmatchedRelease = fixture.controller.textView.string
        grid.mouseDown(with: down)
        grid.mouseUp(with: accepted)

        #expect(held.0 == "party " && held.1)
        #expect(afterCancel.0 == "party " && afterCancel.1)
        #expect(unmatchedRelease == "party ")
        #expect(fixture.controller.textView.string == "party 🎉" && !picker.isShown)
    }

    /// Delivers a test-only event to the offscreen grid.
    private static func emojiPointer(_ type: NSEvent.EventType, point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// The edit's Emoji opens the same picker for the edit's own composer: the emoji goes into the edit, never into the
    /// conversation's box.
    @Test func editorEmojiInsertsIntoTheEdit() throws {
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try InlineEditorTests.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: InlineEditorTests.key)
        let text = editor.composer.textView
        text.setSelectedRange(NSRange(location: text.string.utf16.count, length: 0))

        editor.view.emojiButton.performClick(nil)
        let picker = try #require(editor.composer.emojiPicker)
        picker.pickerView.grid.click(index: try Self.cell("+1", in: picker))

        #expect(text.string == "see you at nine👍")
        #expect(fixture.controller.textView.string.isEmpty && fixture.controller.emojiPicker == nil)
    }

    /// The account leaving (3.19) closes every picker its composers opened: dismissing the conversation's composer's
    /// suggestions, as the account's scope does, closes the picker open from its box and the one open from an edit made
    /// from it.
    @Test func dismissingSuggestionsClosesEveryPicker() throws {
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try InlineEditorTests.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: InlineEditorTests.key)
        fixture.controller.openEmojiPicker(from: NSView(), preferences: ComposerFormattingPreference())
        editor.view.emojiButton.performClick(nil)
        let pickers = [fixture.controller.emojiPicker, editor.composer.emojiPicker].compactMap(\.self)
        let opened = pickers.map(\.isShown)

        fixture.controller.dismissSuggestions()

        #expect(opened == [true, true])
        #expect(pickers.allSatisfy { !$0.isShown })
        #expect(fixture.controller.emojiPicker == nil && editor.composer.emojiPicker == nil)
    }

    /// The picker is Slack's: a search tab then a tab per section in Slack's order, each section's heading over its
    /// cells; a tab scrolls the grid to its section and takes the underline; hovering an emoji previews it in the footer
    /// with its name and `:name:`.
    @Test func pickerHasSlacksSectionsGridAndFooter() throws {
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .offscreen(SurfaceRecorder()))
        let view = picker.pickerView
        view.layoutSubtreeIfNeeded()
        let grid = view.grid

        let first = try #require(grid.layout.items.first)
        grid.hover(at: CGPoint(x: first.frame.midX, y: first.frame.midY))
        #expect(view.previewGlyph.stringValue == first.entry.emoji)
        #expect(view.previewName.stringValue == "grinning face" && view.previewShortcode.stringValue == ":grinning:")

        view.scrollTo(.flags)
        view.layoutSubtreeIfNeeded()

        #expect(grid.layout.headings.compactMap(\.section) == EmojiSection.allCases)
        #expect(view.tabs.map { $0.toolTip ?? "" } == [L10n.emojiPickerSearch()] + EmojiSection.allCases.map(\.title))
        #expect(view.activeSection == .flags && view.tabUnderline.frame.minX == view.tabs[EmojiSection.flags.rawValue + 1].frame.minX)
        #expect(view.previewGlyph.stringValue.isEmpty)
    }

    @Test func aCellBehindThePinnedHeadingIsNotAReactionTarget() throws {
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .offscreen(SurfaceRecorder()))
        let view = picker.pickerView
        view.layoutSubtreeIfNeeded()
        let first = try #require(view.grid.layout.items.first).frame
        view.scroll.contentView.scroll(to: CGPoint(x: 0, y: first.minY))
        view.grid.hover(at: CGPoint(x: first.midX, y: first.midY))
        #expect(view.grid.hoveredEntry == nil)
        view.grid.hover(at: CGPoint(x: first.midX, y: first.maxY - 1))
        #expect(view.grid.hovered == 0)
    }

    /// Typing filters the grid to one "Search Results" section with its first emoji chosen; Return inserts it; a text
    /// nothing matches says so.
    @Test func searchFiltersAndReturnChoosesTheFirstMatch() throws {
        let fixture = ComposerControllerFixture()
        fixture.controller.openEmojiPicker(from: NSView(), preferences: ComposerFormattingPreference())
        let picker = try #require(fixture.controller.emojiPicker)
        let view = picker.pickerView

        view.filter("zzzz")
        let nothing = (items: view.grid.layout.items.count, said: !view.noMatch.isHidden)
        view.filter("tada")
        let found = (headings: view.grid.layout.headings.map(\.section), first: view.grid.chosenEntry?.shortNames.first)
        let took = picker.handle(#selector(NSResponder.insertNewline(_:)))

        #expect(nothing.items == 0 && nothing.said)
        #expect(found.headings == [nil] && found.first == "tada")
        #expect(took && fixture.controller.textView.string == "🎉")
    }

    @Test func composerPickerOpensOverItsButtonAndStaysInTheWindowAtTheEdges() {
        let area = CGRect(x: 0, y: 0, width: 1372, height: 866)
        let anchor = CGRect(x: 443, y: 37, width: 30, height: 30)

        let card = ComposerEmojiFrames.placement(anchor: anchor, in: area)
        let layout = ComposerEmojiFrames(categories: 9, selected: 0, tones: 6)

        #expect(card.minX + layout.glyph.midX == anchor.midX)
        #expect(card.minY - anchor.maxY == 8)
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: area.maxX, y: area.maxY)] {
            let frame = ComposerEmojiFrames.placement(anchor: CGRect(origin: point, size: anchor.size), in: area)
            #expect(area.insetBy(dx: 8, dy: 8).contains(frame))
        }
    }

    /// Drawing a toned hand must leave the adjacent water wave and the original hand's pixels intact.
    @Test func changingToneRedrawsOnlyTheHandAndRestoresItsOriginalPixels() throws {
        let fixture = ComposerControllerFixture()
        fixture.controller.openEmojiPicker(from: NSView(), preferences: ComposerFormattingPreference())
        let view = try #require(fixture.controller.emojiPicker?.pickerView)
        view.filter("wave")
        let grid = view.grid
        let hand = try #require(grid.layout.items.first { $0.entry.emoji == "👋" })
        let water = try #require(grid.layout.items.first { $0.entry.emoji == "🌊" })
        let size = CGSize(width: max(hand.frame.maxX, water.frame.maxX), height: grid.layout.height)
        func cells(_ tone: EmojiSkinTone) throws -> (hand: Data, water: Data) {
            grid.tone = tone
            let pixels = try #require(ComponentGallery.bitmap(size: size, appearance: .dark) { _ in grid })
            let image = try #require(pixels.cgImage)
            func cell(_ frame: CGRect) throws -> Data {
                let area = frame.applying(CGAffineTransform(scaleX: 2, y: 2))
                let crop = try #require(image.cropping(to: area))
                return try #require(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
            }
            return (try cell(hand.frame), try cell(water.frame))
        }

        let original = try cells(.none)
        let changed = try cells(.mediumDark)
        let restored = try cells(.none)

        #expect(changed.hand != original.hand)
        #expect(changed.water == original.water)
        #expect(restored.hand == original.hand)
        #expect(restored.water == original.water)
    }

    @Test func cancellingToneChoiceKeepsSearchAndSelectionUntilTheNextEscape() throws {
        let fixture = ComposerControllerFixture()
        fixture.controller.openEmojiPicker(from: NSView(), preferences: ComposerFormattingPreference())
        let picker = try #require(fixture.controller.emojiPicker)
        let view = picker.pickerView

        view.search.stringValue = "wave"
        view.filter("wave")
        view.grid.choose(index: 1)
        let buttonsBeforeOpening = view.toneButtons.count
        view.skinToneButton.performClick(nil)

        #expect(buttonsBeforeOpening == 0)
        #expect(view.toneButtons.count == EmojiSkinTone.allCases.count)
        #expect(view.toneButtons.allSatisfy { !$0.frame.isEmpty && view.toneChooser.bounds.contains($0.frame) })
        #expect(!view.toneChooser.isHidden)
        #expect(picker.handle(#selector(NSResponder.cancelOperation(_:))))
        #expect(picker.isShown && view.toneChooser.isHidden)
        #expect(view.search.stringValue == "wave")
        #expect(view.grid.chosenEntry?.emoji == "🌊")
        view.skinToneButton.performClick(nil)
        view.filter("smile")
        #expect(view.toneChooser.isHidden)
        #expect(picker.handle(#selector(NSResponder.cancelOperation(_:))))
        #expect(!picker.isShown)
    }

    /// A retained accessibility button must never choose the new search result at the same index.
    @Test func anOldEmojiButtonCannotPressTheReplacementAtItsPosition() throws {
        let fixture = ComposerControllerFixture()
        fixture.controller.openEmojiPicker(from: NSView(), preferences: ComposerFormattingPreference())
        let picker = try #require(fixture.controller.emojiPicker)
        let view = picker.pickerView
        let original = try #require(view.grid.accessibilityChildren() as? [PressableElement])
        let previous = try #require(original.first)
        let repeated = view.grid.accessibilityChildren()?.first as? PressableElement

        view.filter("wave")
        _ = previous.accessibilityPerformPress()
        let stayed = picker.isShown && fixture.controller.textView.string.isEmpty
        let results = try #require(view.grid.accessibilityChildren() as? [PressableElement])
        let first = try #require(results.first)
        _ = first.accessibilityPerformPress()

        #expect(original.count == EmojiTable.entries.count)
        #expect(repeated === previous)
        #expect(results.count == EmojiTable.pickerResults(for: "wave").count)
        #expect(stayed && first !== previous)
        #expect(fixture.controller.textView.string == "👋")
    }

    /// Account recents, typed aliases and Unicode names use the same catalogue. A tone
    /// in a search is literal, whereas the strip of base emoji uses the account's tone.
    @Test func indexedPickerLookupsKeepAliasesTonesAndUnicodeNames() {
        let queries = ["åland", "BARTHE\u{301}LEMY", "côte"]
        let favorites = ["❤", "❤️", "👋", "👍🏻", "👋", "absent"]

        let names = queries.map { EmojiTable.pickerResults(for: $0).first?.emoji }
        let recent = EmojiGridLayout.entries(of: favorites).map(\.emoji)
        let toned = EmojiTable.entry(for: "👍🏻")
        let alias = EmojiTable.entry(named: "+1")
        let suggested = EmojiTable.suggestions(for: "thu", limit: 1, recent: ["👍🏻"])

        #expect(names == ["🇦🇽", "🇧🇱", "🇨🇮"])
        #expect(recent == ["❤️", "👋"])
        #expect(toned?.emoji == "👍")
        #expect(toned == alias)
        #expect(suggested.first?.entry == toned)
    }

    @Test func thePickerFindsItsOwnLabelsAndLiteralEmoji() {
        let examples = [
            (" :waVE:  ", "👋"), ("：+1：", "👍"), ("red heart", "❤️"), ("raised  hands", "🙌"),
            ("white check mark", "✅"), ("👍🏻", "👍🏻"), ("❤", "❤️"), ("😌", "😌")
        ]

        for (query, glyph) in examples {
            #expect(EmojiTable.pickerResults(for: query).first?.emoji == glyph, "Looking for \(query)")
        }

        #expect(EmojiTable.pickerResults(for: "::").isEmpty)
    }

    @Test func reactionNamesAndExplicitShortcodesChooseTheirOwnGlyphs() {
        for (term, glyph) in [
            ("train", "🚆"), (":train:", "🚋"), ("Pencil", "✏️"), ("：pencil：", "📝"),
            ("sunglasses", "🕶️"), (":sunglasses:", "😎"), ("flag: Qatar", "🇶🇦"),
            ("Thumbs Up: Medium Skin Tone", "👍🏽"),
        ] {
            let matches = EmojiTable.pickerResults(for: term)
            #expect(matches.first?.emoji == glyph, "\(term)")
            #expect(matches.filter { $0.emoji == glyph }.count == 1)
        }
        #expect(EmojiTable.suggestions(for: "pencil", limit: 1).first?.entry.emoji == "📝")
    }

    @Test func aReactionCanBeFoundByIntentWithoutChangingTypedShortcodes() {
        for (word, glyph) in [
            ("check", "✅"), ("yes", "👍"), ("thanks", "🙏"), ("high five", "🙌"),
            ("well done", "👏"), ("love", "❤️"), ("app", "🍎"), (":checkered_flag:", "🏁"),
        ] {
            let found = EmojiTable.pickerResults(for: word)
            #expect(found.first?.emoji == glyph, "\(word)")
            #expect(found.filter { $0.emoji == glyph }.count == 1)
        }
        let suggestions = ["tha", "than", "thank", "thanks"].map { EmojiTable.suggestions(for: $0, limit: 1).first?.shortcode }
        #expect(suggestions.allSatisfy { $0 == ":pray:" })
        #expect(EmojiTable.entry(named: "thanks") == nil)
    }

    @Test func thePreviewAndItsAccessibleButtonFollowTheActualTone() throws {
        let fixture = ComposerControllerFixture()
        fixture.controller.openEmojiPicker(from: NSView(), preferences: ComposerFormattingPreference())
        let picker = try #require(fixture.controller.emojiPicker)
        let view = picker.pickerView
        view.filter("thumbs up")
        let button = try #require(view.grid.accessibilityChildren()?.first as? PressableElement)
        #expect(button.accessibilityLabel() == "thumbs up")
        view.pick(.dark)
        #expect(button.accessibilityLabel() == "thumbs up: dark skin tone")
        #expect(view.previewName.accessibilityLabel() == button.accessibilityLabel())
        view.filter("thumbs up: medium skin tone")
        #expect(view.previewGlyph.stringValue == "👍🏽")
        #expect(view.previewName.stringValue == "thumbs up: medium")
        #expect(view.previewName.accessibilityLabel() == "thumbs up: medium skin tone")
        #expect(picker.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(fixture.controller.textView.string == "👍🏽")
        #expect(view.grid.tone == .dark)
    }

    @Test func leavingAHoverPreviewRestoresTheKeyboardChoiceAndReturnInsertsIt() throws {
        let fixture = ComposerControllerFixture()
        fixture.controller.openEmojiPicker(from: NSView(), preferences: ComposerFormattingPreference())
        let picker = try #require(fixture.controller.emojiPicker)
        let view = picker.pickerView

        view.filter("wave")

        #expect(picker.handle(#selector(NSResponder.moveRight(_:))))
        let first = try #require(view.grid.layout.items.first)
        view.grid.hover(at: CGPoint(x: first.frame.midX, y: first.frame.midY))
        #expect(view.previewGlyph.stringValue == "👋")
        view.grid.hover(at: nil)
        #expect(view.previewGlyph.stringValue == "🌊")
        #expect(picker.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(fixture.controller.textView.string == "🌊")
    }

    @Test func arrowsContinueFromThePreviewedEmojiAndTypingStartsFresh() throws {
        let picker = EmojiPickerController(preferences: ComposerFormattingPreference(), presentation: .offscreen(SurfaceRecorder()))
        let view = picker.pickerView
        view.filter("wave")
        try #require(view.grid.layout.items.count >= 3)
        let tile = try checked(1, of: view.grid.layout.items, "second wave match").frame
        let expected = try checked(2, of: view.grid.layout.items, "next wave match").entry

        view.grid.hover(at: CGPoint(x: tile.midX, y: tile.midY))

        #expect(picker.handle(#selector(NSResponder.moveRight(_:))))
        #expect(view.grid.chosenEntry == expected)
        view.filter("grin")
        #expect(view.grid.hovered == nil)
        #expect(view.grid.chosen == 0)
    }

    @Test func changingCategoriesCannotConfirmAnOldReaction() throws {
        let picker = EmojiPickerController(
            preferences: ComposerFormattingPreference(), presentation: .offscreen(SurfaceRecorder()), frequentlyUsed: ["✅", "👍"])
        picker.show(from: NSView())
        let view = picker.pickerView
        view.layoutSubtreeIfNeeded()
        view.grid.choose(index: 0)
        view.scrollTo(.foodAndDrink)
        #expect(picker.handle(#selector(NSResponder.insertNewline(_:))))
        #expect(picker.isShown && view.previewGlyph.stringValue.isEmpty)
        #expect(picker.handle(#selector(NSResponder.moveDown(_:))))
        #expect(view.activeSection == .foodAndDrink)
        #expect(view.grid.chosenEntry?.emoji == "🍇")
    }

    @Test func arrowsFollowTheColumnAcrossAShortRowOfRecentEmoji() {
        let picker = EmojiPickerController(
            preferences: ComposerFormattingPreference(), presentation: .offscreen(SurfaceRecorder()), frequentlyUsed: ["✅", "👍"])
        let grid = picker.pickerView.grid
        grid.choose(index: 0)
        #expect(picker.handle(#selector(NSResponder.moveDown(_:))))
        #expect(grid.chosen == 2)
        grid.choose(index: 7)
        #expect(picker.handle(#selector(NSResponder.moveUp(_:))))
        #expect(grid.chosen == 1)
    }

    /// Skin Tone's medium hand draws and inserts every emoji that takes a tone in it, keeps the choice for the boxes, and
    /// the next picker opens in it; an emoji without tones is inserted as it is.
    @Test func skinToneIsDrawnInsertedAndKept() throws {
        let fixture = ComposerControllerFixture()
        var kept: [EmojiSkinTone] = []
        let preferences = ComposerFormattingPreference(keepSkinTone: { kept.append($0) })
        fixture.controller.openEmojiPicker(from: NSView(), preferences: preferences)
        let picker = try #require(fixture.controller.emojiPicker)

        picker.pickerView.pick(.medium)
        let drawn = picker.pickerView.grid.tone
        picker.pickerView.grid.click(index: try Self.cell("+1", in: picker))
        fixture.controller.openEmojiPicker(from: NSView(), preferences: preferences)
        let next = try #require(fixture.controller.emojiPicker)
        let reopened = next.pickerView.grid.tone
        next.pickerView.grid.click(index: try Self.cell("tada", in: next))

        #expect(drawn == .medium && reopened == .medium && kept == [.medium])
        #expect(fixture.controller.textView.string == "👍🏽🎉")
    }
}
