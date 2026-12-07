import AppKit
import FabricComponents
import FabricCore
import FabricRichText
import FabricStore
import FabricSync
import FabricTextLayout
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// The interaction lines of the rows beyond text and media, a reply right under its original, VoiceOver's reply context
/// and the thread card's rows under its root (DESIGN.md C49, C52, C53, C54, 3.9): a location or a poll draws the reaction
/// pills, the replies bar and a reply's context and quote that its hover bar and menu offer to create; a removed thread
/// root keeps its replies bar; a reply whose original is the row directly above shows only the context; VoiceOver reads
/// the context with the quote's words; the card shows no gap and no day separator between its root and first reply.
@MainActor
struct RowInteractionKindsTests {
    /// The original message.
    static let original = try! EventId("$original:example.org")
    /// The row under test.
    static let subject = try! EventId("$subject:example.org")
    /// A live English context in the conversation.
    static let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"))
    /// The width of the table the rows are laid out in.
    static let width: CGFloat = 640

    /// A header of `event` from Ava Chen.
    static func header(_ event: EventId, reactions: [ReactionItem] = [], thread: ThreadMark = .none) throws -> EventHeader {
        EventHeader(
            event: event, sender: try UserId("@ava:example.org"), senderLabel: .named(UserText("Ava Chen")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:10", edit: .unedited, reactions: reactions, thread: thread,
            authenticity: .notEncrypted)
    }

    /// Ava's message `body`.
    static func message(_ event: EventId, body: String, reply: ReplyMark = .none) throws -> TimelineItem {
        let item = MessageItem(
            header: try header(event), style: .text, document: RichContent.document(plainBody: body), mentions: DocumentMentions(users: [], room: .absent),
            reply: reply, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(event)), content: .message(item))
    }

    /// A rich reply's mark quoting `original`.
    static func quote(of original: TimelineItem) throws -> ReplyMark {
        guard case .item(.event(let event)) = original.id else {
            throw RowKindsTestFailure.notAnEvent
        }
        return .to(ReplyQuote(event: event, target: .shown(original.content)))
    }

    /// A row view showing `item` at the height the table gives it, laid out, sending to `handler`.
    static func row(_ item: TimelineItem, handler: any TimelineRowHandling) -> TimelineRowView {
        let height = TimelineRowMetrics.height(of: item, textHeight: 0, textWidth: TimelineRowMetrics.textWidth(inTableOf: width))
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 0, image: nil, context: context, handler: handler))
        row.layoutSubtreeIfNeeded()
        return row
    }

    /// A location and a poll, each a reply carrying a reaction and rooting a thread, draw the context, the quote, the pills
    /// and the replies bar, and their rows are taller by exactly those lines; a location with none of them is its name
    /// row and its card (DESIGN C42), a poll its name row and its card (C44).
    @Test func locationAndPollRowsDrawTheirReplyReactionsAndReplies() throws {
        // Arrange
        let handler = SilentRowHandler()
        let original = try Self.message(Self.original, body: "where should we meet?")
        let reply = try Self.quote(of: original)
        let header = try Self.header(
            Self.subject, reactions: [ReactionItem(key: "👍", count: 2, own: .none)], thread: .root(replies: .exact(3), participation: .no))
        let location = TimelineItem(
            id: .item(.event(Self.subject)),
            content: .location(LocationItem(header: header, body: UserText("The cafe"), geoUri: "geo:51.5,-0.1", reply: reply)))
        let pollItem = PollItem(header: header, question: UserText("Lunch?"), reply: reply)
        let poll = TimelineItem(id: .item(.event(Self.subject)), content: .poll(pollItem))
        let plain = TimelineItem(
            id: .item(.event(Self.subject)),
            content: .location(LocationItem(header: try Self.header(Self.subject), body: UserText("The cafe"), geoUri: "geo:51.5,-0.1", reply: .none)))
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: Self.width)
        let reactions = RowInteractionsLayout.reactions(header.reactions, textWidth: textWidth)
        let lines = RowInteractionsLayout.quoteHeight(of: reply) + RowInteractionsLayout.footerHeight(of: header, reactions: reactions)
        let headerAndLine = TimelineRowMetrics.runTop + TimelineRowMetrics.headerHeight + TimelineRowMetrics.headerToBody
            + TimelineRowMetrics.noticeHeight + TimelineRowMetrics.runBottom
        let headerAndCard = TimelineRowMetrics.runTop + TimelineRowMetrics.headerHeight + TimelineRowMetrics.headerToBody
            + TimelineRowMetrics.mediaAbove + TimelineRowMetrics.fileCardHeight + TimelineRowMetrics.runBottom

        // Act
        let rows = [location, poll].map { Self.row($0, handler: handler) }
        let plainRow = Self.row(plain, handler: handler)

        // Assert
        for row in rows {
            #expect(!row.replyContext.isHidden)
            #expect(!row.replyQuote.isHidden)
            #expect(!row.pills.isHidden)
            #expect(!row.repliesBar.isHidden)
            #expect(row.accessibilityChildren()?.contains { $0 is RepliesBarView } == true)
            #expect(row.repliesBar.frame.maxY <= row.bounds.height)
            #expect(row.openableQuote?.event == Self.original)
        }
        #expect(lines > 0)
        #expect(headerAndLine == 53)
        #expect(TimelineRowMetrics.height(of: location, textHeight: 0, textWidth: textWidth) == headerAndCard + lines)
        #expect(
            TimelineRowMetrics.height(of: poll, textHeight: 0, textWidth: textWidth)
                == headerAndLine - TimelineRowMetrics.noticeHeight + TimelineRowMetrics.mediaAbove + PollCard.height(of: pollItem, textWidth: textWidth) + lines)
        #expect(plainRow.bounds.height == headerAndCard)
        #expect(plainRow.replyContext.isHidden && plainRow.pills.isHidden && plainRow.repliesBar.isHidden)
    }

    /// VoiceOver reads a root's thread in the singular for one reply ("1 reply in thread", never "1 replies in
    /// thread") and in the plural for more, as its replies bar shows "1 reply" and "3 replies".
    @Test func rootLabelSaysOneReplyInTheSingular() throws {
        // Arrange
        let one = try Self.header(Self.subject, thread: .root(replies: .exact(1), participation: .no))
        let three = try Self.header(Self.subject, thread: .root(replies: .exact(3), participation: .no))
        let items = [one, three].map { header in
            TimelineItem(id: .item(.event(Self.subject)), content: .location(LocationItem(header: header, body: UserText("The cafe"), geoUri: "geo:51.5,-0.1", reply: .none)))
        }

        // Act
        let labels = items.map { TimelineRowDescription(item: $0, context: Self.context).label }

        // Assert
        #expect(labels[0].hasSuffix(", 1 reply in thread"), "\(labels[0])")
        #expect(labels[1].hasSuffix(", 3 replies in thread"), "\(labels[1])")
    }

    /// A removed message that roots a thread keeps its replies bar in the conversation (the way into its replies), under
    /// its 36 pt tile as Slack's tombstone keeps it (`messages/020`), and its divider as the thread card's root, the tile
    /// seated higher and the divider further below it, which runs from under the avatar's edge to 22 pt before the row's
    /// end, in a band shorter than the bar's, as Slack's does.
    @Test func removedThreadRootKeepsItsRepliesBar() throws {
        // Arrange
        let handler = SilentRowHandler()
        let header = try Self.header(Self.subject, thread: .root(replies: .exact(4), participation: .no))
        let removed = TimelineItem(id: .item(.event(Self.subject)), content: .redacted(header))
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: Self.width)
        let cardContext = TimelineRowContext(
            backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"), thread: .thread(root: Self.subject))

        // Act
        let row = Self.row(removed, handler: handler)
        let cardHeight = TimelineRowMetrics.measure(of: removed, textHeight: 0, textWidth: textWidth, thread: .thread(root: Self.subject)).height
        let cardRow = TimelineRowView(frame: NSRect(x: 0, y: 0, width: Self.width, height: cardHeight))
        cardRow.configure(TimelineRowConfiguration(item: removed, prepared: nil, textHeight: 0, image: nil, context: cardContext, handler: handler))
        cardRow.layoutSubtreeIfNeeded()

        // Assert
        #expect(!row.repliesBar.isHidden)
        #expect(row.accessibilityChildren()?.contains { $0 is RepliesBarView } == true)
        #expect(
            TimelineRowMetrics.height(of: removed, textHeight: 0, textWidth: textWidth)
                == TimelineRowMetrics.avatarTop + TimelineRowMetrics.avatarSide + RowInteractionsLayout.repliesAbove + RowInteractionsLayout.repliesHeight
                + TimelineRowMetrics.runBottom)
        #expect(row.repliesBar.frame.minY == TimelineRowMetrics.avatarTop + TimelineRowMetrics.avatarSide + RowInteractionsLayout.repliesAbove)
        #expect(!cardRow.repliesBar.isHidden)
        #expect(cardRow.repliesBar.style == .divider)
        // The card seats its tile higher and its divider further below it.
        let tile = TimelineRowMetrics.avatarTop - TimelineRowMetrics.cardTombstoneRise + TimelineRowMetrics.avatarSide + TimelineRowMetrics.cardTombstoneDividerDrop
        #expect(cardHeight == tile + RowInteractionsLayout.dividerAbove + RowInteractionsLayout.dividerHeight + TimelineRowMetrics.runBottom)
        #expect(cardHeight < TimelineRowMetrics.height(of: removed, textHeight: 0, textWidth: textWidth))
        let start = TimelineRowMetrics.leadingInset - ReplySummaryLayout.leadingInset
        #expect(
            cardRow.repliesBar.frame
                == CGRect(x: start, y: tile + RowInteractionsLayout.dividerAbove, width: Self.width - 22 - start, height: RowInteractionsLayout.dividerHeight))
    }

    /// A reply whose original is the row directly above shows the context without the quote, and its row is a quote line
    /// shorter; one row between them brings the quote back. Show Original stays offered either way.
    @Test func replyRightUnderItsOriginalShowsOnlyTheContext() throws {
        // Arrange
        let handler = SilentRowHandler()
        let original = try Self.message(Self.original, body: "where should we meet?")
        let other = try Self.message(try EventId("$other:example.org"), body: "anyone?")
        let reply = try Self.message(Self.subject, body: "the cafe", reply: try Self.quote(of: original))
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: Self.width)

        // Act
        let adjacent = ReplyAdjacency.marked([original, reply])[1]
        let apart = ReplyAdjacency.marked([original, other, reply])[2]
        let adjacentRow = Self.row(adjacent, handler: handler)
        let apartRow = Self.row(apart, handler: handler)
        let adjacentHeight = TimelineRowMetrics.height(of: adjacent, textHeight: 18, textWidth: textWidth)
        let apartHeight = TimelineRowMetrics.height(of: apart, textHeight: 18, textWidth: textWidth)

        // Assert
        #expect(!adjacentRow.replyContext.isHidden)
        #expect(adjacentRow.replyQuote.isHidden)
        #expect(adjacentRow.openableQuote?.event == Self.original)
        #expect(!apartRow.replyContext.isHidden)
        #expect(!apartRow.replyQuote.isHidden)
        #expect(apartHeight - adjacentHeight == RowInteractionsLayout.quoteHeight + RowInteractionsLayout.quoteBelow)
    }

    /// VoiceOver reads a rich reply's context and its quote's words after the sender and time, before the reply's text;
    /// a reply to someone the account blocked reads only that its sender is blocked.
    @Test func voiceOverReadsTheReplyContext() throws {
        // Arrange
        let original = try Self.message(Self.original, body: "where should we meet?")
        let reply = try Self.message(Self.subject, body: "the cafe", reply: try Self.quote(of: original))
        let blocked = try Self.message(Self.subject, body: "the cafe", reply: .to(ReplyQuote(event: Self.original, target: .blocked)))

        // Act
        let label = TimelineRowDescription(item: reply, context: Self.context).label.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
        let blockedLabel = TimelineRowDescription(item: blocked, context: Self.context).label.filter { $0 != "\u{2068}" && $0 != "\u{2069}" }

        // Assert
        #expect(label == "Ava Chen, 09:10, replied to Ava Chen, where should we meet?, the cafe")
        #expect(blockedLabel == "Ava Chen, 09:10, replied to a message, Message from someone you blocked, the cafe")
    }

    /// Under the root the thread card shows the first reply and nothing before it: no gap for the thread's start not read
    /// yet and no day separator; later separators stay. A thread whose replies are not read yet shows its root alone.
    @Test func threadCardShowsNoGapOrDaySeparatorBeforeTheFirstReply() throws {
        // Arrange
        let root = try Self.message(Self.original, body: "where should we meet?")
        let first = try Self.message(Self.subject, body: "the cafe")
        let later = try Self.message(try EventId("$later:example.org"), body: "see you")
        let gap = TimelineItem(
            id: .item(.threadGap(try ThreadGapID(7))), content: .gap(GapItem(gap: .thread(try ThreadGapID(7)), fill: .idle)))
        let tuesday = try DayStamp(year: 2026, month: 10, day: 27)
        let wednesday = try DayStamp(year: 2026, month: 10, day: 28)
        let firstDay = TimelineItem(
            id: .daySeparator(tuesday, before: .event(Self.subject)),
            content: .daySeparator(DaySeparatorItem(day: tuesday, text: "Tuesday, October 27, 2026")))
        let laterDay = TimelineItem(
            id: .daySeparator(wednesday, before: .event(try EventId("$later:example.org"))),
            content: .daySeparator(DaySeparatorItem(day: wednesday, text: "Wednesday, October 28, 2026")))

        // Act
        let shown = ThreadCardRows.rows([gap, firstDay, first, laterDay, later], root: root)
        let loading = ThreadCardRows.rows([gap], root: root)

        // Assert
        #expect(shown.map(\.id) == [root.id, first.id, laterDay.id, later.id])
        #expect(loading.map(\.id) == [root.id])
    }
}

/// A row handler that does nothing, held by the test so the row's weak reference stays alive.
@MainActor
private final class SilentRowHandler: TimelineRowHandling {
    /// Does nothing.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {}

    /// Opens nothing.
    func open(_ target: RegionTarget) {}

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}

/// Why a fixture could not be built.
private enum RowKindsTestFailure: Error {
    /// A quote was asked of a row that is no event.
    case notAnEvent
}
