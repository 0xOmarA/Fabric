import AppKit
import FabricAPI
import FabricCore
import FabricE2EE
import FabricRichText
import FabricSync
import FabricTextLayout
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// The results page at rest (the owner's report of 2026-11-22: for some queries the results page redrew again and again
/// without end). Each test names the mistake it fails on.
@MainActor
@Suite
struct SearchPageRedrawTests {
    /// Mistake: results of more conversations than the window's text caches keep (five conversations' lines, ten
    /// conversations' heights) laid out per conversation, so typesetting one conversation's results pushed another's out
    /// and the page typeset and redrew itself without end; or a result drawn without its typeset text.
    @Test func resultsOfManyConversationsAreLaidOutOnceAndThePageRests() async throws {
        // Arrange
        let page = try Self.page(conversations: 12)
        let watch = PassWatch()
        page.textLaidOut = { watch.passed() }

        // Act
        page.model.search("pricing")
        await SearchPageViewTests.until { page.model.items.count == 12 }
        page.refresh()
        let rested = await watch.restOrLoop(page, limit: 20)
        let atRest = page.document.layoutPasses
        if rested {
            await page.settled()
            await page.model.settled()
        }

        // Assert
        #expect(rested)
        #expect(watch.passes <= 2)
        #expect(page.document.layoutPasses == atRest)
        let rows = try #require(page.messageRows)
        let width = try #require(page.cards.first.map { try LayoutWidth(points: Double(SearchPageCardView.rowTextWidth($0.frame.width))) })
        #expect(page.cards.count == 12)
        #expect(
            page.cards.allSatisfy { card in
                page.model.items[card.result.record.event].map { item in
                    rows.textLayout.preparedText(
                        of: item, in: rows.layoutTimeline(of: card.result.record.room), width: width,
                        highlighting: SearchResultsPageController.markedWords(of: card.result)) != nil
                } ?? false
            })
    }

    // MARK: Support

    /// Counts the page's text layout passes and tells whether the page came to rest before `limit` of them.
    @MainActor
    final class PassWatch {
        /// The passes so far.
        private(set) var passes = 0
        /// Told once: true when the page rested, false at the pass past the limit.
        private var answer: ((Bool) -> Void)?
        /// The most passes before the page counts as looping.
        private var limit = Int.max

        /// None yet.
        init() {}

        /// One pass ended.
        func passed() {
            passes += 1
            if passes > limit {
                finish(false)
            }
        }

        /// True once `page` has no work left, false once it passed `limit` text layout passes first.
        func restOrLoop(_ page: SearchResultsPageController, limit: Int) async -> Bool {
            self.limit = limit
            return await withCheckedContinuation { continuation in
                answer = { continuation.resume(returning: $0) }
                Task { @MainActor [weak self] in
                    await page.settled()
                    self?.finish(true)
                }
            }
        }

        /// Tells the waiting test once.
        private func finish(_ rested: Bool) {
            let told = answer
            answer = nil
            told?(rested)
        }
    }

    /// Reads each hit's record as a plain text message row, as the store's reader classifies one.
    struct RecordRows: SearchMessageItemReading {
        /// A row for every record.
        func items(of records: [SearchPageRecord]) async -> [EventId: SearchMessageItem] {
            var items: [EventId: SearchMessageItem] = [:]
            for record in records {
                let header = EventHeader(
                    event: record.event, sender: record.sender, senderLabel: .named(UserText("Ava Chen")), authorship: .others,
                    timestamp: ServerInstant(milliseconds: Int64(record.sent.timeIntervalSince1970 * 1_000)), time: "09:00", edit: .unedited, reactions: [],
                    thread: .none, authenticity: .notEncrypted)
                let message = MessageItem(
                    header: header, style: .text, document: RichContent.document(plainBody: record.text), mentions: DocumentMentions(users: [], room: .absent),
                    reply: .none, mentionsOfYou: .unmentioned)
                items[record.event] = SearchMessageItem(row: TimelineItem(id: .item(.event(record.event)), content: .message(message)), mentionedNames: [:])
            }
            return items
        }
    }

    /// Takes no media.
    final class NoMedia: MediaInterestSource {
        /// The last token.
        private var last: UInt64 = 0

        /// None.
        init() {}

        /// A token that delivers nothing.
        func subscribe(_ media: MediaItem, priority: RequestPriority, deliver: @escaping (MediaTileState) -> Void) -> MediaInterestToken {
            last += 1
            return MediaInterestToken(value: last)
        }

        /// Nothing held.
        func release(_ token: MediaInterestToken) {}

        /// Nothing to try again.
        func retry(_ token: MediaInterestToken) {}
    }

    /// A page drawing its cards with the window's text layout, over `conversations` conversations of one "pricing"
    /// message each, laid out 900 by 700.
    static func page(conversations: Int) throws -> SearchResultsPageController {
        try page(texts: (0..<conversations).map { index in
            "The pricing plan for region \(index) is ready for review, with the annual renewal terms and the support macros."
        })
    }

    /// A page drawing its cards with the window's text layout, over one conversation for each of `texts`, each holding
    /// that one message, newest first in the order given, laid out 900 by 700.
    static func page(texts: [String]) throws -> SearchResultsPageController {
        let conversations = texts.count
        let calendar = SearchPageViewTests.calendar
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12)))
        let me = try UserId("@ava:example.org")
        let rooms = try (0..<conversations).map { index in
            SearchStandInRoom(
                room: try RoomId("!room\(index):example.org"), name: "room-\(index)", alias: "room-\(index)", face: .room, anyoneMayJoin: true, members: 3,
                encrypted: false)
        }
        let messages = try rooms.enumerated().map { index, room in
            SearchStandInMessage(
                event: try EventId("$pricing-\(index)"), room: room.room, sender: me, sent: today.addingTimeInterval(Double(-60 * index)),
                text: texts[index])
        }
        let corpus = SearchStandInCorpus(me: me, people: [SearchStandInPerson(user: me, name: "Ava Chen")], rooms: rooms, messages: messages, calendar: calendar)
        let model = SearchPageModel(source: SearchStandInSource(corpus: corpus), today: { today }, calendar: calendar)
        model.itemReader = RecordRows()
        let page = SearchResultsPageController(model: model)
        page.locale = Locale(identifier: "en_US")
        let layout = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .transcript(textSize: .standard, appearance: .light))
        page.messageRows = SearchPageRows(
            account: try AccountKey(String(repeating: "a", count: 32)), textLayout: layout, media: TimelineMediaInterest(source: NoMedia()), people: nil,
            locale: Locale(identifier: "en_US"))
        page.view.frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        return page
    }
}
