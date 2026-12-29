import AppKit
import FabricComponents
import FabricCore
import FabricUI
import Testing
import FabricTestScratchTesting
import FabricTestTime

/// The message box's layout rules (DESIGN.md 3.11.2), Slack's numbers measured from its composer at 1x: how tall the
/// box is, where the tools stand, how it grows and where it stops.
struct ComposerLayoutTests {
    /// Slack's box is 84.5 pt with one line and no bar (`composer/039`) and 122.5 pt with the formatting bar
    /// (`composer/018`); each further line adds 22.5 pt, the line Slack's message input sets its 15 pt text on (the
    /// reference Slack, 2026-12-05); a context band stacks on top of the bar.
    @Test func composerHeightsAreSlacks() {
        let card: CGFloat = 900

        let bare = ComposerLayout.glassHeight(lines: 1, fillRows: [], chipRows: 0, cardHeight: card)
        let formatting = ComposerLayout.glassHeight(lines: 1, fillRows: [.formatting], chipRows: 0, cardHeight: card)
        let fourLines = ComposerLayout.glassHeight(lines: 4, fillRows: [.formatting], chipRows: 0, cardHeight: card)
        let replying = ComposerLayout.glassHeight(lines: 1, fillRows: [.reply, .formatting], chipRows: 0, cardHeight: card)
        let chips = ComposerLayout.glassHeight(lines: 1, fillRows: [], chipRows: 1, cardHeight: card)

        #expect(bare == ComposerHeight(glass: 84.5, visibleLines: 1))
        #expect(formatting == ComposerHeight(glass: 122.5, visibleLines: 1))
        #expect(fourLines == ComposerHeight(glass: 122.5 + 3 * 22.5, visibleLines: 4))
        #expect(replying.glass == 48 + 122.5 as CGFloat)
        #expect(chips.glass == 9 + 22.5 + 16 + 62 + 9 + 44 as CGFloat)
        #expect(ComposerLayout.textTop(under: []) == 9)
        #expect(ComposerLayout.textTop(under: [.formatting]) == 47)
    }

    /// The formatting bar's cells keep their pitch and the rules between groups, Bold 5 pt in as Slack's.
    @MainActor
    @Test func formattingCellsKeepTheirPitchAndGroups() {
        let items = ComposerFormattingRow.items.count

        let bar = ComposerLayout.cells(
            count: items, groupStarts: ComposerFormattingRow.groupStarts, leading: ComposerLayout.formattingLeading, ruleGap: ComposerLayout.formattingRuleGap)

        #expect(bar.cells == [5, 37, 69, 101, 142, 174, 206, 247, 279, 311, 343])
        #expect(bar.rules == [135, 240])
        #expect(ComposerFormattingRow.items == [.bold, .italic, .underline, .strikethrough, .link, .numberedList, .bulletedList, .quote, .inlineCode, .codeBlock, .divider])
        #expect(ComposerLayout.sendLeading(glassWidth: 860) == 821)
    }

    /// Text pasted to 40 lines stops growing at 40 percent of the card and shows fewer lines than it holds; with the
    /// reply, formatting and notice bands in a short card three full text lines still show, past the cap (A117).
    @Test func composerGrowsThenScrollsAtItsCap() {
        let tall: CGFloat = 822
        let short: CGFloat = 402
        let rows: [ComposerFillRow] = [.notice(lines: 1), .reply, .formatting]

        let pasted = ComposerLayout.glassHeight(lines: 40, fillRows: [], chipRows: 0, cardHeight: tall)
        let pastedShort = ComposerLayout.glassHeight(lines: 40, fillRows: [], chipRows: 0, cardHeight: short)
        let crowded = ComposerLayout.glassHeight(lines: 5, fillRows: rows, chipRows: 0, cardHeight: short)

        #expect(pasted.glass <= tall * 0.4 && pasted.visibleLines < 40 && pasted.visibleLines > 4)
        #expect(pastedShort.glass <= short * 0.4 && pastedShort.visibleLines < pasted.visibleLines)
        #expect(crowded.visibleLines == 3)
        #expect(crowded.glass == 36 + 48 + 39 + 8 + 3 * 22.5 + 9 + 44 as CGFloat)
    }

    /// A117: in the minimum window, where the 40 percent cap leaves less than one line beside the formatting bar, a
    /// fourteen-line draft still shows three lines, and a two-line draft shows both.
    @Test func longDraftShowsThreeLinesInTheMinimumWindow() {
        let card: CGFloat = 300

        let long = ComposerLayout.glassHeight(lines: 14, fillRows: [.formatting], chipRows: 0, cardHeight: card)
        let short = ComposerLayout.glassHeight(lines: 2, fillRows: [.formatting], chipRows: 0, cardHeight: card)

        #expect(long == ComposerHeight(glass: 122.5 + 2 * 22.5, visibleLines: 3))
        #expect(short == ComposerHeight(glass: 122.5 + 22.5, visibleLines: 2))
    }

    /// A118: fourteen lines laid out at the editor's 20.5 pt pitch show as many whole lines as the cap allows (six in
    /// the 140 pt a 600 pt card leaves beside the bar), and the text area ends at the last shown line's bottom, never
    /// inside the next line; at the minimum window three show.
    @Test func longDraftShowsWholeLinesOnly() {
        let bottoms = (1...14).map { CGFloat($0) * 20.5 }
        let fixed = ComposerLayout.glassHeight(lines: 1, fillRows: [.formatting], chipRows: 0, cardHeight: 900).glass - 22.5

        let tall = ComposerLayout.glassHeight(lineBottoms: bottoms, fillRows: [.formatting], chipRows: 0, cardHeight: 600)
        let minimum = ComposerLayout.glassHeight(lineBottoms: bottoms, fillRows: [.formatting], chipRows: 0, cardHeight: 300)
        let one = ComposerLayout.glassHeight(lineBottoms: [20.5], fillRows: [.formatting], chipRows: 0, cardHeight: 600)

        #expect(tall.visibleLines == 6 && tall.glass - fixed == 6 * 20.5)
        #expect(minimum.visibleLines == 3 && minimum.glass - fixed == 3 * 20.5)
        #expect(one == ComposerHeight(glass: 122.5, visibleLines: 1))
    }

    /// A fractional extra line leaves the first visible line cut off at the end of a pasted draft.
    @Test func aWindowLimitBetweenLinesStillLeavesWholeLines() {
        let bottoms = (1...40).map { CGFloat($0) * 20.5 }
        let fixed = ComposerLayout.glassHeight(lines: 1, fillRows: [.formatting], chipRows: 0, cardHeight: 900).glass - ComposerLayout.lineHeight
        let room = ComposerLayout.textRoom(windowHeight: 800)

        let long = ComposerLayout.glassHeight(lineBottoms: bottoms, fillRows: [.formatting], chipRows: 0, cardHeight: 600, windowHeight: 800)
        let short = ComposerLayout.glassHeight(lineBottoms: Array(bottoms.prefix(3)), fillRows: [.formatting], chipRows: 0, cardHeight: 600, windowHeight: 800)

        #expect(long.glass - fixed == CGFloat(long.visibleLines) * 20.5)
        #expect(long.glass - fixed <= room && long.glass - fixed + 20.5 > room)
        #expect(short.glass - fixed == 3 * 20.5)
    }

    /// Large text keeps a full editable line without forcing three large lines into a short viewport.
    @Test func largeDraftKeepsRoomForTheTranscript() {
        let lines: [CGFloat] = [56, 112, 168, 224]

        let layout = ComposerLayout.glassHeight(
            lineBottoms: lines, fillRows: [.formatting], chipRows: 0, cardHeight: 320, bodyLineHeight: 56)

        #expect(layout.visibleLines == 1)
    }

    /// Three chips wrap into the band's rows by width; ten chips need more rows than the band shows, so the band
    /// shows two rows and scrolls.
    @Test func attachmentChipsWrapThenScroll() {
        let file = ComposerChipContent(name: "spec.pdf", detail: "PDF · 2.4 MB", isVisual: false)
        let image = ComposerChipContent(name: "photo.png", detail: "", isVisual: true)

        let three = ComposerChipContent.rows(of: [file, file, image], width: 500)
        let ten = ComposerChipContent.rows(of: Array(repeating: file, count: 10), width: 500)
        let band = ComposerLayout.chipBandHeight(chipRows: ten)

        #expect(three == 2)
        #expect(ten == 5)
        let twoRows = ComposerLayout.chipBandHeight(chipRows: three)
        #expect(twoRows == CGFloat(62 + 12 + 62))
        #expect(band > twoRows && band < twoRows + 62, "The clipped queue includes its review control")
        #expect(band == ComposerLayout.chipBandHeight(chipRows: ten + 1))
    }
}

/// Where the autocomplete panel sits (DESIGN.md 3.11.9).
struct SuggestionPlacementTests {
    /// For a trigger at the start, the middle and the end of a long line, in the conversation's composer and the
    /// thread's narrow one, the panel's bottom edge is on the glass's drawn edge, it stays inside the composer's width, and
    /// it is never wider than the composer.
    @Test func autocompletePanelNeverCoversComposer() {
        let composers = [CGRect(x: 300, y: 100, width: 868, height: 44), CGRect(x: 1100, y: 100, width: 288, height: 84)]

        for composer in composers {
            for caretX in [composer.minX + 46, composer.midX, composer.maxX - 60] {
                let caret = CGRect(x: caretX, y: composer.minY + 12, width: 1, height: 21)
                let people = SuggestionPlacement(caret: caret, composer: composer, rows: 12, commands: false).frame
                let commands = SuggestionPlacement(caret: caret, composer: composer, rows: 3, commands: true).frame

                for frame in [people, commands] {
                    #expect(frame.map { $0.minY >= composer.maxY + SuggestionPlacement.gap } == true, "\(composer) \(caretX)")
                    #expect(frame.map { $0.minX >= composer.minX && $0.maxX <= composer.maxX } == true, "\(composer) \(caretX)")
                }
                #expect(people?.height == SuggestionPlacement.maximumListHeight)
                #expect(people?.width == min(SuggestionPlacement.width, composer.width))
                #expect(commands?.width == min(SuggestionPlacement.commandWidth, composer.width))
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
        let encrypted = ComposerSubject(name: "design-review", glyph: .privateRoom, notEncrypted: false)
        let open = ComposerSubject(name: "glass-experiments", glyph: .number, notEncrypted: true)
        let person = ComposerSubject(name: "Ava Chen", glyph: nil, notEncrypted: false)

        let message = ComposerPlaceholder(subject: encrypted, purpose: .message)
        let openMessage = ComposerPlaceholder(subject: open, purpose: .message)
        let reply = ComposerPlaceholder(subject: open, purpose: .reply)
        let threadReply = ComposerPlaceholder(subject: encrypted, purpose: .threadReply)
        let caption = ComposerPlaceholder(subject: open, purpose: .caption)
        let direct = ComposerPlaceholder(subject: person, purpose: .message)

        #expect(message == ComposerPlaceholder(lead: "Message", glyph: .privateRoom, name: "design-review", suffix: nil))
        #expect(openMessage == ComposerPlaceholder(lead: "Message", glyph: .number, name: "glass-experiments", suffix: "(not encrypted)"))
        #expect(reply == ComposerPlaceholder(lead: "Reply…", glyph: nil, name: nil, suffix: "(not encrypted)"))
        #expect(threadReply == ComposerPlaceholder(lead: "Reply to thread…", glyph: nil, name: nil, suffix: nil))
        #expect(caption == ComposerPlaceholder(lead: "Add a caption", glyph: nil, name: nil, suffix: "(not encrypted)"))
        #expect(direct == ComposerPlaceholder(lead: "Message", glyph: nil, name: "Ava Chen", suffix: nil))
        #expect(Self.plain(openMessage.spoken) == "Message glass-experiments, not encrypted")
        #expect(Self.plain(message.spoken) == "Message design-review")
    }

    /// A conversation not named yet (its facts are being read and the list does not show it) gets "Message" alone: no
    /// glyph before a name that is not there.
    @Test func anUnnamedConversationGetsTheLeadAlone() {
        let unnamed = ComposerSubject(name: "", glyph: .number, notEncrypted: false)

        let message = ComposerPlaceholder(subject: unnamed, purpose: .message)

        #expect(message == ComposerPlaceholder(lead: "Message", glyph: nil, name: nil, suffix: nil))
    }

    /// The glyph is the room row's: `number` for a room anyone can join, `lock` for one people must be invited to,
    /// none for a person; the "Not encrypted" fact is the header's.
    @Test func placeholderGlyphMatchesTheRoomRow() {
        func header(_ kind: HeaderKind, notEncrypted: Bool) -> ConversationHeaderContent {
            ConversationHeaderContent(name: "Room", kind: kind, star: .off, notEncrypted: notEncrypted, members: nil, alerts: .absent, tabs: .all)
        }

        let open = ComposerSubject(header: header(.publicRoom, notEncrypted: true))
        let invited = ComposerSubject(header: header(.privateRoom, notEncrypted: false))
        let person = ComposerSubject(header: header(.person(.person("@ava:example.org")), notEncrypted: false))

        #expect(open == ComposerSubject(name: "Room", glyph: .number, notEncrypted: true))
        #expect(invited == ComposerSubject(name: "Room", glyph: .privateRoom, notEncrypted: false))
        #expect(person.glyph == nil)
    }

    /// A 64-character name in the narrowest thread card's box and in a 480 pt card: the name is cut at its end with "…" and
    /// "(not encrypted)" stays whole; when not one character fits, the glyph and the name go.
    @MainActor
    @Test func unencryptedSuffixNeverTruncates() {
        let name = String(repeating: "glass-experiments-", count: 4).prefix(64)
        let subject = ComposerSubject(name: String(name), glyph: .number, notEncrypted: true)
        let full = ComposerPlaceholder(subject: subject, purpose: .message)
        let measure: (ComposerPlaceholder) -> CGFloat = { ComposerSurfaceView.placeholderText($0).size().width }

        let thread = full.fitted(to: ComposerLayout.textWidth(glassWidth: 320 - 40), measure: measure)
        let card = full.fitted(to: ComposerLayout.textWidth(glassWidth: 480 - 40), measure: measure)
        let tiny = full.fitted(to: measure(ComposerPlaceholder(lead: "Message", glyph: nil, name: nil, suffix: "(not encrypted)")) + 2, measure: measure)

        for fitted in [thread, card] {
            #expect(fitted.suffix == "(not encrypted)")
            #expect(fitted.lead == "Message")
            #expect(fitted.name?.hasSuffix("…") == true)
            #expect(fitted.glyph == .number)
        }
        #expect(measure(thread) <= ComposerLayout.textWidth(glassWidth: 320 - 40))
        #expect(tiny == ComposerPlaceholder(lead: "Message", glyph: nil, name: nil, suffix: "(not encrypted)"))
    }

    /// Opening the conversation already shown again binds a new composer to the surface with the same subject, purpose
    /// and width: the new text view is still named for VoiceOver by the placeholder (3.11.12), as the first one was.
    @MainActor
    @Test func newComposerForTheSameConversationIsNamed() {
        let first = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(first)
        let second = ComposerControllerFixture()

        surface.bind(second.controller)
        surface.show(subject: ComposerSubject(name: "design-review", glyph: .privateRoom, notEncrypted: false))
        ComposerSurfaceTests.lay(surface)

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
        func sends(_ text: String, chips: Int = 0, tooLarge: Int = 0, editing: Bool = false, key: Bool = true) -> Bool {
            ComposerSendability(text: text, chips: chips, tooLargeChips: tooLarge, editing: editing, windowIsKey: key).sends
        }

        let cases = [
            sends(""), sends("  \n "), sends("hi"), sends("", chips: 1), sends("", chips: 1, tooLarge: 1), sends("hi", chips: 1, tooLarge: 1),
            sends("hi", editing: true), sends("hi", key: false),
        ]

        #expect(cases == [false, false, true, true, false, false, false, false])
    }

    /// For both Return settings the hint names the key Return doesn't take, as Slack writes it: "Shift + Return to add a
    /// new line" while Return sends, "Shift + Return to send" while Return breaks the line; the key rules do exactly that
    /// with the key it names, and the name is the bold run.
    @Test func returnHintMatchesKeyHandling() {
        let keys: [String: ComposerKey] = ["Return": .returnKey(.plain), "Shift + Return": .returnKey(.shift)]
        let cases: [(setting: ReturnKeySetting, text: String, action: ComposerKeyAction)] = [
            (.returnSends, "Shift + Return to add a new line", .insertNewline), (.returnInsertsNewline, "Shift + Return to send", .send),
        ]

        for (setting, text, action) in cases {
            let hint = ReturnHint(setting: setting)
            let context = ComposerKeyContext(composition: .committed, content: .hasText, popup: .hidden, returnSetting: setting, caretLine: .ordinary, reply: .none)
            let named = keys[hint.shownKey].map { ComposerKeyRules.action(for: $0, in: context) }
            let send = keys[hint.sendKey].map { ComposerKeyRules.action(for: $0, in: context) }

            #expect(ComposerPlaceholderTests.plain(hint.text) == text, "\(setting)")
            #expect(named == action, "\(setting)")
            #expect(send == .send, "\(setting)")
            #expect(hint.keyRanges.map { (hint.text as NSString).substring(with: $0) } == [hint.shownKey])
        }
    }
}

/// The composer's surface in a card (DESIGN.md 3.11.1 to 3.11.3, 3.11.8): one glass shape, its geometry and its rows.
@MainActor
struct ComposerSurfaceTests {
    /// A surface showing `fixture`'s composer across a card `width` wide and 700 pt tall, laid out, with its own formatting
    /// bar choice: shown, as Slack starts, unless `formatting` is false.
    static func surface(_ fixture: ComposerControllerFixture, width: CGFloat = 900, formatting: Bool = true) -> ComposerSurfaceView {
        let surface = ComposerSurfaceView(formatting: ComposerFormattingPreference(shown: formatting))
        surface.frame = CGRect(x: 0, y: 0, width: width, height: 100)
        surface.bind(fixture.controller)
        surface.show(subject: ComposerSubject(name: "design-review", glyph: .privateRoom, notEncrypted: false))
        lay(surface)
        return surface
    }

    /// Sizes `surface` for a 700 pt card and lays it out.
    static func lay(_ surface: ComposerSurfaceView) {
        surface.frame.size.height = surface.accessoryHeight(cardHeight: 700)
        surface.needsLayout = true
        surface.layoutSubtreeIfNeeded()
    }

    /// A page of threads has many reply boxes. Layout and shortcut validation should only build controls in use.
    @Test func aPlainMessageBoxDefersItsFormattingAndPollEditors() throws {
        func optionalRows(_ view: NSView) -> [NSView] {
            if view is ComposerFormattingRow || view is ComposerPollEditorRow { return [view] }
            return view.subviews.flatMap { optionalRows($0) }
        }

        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture, formatting: false)
        let resting = ComposerSurfaceView(formatting: surface.formatting)

        resting.resting = .threadReply
        Self.lay(resting)

        #expect(surface.action(for: .moreFormatting) == nil)
        #expect(optionalRows(surface).isEmpty)
        #expect(optionalRows(resting).isEmpty)

        surface.setFormattingShown(true)
        Self.lay(surface)
        Self.lay(resting)
        for box in [surface, resting] {
            let rows = optionalRows(box)
            #expect(rows.count == 1)
            let row = try #require(rows.first as? ComposerFormattingRow)
            #expect(!row.isHiddenOrHasHiddenAncestor)
        }
    }

    @Test func selectingAPhraseOffersLocalToolsWithoutChangingTheSavedChoice() async {
        let fixture = ComposerControllerFixture()
        let window = ComposerSurfaceBehaviourTests.window()
        defer { window.close() }
        fixture.controller.window = window
        let surface = Self.surface(fixture, formatting: false)
        window.contentView?.addSubview(surface)
        let view = fixture.controller.textView
        #expect(window.makeFirstResponder(view))
        fixture.type("Meet on the terrace.")
        view.setSelectedRange(NSRange(location: 5, length: 14))
        await fixture.time.advance(by: .milliseconds(100))
        Self.lay(surface)
        #expect(surface.formattingRow.isHidden)
        await fixture.time.advance(by: .milliseconds(60))
        Self.lay(surface)
        #expect(!surface.formattingRow.isHidden)
        view.toggleComposerItalic(nil)
        Self.lay(surface)
        #expect(!surface.formattingRow.isHidden)
        #expect(view.selectedRange() == NSRange(location: 5, length: 14))
        surface.formattingButton.performClick(nil)
        Self.lay(surface)
        #expect(surface.formattingRow.isHidden)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.setSelectedRange(NSRange(location: 0, length: 4))
        await fixture.time.advance(by: .milliseconds(160))
        Self.lay(surface)
        #expect(!surface.formattingRow.isHidden)
        view.selectAll(nil)
        Self.lay(surface)
        #expect(surface.formattingRow.isHidden)
    }

    /// The reveal leaves both the editor and the prefix where they are.
    @Test func inlineFormattingKeepsTheComposerStill() {
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture, formatting: false)
        let initial = surface.glassContainer.frame
        let prefix = [surface.plusButton, surface.emojiButton, surface.mentionButton, surface.draftsButton]
        let positions = prefix.map { $0.frame.midX }
        #expect(!surface.mentionButton.isHidden)
        #expect(zip(prefix, prefix.dropFirst()).allSatisfy { $0.frame.maxX <= $1.frame.minX })
        #expect(surface.formattingRow.isHidden)
        let toggle = surface.formattingButton.frame
        surface.formattingButton.pointerHoverChanged(true)
        #expect(surface.formattingButton.frame == toggle)
        surface.setFormattingShown(true)
        Self.lay(surface)
        #expect(surface.glassContainer.frame == initial)
        #expect(prefix.map { $0.frame.midX } == positions)
        #expect(surface.formattingRow.frame.width == 414)
        #expect(surface.formattingButton.frame == toggle)
        #expect(surface.formattingButton.isUnderlined)
        #expect(surface.formattingRow.frame.minX > toggle.maxX)
        #expect(!surface.formattingRow.isHidden)
        #expect(surface.formattingRow.frame.maxX < surface.sendButton.frame.minX)
        surface.formattingButton.performClick(nil)
        Self.lay(surface)
        #expect(surface.formattingRow.isHidden && surface.formattingButton.frame == toggle)
        #expect(!surface.formattingButton.isUnderlined)
    }

    /// Starting a quote and typing its first character keep the composer and transcript in place.
    @Test(arguments: [true, false])
    func typingIntoAnEmptyQuoteKeepsItsHeight(formatting: Bool) throws {
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture, formatting: formatting)
        let view = fixture.controller.textView
        let height = surface.frame.height
        view.toggleComposerQuote(nil)
        Self.lay(surface)
        let bar = try #require(view.currentMarks().first { $0.kind == .quoteBar })
        #expect(surface.frame.height == height)

        for text in ["w", "hen"] {
            fixture.type(text)
            Self.lay(surface)
            let typed = try #require(view.currentMarks().first { $0.kind == .quoteBar })
            #expect(typed.rect == bar.rect)
            #expect(surface.frame.height == height)
        }
        fixture.type("\n")
        Self.lay(surface)
        #expect(surface.frame.height > height)
    }

    /// B-121, B-112: the gray Send of an empty draft keeps the arrow and its rest face under the pointer; once the draft
    /// can be sent, Send shows the hand and its green darkens a step on hover and two while the cell is held down, as a
    /// real press of this momentary-change button holds it.
    @Test func sendReactsToThePointerOnlyWhenItCanSend() throws {
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture)
        let send = surface.sendButton
        let frame = send.convert(send.bounds, to: nil)
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        send.pointerHoverChanged(true)
        let idle = (hand: send.pointerHand.shape(at: middle), face: Self.sendFace(send))
        send.pointerHoverChanged(false)

        fixture.controller.textView.insertText("ready", replacementRange: NSRange(location: 0, length: 0))
        Self.lay(surface)
        let resting = Self.sendFace(send)
        send.pointerHoverChanged(true)
        let ready = (hand: send.pointerHand.shape(at: middle), face: Self.sendFace(send))
        send.isHighlighted = true
        let held = Self.sendFace(send)
        send.cell?.isHighlighted = false
        let draggedOff = Self.sendFace(send)
        send.isHighlighted = false
        let released = Self.sendFace(send)

        #expect(send.trackingAreas.contains { $0.owner === send.pointerHover }, "the real pointer has no route to Send's hover face")
        #expect(idle.hand == .arrow && idle.face == nil)
        #expect(send.isTinted && resting == .rest)
        #expect(ready.hand == .pointingHand && ready.face == .hovered)
        #expect(held == .pressed && draggedOff == .hovered && released == .hovered, "\(String(describing: held)) \(String(describing: draggedOff)) \(String(describing: released))")
    }

    /// The green state Send draws, or nil while it draws no fill.
    static func sendFace(_ send: ComposerSendButton) -> ContentButtonState? {
        let drawn =
            send.layer?.sublayers?.compactMap { $0 as? CAShapeLayer }.first { !$0.isHidden && $0.fillColor != nil && !($0 is ComponentInsideEdgeLayer) && !($0 is ComponentFocusHaloLayer) }?.fillColor
            ?? send.layer?.backgroundColor
        let appearance = DesignAppearance(send.effectiveAppearance)
        return ContentButtonState.allCases.first { ComposerSendButton.fill(in: $0, appearance: appearance).cgColor == drawn }
    }

    /// A surface resting for a thread reply, with no composer bound, draws the box as an empty, unfocused thread box
    /// draws it, as Slack's Threads view shows every card's message input before one is clicked: the same glass, the
    /// formatting bar greyed while Aa is on, "Reply to thread…" where typed text starts, Aa underlined, the tools and
    /// an untinted Send, at the height the resting height names; with the bar hidden, the bar goes from both.
    @Test(arguments: [true, false])
    func aRestingBoxIsTheEmptyThreadBox(formatting: Bool) throws {
        let bound = Self.surface(ComposerControllerFixture(timeline: .thread(root: try EventId("$root:example.org"))), formatting: formatting)
        let resting = ComposerSurfaceView(formatting: ComposerFormattingPreference(shown: formatting))
        resting.frame = CGRect(x: 0, y: 0, width: 900, height: 100)

        resting.resting = .threadReply
        Self.lay(resting)
        let parts = { (surface: ComposerSurfaceView) in
            [surface.glassContainer.frame, surface.formattingRow.frame, surface.placeholderField.frame, surface.plusButton.frame,
             surface.formattingButton.frame, surface.mentionButton.frame, surface.draftsButton.frame, surface.sendButton.frame]
        }

        #expect(parts(resting) == parts(bound))
        #expect(resting.frame.height == bound.frame.height)
        #expect(resting.glassContainer.frame.height == resting.restingGlassHeight)
        #expect(resting.placeholder == ComposerPlaceholder(lead: "Reply to thread…", glyph: nil, name: nil, suffix: nil))
        #expect(resting.placeholder == bound.placeholder)
        #expect(resting.formattingRow.isHidden == !formatting && bound.formattingRow.isHidden == !formatting)
        #expect(resting.formattingShown == formatting)
        #expect(!resting.sendButton.isTinted && !bound.sendButton.isTinted)
    }

    /// A reply puts the reply row into the glass and the placeholder says "Reply…"; its ✕ removes the row and keeps
    /// the text.
    @Test func replyRowFollowsTheReply() throws {
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture, formatting: false)
        surface.replyPreview = { _ in ComposerReplyPreview(sender: UserText("Ava Chen"), quote: "Can we settle the rail order?") }
        let event = try EventId("$target")

        fixture.controller.beginReply(to: event, thread: .main)
        Self.lay(surface)
        let replying = (rows: surface.fillRows, lead: surface.placeholder.lead, shown: !surface.replyRow.isHidden, height: surface.glassContainer.frame.height)
        fixture.controller.textView.insertText("kept", replacementRange: NSRange(location: 0, length: 0))
        surface.replyRow.close.performClick(nil)
        Self.lay(surface)

        #expect(replying.rows == [.reply])
        #expect(replying.lead == "Reply…")
        #expect(replying.shown)
        #expect(replying.height == 48 + 8 + 22.5 + 9 + 44 as CGFloat)
        #expect(surface.fillRows.isEmpty)
        #expect(surface.replyRow.isHidden)
        #expect(fixture.controller.textView.string == "kept")
    }

    /// Text in the key window tints Send and shows the Return hint; an empty field leaves both off.
    @Test func sendAndHintFollowTheText() {
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture)
        let emptyTinted = surface.sendButton.isTinted
        let emptyHintHidden = surface.returnHint.isHidden

        fixture.controller.textView.insertText("hello", replacementRange: NSRange(location: 0, length: 0))
        Self.lay(surface)

        #expect(!emptyTinted)
        #expect(emptyHintHidden)
        #expect(surface.sendButton.isTinted)
        #expect(!surface.returnHint.isHidden)
        #expect(ComposerPlaceholderTests.plain(surface.returnHint.stringValue) == "Shift + Return to add a new line")
    }

    /// Offer Down only where it can start a paragraph outside this block.
    @Test(arguments: [">quoted", "```print(n)"])
    func blockExitFollowsTheCaret(_ text: String) {
        let fixture = ComposerControllerFixture()
        let field = fixture.controller.textView
        field.returnSetting = .returnInsertsNewline
        let surface = Self.surface(fixture, width: 320)
        fixture.type(text)
        Self.lay(surface)
        let end = field.selectedRange()
        let hint = surface.returnHint.stringValue
        #expect(hint.contains("↓") && hint.contains("to send"))
        #expect(!surface.returnHint.isHidden && surface.returnHint.frame.minX >= 0)
        #expect(field.accessibilityHelp() == hint)

        field.setSelectedRange(NSRange(location: end.location - 1, length: 0))
        #expect(!surface.returnHint.stringValue.contains("↓"))
        field.setSelectedRange(end)
        #expect(surface.returnHint.stringValue == hint)
        field.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(!surface.returnHint.stringValue.contains("↓"))
    }

    /// A bar in the composer's place takes the glass at its own height and hides every part of the composer and the
    /// strip; taking it away brings the composer back.
    @Test func replacementBarTakesTheComposersGlass() {
        let fixture = ComposerControllerFixture()
        let surface = Self.surface(fixture, formatting: false)
        let bar = FixedBar(height: 64)

        surface.showReplacement(bar)
        Self.lay(surface)
        let replaced = (glass: surface.glassContainer.frame.height, bar: bar.frame, send: surface.sendButton.isHidden, strip: surface.strip.isHidden)
        surface.showReplacement(nil)
        Self.lay(surface)

        #expect(replaced.glass == 64)
        #expect(replaced.bar == CGRect(x: 0, y: 0, width: 860, height: 64))
        #expect(replaced.send && replaced.strip)
        #expect(surface.glass.contentView?.subviews.contains { $0 === bar } == false)
        #expect(!surface.sendButton.isHidden && !surface.strip.isHidden)
        #expect(surface.glassContainer.frame.height == 84.5)
    }
}

/// A bar of a fixed height.
@MainActor
final class FixedBar: ProgrammaticView, ComposerReplacementBar {
    let height: CGFloat

    /// A bar `height` tall.
    init(height: CGFloat) {
        self.height = height
        super.init(frame: .zero)
    }

    func barHeight(forWidth width: CGFloat) -> CGFloat {
        height
    }
}
