import AppKit
import FabricCore
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import FabricTextLayout
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// The transcript's parts measured against Slack's own captures (`messages/008`, `010`, `012`, `013`, `030`,
/// `threads/017`, the 2026 gallery's channel with its thread open): the date divider and its sticky pill, the New line,
/// the quiet system row and the tombstone, the open thread root's highlight, the Add Reaction pill at rest and the
/// replies bar's last reply.
@MainActor
struct SlackTranscriptTests {
    /// The width the rows are drawn at.
    static let width: CGFloat = 900

    /// The divider's hairline runs 20 pt from the top of its 41 pt band, and its pill is 24 pt tall with its middle on
    /// the hairline, centred across the card, the day 15 pt in from its leading edge and the chevron 10 pt from its
    /// trailing one.
    @Test func dateDividerIsSlacksPillOnItsHairline() throws {
        // Arrange
        let divider = TimelineItem(id: .readMarker, content: .daySeparator(DaySeparatorItem(day: try DayStamp(year: 2026, month: 10, day: 27), text: "Tuesday")))

        // Act
        let drawing = TimelineRowLines.drawing(
            for: divider, width: Self.width, height: TimelineRowMetrics.daySeparatorHeight, context: TranscriptRowTests.context(), reveal: .resting)

        // Assert
        #expect(TimelineRowMetrics.daySeparatorHeight == 41)
        let rule = try #require(drawing.marks.first)
        #expect(rule.frame == NSRect(x: 0, y: 20, width: Self.width, height: 1))
        let pill = try #require(drawing.marks.first { if case .raised = $0.shape { true } else { false } })
        #expect(pill.frame.height == 24 && pill.frame.midY == 20.5)
        #expect(abs(pill.frame.midX - Self.width / 2) <= 0.5)
        let label = try #require(drawing.lines.first)
        #expect(label.style == .separator && label.frame.minX == pill.frame.minX + 15)
        let chevron = try #require(drawing.marks.last)
        #expect(chevron.frame.maxX == pill.frame.maxX - 10)
    }

    /// The floating date pill uses the same measured height as the pill drawn in the day divider.
    @Test func floatingDatePillMatchesTheInlineHeight() throws {
        // Arrange
        let label = "Tuesday"
        let middle = TimelineRowMetrics.dayRuleTop + 0.5
        let sticky = StickyDatePillView(frame: NSRect(x: 0, y: 0, width: Self.width, height: TimelineRowMetrics.daySeparatorHeight))

        // Act
        sticky.show(label, middle: middle)
        let drawing = try #require(sticky.subviews.first as? RowTextView)
        let floating = try #require(drawing.shownMarks.first)
        let inline = TimelineRowLines.datePill(label: label, centredIn: Self.width, on: middle)

        // Assert
        #expect(floating.frame.height == 24)
        #expect(floating.frame.height == inline.frame.height)
        #expect(MetricToken.dateDivider.numbers == [41, 24, 24])
    }

    /// The sticky pill shows only once the topmost day's divider row has scrolled above the top of the list, rests where
    /// the divider's own pill rests when its row is the first, and belongs to its day as Slack's does: the next day's
    /// divider pushes it up so its bottom never passes the day's last row, a day with 3 pt left in view shows 3 pt of
    /// pill, and it goes once the day has left the list. Its view clips it at the list's top, so a pushed pill slides
    /// under the header's edge instead of drawing over the header beside the next day's pill.
    @Test func stickyDatePillFollowsTheTopmostDay() {
        // Arrange
        let resting = TimelineRowMetrics.dayRuleTop + 0.5
        let half = TimelineRowMetrics.datePillHeight / 2
        let view = StickyDatePillView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 38))

        // Act
        let atTheTop = StickyDatePlacement.middle(separatorTop: 100, nextSeparatorTop: nil, visibleTop: 100)
        let below = StickyDatePlacement.middle(separatorTop: 140, nextSeparatorTop: nil, visibleTop: 100)
        let scrolledPast = StickyDatePlacement.middle(separatorTop: 99, nextSeparatorTop: 900, visibleTop: 100)
        let nextClose = StickyDatePlacement.middle(separatorTop: 0, nextSeparatorTop: 120, visibleTop: 100)
        let sliver = StickyDatePlacement.middle(separatorTop: 0, nextSeparatorTop: 103.5, visibleTop: 100)
        let pushedOut = StickyDatePlacement.middle(separatorTop: 0, nextSeparatorTop: 100, visibleTop: 100)

        // Assert
        #expect(atTheTop == nil)
        #expect(below == nil)
        #expect(scrolledPast == resting)
        #expect(nextClose == 20 - half)
        #expect(sliver.map { $0 + half } == 3.5)
        #expect(pushedOut == nil)
        #expect(view.clipsToBounds)
    }

    /// The unread bar takes the whole top strip while it shows, so a divider's pill appears only when it clears the bar.
    @Test func inlineDatePillClearsTheUnreadBarBeforeShowing() {
        // Arrange
        let viewportTop: CGFloat = 127
        let cover = UnreadSinceBar.cover(gap: NewMessagesCapsule.gapBelowHeader)
        let pillInset = TimelineRowMetrics.dayRuleTop + 0.5 - TimelineRowMetrics.datePillHeight / 2
        let clearTop = viewportTop + cover - pillInset

        // Act
        let onOpening = StickyDatePlacement.inlinePillClearsUnreadBar(separatorTop: 115.5, viewportTop: viewportTop, cover: cover)
        let stillCrossing = StickyDatePlacement.inlinePillClearsUnreadBar(separatorTop: clearTop - 0.5, viewportTop: viewportTop, cover: cover)
        let clear = StickyDatePlacement.inlinePillClearsUnreadBar(separatorTop: clearTop, viewportTop: viewportTop, cover: cover)

        // Assert
        #expect(!onOpening)
        #expect(!stillCrossing)
        #expect(clear)
    }

    /// The New line takes no room between two messages: its row is the rule's one point, the rule ends 6 pt before
    /// "New" at the trailing end, and the label's middle sits on the rule.
    @Test func newLineIsARuleOnTheBoundary() throws {
        // Arrange
        let marker = TimelineItem(id: .readMarker, content: .readMarker)

        // Act
        let drawing = TimelineRowLines.drawing(
            for: marker, width: Self.width, height: TimelineRowMetrics.readMarkerHeight, context: TranscriptRowTests.context(), reveal: .resting)

        // Assert
        #expect(TimelineRowMetrics.height(of: marker, textHeight: 0, textWidth: 600) == 1)
        let rule = try #require(drawing.marks.first)
        let label = try #require(drawing.lines.first)
        #expect(rule.frame.minY == 0 && rule.frame.height == 1)
        #expect(rule.frame.maxX == label.frame.minX - 6)
        #expect(label.frame.maxX == Self.width - TimelineRowMetrics.trailingInset)
        #expect(abs((label.frame.minY + (label.frame.height - 2) / 2) - 0.5) <= 0.5)
    }

    /// A system row is Slack's quiet 36 pt row with its sentence on a baseline 8 pt into a 20 pt line; a removed message
    /// is the tombstone, the trash tile at the avatar's place and Slack's "This message was deleted." beside it in the
    /// body's size, its capitals centred on the tile's height (not on the name row's line, at the tile's top: the owner's
    /// report), alone: no name and no time (`states/076`, `messages/020`); the thread card draws it the same way.
    @Test func systemRowsAndTheTombstoneAreSlacks() throws {
        // Arrange
        let header = try Self.header("$gone")
        let removed = TimelineItem(id: .item(.event(header.event)), content: .redacted(header))
        let cardContext = TimelineRowContext(
            backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"), thread: .thread(root: header.event))

        // Act
        let height = TimelineRowMetrics.height(of: removed, textHeight: 0, textWidth: 600)
        let drawing = TimelineRowLines.drawing(for: removed, width: Self.width, height: height, context: TranscriptRowTests.context(), reveal: .resting)
        let inCard = TimelineRowLines.drawing(for: removed, width: Self.width, height: height, context: cardContext, reveal: .resting)

        // Assert
        #expect(TimelineRowMetrics.compactHeight == 36)
        #expect(height == TimelineRowMetrics.avatarTop + TimelineRowMetrics.avatarSide + TimelineRowMetrics.runBottom)
        let tile = try #require(drawing.marks.first)
        #expect(tile.frame == NSRect(x: 20, y: 8, width: 36, height: 36))
        let sentence = try #require(drawing.lines.first)
        #expect(sentence.style == .tombstone && sentence.frame.minX == 64)
        #expect(sentence.text == "This message was deleted.")
        #expect(drawing.lines.map(\.text) == ["This message was deleted."])
        let font = RowLineStyle.tombstone.font
        let capitalsMiddle = sentence.frame.minY + font.ascender - font.capHeight / 2
        #expect(abs(capitalsMiddle - tile.frame.midY) < 0.25, "capitals' middle \(capitalsMiddle), tile's middle \(tile.frame.midY)")
        let cardTile = try #require(inCard.marks.first)
        let cardSentence = try #require(inCard.lines.first)
        #expect(cardTile.frame == tile.frame && cardSentence.frame == sentence.frame)
    }

    /// The root of the thread open beside the conversation takes Slack's highlight across the row with no bar, a root that
    /// mentions the account's user included; hovered, `rowHover` lies over it; once the thread closes the row draws no tint.
    @Test func openThreadRootTakesSlacksHighlight() throws {
        // Arrange
        let mentioned = try TranscriptRowTests.message(
            "$root", from: TranscriptRowTests.alice, at: 0, mentions: MentionsOfYou(pills: .naming(TranscriptRowTests.me), highlight: .highlighted))
        let plain = try TranscriptRowTests.message("$plain", from: TranscriptRowTests.alice, at: 0)
        func fills(_ item: TimelineItem, _ reveal: RowReveal, _ thread: ThreadOpening) -> [ColourRole] {
            TimelineRowLines.drawing(for: item, width: Self.width, height: 52, context: TranscriptRowTests.context(), reveal: reveal, thread: thread)
                .marks.compactMap(TranscriptRowTests.fill)
        }

        // Act
        let open = fills(mentioned, .resting, .openBeside)
        let hovered = fills(plain, .revealed, .openBeside)
        let closed = fills(plain, .resting, .closed)

        // Assert
        #expect(open == [.threadRootTint])
        #expect(hovered == [.threadRootTint, .rowHover])
        #expect(closed.isEmpty)
    }

    /// A folded run is Slack's quiet row in words (`messages/013`, `034`): who did what, one sentence per kind in the order
    /// the kinds first happen, naming one person, two, or the first and how many others; a joiner's invitation and the
    /// profile set on joining are part of the join. The row draws the first kind's glyph in the avatar column, the
    /// sentence in 13 pt at the text column and the run's first time 6 pt after it, on one baseline.
    @Test func foldedRunNamesWhoDidWhatWithItsTime() throws {
        // Arrange
        func change(_ user: String, _ name: String, _ kind: MembershipChangeKind) throws -> MembershipChange {
            MembershipChange(subject: try UserId("@\(user):fabric.test"), subjectName: UserText(name), kind: kind, reason: nil)
        }
        let profile = MembershipChangeKind.profileChanged(ProfileChange(name: .set(UserText("Ava C"), previous: nil), avatar: .unchanged))
        let one = CollapsedRun(changes: [try change("ava", "Ava", .invited), try change("ava", "Ava", .joined), try change("ava", "Ava", profile)], hiddenEvents: 0, time: "4:42 PM")
        let two = CollapsedRun(changes: [try change("ava", "Ava", .joined), try change("ben", "Ben", .joined)], hiddenEvents: 1, time: "4:42 PM")
        let many = CollapsedRun(
            changes: [try change("ava", "Ava", .joined), try change("ben", "Ben", .joined), try change("cy", "Cy", .left), try change("di", "Di", .joined),
                try change("ed", "Ed", .invited), try change("fa", "Fa", .invited), try change("gil", "Gil", profile)],
            hiddenEvents: 0, time: "4:42 PM")
        let leaves = CollapsedRun(changes: [try change("cy", "Cy", .left), try change("di", "Di", .declinedInvite)], hiddenEvents: 0, time: "4:42 PM")
        let row = TimelineItem(id: .readMarker, content: .collapsedRun(many))

        // Act
        let words = [one, two, many, leaves].map { TranscriptRowTests.withoutIsolates(RunSentence.text(of: $0)) }
        let drawing = TimelineRowLines.drawing(for: row, width: Self.width, height: TimelineRowMetrics.compactHeight, context: TranscriptRowTests.context(), reveal: .resting)
        let glyphs = [many, leaves].map { run in
            TimelineRowLines.drawing(
                for: TimelineItem(id: .readMarker, content: .collapsedRun(run)), width: Self.width, height: TimelineRowMetrics.compactHeight,
                context: TranscriptRowTests.context(), reveal: .resting
            ).marks.compactMap { mark -> SymbolName? in if case .symbol(let name, _, _, _) = mark.shape { name } else { nil } }
        }

        // Assert
        #expect(words[0] == "Ava joined.")
        #expect(words[1] == "Ava and Ben joined.")
        #expect(words[2] == "Ava and 2 others joined. Cy left. Ed and Fa were invited. Gil changed their profile.")
        #expect(words[3] == "Cy left. Di declined the invitation.")
        #expect(glyphs == [[.personBadgePlus], [.personBadgeMinus]])
        let sentence = try #require(drawing.lines.first { $0.style == .summary })
        let time = try #require(drawing.lines.first { $0.style == .secondary })
        #expect(TranscriptRowTests.withoutIsolates(sentence.text) == words[2])
        #expect(sentence.frame.minX == 64 && time.text == "4:42 PM" && abs(time.frame.minX - sentence.frame.maxX - 6) < 0.5)
        #expect(abs((sentence.frame.minY + sentence.style.font.ascender) - (time.frame.minY + time.style.font.ascender)) < 0.5)
    }

    /// A direct conversation's intro is Slack's (`owner/02`): beside the 100 pt avatar, 12 pt after it, the person's name
    /// in 18 pt Bold over the name again in the body's 15 pt, where Slack shows the display name ("The colleague" under
    /// "The colleague"), never their user ID; the block centred on the avatar (the title alone centred while the person
    /// or their name is unknown); the sentence's 22 pt line 14 pt under the avatar, wrapping under itself in a narrow
    /// column; then the encryption line and, 17 pt under it, the 36 pt View Profile button, whose press opens the
    /// person's profile as a pill of them does (pressed as VoiceOver does, through the button's cell, the element the row
    /// lists for it). The row's height holds every part and 40 pt under the button.
    @Test func directIntroIsSlacksWithItsViewProfileButton() throws {
        // Arrange
        let person = try UserId("@colleague:fabric.test")
        let room = try RoomId("!dm:fabric.test")
        let item = TimelineItem(id: .readMarker, content: .boundary(.roomStart))
        func state(_ person: UserId?, _ encryption: IntroEncryption = .encrypted, named: Bool = true) -> TranscriptIntroState {
            .known(
                TranscriptIntro(
                    room: room, title: .plain(UserText(named ? "The colleague" : "@colleague:fabric.test")), direct: true, encryption: encryption,
                    person: person, personName: person != nil && named ? UserText("The colleague") : nil))
        }
        func context(_ intro: TranscriptIntroState) -> TimelineRowContext {
            TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: TranscriptRowTests.locale, intro: intro)
        }
        func drawing(_ intro: TranscriptIntroState, width: CGFloat = Self.width) -> RowDrawing {
            TimelineRowLines.drawing(for: item, width: width, height: 300, context: context(intro), reveal: .resting)
        }
        let handler = RecordingRowHandler()
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 277))

        // Act
        let known = drawing(state(person))
        let unknown = drawing(state(nil, .unknown))
        let nameless = drawing(state(person, .unknown, named: false))
        let narrow = drawing(state(person), width: 360)
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: Self.width)
        let heights = [state(person), state(nil, .unknown)].map { TimelineRowLines.introHeight(of: $0, textWidth: textWidth, locale: TranscriptRowTests.locale) }
        let narrowHeight = TimelineRowLines.introHeight(of: state(person), textWidth: TimelineRowMetrics.textWidth(inTableOf: 360), locale: TranscriptRowTests.locale)
        row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 0, image: nil, context: context(state(person)), handler: handler))
        row.layoutSubtreeIfNeeded()
        let button = try #require(row.accessibilityChildren()?.compactMap { $0 as? NSButtonCell }.first { $0.accessibilityLabel() == L10n.timelineIntroViewProfile() })
        _ = button.accessibilityPerformPress()

        // Assert
        let title = try #require(known.lines.first { $0.style == .introPersonTitle })
        let subtitle = try #require(known.lines.first { $0.style == .notice })
        let titleFont = RowLineStyle.introPersonTitle.font
        let bodyFont = RowLineStyle.notice.font
        #expect(titleFont.pointSize == 18 && title.text == "The colleague" && title.frame.minX == 132)
        #expect(subtitle.text == "The colleague" && subtitle.frame.minX == 132)
        #expect(!known.lines.contains { $0.text.contains(person.rawValue) })
        let titleBaseline = title.frame.minY + titleFont.ascender
        let subtitleBaseline = subtitle.frame.minY + bodyFont.ascender
        #expect(abs(subtitleBaseline - titleBaseline - 23.5) < 0.01)
        #expect(abs((titleBaseline - titleFont.ascender + subtitleBaseline - bodyFont.descender) / 2 - 74) < 0.01)
        let lone = try #require(unknown.lines.first { $0.style == .introPersonTitle })
        #expect(abs(lone.frame.minY + (titleFont.ascender - titleFont.descender) / 2 - 74) < 0.01)
        #expect(!unknown.lines.contains { $0.style == .notice || $0.style == .introButton } && unknown.profileButton == nil)
        let alone = try #require(nameless.lines.first { $0.style == .introPersonTitle })
        #expect(alone.text == person.rawValue && abs(alone.frame.minY + (titleFont.ascender - titleFont.descender) / 2 - 74) < 0.01)
        #expect(!nameless.lines.contains { $0.style == .notice } && nameless.profileButton?.person == person)
        let sentence = known.lines.filter { $0.style == .introSentence || $0.style == .mention }
        #expect(abs(sentence[0].frame.minY + bodyFont.ascender - (138 + (22 - bodyFont.ascender + bodyFont.descender) / 2 + bodyFont.ascender)) < 0.01)
        let profile = try #require(known.profileButton)
        #expect(profile.person == person && profile.frame.height == 36 && profile.frame.minX == 20)
        #expect(abs(profile.frame.minY - (138 + 22 + 6 + 18 + 17)) < 0.01)
        let label = try #require(known.lines.first { $0.style == .introButton })
        #expect(label.text == L10n.timelineIntroViewProfile() && abs(label.frame.minX - profile.frame.minX - 13) < 0.01)
        #expect(known.marks.contains { $0.frame == profile.frame && $0.shape == .rounded(radius: 8, fill: nil, edge: .controlEdge) })
        #expect(abs(heights[0] - (profile.frame.maxY + 40)) < 0.01 && heights[1] == 138 + 22 + 40)
        let narrowLines = narrow.lines.filter { $0.style == .introSentence }
        let narrowWidth = TimelineRowMetrics.textWidth(inTableOf: 360) + 44
        #expect(Set(narrowLines.map(\.frame.minY)).count >= 3)
        #expect(narrowLines.allSatisfy { ($0.text as NSString).size(withAttributes: [.font: bodyFont]).width <= 20 + narrowWidth - $0.frame.minX + 0.5 })
        #expect(abs(narrowHeight - (heights[0] + CGFloat(Set(narrowLines.map(\.frame.minY)).count - 1) * 22)) < 0.01)
        #expect(handler.opened == [.mention(.user(person))])
    }

    /// The Add Reaction pill shows after a message's reactions at rest, as Slack's does, not only on hover; under no
    /// reactions, or where adding is refused, it hides.
    @Test func addReactionPillShowsAtRest() throws {
        // Arrange
        let reactions = [ReactionItem(key: "👍", count: 1, own: .none)]
        let allowed = ReactionGating(adding: .allowed, takingBack: .allowed)
        let refused = ReactionGating(adding: .denied, takingBack: .allowed)
        let atRest = ReactionPillsView()
        let none = ReactionPillsView()
        let denied = ReactionPillsView()

        // Act
        atRest.show(reactions, gating: allowed, hovering: false)
        none.show([], gating: allowed, hovering: true)
        denied.show(reactions, gating: refused, hovering: true)
        atRest.showAddPill(false)

        // Assert
        #expect(atRest.showsAddPill)
        #expect(!none.showsAddPill)
        #expect(!denied.showsAddPill)
    }

    /// The replies bar says "Last reply today at" and the time for a reply of today, and the reply's age before that:
    /// a day, days, a month, months, a year, years; while today is unknown, the day and the time.
    @Test func repliesBarSaysTheLastReplyAsSlackDoes() throws {
        // Arrange
        let today = try DayStamp(year: 2026, month: 11, day: 8)
        let days: [(Int, Int, Int)] = [(2026, 11, 8), (2026, 11, 7), (2026, 10, 27), (2026, 10, 1), (2026, 6, 1), (2025, 9, 1), (2023, 1, 1)]

        // Act
        let words = try days.map { year, month, day in
            RowInteractionsLayout.lastReplyText(
                RepliesSummary(repliers: [], day: "Oct 28", time: "9:46 AM", stamp: try DayStamp(year: year, month: month, day: day)), today: .known(today))
        }
        let unknown = RowInteractionsLayout.lastReplyText(
            RepliesSummary(repliers: [], day: "Oct 28", time: "9:46 AM", stamp: today), today: .unknown)

        // Assert
        #expect(
            words.map(TranscriptRowTests.withoutIsolates) == [
                "Last reply today at 9:46 AM", "1 day ago", "12 days ago", "1 month ago", "5 months ago", "1 year ago", "3 years ago",
            ])
        #expect(TranscriptRowTests.withoutIsolates(unknown) == "Last reply Oct 28 at 9:46 AM")
    }

    /// Lines that arrive after a row was configured without them take their own height in the row, so a row whose
    /// measured height was not known shows its body, not an empty line (the thread card's reply that drew no text).
    @Test func linesArrivingLaterTakeTheirHeight() throws {
        // Arrange
        let item = try TranscriptRowTests.message("$late", from: TranscriptRowTests.alice, at: 0)
        let text = TextLayoutEngine.preparedText(
            for: LayoutRequest(
                document: RichContent.document(plainBody: "Then the overflow menu takes the rest."), width: try LayoutWidth(points: 400), style: .standard,
                names: NoMentionNames(), details: .allCollapsed))
        let handler = QuietRowHandler()
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 52))
        row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 0, image: nil, context: TranscriptRowTests.context(), handler: handler))
        row.layoutSubtreeIfNeeded()

        // Act
        row.showPrepared(text)
        row.layoutSubtreeIfNeeded()

        // Assert
        #expect(text.size.height > 0)
        #expect(row.textView.frame.height >= CGFloat(text.size.height))
    }

    /// A room change is Slack's sender row (`messages/029`, `033`, `034`, the 2026 gallery's "joined #social."): the
    /// actor's 36 pt avatar at Slack's inset, the bold name and the time on the name row, and the change without its
    /// actor as the row's grey text, which wraps as a message's does; a one-line change is Slack's 52 pt. A run of
    /// membership changes still folds into one quiet row.
    @Test func roomChangeIsSlacksSenderRow() throws {
        // Arrange
        let header = try Self.header("$join")
        let join = TimelineItem(
            id: .item(.event(header.event)),
            content: .stateChange(
                StateChangeItem(
                    header: header,
                    change: .membership(MembershipChange(subject: TranscriptRowTests.alice, subjectName: UserText("Alice"), kind: .joined, reason: nil)))))
        let topic = TimelineItem(
            id: .item(.event(try EventId("$topic"))), content: .stateChange(StateChangeItem(header: try Self.header("$topic"), change: .topic(UserText("Launch week")))))
        let run = TimelineItem(id: .readMarker, content: .collapsedRun(CollapsedRun(changes: [], hiddenEvents: 2, time: "9:00 AM")))
        let layout = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .standard)
        let width = try LayoutWidth(points: Double(TimelineRowMetrics.textWidth(inTableOf: Self.width)))
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 52))
        let handler = QuietRowHandler()

        // Act
        let drawing = TimelineRowLines.drawing(for: join, width: Self.width, height: 52, context: TranscriptRowTests.context(), reveal: .resting)
        let joinText = layout.textRow(for: join, width: width)
        let topicText = layout.textRow(for: topic, width: width)
        row.configure(TimelineRowConfiguration(item: join, prepared: nil, textHeight: 22, image: nil, context: TranscriptRowTests.context(), handler: handler))
        row.layoutSubtreeIfNeeded()

        // Assert
        #expect(TimelineRowMetrics.kind(of: join) == .roomChange)
        #expect(TimelineRowMetrics.kind(of: run) == .compact)
        #expect(TimelineRowMetrics.height(of: join, textHeight: 22, textWidth: 600) == 52)
        #expect(TimelineRowMetrics.height(of: join, textHeight: 44, textWidth: 600) == 74)
        #expect(drawing.avatar?.user == TranscriptRowTests.alice.rawValue)
        #expect(drawing.avatar?.frame == NSRect(x: 20, y: 8, width: 36, height: 36))
        #expect(drawing.lines.map(\.style) == [.sender, .secondary])
        #expect(drawing.lines.first?.text == "Alice")
        #expect(drawing.lines.first?.frame.minX == 64)
        #expect(joinText?.document == RichContent.document(plainBody: L10n.eventMemberJoined()))
        #expect(topicText?.document == RichContent.document(plainBody: L10n.eventTopicSet(topic: UserText("Launch week"))))
        #expect(!row.textView.isHidden)
        #expect(row.textView.textRole == .metaText)
        #expect(row.showsAvatar)
    }

    /// A location card's title is the place in the sender's words; with none, the kind's name. A location whose
    /// `geo_uri` is not a position shows the words alone, in the line a message's text takes.
    @Test func locationRowShowsTheSendersWords() throws {
        // Arrange
        let header = try Self.header("$place")
        let named = TimelineItem(
            id: .item(.event(header.event)), content: .location(LocationItem(header: header, body: UserText("Café on Rua Augusta"), geoUri: "geo:38.7,-9.1", reply: .none)))
        let bare = TimelineItem(id: .item(.event(header.event)), content: .location(LocationItem(header: header, body: UserText(""), geoUri: "geo:38.7,-9.1", reply: .none)))
        let unread = TimelineItem(
            id: .item(.event(header.event)), content: .location(LocationItem(header: header, body: UserText("Café on Rua Augusta"), geoUri: "geo:338.7,-9.1", reply: .none)))

        // Act
        let words = TimelineRowLines.drawing(for: named, width: Self.width, height: 52, context: TranscriptRowTests.context(), reveal: .resting)
        let fallback = TimelineRowLines.drawing(for: bare, width: Self.width, height: 52, context: TranscriptRowTests.context(), reveal: .resting)
        let text = TimelineRowLines.drawing(for: unread, width: Self.width, height: 52, context: TranscriptRowTests.context(), reveal: .resting)

        // Assert
        #expect(words.lines.filter { $0.style == .fileTitle }.map(\.text) == ["Café on Rua Augusta"])
        #expect(fallback.lines.filter { $0.style == .fileTitle }.map(\.text) == [TimelineText.summary(of: bare.content, context: TranscriptRowTests.context())])
        #expect(text.lines.filter { $0.style == .notice }.map(\.text) == ["Café on Rua Augusta"])
    }

    /// The Add Reaction pill's image cell, an accessibility element of its own, reads the pill's name now that the pill
    /// shows at rest.
    @Test func addReactionPillsCellIsNamed() throws {
        // Arrange
        let view = ReactionPillsView()

        // Act
        view.show([ReactionItem(key: "👍", count: 1, own: .none)], gating: ReactionGating(adding: .allowed, takingBack: .allowed), hovering: false)
        let pill = try #require(view.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden && $0.accessibilityLabel() == L10n.actionsAddReaction() })

        // Assert
        #expect(pill.cell?.accessibilityLabel() == L10n.actionsAddReaction())
    }

    /// In a right-to-left language each row mirrors as a whole (DESIGN.md 3.0, C40, `rightToLeftMirrorsTheRow`): every
    /// part takes the place the left-to-right row gives it measured from the right edge, so the 36 pt avatar ends 20 pt
    /// from the right edge, the name ends at the 64 pt text column with the time to its left, the text column ends 64 pt
    /// from the right edge, and the reaction pills start at its right end, the first pill rightmost.
    @Test func rightToLeftMirrorsTheRow() throws {
        // Arrange
        let item = try #require(TranscriptRuns.placed([try TranscriptRowTests.message("$rtl", from: TranscriptRowTests.alice, at: 0, reactions: [
            ReactionItem(key: "👍", count: 1, own: .none), ReactionItem(key: "🎉", count: 2, own: .none),
        ])]).first)
        let handler = QuietRowHandler()
        func row(_ direction: NSUserInterfaceLayoutDirection) -> TimelineRowView {
            let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 86))
            row.userInterfaceLayoutDirection = direction
            row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 22, image: nil, context: TranscriptRowTests.context(), handler: handler))
            row.layoutSubtreeIfNeeded()
            return row
        }
        func mirrored(_ rect: CGRect) -> CGRect {
            CGRect(x: Self.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
        }
        func parts(of row: TimelineRowView) -> (avatar: CGRect?, text: CGRect, lines: [CGRect], pills: [CGRect]) {
            let avatar = row.subviews.compactMap { $0 as? AvatarView }.first { !$0.isHidden }?.frame
            let strip = row.subviews.compactMap { $0 as? ReactionPillsView }.first
            let pills = strip.map { strip in strip.subviews.filter { !$0.isHidden }.map { $0.convert($0.bounds, to: row) } } ?? []
            return (avatar, row.textView.frame, row.drawnLines.map(\.frame), pills)
        }

        // Act
        let plain = parts(of: row(.leftToRight))
        let mirror = parts(of: row(.rightToLeft))

        // Assert
        let avatar = try #require(mirror.avatar)
        #expect(avatar == NSRect(x: Self.width - 20 - 36, y: 8, width: 36, height: 36))
        #expect(mirror.avatar == plain.avatar.map(mirrored))
        #expect(mirror.text == mirrored(plain.text) && mirror.text.maxX == Self.width - 64, "\(mirror.text)")
        #expect(mirror.lines == plain.lines.map(mirrored), "\(mirror.lines)")
        let name = try #require(mirror.lines.first)
        #expect(name.maxX == Self.width - 64 && mirror.lines.dropFirst().allSatisfy { $0.maxX < name.minX }, "\(mirror.lines)")
        #expect(mirror.pills.count >= 2 && mirror.pills == plain.pills.map(mirrored), "\(mirror.pills) against \(plain.pills)")
        #expect(mirror.pills.map(\.maxX).max() == Self.width - 64, "\(mirror.pills)")
    }

    /// In a right-to-left language the date divider's pill and the New line mirror with the row (C45, C46): the day
    /// stands 15 pt from the pill's right edge with the chevron to its left, the pill still centred on the card, and
    /// "New" sits at the left end with its rule running from it to the right edge.
    @Test func dividersMirrorForRightToLeft() throws {
        // Arrange
        let divider = TimelineItem(id: .readMarker, content: .daySeparator(DaySeparatorItem(day: try DayStamp(year: 2026, month: 10, day: 27), text: "Tuesday")))
        let marker = TimelineItem(id: .readMarker, content: .readMarker)
        let day = TimelineRowLines.drawing(for: divider, width: Self.width, height: TimelineRowMetrics.daySeparatorHeight, context: TranscriptRowTests.context(), reveal: .resting)
        let new = TimelineRowLines.drawing(for: marker, width: Self.width, height: TimelineRowMetrics.readMarkerHeight, context: TranscriptRowTests.context(), reveal: .resting)
        let dayView = RowTextView(frame: NSRect(x: 0, y: 0, width: Self.width, height: TimelineRowMetrics.daySeparatorHeight))
        let newView = RowTextView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 1))
        dayView.userInterfaceLayoutDirection = .rightToLeft
        newView.userInterfaceLayoutDirection = .rightToLeft

        // Act
        dayView.show(day.lines, marks: day.marks)
        newView.show(new.lines, marks: new.marks)
        let pill = try #require(dayView.shownMarks.first { if case .raised = $0.shape { true } else { false } })
        let chevron = try #require(dayView.shownMarks.last)
        let label = try #require(dayView.shownLines.first)
        let rule = try #require(newView.shownMarks.first)
        let word = try #require(newView.shownLines.first)

        // Assert
        #expect(abs(pill.frame.midX - Self.width / 2) <= 0.5, "\(pill.frame)")
        #expect(label.frame.maxX == pill.frame.maxX - 15, "\(label.frame) \(pill.frame)")
        #expect(chevron.frame.minX == pill.frame.minX + 10 && chevron.frame.maxX < label.frame.minX, "\(chevron.frame)")
        #expect(word.frame.minX == TimelineRowMetrics.trailingInset, "\(word.frame)")
        #expect(rule.frame.minX == word.frame.maxX + 6 && rule.frame.maxX == Self.width, "\(rule.frame)")
    }

    /// A header of `event` from Alice, at 9:00 AM.
    static func header(_ event: String) throws -> EventHeader {
        EventHeader(
            event: try EventId(event), sender: TranscriptRowTests.alice, senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
    }
}

/// A row handler that does nothing, held by the test so the row's weak reference stays alive.
@MainActor
private final class QuietRowHandler: TimelineRowHandling {
    /// Does nothing.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {}

    /// Opens nothing.
    func open(_ target: RegionTarget) {}

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}

/// A row handler that records what the row opens.
@MainActor
private final class RecordingRowHandler: TimelineRowHandling {
    /// The targets opened, in order.
    private(set) var opened: [RegionTarget] = []

    /// Does nothing.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {}

    /// Records `target`.
    func open(_ target: RegionTarget) {
        opened.append(target)
    }

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}
