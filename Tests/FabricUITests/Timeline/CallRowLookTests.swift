import AppKit
import FabricCore
import FabricRichText
import FabricStrings
import FabricSync
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// A call in the conversation drawn as Slack draws a huddle (`huddles/038`, `huddles/039`): a message row with a 36 pt
/// headphones tile and the sentence in Bold, mint with a LIVE badge while the call is under way.
@MainActor
struct CallRowLookTests {
    /// A call's start is a message row, never a grey one-line system row: 48 pt tall, its 36 pt tile of radius 8 in the
    /// avatar column holding Slack's outlined headphones, the sentence in the sender's Bold on the name row and the time
    /// after it. While its call is under way (the context's live call) the row takes `callRowLive` mint across its width,
    /// the tile `callRowTile` green with white headphones, and the LIVE badge in `callLiveBadge` sits between the sentence
    /// and the time; afterwards the tile is `tileFill` with `metaText` headphones and there is no tint or badge. A call's
    /// answer stays a quiet line, with the headphones in place of the phone.
    @Test func callStartIsSlacksCallRowLiveWhileTheCallIsUnderWay() throws {
        // Arrange
        let start = try Self.item(.invited(.voice), id: "$start:example.org", call: "now")
        let answer = try Self.item(.answered, id: "$answer:example.org", call: "now")
        let live = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"), liveCall: start.id)
        let quiet = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"))
        let width: CGFloat = 800

        // Act
        let height = TimelineRowMetrics.height(of: start, textHeight: 0, textWidth: TimelineRowMetrics.textWidth(inTableOf: width))
        let answerHeight = TimelineRowMetrics.height(of: answer, textHeight: 0, textWidth: TimelineRowMetrics.textWidth(inTableOf: width))
        let underWay = TimelineRowLines.drawing(for: start, width: width, height: height, context: live, reveal: .resting)
        let over = TimelineRowLines.drawing(for: start, width: width, height: height, context: quiet, reveal: .resting)
        let answered = TimelineRowLines.drawing(for: answer, width: width, height: answerHeight, context: live, reveal: .resting)
        let tile = NSRect(x: 16, y: 8, width: 36, height: 36)

        // Assert
        #expect(height == 48 && answerHeight == TimelineRowMetrics.compactHeight)
        #expect(underWay.marks.first == RowMark(frame: NSRect(x: 0, y: 0, width: width, height: height), shape: .rounded(radius: 0, fill: .callRowLive, edge: nil)))
        #expect(underWay.marks.contains(RowMark(frame: tile, shape: .rounded(radius: 8, fill: .callRowTile, edge: nil))))
        #expect(underWay.marks.contains(RowMark(frame: tile, shape: .slackGlyph(.headphones, width: 20, colour: .onPrimary))))
        #expect(underWay.marks.contains { if case .rounded(4, .callLiveBadge, nil) = $0.shape { true } else { false } })
        #expect(underWay.lines.map(\.text) == [L10n.timelineCallStarted(sender: UserText("Alice")), "LIVE", "09:00"])
        #expect(underWay.lines.first?.style == .sender && underWay.lines[1].style == .liveBadge)
        #expect(over.marks == [RowMark(frame: tile, shape: .rounded(radius: 8, fill: .tileFill, edge: nil)), RowMark(frame: tile, shape: .slackGlyph(.headphones, width: 20, colour: .metaText))])
        #expect(over.lines.map(\.text) == [L10n.timelineCallStarted(sender: UserText("Alice")), "09:00"])
        #expect(answered.marks.contains { if case .slackGlyph(.headphones, _, .metaText) = $0.shape { true } else { false } })
        #expect(!answered.marks.contains { if case .symbol(.phone, _, _, _) = $0.shape { true } else { false } })
        #expect(answered.lines.first?.style == .summary)
    }

    /// The row that draws as live is the start of the call under way in the room, matched by its call ID, and none
    /// otherwise: an answer of that call is never it, nor an older call's start, even the latest start loaded while
    /// the live call's own start is not loaded yet (its invite lies in history not yet fetched).
    @Test func liveCallIsTheStartOfTheCallUnderWay() throws {
        // Arrange
        let old = try Self.item(.invited(.video), id: "$old:example.org", call: "earlier")
        let newer = try Self.item(.invited(.voice), id: "$new:example.org", call: "now")
        let answer = try Self.item(.answered, id: "$answer:example.org", call: "now")
        let room = try RoomId("!ava:example.org")
        let key = TimelineKey(account: try AccountKey(String(repeating: "a", count: 32)), room: room, thread: .main)
        let underWay = try CallID("now")

        // Act
        let live = TimelineViewController.liveCall(among: [old, newer, answer], key: key, live: [room: underWay])
        let startNotLoaded = TimelineViewController.liveCall(among: [old, answer], key: key, live: [room: underWay])
        let none = TimelineViewController.liveCall(among: [old, newer, answer], key: key, live: [:])

        // Assert
        #expect(live == newer.id)
        #expect(startNotLoaded == nil, "an older call's start drew as live")
        #expect(none == nil)
    }

    /// A call row from Alice with `kind` of the call `call`, identified by `id`.
    static func item(_ kind: CallEventKind, id: String, call: String) throws -> TimelineItem {
        let event = try EventId(id)
        let header = EventHeader(
            event: event, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        return TimelineItem(id: .item(.event(event)), content: .call(CallItem(header: header, call: try CallID(call), event: kind)))
    }
}
