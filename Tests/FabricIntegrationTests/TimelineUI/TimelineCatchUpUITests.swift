import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Testing

/// C53 with DC: a catch-up after 500 missed messages shown by the production timeline view, against tuwunel with
/// Bob's history written by nio; the oracle of the order is tuwunel's own `/messages`, paged as Alice.
@Suite(.serialized, .scratchDirectory)
struct TimelineCatchUpUITests {
    /// Fabric slept while Bob sent 500 messages; the catch-up sync is limited to 50. The timeline first shows the 50
    /// newest messages in server order at the live edge with a gap row right above them; scrolling to the gap fills
    /// it page by page, every window shown on the way holds runs of the server's order separated only by gap rows,
    /// and at the end the window shows the room from its start with no gap and the store holds the server's order.
    @Test func catchUpOf500MessagesShowsLatestWithGapThenFillsInOrder() async throws {
        try await HistoryFixture.with { fixture in
            // Arrange
            let room = try await fixture.sharedRoom(name: "catch-up")
            try await fixture.bobSends(3, prefix: "before", in: room)
            try await fixture.syncer.sync(limit: 50)
            let missed = try await fixture.bobSends(500, prefix: "missed", in: room)

            // Act
            try await fixture.syncer.sync(limit: 50)
            let observed = try await CatchUpUIRun.run(fixture: fixture, room: room)
            let server = try await fixture.serverOrder(of: room)
            let stored = try await fixture.storedOrder(of: room)

            // Assert
            #expect(observed.first.runs.last == missed.suffix(50).map(\.rawValue))
            #expect(observed.first.runs.count == 2)
            #expect(observed.first.atLiveEdge)
            #expect(observed.windows.count > 2)
            #expect(observed.windows.allSatisfy { Self.isOrdered($0.runs, in: server) })
            #expect(observed.windows.allSatisfy { Self.missedRunsAreContiguous($0.runs, missed: missed.map(\.rawValue)) })
            #expect(observed.last.runs.count == 1)
            #expect(observed.last.reachesStart)
            #expect(stored.mainGaps.isEmpty)
            #expect(stored.mainEvents == server)
        }
    }

    /// Whether the event rows of all runs, in display order, follow `order` (rows that collapse several events, such
    /// as membership runs, leave some events out, so this checks the order, and the missed messages' contiguity is
    /// checked separately).
    static func isOrdered(_ runs: [[String]], in order: [String]) -> Bool {
        let positions = runs.flatMap { $0 }.map { order.firstIndex(of: $0) ?? -1 }
        return !positions.contains(-1) && zip(positions, positions.dropFirst()).allSatisfy { $0 < $1 }
    }

    /// Whether, within each run, the missed messages it shows are a contiguous slice of what Bob sent: a run never
    /// skips a message, because a missing stretch can only be a gap row, which ends the run.
    static func missedRunsAreContiguous(_ runs: [[String]], missed: [String]) -> Bool {
        runs.allSatisfy { run in
            let positions = run.compactMap { missed.firstIndex(of: $0) }
            return zip(positions, positions.dropFirst()).allSatisfy { $1 == $0 + 1 }
        }
    }
}

/// The catch-up as the timeline view showed it.
struct CatchUpObservation: Sendable {
    /// The first window shown after the catch-up.
    let first: ShownWindow
    /// Every window shown while history filled.
    let windows: [ShownWindow]
    /// The last window shown.
    let last: ShownWindow
}

/// One window as the table showed it.
struct ShownWindow: Sendable {
    /// The event rows' IDs, in runs separated by gap rows.
    let runs: [[String]]
    /// Whether the viewport is at the live edge.
    let atLiveEdge: Bool
    /// Whether the window starts at the room's start.
    let reachesStart: Bool
    /// Whether a gap row is shown: one after the last event row starts no run, so the runs alone do not say it.
    let showsGap: Bool
}

/// Drives the timeline view through the catch-up on the main actor.
@MainActor
enum CatchUpUIRun {
    /// The most scroll rounds before giving up.
    static let rounds = 200

    /// Shows `room`, then scrolls to the first gap row (or to the top) until the window reaches the room's start, shows
    /// no gap row, and the store holds no gap in main. A window holds a few hundred rows, so it can reach the start with
    /// one run of events while a gap lies past its newer end, or with a gap row after its last event (which starts no
    /// run): the window alone never says the room is whole (the 2026-11-15 flake stopped at such a window with 100
    /// messages unfetched).
    static func run(fixture: HistoryFixture, room: RoomId) async throws -> CatchUpObservation {
        let harness = TimelineUIHarness(
            readers: fixture.readers, feed: fixture.feed, pagination: PaginationSource(fixture.controller), account: fixture.net.account, me: fixture.alice, room: room)
        defer { harness.close() }
        await harness.run { !harness.shownEvents.isEmpty && harness.scheduler.state == .paused }
        let first = shown(harness)
        var windows = [first]
        for _ in 0..<rounds {
            let current = shown(harness)
            if current.reachesStart, current.runs.count == 1, !current.showsGap, try await fixture.storedOrder(of: room).mainGaps.isEmpty {
                break
            }
            let applications = harness.timeline.statistics.applications
            if let gap = harness.timeline.displayed.firstIndex(where: { if case .gap = $0.content { true } else { false } }) {
                harness.reveal(row: gap)
            } else {
                harness.scrollToTop()
            }
            await harness.run {
                harness.timeline.statistics.applications > applications && harness.model.backward == .idle
                    && harness.timeline.gapRequestsInFlight == 0 && harness.scheduler.state == .paused
            }
            windows.append(shown(harness))
        }
        return CatchUpObservation(first: first, windows: windows, last: shown(harness))
    }

    /// The window the table shows now.
    private static func shown(_ harness: TimelineUIHarness) -> ShownWindow {
        var runs: [[String]] = [[]]
        for item in harness.timeline.displayed {
            switch (item.id, item.content) {
            case (_, .gap):
                if !(runs.last?.isEmpty ?? true) {
                    runs.append([])
                }
            case (.item(.event(let event)), _):
                runs[runs.count - 1].append(event.rawValue)
            default:
                continue
            }
        }
        let reachesStart: Bool =
            if case .loaded(let loaded) = harness.model.content, case .boundary = loaded.output.older { true } else { false }
        let showsGap = harness.timeline.displayed.contains { if case .gap = $0.content { true } else { false } }
        return ShownWindow(runs: runs.filter { !$0.isEmpty }, atLiveEdge: harness.isAtBottom, reachesStart: reachesStart, showsGap: showsGap)
    }
}
