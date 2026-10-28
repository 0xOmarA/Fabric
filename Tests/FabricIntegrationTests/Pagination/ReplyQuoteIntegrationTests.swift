import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A reply's quote against tuwunel (DC 8.6, 8.8): Bob (nio) replies to his own older message, Alice's limited sync
/// stores only the reply, and her timeline's quote fetches the target with `GET /rooms/{roomId}/event/{eventId}`
/// through the owner's `EventLoader` and resolves to the text tuwunel returns.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(5)))
struct ReplyQuoteIntegrationTests {
    /// The reply's row first quotes a loading placeholder, then Bob's message as tuwunel holds it; the target is asked
    /// for once and stays out of the timeline's rows.
    @Test func replyToUnstoredMessageFetchesItFromTuwunelAndTheQuoteResolves() async throws {
        try await HistoryFixture.with(suite: "w102-replyquote") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "reply quote")
            let target = try await fixture.bob.sendText("lunch at noon?", to: room)
            try await fixture.bobSends(5, prefix: "filler", in: room)
            _ = try await fixture.bob.peer.send(
                "send_event",
                [
                    "room": .string(room.rawValue), "type": "m.room.message",
                    "content": ["msgtype": "m.text", "body": "sure", "m.relates_to": ["m.in_reply_to": ["event_id": .string(target.rawValue)]]],
                ])
            try await fixture.syncer.sync(limit: 1)

            // Act
            let observed = try await Self.observeQuote(fixture: fixture, room: room)
            let fetches = try await fixture.fabricRequests(startingWith: "/event/\(target.rawValue)")

            // Assert
            #expect(observed.placeholder == .missing(.fetching))
            #expect(observed.quote?.event == target)
            if case .shown(.message(let message))? = observed.quote?.target {
                #expect(message.document == RichContent.document(plainBody: "lunch at noon?"))
                #expect(message.header.sender == fixture.bob.account.userID)
            } else {
                Issue.record("the quote did not resolve: \(String(describing: observed.quote))")
            }
            #expect(fetches == 1)
            #expect(!observed.rowEvents.contains(target))
        }
    }

    /// Shows `room`'s timeline over the fixture's store and loader until the reply's quote resolves.
    @MainActor
    private static func observeQuote(fixture: HistoryFixture, room: RoomId) async throws -> ObservedQuote {
        let frames = QuoteFrames()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let context = TimelineContext(
            account: fixture.net.account, ownUser: fixture.alice, ownDevice: try DeviceId("REPLYQUOTE"), reader: fixture.readers, feed: fixture.feed, scheduler: frames,
            pagination: fixture.controller, events: fixture.loader, echoes: QuoteNoEchoes(), freshness: FreshnessBoard(), warm: WarmTimelines(),
            formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")))
        let timeline = TimelineModel(context: context, room: room, thread: .main)
        await frames.run { timeline.statistics.applications >= 1 }
        let placeholder = quote(in: timeline)?.target
        await frames.run { if case .shown = quote(in: timeline)?.target { true } else { false } }
        let rows = timeline.rows.compactMap { row -> EventId? in if case .item(.event(let event)) = row.id { event } else { nil } }
        return ObservedQuote(placeholder: placeholder, quote: quote(in: timeline), rowEvents: rows)
    }

    /// The quote of the timeline's first reply row.
    @MainActor
    private static func quote(in timeline: TimelineModel) -> ReplyQuote? {
        for row in timeline.rows {
            if case .message(let message) = row.content, case .to(let quote) = message.reply {
                return quote
            }
        }
        return nil
    }
}

/// What the timeline showed of the reply's quote.
private struct ObservedQuote: Sendable {
    /// The quote's target at the first frame.
    let placeholder: ReferencedEvent?
    /// The quote once resolved.
    let quote: ReplyQuote?
    /// The events of the timeline's rows then.
    let rowEvents: [EventId]
}

/// No outgoing items.
private struct QuoteNoEchoes: EchoSource {
    /// None.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        []
    }
}

/// A frame scheduler the test drives: a frame runs as soon as a client asked for one, so the test waits on the model's
/// own requests, never on a clock.
@MainActor
private final class QuoteFrames: FrameScheduling {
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
