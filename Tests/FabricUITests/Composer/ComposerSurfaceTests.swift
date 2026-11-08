import AppKit
import FabricCore
import FabricUI
import Testing

/// The composer's layout rules (DESIGN.md 3.11.2, 3.11.4): when it takes one row or two, how tall the glass grows, and
/// where it stops.
struct ComposerLayoutTests {
    /// An empty composer in a card 900 pt wide.
    static let resting = ComposerLayoutInput(cardWidth: 900, isEmpty: true, outgrowsOneRow: false)

    /// Each trigger alone switches to two rows; taking it away while text is present keeps two rows; an empty field
    /// with no trigger returns to one row.
    @Test func composerSwitchesToTwoRowsWhenNeeded() {
        // Arrange
        var wraps = Self.resting
        wraps.isEmpty = false
        wraps.outgrowsOneRow = true
        var notice = Self.resting
        notice.fillRows = [.notice(lines: 1)]
        var reply = Self.resting
        reply.fillRows = [.reply]
        var chip = Self.resting
        chip.chips = 1
        var formatting = Self.resting
        formatting.formattingShown = true
        var typedShort = Self.resting
        typedShort.isEmpty = false

        // Act
        let triggered = [wraps, notice, reply, chip, formatting].map { ComposerLayout.rows(for: $0, after: .one) }
        let keptWithText = ComposerLayout.rows(for: typedShort, after: .two)
        let afterSend = ComposerLayout.rows(for: Self.resting, after: .two)
        let shortText = ComposerLayout.rows(for: typedShort, after: .one)

        // Assert
        #expect(triggered == Array(repeating: .two, count: 5))
        #expect(keptWithText == .two)
        #expect(afterSend == .one)
        #expect(shortText == .one)
    }

    /// Typing and deleting one character at the wrap point 50 times changes the layout once: the text wraps, and the
    /// composer keeps two rows while text is there.
    @Test func composerLayoutDoesNotOscillate() {
        // Arrange
        var shown = ComposerRows.one
        var changes = 0

        // Act
        for step in 0..<100 {
            let input = ComposerLayoutInput(cardWidth: 900, isEmpty: false, outgrowsOneRow: step.isMultiple(of: 2))
            let next = ComposerLayout.rows(for: input, after: shown)
            if next != shown {
                changes += 1
            }
            shown = next
        }

        // Assert
        #expect(changes == 1)
        #expect(shown == .two)
    }

    /// A card narrower than 480 pt always uses two rows, empty or not (the thread card at 320, 400 and 479 pt); at
    /// 480 pt an empty composer takes one row.
    @Test func narrowCardComposerAlwaysTwoRows() {
        // Arrange
        let widths: [CGFloat] = [320, 400, 479]

        // Act
        let narrow = widths.map { ComposerLayout.rows(for: ComposerLayoutInput(cardWidth: $0, isEmpty: true, outgrowsOneRow: false), after: .one) }
        let wide = ComposerLayout.rows(for: ComposerLayoutInput(cardWidth: 480, isEmpty: true, outgrowsOneRow: false), after: .one)

        // Assert
        #expect(narrow == [.two, .two, .two])
        #expect(wide == .one)
    }

    /// Text pasted to 40 lines stops growing at 40 percent of the card and shows fewer lines than it holds; with the
    /// reply, formatting and notice rows in a short card one full text line still shows, past the cap.
    @Test func composerGrowsThenScrollsAtItsCap() {
        // Arrange
        let tall: CGFloat = 822
        let short: CGFloat = 402
        let rows: [ComposerFillRow] = [.notice(lines: 1), .reply, .formatting]

        // Act
        let oneLine = ComposerLayout.glassHeight(rows: .two, lines: 1, fillRows: [], chipRows: 0, cardHeight: tall)
        let fourLines = ComposerLayout.glassHeight(rows: .two, lines: 4, fillRows: [], chipRows: 0, cardHeight: tall)
        let pasted = ComposerLayout.glassHeight(rows: .two, lines: 40, fillRows: [], chipRows: 0, cardHeight: tall)
        let pastedShort = ComposerLayout.glassHeight(rows: .two, lines: 40, fillRows: [], chipRows: 0, cardHeight: short)
        let crowded = ComposerLayout.glassHeight(rows: .two, lines: 5, fillRows: rows, chipRows: 0, cardHeight: short)

        // Assert
        #expect(oneLine == ComposerHeight(glass: 84, visibleLines: 1))
        #expect(fourLines == ComposerHeight(glass: 84 + 3 * 21, visibleLines: 4))
        #expect(pasted.glass <= tall * 0.4 && pasted.visibleLines < 40 && pasted.visibleLines > 4)
        #expect(pastedShort.glass <= short * 0.4 && pastedShort.visibleLines < pasted.visibleLines)
        #expect(crowded.visibleLines == 1)
        #expect(crowded.glass == ComposerLayout.fillBlockHeight(rows) + 8 + 21 + 11 + 40)
    }

    /// Three chips wrap into the band's rows by width; ten chips need more rows than the band shows, so the band
    /// shows two rows and scrolls.
    @Test func attachmentChipsWrapThenScroll() {
        // Arrange
        let file = ComposerChipContent(name: "spec.pdf", detail: "PDF · 2.4 MB", isVisual: false)
        let image = ComposerChipContent(name: "photo.png", detail: "", isVisual: true)

        // Act
        let three = ComposerChipContent.rows(of: [file, file, image], width: 500)
        let ten = ComposerChipContent.rows(of: Array(repeating: file, count: 10), width: 500)
        let band = ComposerLayout.chipBandHeight(chipRows: ten)

        // Assert
        #expect(three == 2)
        #expect(ten == 5)
        #expect(band == 60 + 8 + 60 as CGFloat)
    }
}

/// Where the autocomplete panel sits (DESIGN.md 3.11.9).
struct SuggestionPlacementTests {
    /// For a trigger at the start, the middle and the end of a long line, in the conversation's composer and the
    /// thread's narrow one, the panel's bottom edge is 6 pt above the glass, it stays inside the composer's width, and
    /// it is never wider than the composer.
    @Test func autocompletePanelNeverCoversComposer() {
        // Arrange
        let composers = [CGRect(x: 300, y: 100, width: 868, height: 44), CGRect(x: 1100, y: 100, width: 288, height: 84)]

        for composer in composers {
            for caretX in [composer.minX + 46, composer.midX, composer.maxX - 60] {
                // Act
                let caret = CGRect(x: caretX, y: composer.minY + 12, width: 1, height: 21)
                let people = SuggestionPlacement(caret: caret, composer: composer, rows: 12, commands: false).frame
                let commands = SuggestionPlacement(caret: caret, composer: composer, rows: 3, commands: true).frame

                // Assert
                for frame in [people, commands] {
                    #expect(frame.map { $0.minY >= composer.maxY + 6 } == true, "\(composer) \(caretX)")
                    #expect(frame.map { $0.minX >= composer.minX && $0.maxX <= composer.maxX } == true, "\(composer) \(caretX)")
                }
                #expect(people?.height == 8 * 32 + 12 as CGFloat)
                #expect(people?.width == min(320, composer.width))
                #expect(commands?.width == min(380, composer.width))
            }
        }
    }
}

/// The placeholder (DESIGN.md 3.11.5): it names the conversation with the room row's glyph and carries "(not
/// encrypted)", which is never cut.
struct ComposerPlaceholderTests {
    /// `text` without the isolation marks the strings put around their arguments.
    static func plain(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// Each row of the placeholder table in an encrypted and an unencrypted conversation.
    @Test func placeholderFollowsRoomEncryption() {
        // Arrange
        let encrypted = ComposerSubject(name: "design-review", glyph: .lock, notEncrypted: false)
        let open = ComposerSubject(name: "glass-experiments", glyph: .number, notEncrypted: true)
        let person = ComposerSubject(name: "Ava Chen", glyph: nil, notEncrypted: false)

        // Act
        let message = ComposerPlaceholder(subject: encrypted, purpose: .message)
        let openMessage = ComposerPlaceholder(subject: open, purpose: .message)
        let reply = ComposerPlaceholder(subject: open, purpose: .reply)
        let caption = ComposerPlaceholder(subject: open, purpose: .caption)
        let direct = ComposerPlaceholder(subject: person, purpose: .message)

        // Assert
        #expect(message == ComposerPlaceholder(lead: "Message", glyph: .lock, name: "design-review", suffix: nil))
        #expect(openMessage == ComposerPlaceholder(lead: "Message", glyph: .number, name: "glass-experiments", suffix: "(not encrypted)"))
        #expect(reply == ComposerPlaceholder(lead: "Reply…", glyph: nil, name: nil, suffix: "(not encrypted)"))
        #expect(caption == ComposerPlaceholder(lead: "Add a caption", glyph: nil, name: nil, suffix: "(not encrypted)"))
        #expect(direct == ComposerPlaceholder(lead: "Message", glyph: nil, name: "Ava Chen", suffix: nil))
        #expect(Self.plain(openMessage.spoken) == "Message glass-experiments, not encrypted")
        #expect(Self.plain(message.spoken) == "Message design-review")
    }

    /// The glyph is the room row's: `number` for a room anyone can join, `lock` for one people must be invited to,
    /// none for a person; the "Not encrypted" fact is the header's.
    @Test func placeholderGlyphMatchesTheRoomRow() {
        // Arrange
        func header(_ kind: HeaderKind, notEncrypted: Bool) -> ConversationHeaderContent {
            ConversationHeaderContent(name: "Room", kind: kind, star: .off, notEncrypted: notEncrypted, topic: nil, members: nil, alerts: .absent, tabs: .all)
        }

        // Act
        let open = ComposerSubject(header: header(.publicRoom, notEncrypted: true))
        let invited = ComposerSubject(header: header(.privateRoom, notEncrypted: false))
        let person = ComposerSubject(header: header(.person(.personMonogram(userID: "@ava:example.org", name: "Ava")), notEncrypted: false))

        // Assert
        #expect(open == ComposerSubject(name: "Room", glyph: .number, notEncrypted: true))
        #expect(invited == ComposerSubject(name: "Room", glyph: .lock, notEncrypted: false))
        #expect(person.glyph == nil)
    }

    /// A 64-character name in the 288 pt thread composer and in a 480 pt card: the name is cut at its end with "…" and
    /// "(not encrypted)" stays whole; when not one character fits, the glyph and the name go.
    @MainActor
    @Test func unencryptedSuffixNeverTruncates() {
        // Arrange
        let name = String(repeating: "glass-experiments-", count: 4).prefix(64)
        let subject = ComposerSubject(name: String(name), glyph: .number, notEncrypted: true)
        let full = ComposerPlaceholder(subject: subject, purpose: .message)
        let measure: (ComposerPlaceholder) -> CGFloat = { ComposerSurfaceView.placeholderText($0).size().width }

        // Act
        let thread = full.fitted(to: 288 - 24, measure: measure)
        let card = full.fitted(to: ComposerLayout.oneRowTextWidth(glassWidth: 480 - 32), measure: measure)
        let tiny = full.fitted(to: measure(ComposerPlaceholder(lead: "Message", glyph: nil, name: nil, suffix: "(not encrypted)")) + 2, measure: measure)

        // Assert
        for fitted in [thread, card] {
            #expect(fitted.suffix == "(not encrypted)")
            #expect(fitted.lead == "Message")
            #expect(fitted.name?.hasSuffix("…") == true)
            #expect(fitted.glyph == .number)
        }
        #expect(measure(thread) <= 288 - 24)
        #expect(tiny == ComposerPlaceholder(lead: "Message", glyph: nil, name: nil, suffix: "(not encrypted)"))
    }

    /// Opening the conversation already shown again binds a new composer to the surface with the same subject, purpose
    /// and width: the new text view is still named for VoiceOver by the placeholder (3.11.12), as the first one was.
    @MainActor
    @Test func newComposerForTheSameConversationIsNamed() {
        // Arrange
        let first = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(first)
        let second = ComposerControllerFixture()

        // Act
        surface.bind(second.controller)
        surface.show(subject: ComposerSubject(name: "design-review", glyph: .lock, notEncrypted: false))
        ComposerSurfaceTests.lay(surface)

        // Assert
        #expect(Self.plain(first.controller.textView.accessibilityLabel() ?? "") == "Message design-review")
        #expect(Self.plain(second.controller.textView.accessibilityLabel() ?? "") == "Message design-review")
        #expect(Self.plain(second.controller.textView.accessibilityPlaceholderValue() ?? "") == "Message design-review")
    }
}

/// Send's tint and the Return hint (DESIGN.md 3.11.7, 3.11.11).
struct ComposerSendTests {
    /// Send is tinted exactly when Return would send: text that is not whitespace or a chip, none too large, not
    /// editing, in the key window.
    @Test func sendTintFollowsSendability() {
        // Arrange
        func sends(_ text: String, chips: Int = 0, tooLarge: Int = 0, editing: Bool = false, key: Bool = true) -> Bool {
            ComposerSendability(text: text, chips: chips, tooLargeChips: tooLarge, editing: editing, windowIsKey: key).sends
        }

        // Act
        let cases = [
            sends(""), sends("  \n "), sends("hi"), sends("", chips: 1), sends("", chips: 1, tooLarge: 1), sends("hi", chips: 1, tooLarge: 1),
            sends("hi", editing: true), sends("hi", key: false),
        ]

        // Assert
        #expect(cases == [false, false, true, true, false, false, false, false])
    }

    /// For both Return settings the hint names the key that sends and the key that breaks the line, and the key rules
    /// do exactly that with each.
    @Test func returnHintMatchesKeyHandling() {
        // Arrange
        let keys: [String: ComposerKey] = ["Return": .returnKey(.plain), "Shift-Return": .returnKey(.shift)]

        for setting in [ReturnKeySetting.returnSends, .returnInsertsNewline] {
            // Act
            let hint = ReturnHint(setting: setting)
            let context = ComposerKeyContext(composition: .committed, content: .hasText, popup: .hidden, returnSetting: setting, caretLine: .ordinary, reply: .none)
            let send = keys[hint.sendKey].map { ComposerKeyRules.action(for: $0, in: context) }
            let newLine = keys[hint.newLineKey].map { ComposerKeyRules.action(for: $0, in: context) }

            // Assert
            #expect(send == .send, "\(setting)")
            #expect(newLine == .insertNewline, "\(setting)")
            #expect(ComposerPlaceholderTests.plain(hint.text) == "\(hint.sendKey) to send · \(hint.newLineKey) for a new line")
            #expect(hint.keyRanges.map { (hint.text as NSString).substring(with: $0) } == [hint.sendKey, hint.newLineKey])
        }
    }
}

/// The composer's surface in a card (DESIGN.md 3.11.1 to 3.11.3, 3.11.8): one glass shape, its geometry and its rows.
@MainActor
struct ComposerSurfaceTests {
    /// A surface showing `fixture`'s composer across a card `width` wide and 700 pt tall, laid out.
    static func surface(_ fixture: ComposerControllerFixture, width: CGFloat = 900) -> ComposerSurfaceView {
        let surface = ComposerSurfaceView()
        surface.frame = CGRect(x: 0, y: 0, width: width, height: 100)
        surface.bind(fixture.controller)
        surface.show(subject: ComposerSubject(name: "design-review", glyph: .lock, notEncrypted: false))
        lay(surface)
        return surface
    }

    /// Sizes `surface` for a 700 pt card and lays it out.
    static func lay(_ surface: ComposerSurfaceView) {
        surface.frame.size.height = surface.accessoryHeight(cardHeight: 700)
        surface.needsLayout = true
        surface.layoutSubtreeIfNeeded()
    }

    /// One container, one glass view and no other glass: Send and every part inside are plain, never a glass view or a
    /// glass bezel of their own.
    @Test func composerIsOneGlassShape() {
        // Arrange
        let fixture = ComposerControllerFixture()

        // Act
        let surface = Self.surface(fixture)
        surface.setFormattingShown(true)
        Self.lay(surface)
        var containers = 0
        var glass = 0
        var bezels = 0
        var pending: [NSView] = [surface]
        while let view = pending.popLast() {
            pending += view.subviews
            if view is NSGlassEffectContainerView { containers += 1 }
            if view is NSGlassEffectView { glass += 1 }
            if let button = view as? NSButton, button.isBordered, button.bezelStyle == .glass { bezels += 1 }
        }

        // Assert
        #expect(containers == 1)
        #expect(glass == 1)
        #expect(bezels == 0)
        #expect(surface.glass.cornerRadius == 14)
        #expect(surface.sendButton.isDescendant(of: surface.glass))
    }

    /// The one-row geometry in a 900 pt card: the glass 16 pt from the sides and 28 pt above the bottom, 44 pt tall; +
    /// 8 pt in; Send 40 x 28 pt 8 pt from the trailing edge; the hairline and the four 30 pt tools before it; the text
    /// 10 pt after +; the 18 pt strip 6 pt above the bottom. Two lines of text give two rows: 105 pt with the tool row
    /// at the glass's foot.
    @Test func composerGeometryMatchesSpec() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture)
        let one = (glass: surface.glassContainer.frame, plus: surface.plusButton.frame, send: surface.sendButton.frame, tools: surface.formattingButton.frame,
            commands: surface.commandsButton.frame, placeholder: surface.placeholderField.frame, strip: surface.strip.frame, height: surface.frame.height)

        // Act
        fixture.controller.textView.insertText("first line\nsecond line", replacementRange: NSRange(location: 0, length: 0))
        Self.lay(surface)

        // Assert
        #expect(one.height == 72)
        #expect(one.glass == CGRect(x: 16, y: 0, width: 868, height: 44))
        #expect(one.plus == CGRect(x: 8, y: 8, width: 28, height: 28))
        #expect(one.send == CGRect(x: 820, y: 8, width: 40, height: 28))
        #expect(one.commands.maxX == 820 - 6 - 1 - 6 as CGFloat)
        #expect(one.tools.minX == one.commands.maxX - 4 * 30)
        #expect(one.placeholder.minX == 46 && one.placeholder.maxX == one.tools.minX - 8)
        #expect(one.strip == CGRect(x: 0, y: 48, width: 900, height: 18))
        #expect(surface.rows == .two)
        #expect(surface.glassContainer.frame == CGRect(x: 16, y: 0, width: 868, height: 105))
        #expect(surface.frame.height == 105 + 28 as CGFloat)
        #expect(surface.plusButton.frame.minY == 105 - 40 + 6 as CGFloat)
        #expect(surface.sendButton.frame == CGRect(x: 820, y: 105 - 40 + 6, width: 40, height: 28))
    }

    /// A reply puts the reply row into the glass and the placeholder says "Reply…"; its ✕ removes the row and keeps
    /// the text.
    @Test func replyRowFollowsTheReply() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture)
        surface.replyPreview = { _ in ComposerReplyPreview(sender: UserText("Ava Chen"), quote: "Can we settle the rail order?") }
        let event = try EventId("$target")

        // Act
        fixture.controller.beginReply(to: event, thread: .main)
        Self.lay(surface)
        let replying = (rows: surface.fillRows, lead: surface.placeholder.lead, shown: !surface.replyRow.isHidden, height: surface.glassContainer.frame.height)
        fixture.controller.textView.insertText("kept", replacementRange: NSRange(location: 0, length: 0))
        surface.replyRow.close.performClick(nil)
        Self.lay(surface)

        // Assert
        #expect(replying.rows == [.reply])
        #expect(replying.lead == "Reply…")
        #expect(replying.shown)
        #expect(replying.height == 6 + 44 + 8 + 21 + 11 + 40 as CGFloat)
        #expect(surface.fillRows.isEmpty)
        #expect(surface.replyRow.isHidden)
        #expect(fixture.controller.textView.string == "kept")
    }

    /// Text in the key window tints Send and shows the Return hint; an empty field leaves both off.
    @Test func sendAndHintFollowTheText() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture)
        let emptyTinted = surface.sendButton.isTinted
        let emptyHintHidden = surface.returnHint.isHidden

        // Act
        fixture.controller.textView.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
        Self.lay(surface)

        // Assert
        #expect(!emptyTinted)
        #expect(emptyHintHidden)
        #expect(surface.sendButton.isTinted)
        #expect(!surface.returnHint.isHidden)
        #expect(ComposerPlaceholderTests.plain(surface.returnHint.stringValue) == "Return to send · Shift-Return for a new line")
    }

    /// A bar in the composer's place takes the glass at its own height and hides every part of the composer and the
    /// strip; taking it away brings the composer back.
    @Test func replacementBarTakesTheComposersGlass() {
        // Arrange
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture)
        let bar = FixedBar(height: 64)

        // Act
        surface.showReplacement(bar)
        Self.lay(surface)
        let replaced = (glass: surface.glassContainer.frame.height, bar: bar.frame, send: surface.sendButton.isHidden, strip: surface.strip.isHidden)
        surface.showReplacement(nil)
        Self.lay(surface)

        // Assert
        #expect(replaced.glass == 64)
        #expect(replaced.bar == CGRect(x: 0, y: 0, width: 868, height: 64))
        #expect(replaced.send && replaced.strip)
        #expect(surface.glass.contentView?.subviews.contains { $0 === bar } == false)
        #expect(!surface.sendButton.isHidden && !surface.strip.isHidden)
        #expect(surface.glassContainer.frame.height == 44)
    }
}

/// A bar of a fixed height.
@MainActor
final class FixedBar: NSView, ComposerReplacementBar {
    /// The bar's height.
    let height: CGFloat

    /// A bar `height` tall.
    init(height: CGFloat) {
        self.height = height
        super.init(frame: .zero)
    }

    /// Bars are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The fixed height.
    func barHeight(forWidth width: CGFloat) -> CGFloat {
        height
    }
}
