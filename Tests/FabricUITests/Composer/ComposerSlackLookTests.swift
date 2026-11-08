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
        #expect(surface.focusRing.frame == surface.glassContainer.frame.insetBy(dx: -3, dy: -3))
        #expect(ComposerFocusSource.isKeyboard(Self.tab) && !ComposerFocusSource.isKeyboard(Self.click) && !ComposerFocusSource.isKeyboard(nil))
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
