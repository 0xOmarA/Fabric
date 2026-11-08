import AppKit
import FabricCore
import FabricRichText
import FabricSync
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// The transcript's rows as Slack draws them (DESIGN C40, C41, C45, C48): the avatar and name row of a run's first
/// row, a continuation's gutter time, the mention tint, the day divider's words and the status line's readers.
@MainActor
struct TranscriptRowTests {
    /// The account.
    static let me = try! UserId("@me:fabric.test")
    /// Another member.
    static let alice = try! UserId("@alice:fabric.test")
    /// The locale the words are checked in.
    static let locale = Locale(identifier: "en_US")

    /// A run's first row puts the 36 pt avatar 20 pt from the leading edge, the name at the 68 pt text column and the
    /// time 6 pt after the name; a continuation has no avatar and no name, is shorter, and shows its time in the gutter,
    /// right-aligned to the avatar column's trailing edge, only when revealed.
    @Test func messageRowMetricsMatchSpec() throws {
        // Arrange
        let rows = TranscriptRuns.placed([try Self.message("$1", from: Self.alice, at: 0), try Self.message("$2", from: Self.alice, at: 30)])
        let context = Self.context()
        let first = TimelineRowMetrics.height(of: rows[0], textHeight: 18, textWidth: 600)
        let continuation = TimelineRowMetrics.height(of: rows[1], textHeight: 18, textWidth: 600)

        // Act
        let head = TimelineRowLines.drawing(for: rows[0], width: 900, height: first, context: context, reveal: .resting)
        let resting = TimelineRowLines.drawing(for: rows[1], width: 900, height: continuation, context: context, reveal: .resting)
        let revealed = TimelineRowLines.drawing(for: rows[1], width: 900, height: continuation, context: context, reveal: .revealed)

        // Assert
        #expect(head.avatar?.frame == NSRect(x: 20, y: TimelineRowMetrics.runTop, width: 36, height: 36))
        let name = try #require(head.lines.first { $0.style == .sender })
        let time = try #require(head.lines.first { $0.style == .secondary })
        #expect(name.text == "Alice" && name.frame.minX == 68)
        #expect(time.text == "9:00 AM" && time.frame.minX == name.frame.maxX + 6)
        #expect(resting.avatar == nil && resting.lines.isEmpty)
        #expect(continuation < first)
        let gutter = try #require(revealed.lines.first)
        #expect(gutter.style == .gutterTime && gutter.text == "9:00 AM" && gutter.frame.maxX == 56 && gutter.alignment == .trailing)
        #expect(TimelineRowMetrics.textWidth(inTableOf: 2000) == 820)
        #expect(TimelineRowMetrics.textWidth(inTableOf: 600) == CGFloat(512))
    }

    /// A message the push rules highlighted takes the mention tint across the row and its bar at the leading edge; a
    /// pill of the account's user without the highlight draws no tint, and the account's own messages never take it.
    @Test func highlightedMessageTakesTheMentionTint() throws {
        // Arrange
        let highlighted = try Self.message("$1", from: Self.alice, at: 0, mentions: MentionsOfYou(pills: .naming(Self.me), highlight: .highlighted))
        let pillOnly = try Self.message("$2", from: Self.alice, at: 0, mentions: MentionsOfYou(pills: .naming(Self.me), highlight: .notHighlighted))
        let own = try Self.message("$3", from: Self.me, at: 0, mentions: MentionsOfYou(pills: .none, highlight: .highlighted))

        // Act
        let tints = [highlighted, pillOnly, own].map { row in
            TimelineRowLines.drawing(for: row, width: 900, height: 60, context: Self.context(), reveal: .resting).marks.compactMap(Self.fill)
        }

        // Assert
        #expect(tints[0] == [.mentionRowTint, .mentionBar])
        #expect(tints[1].isEmpty)
        #expect(tints[2].isEmpty)
    }

    /// The day divider says "Today" and "Yesterday" from the current day, the weekday, month and day within its year,
    /// and the month, day and year before it; without a known day it keeps the full date.
    @Test func dayDividersFollowTheRules() throws {
        // Arrange
        let today = TranscriptToday.known(try DayStamp(year: 2026, month: 10, day: 28))
        let days = [(2026, 10, 28), (2026, 10, 27), (2026, 10, 26), (2025, 10, 26), (2026, 1, 1)]

        // Act
        let labels = try days.map { year, month, day in
            DayDividerLabel.text(of: DaySeparatorItem(day: try DayStamp(year: year, month: month, day: day), text: "full"), today: today, locale: Self.locale)
        }
        let unknown = DayDividerLabel.text(
            of: DaySeparatorItem(day: try DayStamp(year: 2026, month: 10, day: 28), text: "Wednesday, October 28, 2026"), today: .unknown, locale: Self.locale)
        let newYear = DayDividerLabel.text(
            of: DaySeparatorItem(day: try DayStamp(year: 2025, month: 12, day: 31), text: "full"), today: .known(try DayStamp(year: 2026, month: 1, day: 1)),
            locale: Self.locale)

        // Assert
        #expect(labels == ["Today", "Yesterday", "Monday, October 26", "October 26, 2025", "Thursday, January 1"])
        #expect(unknown == "Wednesday, October 28, 2026")
        #expect(newYear == "Yesterday")
    }

    /// The newest own message's status line says "Delivered" until another person's receipt reaches it, then names the
    /// readers: one, two, three, or the two newest and how many others; in a one-to-one conversation "Read" and the
    /// time. Other messages have no status line.
    @Test func statusLineShowsReadersFromOthersReceipts() throws {
        // Arrange
        let placed = TranscriptRuns.placed([try Self.message("$0", from: Self.alice, at: -10), try Self.message("$1", from: Self.me, at: 0)])
        let row = try #require(placed.last)
        let header = try #require(TimelineRowHeader.header(of: row.content))
        let names = ["Ava Chen", "Ben Ortiz", "Chloé Moreau", "Maya Lindqvist", "Priya Nair", "Bob"]
        let readers = try names.enumerated().map { index, name in
            NamedReader(
                reader: MessageReader(user: try UserId("@u\(index):fabric.test"), readAt: ServerInstant(milliseconds: 1_700_000_100_000)),
                name: .named(UserText(name)))
        }
        func text(_ readers: [NamedReader], room: ReaderRoomSize = .group, event: EventId = header.event) -> String? {
            TimelineRowLines.statusText(
                of: row, header: header, context: Self.context(readers: .readers(ShownReaders(event: event, readers: readers, room: room))))
                .map(Self.withoutIsolates)
        }

        // Act
        let lines = (0...3).map { text(Array(readers.prefix($0))) } + [text(readers)]
        let otherMessage = text(readers, event: try EventId("$elsewhere"))
        let oneToOne = text(Array(readers.prefix(1)), room: .oneToOne)
        let notNewest = TimelineRowLines.statusText(
            of: TimelineItem(id: placed[0].id, content: placed[0].content), header: try #require(TimelineRowHeader.header(of: placed[0].content)),
            context: Self.context())

        // Assert
        #expect(lines == ["Delivered", "Read by Ava", "Read by Ava and Ben", "Read by Ava, Ben and Chloé", "Read by Ava, Ben and 4 others"])
        #expect(otherMessage == "Delivered")
        let time = TimeFormatter(calendar: .autoupdatingCurrent, locale: Self.locale).time(of: ServerInstant(milliseconds: 1_700_000_100_000))
        #expect(oneToOne == "Read \(time)")
        #expect(notNewest == nil)
    }

    /// The typing line names one or two people typing, says "Several people are typing…" for three or more, and hides
    /// while nobody types.
    @Test func typingBubbleAppearsWhenAnotherUserTypes() throws {
        // Arrange
        let line = TypingLineView(frame: NSRect(x: 0, y: 0, width: 300, height: 18))
        let members = try ["Ben Ortiz", "Ava Chen", "Maya Lindqvist"].enumerated().map { index, name in
            TypingMember(user: try UserId("@t\(index):fabric.test"), name: .named(UserText(name)))
        }

        // Act
        let shown = (0...3).map { count -> (String?, Bool) in
            line.show(Array(members.prefix(count)))
            return (line.text.map(Self.withoutIsolates), line.isHidden)
        }

        // Assert
        #expect(shown.map(\.0) == [nil, "Ben Ortiz is typing…", "Ben Ortiz and Ava Chen are typing…", "Several people are typing…"])
        #expect(shown.map(\.1) == [true, false, false, false])
    }

    /// `text` without the bidirectional isolates the strings put around names and times.
    static func withoutIsolates(_ text: String) -> String {
        text.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// The fill role of a mark that fills a rectangle.
    static func fill(_ mark: RowMark) -> ColourRole? {
        if case .rounded(_, let fill?, _) = mark.shape { fill } else { nil }
    }

    /// A row context in en_US with `readers`.
    static func context(readers: ReadersSummary = .noOwnMessage) -> TimelineRowContext {
        TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale, readers: readers)
    }

    /// A text message of `event` from `sender`, `seconds` after a fixed instant, at 9:00 AM.
    static func message(_ event: String, from sender: UserId, at seconds: Int64, mentions: MentionsOfYou = .unmentioned) throws -> TimelineItem {
        let header = EventHeader(
            event: try EventId(event), sender: sender, senderLabel: .named(UserText(sender == me ? "Me" : "Alice")), authorship: sender == me ? .own : .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000 + seconds * 1_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "text"), mentions: DocumentMentions(users: [], room: .absent),
            reply: .none, mentionsOfYou: mentions)
        return TimelineItem(id: .item(.event(header.event)), content: .message(item))
    }
}
