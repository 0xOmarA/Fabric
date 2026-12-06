import AppKit
import FabricCore
import FabricMedia
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import Testing

@testable import FabricUI

/// A picture, a video, a file, a code block and a link preview fit the column of the list that shows them (the owner's
/// report of 2026-11-16 18:58: a wide screenshot in a thread card was drawn at the conversation's width and cut off at
/// the card's edge). As Slack's, a picture is scaled down to the width the row has, never up beyond its own size or the
/// 360 pt tile, keeps its proportions and is never clipped; the row's recorded height is the height its tile draws.
///
/// The thread card is checked at its narrowest (320 pt) and at 550 pt, the conversation at its narrowest (400 pt), each
/// with a landscape picture wider than the column, a portrait one, a tiny one, two pictures sent together (Matrix sends
/// each picture as a message of its own, so they are two rows), a video, a file and a code block. Breakage: a tile sized
/// from the 360 pt square alone (`TimelineRowMetrics.fitted` without the column) fails at 320 and 400.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MediaFitsTheColumnTests {
    /// The thread's root event.
    static let root = "$fit-root"

    /// The width a thread card or a conversation shows its rows at, and which list it is.
    enum Shown: CustomStringConvertible {
        /// A thread card this wide.
        case threadCard(CGFloat)
        /// The conversation this wide.
        case conversation(CGFloat)

        /// The width.
        var width: CGFloat {
            switch self {
            case .threadCard(let width), .conversation(let width): width
            }
        }

        /// The name in test results.
        var description: String {
            switch self {
            case .threadCard(let width): "thread card \(Int(width)) pt"
            case .conversation(let width): "conversation \(Int(width)) pt"
            }
        }
    }

    /// A smaller box asked for (Forward…'s card, as Slack's draws its thumbnail) fits a picture inside it, keeping its
    /// proportions, and leaves the transcript's 360 pt box as it is.
    @Test func aSmallerBoxFitsThePictureInsideIt() {
        // Arrange
        let box = DisplayBox(width: 256, height: 144, pictureWidth: 256, pictureHeight: 144)

        // Act
        let card = TimelineRowMetrics.fitted(box, textWidth: 600, within: 204)
        let transcript = TimelineRowMetrics.fitted(box, textWidth: 600)

        // Assert
        #expect(card == CGSize(width: 204, height: 115), "\(card)")
        #expect(transcript == CGSize(width: 256, height: 144), "\(transcript)")
    }

    /// Every media row, file card and code block fits its column at each width, keeps its picture's proportions, never
    /// grows a picture past its own size, and records the height it draws.
    @Test(arguments: [Shown.threadCard(320), .threadCard(550), .conversation(400)])
    func mediaAndCardsFitTheColumn(_ shown: Shown) async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!fit:example.org")
        let window = try await Self.window(showing: shown, room: room, store: store)

        // Act
        window.window.setContentSize(NSSize(width: shown.width, height: 2_400))
        window.layout()
        await Self.settle(window)

        // Assert
        let rows = window.rowViews().values.filter { $0.item.map { Self.checked.contains($0.id) } == true }
        #expect(rows.count == Self.checked.count, "\(shown): \(rows.count) of \(Self.checked.count) rows on the table")
        for row in rows {
            guard let item = row.item, case .item(.event(let event)) = item.id else {
                continue
            }
            let name = "\(shown), \(event.rawValue)"
            let textWidth = TimelineRowMetrics.textWidth(inTableOf: row.bounds.width)
            let columnEnd = TimelineRowMetrics.textLeading + textWidth
            #expect(columnEnd <= shown.width, "\(name): the column ends at \(columnEnd)")
            if case .media(let box) = TimelineRowMetrics.kind(of: item) {
                let frame = try #require(row.mediaFrame, "\(name) draws no tile")
                #expect(frame.maxX <= columnEnd + 0.5, "\(name): the tile ends at \(frame.maxX), past the column's \(columnEnd)")
                #expect(frame.width <= CGFloat(box.width) + 0.5, "\(name): the tile is \(frame.width) wide for a box of \(box.width)")
                #expect(frame.height <= TimelineRowMetrics.mediaBox + 0.5, "\(name): the tile is \(frame.height) tall")
                let drawnAspect = frame.width / frame.height
                let aspect = CGFloat(box.width) / CGFloat(box.height)
                #expect(abs(drawnAspect / aspect - 1) <= 0.02 + 1 / min(frame.width, frame.height), "\(name): \(frame.size) for a box of \(box)")
                #expect(frame.maxY <= row.bounds.height, "\(name): the tile ends at \(frame.maxY) in a row of \(row.bounds.height)")
                let measured = CGFloat(try #require(window.timeline.layoutWidth).points)
                let recorded = TimelineRowMetrics.height(of: item, textHeight: 0, textWidth: measured, locale: Locale(identifier: "en_US_POSIX"))
                #expect(frame.size == TimelineRowMetrics.fitted(box, textWidth: measured), "\(name): the tile is \(frame.size), not fitted to the measured column")
                #expect(abs(row.bounds.height - recorded) < 0.5, "\(name): the row is \(row.bounds.height) tall, its tile asks for \(recorded)")
            }
            for mark in row.drawnMarks {
                #expect(mark.frame.maxX <= columnEnd + 0.5, "\(name): a mark ends at \(mark.frame.maxX), past the column's \(columnEnd)")
            }
            for text in row.textFrames {
                #expect(text.maxX <= columnEnd + 0.5, "\(name): its text ends at \(text.maxX), past the column's \(columnEnd)")
            }
        }
        window.close()
        await store.release()
    }

    /// A link preview card fits the column of a thread card at its narrowest, with a page image wide enough to be drawn
    /// under the text at the card's width.
    @Test(arguments: [CGFloat(320), 550, 400])
    func linkPreviewCardFitsTheColumn(_ width: CGFloat) throws {
        // Arrange
        let column = TimelineRowMetrics.textWidth(inTableOf: width)
        let card = LinkPreviewCard(try LinkPreviewSupportTests.preview(), image: nil)

        // Act
        let layout = LinkPreviewCardLayout(card, column: column)

        // Assert
        #expect(layout.size.width <= column)
    }

    /// When the thread card narrows from 550 to 320 pt and widens again, each picture's tile and recorded height follow
    /// the column, ending where they were.
    @Test func tilesFollowTheCardAsItNarrowsAndWidens() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!fit:example.org")
        let window = try await Self.window(showing: .threadCard(550), room: room, store: store)
        window.window.setContentSize(NSSize(width: 550, height: 2_400))
        window.layout()
        await Self.settle(window)
        let wide = Self.tiles(in: window)

        // Act
        window.window.setContentSize(NSSize(width: 320, height: 2_400))
        window.layout()
        await Self.settle(window)
        let narrow = Self.tiles(in: window)
        window.window.setContentSize(NSSize(width: 550, height: 2_400))
        window.layout()
        await Self.settle(window)
        let widened = Self.tiles(in: window)

        // Assert
        let landscape = try EventId("$fit-wide")
        #expect(wide[landscape].map(\.width) == 360)
        #expect(narrow[landscape].map(\.width).map { $0 <= TimelineRowMetrics.textWidth(inTableOf: 320) } == true)
        #expect(widened == wide)
        window.close()
        await store.release()
    }

    /// The rows the tests check: the replies, by event.
    static let checked: Set<TimelineRowID> = Set(contents.map { .item(.event(try! EventId($0.id))) })

    /// The messages: each event and its content without a thread relation.
    static let contents: [(id: String, content: String)] = [
        ("$fit-wide", #""msgtype":"m.image","body":"wide screenshot.png","url":"mxc://example.org/wide","info":{"w":2880,"h":1200,"mimetype":"image/png","size":900000}"#),
        ("$fit-tall", #""msgtype":"m.image","body":"tall.png","url":"mxc://example.org/tall","info":{"w":1000,"h":3000,"mimetype":"image/png","size":400000}"#),
        ("$fit-tiny", #""msgtype":"m.image","body":"tiny.png","url":"mxc://example.org/tiny","info":{"w":40,"h":30,"mimetype":"image/png","size":900}"#),
        ("$fit-pair-1", #""msgtype":"m.image","body":"first of two.png","url":"mxc://example.org/pair1","info":{"w":1600,"h":1200,"mimetype":"image/png","size":300000}"#),
        ("$fit-pair-2", #""msgtype":"m.image","body":"second of two.png","url":"mxc://example.org/pair2","info":{"w":1200,"h":1600,"mimetype":"image/png","size":300000}"#),
        ("$fit-video", #""msgtype":"m.video","body":"clip.mp4","url":"mxc://example.org/clip","info":{"w":1920,"h":1080,"mimetype":"video/mp4","size":2000000,"duration":4000}"#),
        ("$fit-file", #""msgtype":"m.file","body":"a report with a long name that runs on.pdf","url":"mxc://example.org/report","info":{"mimetype":"application/pdf","size":120000}"#),
        ("$fit-code", #""msgtype":"m.text","body":"let configuration = ServerConfiguration(homeserver: url, timeout: .seconds(30), retries: 5, logging: .verbose)","format":"org.matrix.custom.html","formatted_body":"<pre><code>let configuration = ServerConfiguration(homeserver: url, timeout: .seconds(30), retries: 5, logging: .verbose)</code></pre>""#),
    ]

    /// A window showing the messages: in a thread card (as replies to a root) or in the conversation, at `shown`'s width.
    static func window(showing shown: Shown, room: RoomId, store: ListsStore) async throws -> TimelineWindow {
        try await store.join(room, name: "Fit", members: [ListsStore.alice])
        switch shown {
        case .conversation:
            try await store.sync(
                contents.enumerated().map { index, message in
                    ListsMessage(message.id, in: room, from: ListsStore.alice, type: "m.room.message", content: "{\(message.content)}", at: 1_700_000_200_000 + Int64(index) * 1_000)
                })
            let window = TimelineWindow(store: store)
            window.window.setContentSize(NSSize(width: shown.width, height: 2_400))
            window.layout()
            _ = await window.show(room)
            return window
        case .threadCard:
            try await store.sync([ListsMessage(root, in: room, from: ListsStore.alice, body: "screenshots", at: 1_700_000_100_000)])
            let relation = #""m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root)"}}"#
            let replies = contents.enumerated().map { index, message in
                ListsMessage(
                    message.id, in: room, from: index % 2 == 0 ? ListsStore.me : ListsStore.alice, type: "m.room.message",
                    content: "{\(message.content),\(relation)}", at: 1_700_000_200_000 + Int64(index) * 1_000)
            }
            try await store.sync(replies)
            let rootId = try EventId(root)
            let live = try replies.map { ThreadLiveReply(event: try EventId($0.id), root: rootId) }
            let order = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            _ = try await store.writer.write(.commandImport(TraceID.random()), context: store.context) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive(live, batch: order, in: &txn)
            }
            let conversationRoot = try await Self.conversationRoot(of: room, store: store)
            let window = TimelineWindow(store: store, holding: .threadCard)
            window.window.setContentSize(NSSize(width: shown.width, height: 2_400))
            let card = try #require(window.card)
            let model = window.model(of: room, thread: .thread(root: rootId))
            let content = ThreadCardContent(room: room, root: rootId, roomName: "Fit", kind: .channel, notEncrypted: false, repliesWords: "replies")
            card.show(content, root: conversationRoot, model: model, history: window.pagination, composer: ComposerControllerFixture().controller)
            window.layout()
            await ThreadCardWorkTests.refresh(window, model: model) {
                checked.isSubset(of: Set(window.timeline.displayed.map(\.id))) && window.scheduler.state == .paused
            }
            return window
        }
    }

    /// The thread root as the conversation shows it, which the window hands the card.
    static func conversationRoot(of room: RoomId, store: ListsStore) async throws -> TimelineItem {
        let conversation = TimelineWindow(store: store)
        let root = try EventId(root)
        let model = conversation.model(of: room, anchor: .around(root))
        conversation.timeline.show(model, history: conversation.pagination)
        await ThreadCardWorkTests.refresh(conversation, model: model) { conversation.timeline.displayed.contains { $0.id == .item(.event(root)) } }
        let item = conversation.timeline.displayed.first { $0.id == .item(.event(root)) }
        await conversation.timeline.tasks.untilRunning(atMost: 0)
        conversation.close()
        return try #require(item, "the conversation shows no thread root")
    }

    /// Runs the window's refreshes until it asks for none, each followed by a layout pass, at most a hundred.
    static func settle(_ window: TimelineWindow) async {
        for _ in 0..<100 {
            await window.timeline.tasks.untilRunning(atMost: 0)
            guard window.scheduler.state != .paused else {
                break
            }
            window.frames.refresh()
            window.layout()
        }
        window.layout()
    }

    /// The tile of each picture and video row on the table, by event.
    static func tiles(in window: TimelineWindow) -> [EventId: NSRect] {
        var tiles: [EventId: NSRect] = [:]
        for row in window.rowViews().values {
            if case .item(.event(let event))? = row.item?.id, let frame = row.mediaFrame {
                tiles[event] = frame
            }
        }
        return tiles
    }
}
