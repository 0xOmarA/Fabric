import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// C97: poison events cannot break the room. Bob sends a seeded corpus of 10,000 hostile events through tuwunel;
/// Alice's store pages the whole history in through DC's pagination; the production timeline view then scrolls from
/// the live edge to the room's start and every row is rendered.
@Suite(.serialized, .scratchDirectory)
struct TimelineFuzzUITests {
    /// Every one of the 10,000 events renders as one row with a height and a VoiceOver label; content that fails its
    /// schema and unknown types render as unsupported rows, everything else as its message or media row; nothing
    /// crashes and no row is missing.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(30))) func fuzzCorpusOf10000EventsRendersEveryRow() async throws {
        try await HistoryFixture.with(suite: "w112-fuzz") { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "fuzz")
            try await fixture.syncer.sync(limit: 50)
            let sent = try await FuzzSender.send(PoisonCorpus.events(), to: room, in: fixture)
            try await fixture.syncer.sync(limit: 50)
            try await FuzzSender.fillHistory(of: room, in: fixture)

            // Act
            let rendered = try await FuzzUIRun.scrollEndToEnd(fixture: fixture, room: room)

            // Assert
            let missing = sent.filter { rendered[.item(.event($0.event))] == nil }
            let wrongKind = sent.filter { event in
                guard let row = rendered[.item(.event(event.event))] else {
                    return false
                }
                switch event.expectation {
                case .row: return row.isUnsupported
                case .unsupported: return !row.isUnsupported
                }
            }
            #expect(sent.count == PoisonCorpus.count)
            #expect(missing.isEmpty, "\(missing.prefix(5).map(\.index))")
            #expect(wrongKind.isEmpty, "\(wrongKind.prefix(5).map(\.index))")
            #expect(rendered.values.allSatisfy { $0.height > 0 })
            #expect(rendered.values.allSatisfy { !$0.label.isEmpty })
        }
    }
}

/// One sent corpus event.
struct SentPoison: Sendable {
    /// Its index in the corpus.
    let index: Int
    /// Its event ID.
    let event: EventId
    /// How it must render.
    let expectation: RowExpectation
}

/// Sends the corpus as Bob and pages it into Alice's store.
enum FuzzSender {
    /// Requests in flight at once.
    static let parallel = 8

    /// Sends every event of `corpus` into `room` as Bob, `parallel` at a time; returns each event's ID.
    static func send(_ corpus: [PoisonEvent], to room: RoomId, in fixture: HistoryFixture) async throws -> [SentPoison] {
        try await withThrowingTaskGroup(of: SentPoison.self) { group in
            var sent: [SentPoison] = []
            for (index, event) in corpus.enumerated() {
                if index >= parallel, let done = try await group.next() {
                    sent.append(done)
                }
                group.addTask {
                    let response = try await fixture.net.instance.request(
                        RawAdminRequest(
                            method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/send/\(event.type)/fuzz\(index)", body: try event.body()),
                        as: fixture.bob.account
                    ).requiring(status: 200..<300, path: "send")
                    return SentPoison(index: index, event: try response.document().root.decode(EventId.self, at: "event_id"), expectation: event.expectation)
                }
            }
            for try await done in group {
                sent.append(done)
            }
            return sent.sorted { $0.index < $1.index }
        }
    }

    /// Pages `room`'s history into the store through DC's pagination controller until no gap remains.
    static func fillHistory(of room: RoomId, in fixture: HistoryFixture) async throws {
        for _ in 0..<500 {
            guard let gap = try await fixture.storedOrder(of: room).mainGaps.first.flatMap(GapIDs.parse) else {
                return
            }
            _ = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(500)))
        }
    }
}

/// Scrolls the production timeline view from the live edge to the room's start.
@MainActor
enum FuzzUIRun {
    /// The most window moves before giving up.
    static let rounds = 400

    /// Shows `room`, scrolls through every window from the live edge to the start, and returns every row rendered.
    static func scrollEndToEnd(fixture: HistoryFixture, room: RoomId) async throws -> [TimelineRowID: RenderedRow] {
        let harness = TimelineUIHarness(
            readers: fixture.readers, feed: fixture.feed, pagination: fixture.controller, account: fixture.net.account, me: fixture.alice, room: room)
        defer { harness.close() }
        await harness.run { !harness.shownEvents.isEmpty && harness.scheduler.state == .paused }
        for _ in 0..<rounds {
            let applications = harness.timeline.statistics.applications
            harness.scrollUpward()
            if case .loaded(let loaded) = harness.model.content, case .boundary = loaded.output.older {
                break
            }
            await harness.run { harness.timeline.statistics.applications > applications && harness.scheduler.state == .paused }
        }
        harness.scrollThrough()
        return harness.rendered
    }
}
