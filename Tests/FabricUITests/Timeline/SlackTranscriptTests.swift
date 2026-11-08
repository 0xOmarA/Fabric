import AppKit
import FabricCore
import FabricRichText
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

    /// The divider's hairline runs 20 pt from the top of its 41 pt band, and its pill is 30 pt tall with its middle on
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
        #expect(pill.frame.height == 30 && pill.frame.midY == 20.5)
        #expect(abs(pill.frame.midX - Self.width / 2) <= 0.5)
        let label = try #require(drawing.lines.first)
        #expect(label.style == .separator && label.frame.minX == pill.frame.minX + 15)
        let chevron = try #require(drawing.marks.last)
        #expect(chevron.frame.maxX == pill.frame.maxX - 10)
    }

    /// The sticky pill shows only once the topmost day's divider row has scrolled above the top of the list, rests where
    /// the divider's own pill rests when its row is the first, is pushed up by the next day's divider and goes once it
    /// is pushed out.
    @Test func stickyDatePillFollowsTheTopmostDay() {
        // Arrange
        let resting = TimelineRowMetrics.dayRuleTop + 0.5
        let half = TimelineRowMetrics.datePillHeight / 2

        // Act
        let atTheTop = StickyDatePlacement.middle(separatorTop: 100, nextSeparatorTop: nil, visibleTop: 100)
        let below = StickyDatePlacement.middle(separatorTop: 140, nextSeparatorTop: nil, visibleTop: 100)
        let scrolledPast = StickyDatePlacement.middle(separatorTop: 99, nextSeparatorTop: 900, visibleTop: 100)
        let nextClose = StickyDatePlacement.middle(separatorTop: 0, nextSeparatorTop: 120, visibleTop: 100)
        let pushedOut = StickyDatePlacement.middle(separatorTop: 0, nextSeparatorTop: 60, visibleTop: 100)

        // Assert
        #expect(atTheTop == nil)
        #expect(below == nil)
        #expect(scrolledPast == resting)
        #expect(nextClose == 20 + resting - half - StickyDatePlacement.pushGap - half)
        #expect(pushedOut == nil)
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
    /// is the tombstone, the trash tile at the avatar's place and its sentence on the name row's baseline in the body's
    /// size.
    @Test func systemRowsAndTheTombstoneAreSlacks() throws {
        // Arrange
        let header = try Self.header("$gone")
        let removed = TimelineItem(id: .item(.event(header.event)), content: .redacted(header))

        // Act
        let height = TimelineRowMetrics.height(of: removed, textHeight: 0, textWidth: 600)
        let drawing = TimelineRowLines.drawing(for: removed, width: Self.width, height: height, context: TranscriptRowTests.context(), reveal: .resting)

        // Assert
        #expect(TimelineRowMetrics.compactHeight == 36)
        #expect(height == TimelineRowMetrics.avatarTop + TimelineRowMetrics.avatarSide + TimelineRowMetrics.runBottom)
        let tile = try #require(drawing.marks.first)
        #expect(tile.frame == NSRect(x: 20, y: 8, width: 36, height: 36))
        let sentence = try #require(drawing.lines.first)
        #expect(sentence.style == .tombstone && sentence.frame.minX == 64)
        #expect(abs(sentence.frame.minY + RowLineStyle.tombstone.font.ascender - 20.8) < 0.2)
    }

    /// The root of the thread open beside the conversation takes Slack's highlight across the row with no bar, over any
    /// mention tint; hovered, `rowHover` lies over it; once the thread closes the row draws no tint.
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
        let run = TimelineItem(id: .readMarker, content: .collapsedRun(CollapsedRun(changes: [], hiddenEvents: 2)))
        let layout = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), names: NoMentionNames(), style: .standard)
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

    /// A location row's body is the place in the sender's words, as a message's text; with none, the kind's name.
    @Test func locationRowShowsTheSendersWords() throws {
        // Arrange
        let header = try Self.header("$place")
        let named = TimelineItem(
            id: .item(.event(header.event)), content: .location(LocationItem(header: header, body: UserText("Café on Rua Augusta"), geoUri: "geo:38.7,-9.1", reply: .none)))
        let bare = TimelineItem(id: .item(.event(header.event)), content: .location(LocationItem(header: header, body: UserText(""), geoUri: "geo:38.7,-9.1", reply: .none)))

        // Act
        let words = TimelineRowLines.drawing(for: named, width: Self.width, height: 52, context: TranscriptRowTests.context(), reveal: .resting)
        let fallback = TimelineRowLines.drawing(for: bare, width: Self.width, height: 52, context: TranscriptRowTests.context(), reveal: .resting)

        // Assert
        #expect(words.lines.filter { $0.style == .notice }.map(\.text) == ["Café on Rua Augusta"])
        #expect(fallback.lines.filter { $0.style == .notice }.map(\.text) == [TimelineText.summary(of: bare.content, context: TranscriptRowTests.context())])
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
