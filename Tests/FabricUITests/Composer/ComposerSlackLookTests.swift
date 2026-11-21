import AppKit
import FabricComponents
import FabricCore
import FabricRichText
import FabricStrings
import FabricUI
import Testing
import FabricTestScratchTesting

/// The parts of Slack's message box the layout numbers don't cover (DESIGN.md 3.11.3 to 3.11.8): the keyboard focus
/// ring, the formatting bar giving way to its More menu in a narrow box, the one formatting choice every box follows,
/// the placeholder's "#" and the new-line hint.
@MainActor
struct ComposerSlackLookTests {
    /// A Tab key press, the keyboard's way into the field.
    static let tab = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
        isARepeat: false, keyCode: 48)
    /// A click.
    static let click = NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)

    /// Focus from Tab draws Slack's ring round the box: its halo outside and its sky blue line as the box's own edge, inside
    /// the glass where the glass never covers it; leaving the field takes both away; a click into the field darkens the
    /// edge only.
    @Test func keyboardFocusDrawsTheRingAndAClickOnlyTheEdge() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let window = ComposerSurfaceBehaviourTests.window()
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture)
        window.contentView?.addSubview(surface)
        let view = fixture.controller.textView

        // Act
        surface.focusEvent = { Self.tab }
        window.makeFirstResponder(view)
        ComposerSurfaceTests.lay(surface)
        let tabbed = (ring: !surface.focusRing.isHidden, edge: surface.edge.focus)
        window.makeFirstResponder(nil)
        ComposerSurfaceTests.lay(surface)
        let left = (ring: !surface.focusRing.isHidden, edge: surface.edge.focus)
        surface.focusEvent = { Self.click }
        window.makeFirstResponder(view)
        ComposerSurfaceTests.lay(surface)
        let clicked = (ring: !surface.focusRing.isHidden, edge: surface.edge.focus)
        window.close()

        // Assert
        #expect(tabbed.ring && tabbed.edge == .keyboard)
        #expect(surface.glass.contentView?.subviews.contains { $0 === surface.edge } == true)
        #expect(!left.ring && left.edge == .resting)
        #expect(!clicked.ring && clicked.edge == .editing)
        #expect(surface.focusRing.frame == surface.glassContainer.frame.insetBy(dx: -4, dy: -4))
        #expect(ComposerFocusSource.isKeyboard(Self.tab) && !ComposerFocusSource.isKeyboard(Self.click) && !ComposerFocusSource.isKeyboard(nil))
    }

    /// The ring is Slack's own sky blue whatever the system accent (`composer/051`): the 1 pt line on the box's edge is
    /// #46CFE7, the 4 pt halo outside it the same blue at a third (over white or black, each channel about a third of
    /// the way to the blue), and nothing of the ring inside the box, in light and dark.
    @Test func focusRingIsSlacksSkyBlueWhateverTheAccent() throws {
        // Arrange
        let backdrop = Backdrop(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let chrome = ComposerFieldPalette.conversation()
        let ring = chrome.halo
        ring.frame = backdrop.bounds
        ring.isHidden = false
        let edge = chrome.edge
        edge.frame = backdrop.bounds.insetBy(dx: ComposerFieldMetrics.halo, dy: ComposerFieldMetrics.halo)
        edge.focus = .keyboard
        backdrop.addSubview(ring)
        backdrop.addSubview(edge)
        var drawn: [(line: Int, halo: Int, inside: Int)] = []

        // Act
        for (name, fill) in [(NSAppearance.Name.aqua, NSColor.white), (.darkAqua, .black)] {
            backdrop.appearance = NSAppearance(named: name)
            backdrop.fill = fill
            let rep = try #require(backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds))
            backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / backdrop.bounds.width
            let line = try #require(rep.colorAt(x: Int((ComposerFieldMetrics.halo + 0.5) * scale), y: Int(50 * scale)))
            let halo = try #require(rep.colorAt(x: Int(2 * scale), y: Int(50 * scale)))
            let inside = try #require(rep.colorAt(x: Int((ComposerFieldMetrics.halo + 2) * scale), y: Int(50 * scale)))
            drawn.append((Self.hex(line), Self.hex(halo), Self.hex(inside)))
        }

        // Assert
        #expect(ComposerFieldMetrics.halo == 4)
        let found = drawn.map { "line \(String($0.line, radix: 16)) halo \(String($0.halo, radix: 16)) inside \(String($0.inside, radix: 16))" }
        #expect(Self.near(drawn[0].line, 0x46CFE7) && Self.near(drawn[1].line, 0x46CFE7), "\(found)")
        #expect(Self.share(of: drawn[0].halo, from: 0xFFFFFF, to: 0x46CFE7).allSatisfy { (0.25...0.42).contains($0) }, "\(found)")
        #expect(Self.share(of: drawn[1].halo, from: 0x000000, to: 0x46CFE7).allSatisfy { (0.25...0.42).contains($0) }, "\(found)")
        #expect(drawn[0].inside == 0xFFFFFF && drawn[1].inside == 0x000000, "\(found)")
    }

    /// The new-line hint as Slack draws it under the box while there is text (`composer/022`, `composer/034`): 10.5 pt,
    /// the whole line in one grey with "Shift + Return" bold, its words about 145 pt long, ending 0.5 pt inside Send's
    /// trailing edge (their ink 1.5 pt), on a baseline 16.5 pt under the box.
    @Test func newLineHintIsSlacksSizeGreyAndPlace() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)

        // Act
        fixture.controller.textView.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
        ComposerSurfaceTests.lay(surface)
        let text = surface.returnHint.attributedStringValue
        let attributed = try AttributedString(text, including: \.appKit)
        let runs = attributed.runs
        let colours = Set(runs.map { String(describing: $0.appKit.foregroundColor) })
        let boldRun = runs.filter { $0.appKit.font?.fontDescriptor.symbolicTraits.contains(.bold) == true }.map { String(attributed[$0.range].characters) }.joined()
        let font = try #require(runs.last?.appKit.font)
        let glass = surface.glassContainer.frame
        let hint = surface.returnHint.frame.offsetBy(dx: surface.strip.frame.minX, dy: surface.strip.frame.minY)
        let sendEnd = glass.minX + surface.sendButton.frame.maxX

        // Assert
        #expect(!surface.returnHint.isHidden)
        #expect(font.pointSize == 10.5)
        #expect(colours == [String(describing: Optional(FabricColor.color(.composerGlyph)))])
        #expect(boldRun == "Shift + Return")
        #expect(abs(text.size().width - 145.6) < 1.5)
        #expect(abs(hint.maxX - ComposerLayout.labelPadding - (sendEnd - 0.5)) < 0.5)
        #expect(abs(hint.minY + font.ascender - (glass.maxY + 16.5)) <= 0.5)
    }

    /// In a right-to-left language the box mirrors (DESIGN.md 3.0, 3.11): every part inside it takes the place the
    /// left-to-right box gives it measured from the box's right edge, so + is at the right end of the tool row and Send at
    /// the left, the formatting bar runs from the right with Bold rightmost, and under the box the typing line starts at
    /// the right and the new-line hint sits at the left, its words aligned to its left edge.
    @Test func boxMirrorsForRightToLeft() throws {
        // Arrange
        let plainFixture = ComposerControllerFixture()
        let fixture = ComposerControllerFixture()
        let plain = ComposerSurfaceTests.surface(plainFixture)
        let surface = ComposerSurfaceTests.surface(fixture)
        func give(_ view: NSView) {
            view.userInterfaceLayoutDirection = .rightToLeft
            view.needsLayout = true
            view.subviews.forEach(give)
        }
        give(surface)
        for (box, controller) in [(plain, plainFixture), (surface, fixture)] {
            controller.controller.textView.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
            ComposerSurfaceTests.lay(box)
        }
        let glassWidth = surface.glassContainer.frame.width
        func mirrored(_ rect: CGRect, in width: CGFloat) -> CGRect {
            CGRect(x: width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
        }
        func tools(_ box: ComposerSurfaceView) -> [CGRect] {
            let parts: [NSView] = [box.plusButton, box.formattingButton, box.emojiButton, box.mentionButton, box.commandsButton, box.toolRule, box.sendButton]
            return parts.map(\.frame)
        }

        // Act
        let shownTools = tools(surface)
        let shownCells = surface.formattingRow.cells.map(\.frame)
        let hint = surface.returnHint.frame

        // Assert
        #expect(shownTools == tools(plain).map { mirrored($0, in: glassWidth) }, "\(shownTools)")
        #expect(surface.plusButton.frame.minX > surface.sendButton.frame.maxX)
        #expect(shownCells == plain.formattingRow.cells.map { mirrored($0.frame, in: surface.formattingRow.bounds.width) }, "\(shownCells)")
        #expect(shownCells[0].minX > shownCells[1].maxX)
        #expect(!surface.returnHint.isHidden && hint == mirrored(plain.returnHint.frame, in: surface.strip.bounds.width), "\(hint)")
        #expect(surface.returnHint.alignment == .left && plain.returnHint.alignment == .right)
    }

    /// A colour's 24-bit sRGB value.
    static func hex(_ colour: NSColor) -> Int {
        let srgb = colour.usingColorSpace(.sRGB) ?? colour
        return [srgb.redComponent, srgb.greenComponent, srgb.blueComponent].reduce(0) { $0 << 8 | Int(($1 * 255).rounded()) }
    }

    /// How far `colour` lies from `base` towards `target` in each channel that differs by more than 40, as a share of the
    /// way.
    static func share(of colour: Int, from base: Int, to target: Int) -> [Double] {
        [16, 8, 0].compactMap { shift in
            let start = Double((base >> shift) & 0xFF), end = Double((target >> shift) & 0xFF), value = Double((colour >> shift) & 0xFF)
            return abs(end - start) > 40 ? (value - start) / (end - start) : nil
        }
    }

    /// Whether two 24-bit colours are within 3 of each other in every channel.
    static func near(_ lhs: Int, _ rhs: Int) -> Bool {
        [16, 8, 0].allSatisfy { abs(((lhs >> $0) & 0xFF) - ((rhs >> $0) & 0xFF)) <= 3 }
    }

    /// In the thread card's box (316 pt) the bar shows Bold to Bulleted List, then a rule and a More cell, as Slack's thread
    /// box reads `B I U S | link ol ul | ⋯` (`composer/017`, the 2026 gallery's thread); the More menu holds Quote, Inline
    /// Code and Code Block with the glyphs their cells draw, and its items do what their cells do. A wide box shows every
    /// cell and neither the More cell nor its rule.
    @Test func formattingBarGivesWayToMoreInANarrowBox() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let narrow = ComposerSurfaceTests.surface(fixture, width: 356)
        let wide = ComposerSurfaceTests.surface(ComposerControllerFixture())
        fixture.type("word")
        fixture.controller.textView.setSelectedRange(NSRange(location: 0, length: 4))

        // Act
        let bar = narrow.formattingRow
        let menu = bar.moreMenu()
        let quote = try #require(menu.items.first)
        let images = menu.items.map { $0.image?.size }
        menu.performActionForItem(at: 0)

        // Assert
        #expect(bar.shownCount == 7)
        #expect(bar.cells.map(\.isHidden) == Array(repeating: false, count: 7) + Array(repeating: true, count: 3))
        #expect(!bar.moreRule.isHidden && bar.moreRule.frame.minX == 237 + 6 && bar.moreRule.frame.size == CGSize(width: 1, height: 20))
        #expect(!bar.more.isHidden && bar.more.frame.minX == 250 && bar.more.frame.maxX <= 316 - 8)
        #expect(menu.items.map(\.title) == [ComposerFormat.quote, .inlineCode, .codeBlock].map(\.label))
        let side = CGSize(width: 16, height: 16)
        #expect(images[0] == side && images[2] == side && images[1] != side, "\(images)")
        #expect(try quote.action == checked(7, of: bar.cells, "the formatting bar").action && quote.tag == 7)
        #expect(fixture.controller.textView.formatsCoveringSelection().contains(.quote))
        #expect(wide.formattingRow.shownCount == 10 && wide.formattingRow.more.isHidden && wide.formattingRow.moreRule.isHidden)
    }

    /// A narrow box folds Commands into Slack's "⋯" right after Mention, with no rule (`+ Aa ☺ @ ⋯`: the thread's box and a
    /// narrow channel's, `composer/017`, `018`); its menu holds Commands, which starts the message with "/" while the box is
    /// empty and is disabled once it holds text, as the Commands cell is. A box 520 pt wide or wider keeps the rule and
    /// Commands and no "⋯".
    @Test func narrowBoxFoldsCommandsIntoTheOverflowCell() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let narrow = ComposerSurfaceTests.surface(fixture, width: 356)
        let edge = ComposerSurfaceTests.surface(ComposerControllerFixture(), width: 40 + 520)
        let wide = ComposerSurfaceTests.surface(ComposerControllerFixture())

        // Act
        let emptyMenu = narrow.moreToolsMenu()
        let emptyItem = try #require(emptyMenu.items.first)
        emptyMenu.performActionForItem(at: 0)
        let started = fixture.controller.textView.string
        fixture.type("waves")
        let textItem = try #require(narrow.moreToolsMenu().items.first)

        // Assert
        #expect(!narrow.moreToolsButton.isHidden && narrow.moreToolsButton.frame.minX == narrow.mentionButton.frame.maxX + 4)
        #expect(narrow.toolRule.isHidden && narrow.commandsButton.isHidden)
        #expect(emptyMenu.items.count == 1 && emptyItem.title == L10n.composerCommands() && emptyItem.isEnabled)
        #expect(started == "/")
        #expect(!textItem.isEnabled)
        #expect(narrow.moreToolsButton.accessibilityLabel() == L10n.composerMoreTools())
        for box in [edge, wide] {
            #expect(box.moreToolsButton.isHidden && !box.toolRule.isHidden && !box.commandsButton.isHidden)
            #expect(box.commandsButton.frame.minX == 150)
        }
    }

    /// In dark the box's glass holds Slack's graphite body under everything else in it, spanning the box at its radius
    /// (owner/02: Slack's #222224 box over its #1A1D21 pane), so the glass keeps its rim but reads as Slack's box; in light
    /// the body is clear and the glass over the white card is Slack's white.
    @Test func boxBodyIsSlacksGraphiteInDarkAndClearInLight() {
        // Arrange
        let fixture = ComposerControllerFixture()

        // Act
        let surface = ComposerSurfaceTests.surface(fixture)
        let dark = FabricColor.resolved(.composerBody, in: .dark)
        let light = FabricColor.resolved(.composerBody, in: .light)

        // Assert
        #expect(surface.glass.contentView?.subviews.first === surface.body)
        #expect(surface.body.frame == CGRect(origin: .zero, size: surface.glassContainer.frame.size))
        surface.body.updateLayer()
        #expect(surface.body.layer?.cornerRadius == ComposerLayout.radius)
        #expect(dark.hex == 0x1A1D21 && abs(dark.alpha - 0.6) < 0.001, "\(dark)")
        #expect(light.alpha == 0)
    }

    /// Aa in one box hides the bar in every box that follows the same choice (the conversation's and the thread's), and
    /// its underline goes with it; a second Aa brings both back. The choice starts shown, as Slack's bar does.
    @Test func formattingChoiceIsSharedByEveryBox() {
        // Arrange
        let choice = ComposerFormattingPreference()
        let conversation = ComposerSurfaceView(formatting: choice)
        let thread = ComposerSurfaceView(formatting: choice)
        let first = ComposerControllerFixture()
        let second = ComposerControllerFixture()
        conversation.bind(first.controller)
        thread.bind(second.controller)
        let started = (conversation.fillRows, thread.fillRows, conversation.formattingButton.isUnderlined)

        // Act
        conversation.formattingButton.performClick(nil)
        let hidden = (conversation.fillRows, thread.fillRows, conversation.formattingButton.isUnderlined, thread.formattingButton.isUnderlined)
        thread.formattingButton.performClick(nil)

        // Assert
        #expect(started.0 == [.formatting] && started.1 == [.formatting] && started.2)
        #expect(hidden.0.isEmpty && hidden.1.isEmpty && !hidden.2 && !hidden.3)
        #expect(conversation.fillRows == [.formatting] && thread.fillRows == [.formatting] && conversation.formattingButton.isUnderlined)
    }

    /// The placeholder as Slack writes it: "#" against a public room's name, the sidebar's lock against a private room's
    /// (never "#"), the name alone for a person, and "(not encrypted)" kept at the end.
    @Test func placeholderWritesSlacksHashAndTheSidebarLock() {
        // Arrange
        let open = ComposerPlaceholder(subject: ComposerSubject(name: "glass", glyph: .number, notEncrypted: true), purpose: .message)
        let invited = ComposerPlaceholder(subject: ComposerSubject(name: "design-review", glyph: .lock, notEncrypted: false), purpose: .message)
        let person = ComposerPlaceholder(subject: ComposerSubject(name: "Ava Chen", glyph: nil, notEncrypted: false), purpose: .message)

        // Act
        let texts = [open, invited, person].map { ComposerSurfaceView.placeholderText($0).string }

        // Assert
        #expect(ComposerPlaceholderTests.plain(texts[0]) == "Message #glass (not encrypted)")
        #expect(texts[1].hasPrefix("Message \u{FFFC}") && texts[1].hasSuffix("design-review") && !texts[1].contains("#"))
        #expect(texts[2] == "Message Ava Chen")
    }
}

/// A view filled with one colour, behind what a test draws.
private final class Backdrop: NSView {
    /// The fill.
    var fill = NSColor.white

    /// Fills the bounds.
    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
    }
}
