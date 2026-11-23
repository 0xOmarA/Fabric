import AppKit
import FabricAPI
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// History behind gaps, read through the production timeline view in a real window (ES 1.8.5; DC 7.4): Alice's store is
/// filled by `/sync` answers of a `ServerModel` that caps each room's timeline and leaves a gap with `prev_batch`, and
/// her pages come from its `/messages` through the real pagination controller. Each test reads the conversation as a
/// person does, scrolling a screen at a time or not at all, and the oracle is the server's own order of Bob's messages.
///
/// A held report (`HeldReports`) lets a request's answer reach the view only after the frame that showed its pages, which
/// is what happens whenever a demand pages more than once or the view's frame comes first: the case in which an ask made
/// while the pages arrived was lost (the D7 defect, entry 4).
@Suite(.serialized, .scratchDirectory)
@MainActor
struct TimelineGapUITests {
    /// The D7 shape: a conversation of 60 messages whose first sync gave the 20 newest with a gap above them. The reader
    /// goes straight to the top, where the gap row is, and the first page arrives while they look at it. The messages on
    /// screen stay where they were: every row that kept its height keeps its top, and the message below the gap, which
    /// joins the run of Bob's older messages and loses its sender line, keeps its bottom. Reading on up (Page Up, which
    /// no longer moves at the top) brings every older message by itself, in the server's order, with no gap row left.
    @Test func gapAtTheTopLoadsAllHistoryAsTheReaderScrollsUpKeepingTheirPlace() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 20)
        try await world.bobSends(60, prefix: "history")
        try await world.sync()
        let reader = GapReader(world: world, holding: true)
        defer { reader.close() }
        await reader.open()
        let messages = world.serverMessages
        let firstShown = try #require(reader.harness.shownEvents.first { messages.contains($0) })

        // Act
        reader.harness.scrollToTop()
        let before = reader.harness.eventPlaces()
        await reader.rest()
        let after = reader.harness.eventPlaces(onScreenOnly: false)
        await reader.readUp()

        // Assert
        #expect(before[firstShown] != nil)
        #expect(TimelineUIHarness.moves(from: before, to: after).isEmpty, "\(TimelineUIHarness.moves(from: before, to: after))")
        #expect(reader.harness.shownEvents.filter { messages.contains($0) } == messages, "\(reader.probe)")
        #expect(reader.harness.shownGaps == 0)
    }

    /// The D7 shape on the real app: the pages a gap's first request brings hold only messages the store already has (a
    /// first sync's gap whose token points into history a later sync placed), so the request spends its budget, moves the
    /// gap on and changes no row. The gap is asked again all the same, by itself, and its history then loads: every
    /// message shows in the server's order with no gap left and nothing pressed.
    @Test func gapWhosePagesBringOnlyStoredMessagesIsAskedAgainByItself() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 20)
        try await world.bobSends(60, prefix: "history")
        try await world.sync()
        let stored = try await world.newestPage(limit: 10)
        for _ in 0..<10 {
            world.server.enqueue(.response(ServerResponse(status: 200, body: .bytes(stored, contentType: "application/json"))), for: GapWorld.messages)
        }
        let reader = GapReader(world: world, holding: false)
        defer { reader.close() }
        await reader.open()
        let messages = world.serverMessages

        // Act
        await reader.rest()
        await reader.readUp()

        // Assert
        #expect(world.pageRequests > 10)
        #expect(reader.harness.shownEvents.filter { messages.contains($0) } == messages, "\(reader.probe)")
        #expect(reader.harness.shownGaps == 0)
    }

    /// A gap in the middle after being away: 20 messages were read, then 60 arrived while Alice was away and the sync
    /// gave the 30 newest. While the page behind the gap is on its way the reader puts the gap row at the top of the
    /// screen; the history arrives above the message below it, and the messages on screen stay where they were (a row
    /// that kept its height keeps its top, the message below the gap, which loses its sender line, keeps its bottom).
    /// Reading up closes the gap against the messages read before, in the server's order.
    @Test func gapInTheMiddleFillsAboveTheMessageTheReaderReads() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 30)
        try await world.bobSends(20, prefix: "read")
        try await world.sync()
        let reader = GapReader(world: world, holding: false)
        defer { reader.close() }
        await reader.open()
        world.server.hold(GapWorld.messages)
        try await world.bobSends(60, prefix: "away")
        try await world.sync()
        await reader.showStored()
        _ = await world.server.awaitRequest(GapWorld.messages)
        let messages = world.serverMessages
        let gap = try #require(reader.harness.firstGapRow)
        let below = try #require(reader.harness.timeline.displayed[(gap + 1)...].compactMap { item -> String? in
            if let event = item.shownEvent, messages.contains(event.rawValue) { event.rawValue } else { nil }
        }.first)

        // Act
        reader.harness.scroll(rowToTop: gap)
        let before = reader.harness.eventPlaces()
        world.server.release(GapWorld.messages)
        await reader.rest()
        let after = reader.harness.eventPlaces(onScreenOnly: false)
        await reader.readUp()
        await reader.readDown()

        // Assert
        #expect(before[below] != nil)
        #expect(TimelineUIHarness.moves(from: before, to: after).isEmpty, "\(TimelineUIHarness.moves(from: before, to: after))")
        #expect(reader.harness.shownEvents.filter { messages.contains($0) } == messages)
        #expect(reader.harness.shownGaps == 0)
    }

    /// The owner's report of 2026-11-22: scrolling up loaded so few messages that the next scroll loaded again at once. The
    /// first sync gave the 60 newest of 1,000 messages, more than the window shows; the reader scrolls up six screens, a
    /// screen at a time. The page asked for when the gap comes within reach holds enough that the rest is read from rows
    /// already on the device: one request for six screens.
    @Test func readingSixScreensUpAsksTheServerOnce() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 60)
        try await world.bobSends(1_000, prefix: "history")
        try await world.sync()
        let reader = GapReader(world: world, holding: false)
        defer { reader.close() }
        await reader.open()
        await reader.rest()
        let atOpen = world.pageRequests

        // Act
        for _ in 0..<6 {
            reader.harness.scrollUpOneScreen()
            await reader.rest()
        }

        // Assert
        #expect(atOpen == 0)
        #expect(world.pageRequests == 1, "\(world.pageRequests) requests while reading six screens up; \(reader.harness.timeline.displayed.count) rows drawn in \(reader.harness.timeline.table.rowsHeight) points, a screen of \(reader.harness.clip?.bounds.height ?? 0); pages \(world.server.exchanges(matching: GapWorld.messages).map { $0.request.queryValue("limit") ?? "-" }); \(reader.probe)")
    }

    /// Two gaps in a row (each sync gave the 12 newest events: the first sync's reach the room's creation and leave no
    /// gap above it, then one gap above each of the two later runs of 20 messages), all within reach of the screen,
    /// and nobody scrolls: they fill one after the other by themselves, one request at a time, and the conversation
    /// shows every message in the server's order.
    @Test func twoGapsNearTheScreenAllFillWithoutScrolling() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 12)
        try await world.bobSends(3, prefix: "first")
        try await world.sync()
        try await world.bobSends(20, prefix: "second")
        try await world.sync()
        try await world.bobSends(20, prefix: "third")
        try await world.sync()
        let reader = GapReader(world: world, holding: true)
        defer { reader.close() }
        await reader.open()
        let messages = world.serverMessages
        let gapsBefore = reader.harness.shownGaps

        // Act
        await reader.rest()

        // Assert
        #expect(gapsBefore == 2)
        #expect(world.pageRequests <= 4)
        #expect(reader.harness.shownEvents.filter { messages.contains($0) } == messages)
        #expect(reader.harness.shownGaps == 0)
        #expect(reader.harness.timeline.statistics.gapRequests <= 4)
    }

    /// The owner's report of 2026-11-22: "Load missing messages" sometimes did nothing. Two gaps are near the screen;
    /// the server has not yet answered the page the window asked for by itself, and the reader presses the other gap's
    /// button: that gap shows it is loading at once and its page is asked for, and once the server answers every message
    /// shows in the server's order.
    @Test func pressingAGapWhileAnotherLoadsAsksForIt() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 12)
        try await world.bobSends(3, prefix: "first")
        try await world.sync()
        try await world.bobSends(20, prefix: "second")
        try await world.sync()
        try await world.bobSends(20, prefix: "third")
        try await world.sync()
        world.server.hold(GapWorld.messages)
        let reader = GapReader(world: world, holding: false)
        defer { reader.close() }
        await reader.open()
        await reader.harness.run { reader.harness.timeline.gapRequestsInFlight == 1 }
        let timeline = reader.harness.timeline
        let rows = timeline.displayed.indices.filter { reader.gapItem(at: $0) != nil }
        let idle = try #require(rows.first { row in
            reader.gapItem(at: row).map { timeline.historyActivity(of: $0.gap) == .idle } ?? false
        })
        let pressed = try #require(reader.gapItem(at: idle))
        let messages = world.serverMessages

        // Act
        timeline.perform(.loadMissing, on: timeline.displayed[idle])
        let activity = timeline.historyActivity(of: pressed.gap)
        world.server.release(GapWorld.messages)
        await reader.rest()
        await reader.readUp()

        // Assert
        #expect(rows.count == 2)
        #expect(activity == .loading(pressed.gap))
        #expect(reader.harness.shownEvents.filter { messages.contains($0) } == messages)
        #expect(reader.harness.shownGaps == 0)
    }

    /// The reader opens the conversation at the first of 40 messages they read before 80 more arrived and the sync gave
    /// the 60 newest, and reads down. Coming within reach of the gap below what they read, it is paged forward from its
    /// older side (`dir=f`): the missing messages arrive right after the ones they read, which keep their place.
    @Test func gapBelowTheReaderIsPagedForwardFromWhatTheyRead() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 60)
        try await world.bobSends(40, prefix: "read")
        try await world.sync()
        let read = world.serverMessages
        try await world.bobSends(80, prefix: "away")
        try await world.sync()
        let first = try #require(read.first)
        let reader = GapReader(world: world, holding: false, height: 150, anchor: .around(try EventId(first)))
        defer { reader.close() }
        await reader.open()
        await reader.rest()
        let pagesBeforeReadingDown = world.pageRequests
        let gap = try #require(reader.harness.timeline.displayed.indices.last { index in
            if case .gap = reader.harness.timeline.displayed[index].content { true } else { false }
        })

        // Act
        reader.harness.scroll(bottomAbove: gap, by: 20)
        let readMessage = try #require(read.last { (reader.harness.offset(ofEvent: $0) ?? -1) >= 0 })
        let before = try #require(reader.harness.offset(ofEvent: readMessage))
        await reader.rest()
        let after = reader.harness.offset(ofEvent: readMessage)
        let directions = world.server.exchanges(matching: GapWorld.messages).dropFirst(pagesBeforeReadingDown).map { $0.request.queryValue("dir") }
        let messages = world.serverMessages
        let shown = reader.harness.shownEvents.filter { messages.contains($0) }

        // Assert
        #expect(directions.first == "f")
        #expect(after == before)
        #expect(Array(shown.prefix(read.count + 10)) == Array(messages.prefix(read.count + 10)))
    }

    /// Two gaps, of which the newer one the server says is empty (`/messages` answers no events and no `end`): its row
    /// goes away, the older gap then fills by itself, and no request is sent again however long the reader stays and
    /// scrolls.
    @Test func gapTheServerSaysIsEmptyGoesAwayAndTheNextOneFills() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 12)
        try await world.bobSends(3, prefix: "first")
        try await world.sync()
        try await world.bobSends(20, prefix: "second")
        try await world.sync()
        try await world.bobSends(20, prefix: "third")
        try await world.sync()
        world.server.enqueue(.response(.ok(["chunk": [], "start": "m0"])), for: GapWorld.messages)
        let reader = GapReader(world: world, holding: true)
        defer { reader.close() }
        await reader.open()

        // Act
        await reader.rest()
        let gapsAfterRest = reader.harness.shownGaps
        let requestsAtRest = world.pageRequests
        await reader.readUp()
        reader.harness.scrollThrough()
        await reader.rest()

        // Assert
        #expect(gapsAfterRest == 0)
        #expect(reader.harness.shownGaps == 0)
        #expect(requestsAtRest >= 2)
        #expect(world.pageRequests == requestsAtRest)
    }

    /// The page behind the gap at the top fails (a server error): the gap row says it could not load and offers Try
    /// Again, and nothing is asked again by itself while the reader scrolls. Try Again (the row's button, its keyboard and
    /// Accessibility action alike perform `loadMissing`) loads the history at once, inside the retry policy's wait, which
    /// the clock never leaves: a person who asks is never made to wait it out with nothing sent.
    @Test func failingPageStaysFailedUntilTryAgainLoadsIt() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 10)
        try await world.bobSends(15, prefix: "history")
        try await world.sync()
        world.server.enqueue(.response(.matrixError(status: 500, errcode: "M_UNKNOWN", message: "failing for the test")), for: GapWorld.messages)
        let reader = GapReader(world: world, holding: false)
        defer { reader.close() }
        await reader.open()
        let messages = world.serverMessages

        // Act
        reader.harness.scrollToTop()
        await reader.rest()
        await reader.readUp()
        let gapRow = try #require(reader.harness.firstGapRow)
        let gap = try #require(reader.gapItem(at: gapRow))
        let failed = reader.harness.timeline.historyActivity(of: gap.gap)
        let requestsWhileFailed = world.pageRequests
        reader.harness.timeline.perform(.loadMissing, on: reader.harness.timeline.displayed[gapRow])
        let pressed = "\(reader.harness.timeline.historyActivity(of: gap.gap)) asks \(reader.harness.timeline.statistics.gapRequests)"
        await reader.rest()
        let afterRetry = "pressed \(pressed) pages \(world.server.exchanges(matching: GapWorld.messages).map { "\($0.request.queryValue("from") ?? "-") \($0.disposition)" }) gap \(reader.harness.firstGapRow.flatMap(reader.gapItem(at:)).map { "\(reader.harness.timeline.historyActivity(of: $0.gap)) \($0.fill)" } ?? "none") rows \(reader.harness.timeline.displayed.count)"
        await reader.readUp()

        // Assert
        #expect(failed == .failing(gap.gap, .serverTransient))
        #expect(requestsWhileFailed == 1)
        #expect(reader.harness.shownEvents.filter { messages.contains($0) } == messages, "\(afterRetry) \(reader.probe)")
        #expect(reader.harness.shownGaps == 0)
    }
}

/// A person reading one world's room in the production timeline view.
@MainActor
final class GapReader {
    /// The view and model.
    let harness: TimelineUIHarness
    /// The reports held until their pages showed.
    let reports: HeldReports
    /// The world.
    let world: GapWorld
    /// The store's commits that change a timeline, which the window reads again.
    private let timelineCommits: ChangeSubscription
    /// The version of the newest of them.
    private var newestTimelineCommit: StoreVersion?

    /// A reader of `world`'s room in a window `height` points high, opened at `anchor`, whose pagination reports are held
    /// until their pages showed when `holding`.
    init(world: GapWorld, holding: Bool, height: CGFloat = 600, anchor: TimelineAnchor = .liveEnd) {
        self.world = world
        timelineCommits = world.feed.subscribe([.timeline])
        reports = HeldReports(world.controller, holding: holding)
        harness = TimelineUIHarness(
            readers: world.readers, feed: world.feed, pagination: reports, account: world.account, me: world.alice.userId, room: world.room,
            height: height, anchor: anchor)
        // A held report changes what `rest` waits for without asking for a frame: it wakes the wait for the next frame,
        // which looks again, without marking the source running behind the scheduler's back.
        let frames = harness.frames
        reports.wakeOnHold { frames.wake() }
    }

    /// Runs frames until the room's rows show.
    func open() async {
        await harness.run { !harness.shownEvents.isEmpty && harness.scheduler.state == .paused && harness.model.queryTasks <= 1 }
    }

    /// Runs frames until nothing is under way: no history request of the view or the model loads, no report is held, the
    /// rows query has nothing to read and no frame is wanted. A held report is let go once the frame after its pages ran.
    /// Answers whether it got there within its 200 rounds.
    @discardableResult
    func rest() async -> Bool {
        for _ in 0..<200 {
            await harness.run { reports.held > 0 || atRest }
            await showStored()
            if reports.held > 0 {
                reports.releaseAll()
                continue
            }
            if atRest, reports.held == 0 {
                return true
            }
        }
        return false
    }

    /// Runs frames until the window shows what the store holds now: the model applied a read at the version of the newest
    /// commit that changed the room's timeline (the world has one room) or a newer one, and no frame is wanted. A commit
    /// is published before the write that made it returns, so this is the moment the pages committed so far are on
    /// screen (a test that only looked for a wanted frame could look in the instant between a commit and the frame it
    /// asks for).
    func showStored() async {
        for record in timelineCommits.drain() where newestTimelineCommit.map({ record.version > $0 }) ?? true {
            newestTimelineCommit = record.version
        }
        guard let latest = newestTimelineCommit else {
            return
        }
        await harness.run {
            guard case .loaded(let loaded) = harness.model.content else {
                return false
            }
            return loaded.version >= latest && harness.model.queryTasks <= 1 && !harness.timeline.isPreparingRows
                && harness.scheduler.state == .paused
        }
    }

    /// Pages up a screen at a time, resting after each, until the window reaches the room's start or 60 screens.
    func readUp() async {
        for _ in 0..<60 {
            await rest()
            if case .loaded(let loaded) = harness.model.content, case .boundary = loaded.output.older, harness.shownGaps == 0 {
                return
            }
            harness.scrollUpOneScreen()
        }
        await rest()
    }

    /// The private states that decide whether the window reads and draws again, by reflection (a note on a failure).
    var probe: String {
        func fields(_ subject: Any, _ names: [String]) -> String {
            Mirror(reflecting: subject).children.filter { names.contains($0.label ?? "") }.map { "\($0.label ?? "?")=\($0.value)" }
                .joined(separator: " ")
        }
        let query = Mirror(reflecting: harness.model).children.first { $0.label == "query" }?.value
        let live = query.map { fields($0, ["running", "frameRequest", "demand", "lastJob"]) } ?? "-"
        let version: String = if case .loaded(let loaded) = harness.model.content { "\(loaded.version.commitSeq)" } else { "-" }
        return "view[\(fields(harness.timeline, ["frameRequest", "layoutJob", "prepareJob", "revision"]))] query[\(live)] shown=\(version) newest=\(newestTimelineCommit.map { "\($0.commitSeq)" } ?? "-") scheduler[\(fields(harness.scheduler, ["pending", "sourceState"]))] frames[\(fields(harness.frames, ["running"]))] rows=\(harness.timeline.displayed.count) modelRows=\(harness.model.rows.count)"
    }

    /// Reads down from where the reader is a screen at a time, resting after each, until the window shows no gap or 60
    /// screens.
    func readDown() async {
        for _ in 0..<60 {
            await rest()
            guard harness.shownGaps > 0, let clip = harness.clip else {
                return
            }
            let y = min(clip.documentVisibleRect.minY + clip.bounds.height, max(harness.timeline.table.bounds.height - clip.bounds.height, 0))
            clip.scroll(to: NSPoint(x: 0, y: y))
            harness.timeline.view.layoutSubtreeIfNeeded()
        }
    }

    /// The gap item at `row`.
    func gapItem(at row: Int) -> GapItem? {
        if case .gap(let gap) = harness.timeline.displayed[row].content { gap } else { nil }
    }

    /// Whether nothing is under way.
    private var atRest: Bool {
        let loading = if case .loading = harness.model.backward { true } else { false }
        return !loading && harness.timeline.gapRequestsInFlight == 0 && harness.model.queryTasks <= 1 && !harness.timeline.isPreparingRows
            && harness.scheduler.state == .paused
    }

    /// Closes the window and the world.
    func close() {
        harness.close()
        reports.releaseAll()
    }
}

/// The pagination controller with its reports held, when asked, until the test lets them go: the pages are committed
/// (and shown at the next frame) before the view hears that the request ended, as with any demand that pages twice.
final class HeldReports: PaginationRequesting {
    /// The controller.
    private let inner: PaginationController
    /// Whether reports are held.
    private let holding: Bool
    /// The held reports' continuations, and the waits for a report to be held.
    private let waiting = Mutex(HeldState())
    /// Called on the main actor each time a report is held.
    private let onHold = Mutex<(@MainActor @Sendable () -> Void)?>(nil)

    /// `inner`, its reports held when `holding`.
    init(_ inner: PaginationController, holding: Bool) {
        self.inner = inner
        self.holding = holding
    }

    /// Runs the demand, then waits to be let go when holding.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        let result = await inner.paginate(demand)
        if holding {
            await withCheckedContinuation { continuation in
                let woken = waiting.withLock { state in
                    state.held.append(continuation)
                    defer { state.untilHeld.removeAll() }
                    return state.untilHeld
                }
                for wait in woken {
                    wait.resume()
                }
                let wake = onHold.withLock { $0 }
                Task { @MainActor in wake?() }
            }
        }
        return result
    }

    /// Forgets the gap's retry wait in the controller.
    func retryNow(_ gap: HistoryGap) async {
        await PaginationSource(inner).retryNow(gap)
    }

    /// Calls `wake` on the main actor each time a report is held.
    func wakeOnHold(_ wake: @escaping @MainActor @Sendable () -> Void) {
        onHold.withLock { $0 = wake }
    }

    /// The reports held now.
    var held: Int {
        waiting.withLock { $0.held.count }
    }

    /// Returns once a report is held: at once when one is, else when the next one is. It runs no frame, so a test can
    /// wait for a request's pages to be stored and its end held while the window has not read them.
    func untilHeld() async {
        await withCheckedContinuation { continuation in
            let now = waiting.withLock { state in
                guard state.held.isEmpty else {
                    return true
                }
                state.untilHeld.append(continuation)
                return false
            }
            if now {
                continuation.resume()
            }
        }
    }

    /// Lets every held report go.
    func releaseAll() {
        let held = waiting.withLock { state in
            defer { state.held.removeAll() }
            return state.held
        }
        for continuation in held {
            continuation.resume()
        }
    }
}

/// The reports `HeldReports` holds, and the waits for one to be held.
private struct HeldState {
    /// The held reports' continuations.
    var held: [CheckedContinuation<Void, Never>] = []
    /// The waits for a report to be held (`HeldReports.untilHeld()`).
    var untilHeld: [CheckedContinuation<Void, Never>] = []
}
