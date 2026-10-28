import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Observation
import Synchronization
import Testing

/// Focused windows, jump to date and a thread's first open against tuwunel (DC 7.5, 8.5, 9.9): Bob (nio) writes the
/// room's history, Alice's limited sync leaves it outside her store, and the production `TimelineModel` over the owner's
/// pagination controller asks tuwunel for it. The oracle is what tuwunel accepted from Bob.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1))
struct FocusIntegrationTests {
    /// A link to an event tuwunel does not have: the timeline's focus state says not found.
    @Test func permalinkToUnknownEventReportsNotFound() async throws {
        try await HistoryFixture.with(suite: "a60-focus-missing") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "missing link")
            try await fixture.bobSends(2, prefix: "filler", in: room)
            try await fixture.syncer.sync(limit: 5)
            let missing = try EventId("$fabricatedmissingevent0000000000000000000000")

            // Act
            let focus = try await FocusTimeline.focus(on: missing, in: room, fixture: fixture)

            // Assert
            #expect(focus == .notFound(missing))
        }
    }

    /// Bob sends a message and edits it, then enough messages that Alice's sync stores neither: a link to the edit opens
    /// the window on the original, which shows the edited text.
    @Test func permalinkToEditOpensTheOriginal() async throws {
        try await HistoryFixture.with(suite: "a60-focus-edit") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "edit link")
            let original = try await fixture.bob.sendText("lunch at noon", to: room)
            let edit = try await fixture.bob.edit(original, to: "lunch at one", in: room)
            try await fixture.bobSends(8, prefix: "filler", in: room)
            try await fixture.syncer.sync(limit: 3)

            // Act
            let shown = try await FocusTimeline.open(edit, showing: original, in: room, fixture: fixture)

            // Assert
            #expect(shown.focus == .placed(original))
            #expect(shown.anchor == .around(original))
            #expect(shown.text == RichContent.document(plainBody: "lunch at one"))
        }
    }

    /// Bob sends three messages; a jump forward from the instant tuwunel stamped the second lands on the second, placed
    /// with its context, within the range.
    @Test func jumpToDateOpensTheTranscriptAtTheFirstMessageAfterTheInstant() async throws {
        try await HistoryFixture.with(suite: "a61-jump-date") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "jump to date")
            let sent = try await fixture.bobSends(3, prefix: "day", in: room)
            try await fixture.bobSends(8, prefix: "later", in: room)
            try await fixture.syncer.sync(limit: 3)
            let instant = try await FocusTimeline.timestamp(of: sent[1], in: room, fixture: fixture)

            // Act
            let result = await fixture.controller.paginate(.focusDate(room, instant, .forward))

            // Assert
            guard case .focusedDate(.centred(let landing)) = result else {
                Issue.record("the jump did not centre a message: \(result)")
                return
            }
            #expect(landing.placement.event == sent[1])
            #expect(landing.timestamp == instant)
            #expect(landing.range == .withinRange)
        }
    }

    /// Bob starts a thread with four replies, then sends enough messages that Alice's first sync stores neither the root
    /// nor its replies: opening the thread through the production model shows every reply, in tuwunel's order.
    @Test func threadOlderThanTheFirstSyncWindowShowsEveryReplyOnOpen() async throws {
        try await HistoryFixture.with(suite: "a62-thread-start") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "old thread")
            let root = try await fixture.bob.sendText("root", to: room)
            var replies: [EventId] = []
            for index in 0..<4 {
                replies.append(try await fixture.bob.sendThreadReply("reply \(index)", root: root, to: room))
            }
            try await fixture.bobSends(8, prefix: "filler", in: room)
            try await FocusTimeline.syncAndKeepPosition(limit: 3, fixture: fixture)

            // Act
            let rows = try await FocusTimeline.openThread(root, in: room, rows: 4, fixture: fixture)

            // Assert
            #expect(rows.map(\.event) == replies)
        }
    }

    /// Bob reacts to a reply of an old thread: the thread's first open fills it through `/relations` with `recurse`, so
    /// the reply shows its reaction.
    @Test func backFilledThreadReplyShowsItsReactions() async throws {
        try await HistoryFixture.with(suite: "a62-thread-reactions") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "reacted thread")
            let root = try await fixture.bob.sendText("root", to: room)
            let reply = try await fixture.bob.sendThreadReply("reply", root: root, to: room)
            try await fixture.bob.sendEvent("m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(reply.rawValue), "key": "👍"]], to: room)
            try await fixture.bobSends(8, prefix: "filler", in: room)
            try await FocusTimeline.syncAndKeepPosition(limit: 3, fixture: fixture)

            // Act
            let rows = try await FocusTimeline.openThread(root, in: room, rows: 1, fixture: fixture)

            // Assert
            #expect(rows.map(\.event) == [reply])
            #expect(rows.first?.reactions == [ShownReaction(key: "👍", count: 1)])
        }
    }
}

/// The production timeline model over the fixture's store and pagination controller.
@MainActor
private enum FocusTimeline {
    /// The device the models are composed for.
    static let device = try! DeviceId("FOCUSLINK")

    /// A model of `room`'s `thread` over the fixture, asking `pagination` (the fixture's controller unless given).
    static func model(
        of room: RoomId, thread: ThreadSelection, fixture: HistoryFixture, frames: FocusFrames, pagination: (any PaginationRequesting)? = nil
    ) -> TimelineModel {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let context = TimelineContext(
            account: fixture.net.account, ownUser: fixture.alice, ownDevice: device, reader: fixture.readers, feed: fixture.feed, scheduler: frames,
            pagination: pagination ?? fixture.controller, events: fixture.loader, echoes: FocusNoEchoes(), freshness: FreshnessBoard(), warm: WarmTimelines(),
            formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")))
        return TimelineModel(context: context, room: room, thread: thread)
    }

    /// Focuses `room`'s main timeline on `event` and returns the focus state once DC answered.
    static func focus(on event: EventId, in room: RoomId, fixture: HistoryFixture) async throws -> EventFocus {
        let frames = FocusFrames()
        let timeline = model(of: room, thread: .main, fixture: fixture, frames: frames)
        await frames.run { timeline.statistics.applications >= 1 }
        timeline.focus(on: event)
        await frames.run { timeline.statistics.applications >= 2 }
        await untilObservedFocus { timeline.focus != .placing(event) }
        return timeline.focus
    }

    /// Focuses on `link`, waits for DC's answer, and when it placed `expected` runs frames until the window shows it.
    static func open(_ link: EventId, showing expected: EventId, in room: RoomId, fixture: HistoryFixture) async throws -> ShownFocus {
        let frames = FocusFrames()
        let timeline = model(of: room, thread: .main, fixture: fixture, frames: frames)
        await frames.run { timeline.statistics.applications >= 1 }
        timeline.focus(on: link)
        await frames.run { timeline.statistics.applications >= 2 }
        await untilObservedFocus { timeline.focus != .placing(link) }
        if timeline.focus == .placed(expected) {
            await frames.run { timeline.rows.contains { $0.id == .item(.event(expected)) } }
        }
        let text: RichDocument? =
            if case .message(let message)? = timeline.rows.first(where: { $0.id == .item(.event(expected)) })?.content { message.document } else { nil }
        return ShownFocus(focus: timeline.focus, anchor: timeline.anchor, text: text)
    }

    /// Opens the thread of `root`, waits for the model's demand to start it to end, and when that placed `count` replies
    /// runs frames until the view shows them; a fill places its replies and stores their relations in one commit, so the
    /// rows read then show the relations too.
    static func openThread(_ root: EventId, in room: RoomId, rows count: Int, fixture: HistoryFixture) async throws -> [ShownReply] {
        let frames = FocusFrames()
        let pagination = AnsweredPagination(controller: fixture.controller)
        let timeline = model(of: room, thread: .thread(root: root), fixture: fixture, frames: frames, pagination: pagination)
        await frames.run { timeline.statistics.applications >= 1 }
        let result = await pagination.firstAnswer()
        if case .paged(let report) = result, report.placed >= count {
            await frames.run { replies(of: timeline).count >= count }
        }
        return replies(of: timeline)
    }

    /// The message rows of `timeline`.
    static func replies(of timeline: TimelineModel) -> [ShownReply] {
        timeline.rows.compactMap { row -> ShownReply? in
            guard case .item(.event(let event)) = row.id, case .message(let message) = row.content else {
                return nil
            }
            return ShownReply(event: event, reactions: message.header.reactions.map { ShownReaction(key: $0.key, count: $0.count) })
        }
    }

    /// When tuwunel stamped `event`.
    nonisolated static func timestamp(of event: EventId, in room: RoomId, fixture: HistoryFixture) async throws -> ServerInstant {
        let response = try await fixture.net.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/event/\(event.rawValue)"), as: fixture.net.alice
        ).requiring(status: 200..<300, path: "event")
        return ServerInstant(milliseconds: try response.document().root.decode(Int64.self, at: "origin_server_ts"))
    }

    /// One limited sync, and its `next_batch` stored as the stream position, as the sync engine stores it.
    nonisolated static func syncAndKeepPosition(limit: Int, fixture: HistoryFixture) async throws {
        let applied = try await fixture.syncer.sync(limit: limit)
        let token = applied.nextBatch
        let now = fixture.time.continuousNow
        _ = try await fixture.writer.write(.commandImport(.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            try txn.execute(FocusSyncPosition.streaming, token, effect: .bookkeeping)
        }
    }
}

/// Suspends until `done` holds, woken by the model's observation of what `done` reads.
@MainActor
private func untilObservedFocus(_ done: @escaping @MainActor () -> Bool) async {
    while !done(), !Task.isCancelled {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            withObservationTracking {
                _ = done()
            } onChange: {
                continuation.resume()
            }
        }
    }
}

/// What a focused window showed.
private struct ShownFocus: Sendable {
    /// The focus state.
    let focus: EventFocus
    /// The window's anchor.
    let anchor: TimelineAnchor
    /// The text of the expected event's row.
    let text: RichDocument?
}

/// A thread reply as its row showed it.
private struct ShownReply: Sendable, Equatable {
    /// The reply.
    let event: EventId
    /// Its reactions.
    let reactions: [ShownReaction]
}

/// A reaction group as a row showed it.
private struct ShownReaction: Sendable, Equatable {
    /// The key.
    let key: String
    /// How many reacted.
    let count: Int64
}

/// The fixture's controller, with the first answer it gave a timeline, awaited by the test.
private final class AnsweredPagination: PaginationRequesting {
    /// The controller.
    private let controller: PaginationController
    /// The first answer, and the test waiting for it.
    private let answer = Mutex(FirstAnswer.pending([]))

    /// Answers through `controller`.
    init(controller: PaginationController) {
        self.controller = controller
    }

    /// Runs `demand` on the controller and hands its first answer to the waiting test.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        let result = await controller.paginate(demand)
        let waiting = answer.withLock { state -> [CheckedContinuation<PaginationResult, Never>] in
            guard case .pending(let waiting) = state else {
                return []
            }
            state = .answered(result)
            return waiting
        }
        waiting.forEach { $0.resume(returning: result) }
        return result
    }

    /// The first answer, once there is one.
    func firstAnswer() async -> PaginationResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<PaginationResult, Never>) in
            let ready = answer.withLock { state -> PaginationResult? in
                switch state {
                case .answered(let result):
                    return result
                case .pending(let waiting):
                    state = .pending(waiting + [continuation])
                    return nil
                }
            }
            if let ready {
                continuation.resume(returning: ready)
            }
        }
    }
}

/// Where the first answer stands.
private enum FirstAnswer {
    /// None yet; these tests wait for it.
    case pending([CheckedContinuation<PaginationResult, Never>])
    /// Given.
    case answered(PaginationResult)
}

/// No outgoing items.
private struct FocusNoEchoes: EchoSource {
    /// None.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        []
    }
}

/// Stores a streaming sync position with a token, as the sync engine's final segment does.
private enum FocusSyncPosition: StoreStatement {
    /// The row.
    case streaming

    /// The token.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest)
        VALUES (1, 2, ?1, 1, x'ABABABABABABABABABABABABABABABABABABABABABABABABABABABABABABABAB')
        ON CONFLICT (id) DO UPDATE SET stream_phase = 2, token = excluded.token
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A frame scheduler the test drives: a frame runs as soon as a client asked for one, so the test waits on the model's
/// own requests, never on a clock.
@MainActor
private final class FocusFrames: FrameScheduling {
    /// The clients that asked for the next frame.
    private var pending: [any FrameClient] = []
    /// The number of the last frame.
    private var number: UInt64 = 0
    /// The test waiting for a request.
    private var waiter: CheckedContinuation<Void, Never>?

    /// A scheduler with no requests.
    init() {}

    /// Records the request once per frame and wakes the waiting test.
    func requestFrame(for client: any FrameClient) {
        guard !pending.contains(where: { $0 === client }) else {
            return
        }
        pending.append(client)
        waiter?.resume()
        waiter = nil
    }

    /// Runs frames as clients ask for them until `done` holds after a frame, or the test is cancelled.
    func run(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            if pending.isEmpty {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { waiter = $0 }
                } onCancel: {
                    Task { @MainActor in self.wake() }
                }
            }
            number += 1
            let clients = pending
            pending.removeAll()
            for client in clients {
                client.frame(FrameTick(number: number))
            }
        }
    }

    /// Wakes the waiting test.
    private func wake() {
        waiter?.resume()
        waiter = nil
    }
}
