import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The app's part of `EveryUpdateKeepsRowsOnTheirRows` (the owner's family of list faults made impossible to return):
/// the updates only the production window gives, through its own send queue, store, history requests and sync over the
/// scripted wire. In every frame while the change lands, the list keeps every row that was on screen where it was, rows
/// in the list, and every row view on its row.
///
/// A message the person sends becomes the event the server gives it: its row appears on its way, and the event that comes
/// back takes its place, whether the row keeps its name or a new row replaces it; the message shows exactly once in every
/// frame. A page of older messages lands far above the screen, its newest from another person than the first message
/// below it, so nothing below the page is noted again; and above a conversation shorter than its pane, which rests on its
/// bottom and keeps its rows where they were as the page fills the space above them.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EveryUpdateKeepsRowsOnTheirRowsInTheApp {
    /// The conversation.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// Where a text is sent in it.
    nonisolated static let sendPrefix = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.room.message/"
    /// The sync path.
    nonisolated static let syncPath = "/_matrix/client/v3/sync"
    /// The event the server gives the sent message.
    nonisolated static let sent = try! EventId("$sent:fabric.test")
    /// Alice's message that arrives through the live stream before the send.
    nonisolated static let warm = try! EventId("$warm:fabric.test")
    /// The sync answer that brings it.
    nonisolated static let warmAnswer =
        #"{"next_batch":"s-warm","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[{"event_id":"$warm:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000190000,"content":{"msgtype":"m.text","body":"before the send"}}]}}}}}"#

    /// A poll with this token proves the engine committed the preceding answer, including its final unit.
    static func syncReached(_ position: String, on transport: HeldTransport) -> Bool {
        transport.requests(.get, syncPath).contains { $0.query("since") == position }
    }

    /// In which order the server's answer to the send and the event through sync arrive.
    enum Order: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The answer, then the event: a quick server.
        case answerFirst
        /// The event through sync while the answer is still on its way.
        case eventFirst
        /// The answer, then the event through sync without the send's `transaction_id` (a server that leaves it off).
        case answerFirstUnlinked
        /// The event through sync without the send's `transaction_id` while the answer is still on its way.
        case eventFirstUnlinked

        /// Whether the synced event names the send's transaction.
        var linked: Bool {
            self == .answerFirst || self == .eventFirst
        }

        var testDescription: String { rawValue }
    }

    /// The frames of the list while a change lands, against the rows on screen before it.
    @MainActor
    final class FrameLook {
        /// The window, laid out before each look.
        let window: NSWindow?
        /// The list.
        let timeline: TimelineViewController
        /// The rows on screen before, but for the one the change is about.
        let before: [TimelineRowID: (offset: CGFloat, height: CGFloat)]
        /// The rows that show the message the change is about, when it is one message.
        let counted: ((TimelineItem) -> Bool)?
        /// What went wrong, by frame.
        private(set) var frames: [[String]] = []
        /// The rows the model gave twice in one read, each with where its copies came from: the window's read, or the
        /// echoes the model adds after it.
        private(set) var doubled: Set<String> = []

        /// Takes the rows on screen of `timeline` now, all but those `excluded` picks.
        init(_ window: NSWindow?, _ timeline: TimelineViewController, excluding excluded: (TimelineItem) -> Bool = { _ in false }, counting counted: ((TimelineItem) -> Bool)? = nil) {
            self.window = window
            self.timeline = timeline
            self.counted = counted
            window?.contentView?.layoutSubtreeIfNeeded()
            let ids = Set(timeline.displayed.filter(excluded).map(\.id))
            before = EveryUpdateKeepsRowsOnTheirRowsInTheApp.places(timeline).filter { !ids.contains($0.key) }
        }

        /// Looks at the list now: every row on screen before that is still in the list on screen where it was, the
        /// message once, rows in the list and every row view on its row.
        func look() {
            window?.contentView?.layoutSubtreeIfNeeded()
            let after = EveryUpdateKeepsRowsOnTheirRowsInTheApp.places(timeline)
            var faults: [String] = []
            if let counted {
                let shown = timeline.displayed.count(where: counted)
                if shown != 1 {
                    faults.append("the message showed \(shown) times")
                }
            }
            if timeline.table.numberOfRows == 0 {
                faults.append("the list had no row")
            }
            faults += EveryUpdateKeepsRowsOnTheirRowsInTheApp.misplaced(timeline)
            let shown = Set(timeline.displayed.map(\.id))
            faults += before.compactMap { row, place -> String? in
                guard let now = after[row] else {
                    // A row the change took out of the list (a day line the page's messages of that day now precede)
                    // is the change itself; one still in the list has left the screen.
                    return shown.contains(row) ? "\(row) left the screen" : nil
                }
                return abs(now.offset - place.offset) > 0.5 || abs(now.height - place.height) > 0.5 ? "\(row) from \(place.offset) to \(now.offset)" : nil
            }
            frames.append(faults)
            noteDoubles()
        }

        /// Notes the rows the model gives twice now, and how many copies of each its window's read holds.
        private func noteDoubles() {
            guard let model = timeline.model else {
                return
            }
            let window: [TimelineItem] =
                switch model.content {
                case .loaded(let loaded), .failedKeeping(let loaded, _): loaded.output.items
                case .loading, .failed: []
                }
            let rows = model.rows
            for id in Set(rows.map(\.id)) where rows.count(where: { $0.id == id }) > 1 {
                doubled.insert("\(id): \(rows.count { $0.id == id }) in the model's rows, \(window.count { $0.id == id }) in its window's read")
            }
        }

        /// The frames that went wrong, with their numbers.
        var faults: [String] {
            frames.enumerated().compactMap { number, faults in faults.isEmpty ? nil : "frame \(number): \(faults.prefix(3))" }
        }
    }

    /// The rows of `timeline` on screen, with each one's offset from the viewport's top and its height.
    static func places(_ timeline: TimelineViewController) -> [TimelineRowID: (offset: CGFloat, height: CGFloat)] {
        let viewport = timeline.scrollView.contentView.documentVisibleRect
        let range = timeline.table.rows(in: viewport)
        var places: [TimelineRowID: (offset: CGFloat, height: CGFloat)] = [:]
        for index in range.lowerBound..<range.upperBound where timeline.displayed.indices.contains(index) {
            let rect = timeline.table.rect(ofRow: index)
            places[timeline.displayed[index].id] = (rect.minY - viewport.minY, rect.height)
        }
        return places
    }

    /// The loaded row views of `timeline` that are not on their row.
    static func misplaced(_ timeline: TimelineViewController) -> [String] {
        let table = timeline.table
        var found: [String] = []
        table.enumerateAvailableRowViews { view, row in
            let rect = table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                found.append("row view \(row) at \(view.frame.minY) on \(rect.minY)")
            }
        }
        return found
    }

    /// Whether `item` shows the sent message: its echo (sent under `transaction`) or its event.
    static func showsSent(_ item: TimelineItem, transaction: TransactionId) -> Bool {
        if TimelineViewController.shows(sent, item) {
            return true
        }
        guard case .outgoing(let echo) = item.content else {
            return false
        }
        return echo.transaction == transaction
    }

    /// The sync answer that brings the sent event back, linked to `transaction`, stamped by the server at `time` (its
    /// milliseconds), as a server stamps a message it takes at once.
    /// Without `linked`, the event carries no `transaction_id`, as a server that leaves it off syncs it back.
    static func eventBack(_ transaction: TransactionId, body: String, at time: Int64, linked: Bool) -> String {
        let unsigned = linked ? #","unsigned":{"transaction_id":"\#(transaction.rawValue)"}"# : ""
        return #"{"next_batch":"s-sent","rooms":{"join":{"\#(room.rawValue)":{"timeline":{"events":[{"event_id":"\#(sent.rawValue)","type":"m.room.message","sender":"@me:fabric.test","origin_server_ts":\#(time),"content":{"msgtype":"m.text","body":"\#(body)"}\#(unsigned)}]}}}}}"#
    }

    /// The person sends a message at the end of a long conversation; the server's answer and the event through sync
    /// arrive in `order`, and the frames from then until the send queue lets the item go keep every other row where it
    /// was, the message once, rows in the list and every row view on its row.
    ///
    /// The live stream runs before the send, as it does in the app: the conversation is written before the app starts,
    /// so the first batch the stream brings cannot be proven continuous with it and puts the line saying earlier
    /// messages are hidden above itself (`MergeSite.ofSync`); the batch that brings the event back is then continuous,
    /// as a running app's is. When the event comes first, the case waits for the model's read of the window to hold
    /// it, since the list may show it as the send's own row until the answer arrives (a server that sends no
    /// `transaction_id` is paired by the words).
    ///
    /// Each sync answer stays available for retries until the client polls from its next token. Seeing the warm row
    /// alone does not prove the batch's final unit committed. The case waits for both before scripting the send.
    @Test(arguments: Order.allCases)
    func aSentMessageBecomingItsEventKeepsRowsOnTheirRows(_ order: Order) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 60)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(Self.room)
        let timeline = open.window.timeline
        let transport = open.scene.transport
        transport.answer(.get, Self.syncPath, status: 200, body: Self.warmAnswer)
        await open.scene.settle {
            Self.syncReached("s-warm", on: transport) && timeline.displayed.last?.id == .item(.event(Self.warm))
        }
        let body = "on its way"
        let send = SendRoomEventCommand(
            room: Self.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        await transport.waitForRequests(1, .put, prefix: Self.sendPrefix)
        await open.scene.settle { timeline.displayed.last.map { Self.showsSent($0, transaction: send.transaction) } == true }
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let transaction = send.transaction
        guard case .outgoing(let echo)? = timeline.displayed.last?.content, let stamp = echo.stamp?.instant.milliseconds else {
            Issue.record("the message on its way has no time: \(String(describing: timeline.displayed.last))")
            await open.close()
            return
        }
        let frames = FrameLook(
            open.window.window, timeline, excluding: { Self.showsSent($0, transaction: transaction) }, counting: { Self.showsSent($0, transaction: transaction) })
        let echoes = open.session.surface.echoes
        let sentAnswer = #"{"event_id":"\#(Self.sent.rawValue)"}"#
        let syncAnswer = Self.eventBack(transaction, body: body, at: stamp, linked: order.linked)

        // Act
        switch order {
        case .answerFirst, .answerFirstUnlinked:
            transport.answer(.put, pathPrefix: Self.sendPrefix, status: 200, body: sentAnswer)
            await open.scene.settle(untilAsync: {
                frames.look()
                return (try? await echoes.echoes(in: Self.room))?.first?.phase == .sent(Self.sent)
            })
            transport.answer(.get, Self.syncPath, status: 200, body: syncAnswer)
        case .eventFirst, .eventFirstUnlinked:
            transport.answer(.get, Self.syncPath, status: 200, body: syncAnswer)
            await open.scene.settle {
                frames.look()
                return Self.syncReached("s-sent", on: transport)
                    && (timeline.model?.content.items ?? []).contains { TimelineViewController.shows(Self.sent, $0) }
            }
            transport.answer(.put, pathPrefix: Self.sendPrefix, status: 200, body: sentAnswer)
        }
        await open.scene.settle(untilAsync: {
            frames.look()
            return (try? await echoes.echoes(in: Self.room))?.isEmpty == true
                && Self.syncReached("s-sent", on: transport)
                && timeline.displayed.contains { TimelineViewController.shows(Self.sent, $0) }
        })
        frames.look()
        let faults = frames.faults
        let showsEvent = timeline.displayed.last.map { TimelineViewController.shows(Self.sent, $0) } == true
        await open.close()

        // Assert
        #expect(frames.before.count > 5, "rows on screen above the sent message: \(frames.before.count)")
        #expect(frames.frames.count > 2)
        #expect(showsEvent)
        #expect(faults.isEmpty, "\(faults.prefix(4))")
        #expect(frames.doubled.isEmpty, "rows the model gave twice: \(frames.doubled.sorted())")
    }

    /// The room's `/messages`.
    nonisolated static let messagesPath = "/_matrix/client/v3/rooms/!room0:fabric.test/messages"

    /// `count` messages from Alice and Bob in turn, a minute apart from `start`, every third long; the first from Alice.
    static func turns(_ count: Int, from start: Int64, prefix: String) -> [SceneMessage] {
        (0..<count).map { index in
            var message = SceneMessage.text(
                "$\(prefix)\(index):fabric.test", in: room, body: index.isMultiple(of: 3) ? "\(index): \(TranscriptFootCompositionTests.rootBody)" : "\(prefix) \(index)",
                at: start + Int64(index) * 60_000)
            message.sender = index.isMultiple(of: 2) ? AppScene.alice : try! UserId("@bob:fabric.test")
            return message
        }
    }

    /// A page of `count` older messages ending an hour before `before`, newest first as `/messages` answers backwards,
    /// Bob's and Alice's in turn, the newest Bob's, reaching the room's start.
    static func olderPage(_ count: Int, before: Int64) -> String {
        let chunk = (0..<count).map { offset in
            let sender = offset.isMultiple(of: 2) ? "@bob:fabric.test" : "@alice:fabric.test"
            let body = offset.isMultiple(of: 3) ? "older \(offset): \(TranscriptFootCompositionTests.rootBody)" : "older \(offset)"
            return #"{"event_id":"$older\#(offset):fabric.test","room_id":"\#(room.rawValue)","type":"m.room.message","sender":"\#(sender)","origin_server_ts":\#(before - 3_600_000 - Int64(offset) * 60_000),"content":{"msgtype":"m.text","body":"\#(body)"}}"#
        }
        return #"{"start":"p0","chunk":[\#(chunk.joined(separator: ","))]}"#
    }

    /// Where an older page lands against what shows.
    enum PagePlace: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Far above the screen: the conversation's live part is three screens and more, the list at its end.
        case above
        /// Above a conversation shorter than its pane.
        case short

        var testDescription: String { rawValue }
    }

    /// A page of older messages lands above what shows: in every frame until it shows, the rows on screen stay where
    /// they were. Above a short conversation the list asks for it itself (the wire holds the request until the test
    /// answers it); far above, where the list asks for nothing, the page is asked for as a scroll up would.
    @Test(arguments: PagePlace.allCases)
    func anOlderPageKeepsRowsOnTheirRows(_ place: PagePlace) async throws {
        // Arrange
        let start: Int64 = 1_700_000_000_000
        let other = SceneMessage.text("$other:fabric.test", in: try RoomId("!room1:fabric.test"), body: "elsewhere", at: start)
        let open = try await OpenWindow.launch(rooms: 2, extra: [other]) { scene, account in
            try await scene.sync(Self.turns(place == .above ? 60 : 3, from: start, prefix: "live"), in: account.key, history: .gapAbove("p0"))
            scene.transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"s-page"}"#)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[1])
        try await open.showRoomWithRows(Self.room)
        let timeline = open.window.timeline
        if place == .short {
            await open.scene.transport.waitForRequests(1, .get, prefix: Self.messagesPath)
        } else {
            let oldest = TimelineRowID.item(.event(try EventId("$live0:fabric.test")))
            timeline.model?.loadOlder()
            await open.scene.settle { timeline.displayed.contains { $0.id == oldest } }
        }
        let frames = FrameLook(open.window.window, timeline, excluding: { if case .gap = $0.content { true } else { false } })
        let first = TimelineRowID.item(.event(try EventId("$older0:fabric.test")))
        let gap = try #require(try await RoomSettingsFollowCompositionTests.mainGaps(of: Self.room, in: open).first)
        let clip = timeline.scrollView.contentView.bounds
        let farAbove = timeline.table.numberOfRows > 0 && timeline.table.rect(ofRow: 0).maxY < clip.minY - clip.height

        // Act
        open.scene.transport.answerOnce(.get, Self.messagesPath, status: 200, body: Self.olderPage(30, before: start))
        if place == .above {
            _ = await open.session.surface.pagination.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(1)))
        }
        await open.scene.settle {
            frames.look()
            return timeline.displayed.contains { $0.id == first } && timeline.gapRequestsInFlight == 0
        }
        frames.look()
        let faults = frames.faults
        await open.close()

        // Assert
        #expect(frames.before.count >= 3, "rows on screen before the page: \(frames.before.count)")
        #expect(farAbove == (place == .above), "the page lands more than a screen above what shows only far above")
        #expect(faults.isEmpty, "\(faults.prefix(4))")
    }
}
