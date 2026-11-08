import AppKit
import FabricCore
import FabricRichText
import FabricUI
import Testing

/// The parts of Slack's message box the layout numbers don't cover (DESIGN.md 3.11.3 to 3.11.8): the keyboard focus
/// ring, the formatting bar giving way to its More menu in a narrow box, the one formatting choice every box follows,
/// the placeholder's "#", and the tools while a message is edited.
@MainActor
struct ComposerSlackLookTests {
    /// A Tab key press, the keyboard's way into the field.
    static let tab = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\t", charactersIgnoringModifiers: "\t",
        isARepeat: false, keyCode: 48)
    /// A click.
    static let click = NSEvent.mouseEvent(
        with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)

    /// Focus from Tab draws Slack's ring round the box and the darker edge; leaving the field takes both away; a click
    /// into the field darkens the edge only.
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
        let tabbed = (ring: !surface.focusRing.isHidden, edge: surface.edge.edge)
        window.makeFirstResponder(nil)
        ComposerSurfaceTests.lay(surface)
        let left = (ring: !surface.focusRing.isHidden, edge: surface.edge.edge)
        surface.focusEvent = { Self.click }
        window.makeFirstResponder(view)
        ComposerSurfaceTests.lay(surface)
        let clicked = (ring: !surface.focusRing.isHidden, edge: surface.edge.edge)
        window.close()

        // Assert
        #expect(tabbed.ring && tabbed.edge == .composerEdgeFocused)
        #expect(!left.ring && left.edge == .composerEdge)
        #expect(!clicked.ring && clicked.edge == .composerEdgeFocused)
        #expect(surface.focusRing.frame == surface.glassContainer.frame.insetBy(dx: -4, dy: -4))
        #expect(ComposerFocusSource.isKeyboard(Self.tab) && !ComposerFocusSource.isKeyboard(Self.click) && !ComposerFocusSource.isKeyboard(nil))
    }

    /// The ring is Slack's own sky blue whatever the system accent (`composer/051`): the 1 pt line on the box's edge is
    /// #46CFE7 and the 4 pt halo outside it the same blue at a third (over white or black, each channel about a third of
    /// the way to the blue), in light and dark.
    @Test func focusRingIsSlacksSkyBlueWhateverTheAccent() throws {
        // Arrange
        let backdrop = Backdrop(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let ring = ComposerFocusRingView(frame: backdrop.bounds)
        backdrop.addSubview(ring)
        var drawn: [(line: Int, halo: Int)] = []

        // Act
        for (name, fill) in [(NSAppearance.Name.aqua, NSColor.white), (.darkAqua, .black)] {
            backdrop.appearance = NSAppearance(named: name)
            backdrop.fill = fill
            let rep = try #require(backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds))
            backdrop.cacheDisplay(in: backdrop.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / backdrop.bounds.width
            let line = try #require(rep.colorAt(x: Int((ComposerFocusRingView.halo + 0.5) * scale), y: Int(50 * scale)))
            let halo = try #require(rep.colorAt(x: Int(2 * scale), y: Int(50 * scale)))
            drawn.append((Self.hex(line), Self.hex(halo)))
        }

        // Assert
        #expect(ComposerFocusRingView.halo == 4)
        let found = drawn.map { "line \(String($0.line, radix: 16)) halo \(String($0.halo, radix: 16))" }
        #expect(Self.near(drawn[0].line, 0x46CFE7) && Self.near(drawn[1].line, 0x46CFE7), "\(found)")
        #expect(Self.share(of: drawn[0].halo, from: 0xFFFFFF, to: 0x46CFE7).allSatisfy { (0.25...0.42).contains($0) }, "\(found)")
        #expect(Self.share(of: drawn[1].halo, from: 0x000000, to: 0x46CFE7).allSatisfy { (0.25...0.42).contains($0) }, "\(found)")
    }

    /// The new-line hint as Slack draws it under the box while there is text (`composer/022`, `composer/034`): 10.5 pt,
    /// the whole line in one grey with "Shift + Return" bold, its words about 145 pt long, ending 1.5 pt inside Send's
    /// trailing edge, on a baseline 16.5 pt under the box.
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
        #expect(abs(hint.maxX - ComposerLayout.labelPadding - (sendEnd - 1.5)) < 1)
        #expect(abs(hint.minY + font.ascender - (glass.maxY + 16.5)) <= 0.5)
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

    /// In the narrowest thread card's box (280 pt) the bar shows Bold to Bulleted List and a More cell, as Slack's thread
    /// box does; the More menu holds Quote, Inline Code and Code Block, and its items do what their cells do. A wide box
    /// shows every cell and no More cell.
    @Test func formattingBarGivesWayToMoreInANarrowBox() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let narrow = ComposerSurfaceTests.surface(fixture, width: 320)
        let wide = ComposerSurfaceTests.surface(ComposerControllerFixture())
        fixture.type("word")
        fixture.controller.textView.setSelectedRange(NSRange(location: 0, length: 4))

        // Act
        let bar = narrow.formattingRow
        let menu = bar.moreMenu()
        let quote = try #require(menu.items.first)
        menu.performActionForItem(at: 0)

        // Assert
        #expect(bar.shownCount == 7)
        #expect(bar.cells.map(\.isHidden) == Array(repeating: false, count: 7) + Array(repeating: true, count: 3))
        #expect(!bar.more.isHidden && bar.more.frame.minX == 241 && bar.more.frame.maxX <= 280 - 8)
        #expect(menu.items.map(\.title) == [ComposerFormat.quote, .inlineCode, .codeBlock].map(\.label))
        #expect(quote.action == bar.cells[7].action && quote.tag == 7)
        #expect(fixture.controller.textView.formatsCoveringSelection().contains(.quote))
        #expect(wide.formattingRow.shownCount == 10 && wide.formattingRow.more.isHidden)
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

    /// While a message is edited the tools and Send are disabled and grey to Slack's idle grey; when the edit ends they
    /// are the tool row's glyph colour again.
    @Test func editingGreysAndDisablesTheTools() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        let tools = [surface.plusButton, surface.formattingButton, surface.emojiButton, surface.mentionButton, surface.commandsButton]
        let message = EditableMessage(
            event: try EventId("$own"), document: RichDocument(blocks: [.paragraph([.text("hi")])]), mentions: DocumentMentions(users: [], room: .absent))

        // Act
        fixture.controller.beginEdit(of: message)
        let editing = (tints: tools.map(\.tint), enabled: (tools + [surface.sendButton]).map(\.isEnabled))
        fixture.controller.composerShouldCancelReplyOrEdit(fixture.controller.textView)

        // Assert
        #expect(editing.tints == Array(repeating: ColourRole.composerGlyphIdle, count: 5))
        #expect(editing.enabled == Array(repeating: false, count: 6))
        #expect(tools.map(\.tint) == Array(repeating: ColourRole.composerGlyph, count: 5))
        #expect(tools.map(\.isEnabled) == Array(repeating: true, count: 5))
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
