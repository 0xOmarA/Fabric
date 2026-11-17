import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestTime
import FabricTextLayout
import FabricUI
import Foundation
import Synchronization

/// The production timeline view in a real window (never ordered on screen) over an account store that tuwunel's
/// responses fill: `TimelineViewController` over `TimelineModel`, with the real pagination controller behind the
/// model, frames driven by hand so the test counts them, and the attention publisher, the timeline and the announcer on
/// one manual clock that nobody advances: their readings never move, so no dwell or announcement delay ends by itself.
/// The timeline's echo clock is moved by hand (`echoes`), so a linked message's bound ends only when a test says so.
@MainActor
final class TimelineUIHarness {
    /// The frame source the test drives.
    let frames = TimelineUIFrames()
    /// The clock of the window's instants: nobody moves it.
    let time = ManualTimeSource()
    /// The timeline's echo clock (a linked message's bound): only a test moves it, with `advance(by:)`.
    let echoes = HandEchoClock()
    /// The scheduler over it.
    let scheduler: FrameScheduler
    /// The window.
    let window: NSWindow
    /// The timeline controller.
    let timeline: TimelineViewController
    /// The model shown.
    let model: TimelineModel
    /// Every row the table configured a view for, by identity.
    private(set) var rendered: [TimelineRowID: RenderedRow] = [:]

    /// A window showing `room` of the store read by `readers` and `feed`, paginating through `pagination`.
    init(
        readers: ReaderPool, feed: ChangeFeed, pagination: any PaginationRequesting, account: AccountKey, me: UserId, room: RoomId,
        height: CGFloat = 600, anchor: TimelineAnchor = .liveEnd
    ) {
        _ = NSApplication.shared
        scheduler = FrameScheduler(source: frames)
        let poster = TimelineUIPoster()
        let instants = TimeSourceInstantClock(time.timeSource)
        let publisher = AttentionPublisher(scheduler: scheduler, clock: instants, sink: TimelineUIAttentionSink())
        let environment = TimelineEnvironment(
            scheduler: scheduler,
            textLayout: TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .standard),
            publisher: publisher, clock: instants,
            announcer: NewMessageAnnouncer(clock: instants, screenReader: TimelineUINoScreenReader(), poster: poster), poster: poster,
            actions: TimelineUIActions(), media: nil, locale: Locale(identifier: "en_US_POSIX"), typing: { _ in .notHandled })
        timeline = TimelineViewController(environment: environment)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let context = TimelineContext(
            account: account, ownUser: me, ownDevice: try! DeviceId("TIMELINEUI"), reader: readers, feed: feed, scheduler: scheduler, pagination: pagination, events: TimelineUINoFetches(), retryClock: time.timeSource.continuous,
            echoes: TimelineUINoEchoes(),
            freshness: FreshnessBoard(), warm: WarmTimelines(), formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")),
            clock: echoes)
        model = TimelineModel(context: context, room: room, thread: .main, anchor: anchor)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: height), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = timeline
        window.setContentSize(NSSize(width: 800, height: height))
        window.layoutIfNeeded()
        timeline.show(model, history: pagination)
    }

    /// The scroll view's clip view.
    var clip: NSClipView? {
        timeline.view.subviews.compactMap { $0 as? NSScrollView }.first?.contentView
    }

    /// Runs frames until `done` holds, recording the rows on screen after each refresh.
    func run(until done: () -> Bool) async {
        while !done(), !Task.isCancelled {
            await frames.untilRunning()
            frames.refresh()
            layout()
            recordLoadedRows()
        }
    }

    /// Scrolls to the top of the table, which asks the model for older history.
    func scrollToTop() {
        clip?.scroll(to: .zero)
        layout()
        recordLoadedRows()
    }

    /// Scrolls from the current position up to the top a screen at a time, as a reader scrolling back does, recording
    /// every row's view; near the top the timeline asks for older rows.
    func scrollUpward() {
        guard let clip else {
            return
        }
        var y = clip.documentVisibleRect.minY
        while true {
            clip.scroll(to: NSPoint(x: 0, y: max(y, 0)))
            layout()
            recordLoadedRows()
            guard y > 0 else {
                return
            }
            y -= max(clip.bounds.height, 1)
        }
    }

    /// Scrolls up by one screen, as a reader's Page Up does: at the top it does not move.
    func scrollUpOneScreen() {
        guard let clip else {
            return
        }
        clip.scroll(to: NSPoint(x: 0, y: max(clip.documentVisibleRect.minY - max(clip.bounds.height, 1), 0)))
        layout()
        recordLoadedRows()
    }

    /// Scrolls so `row`'s top is the viewport's top (as far as the document allows).
    func scroll(rowToTop row: Int) {
        guard let clip else {
            return
        }
        let maximum = max(timeline.table.bounds.height - clip.bounds.height, 0)
        clip.scroll(to: NSPoint(x: 0, y: min(max(timeline.table.rect(ofRow: row).minY, 0), maximum)))
        layout()
        recordLoadedRows()
    }

    /// Scrolls so the viewport's bottom is `margin` points above `row`'s top, as a reader reading down toward it.
    func scroll(bottomAbove row: Int, by margin: CGFloat) {
        guard let clip else {
            return
        }
        clip.scroll(to: NSPoint(x: 0, y: max(timeline.table.rect(ofRow: row).minY - margin - clip.bounds.height, 0)))
        layout()
        recordLoadedRows()
    }

    /// The offset of the row of the event `event` from the viewport's top (negative above it), or nil when it is not
    /// shown.
    func offset(ofEvent event: String) -> CGFloat? {
        guard let clip, let index = timeline.displayed.firstIndex(where: { if case .item(.event(let id)) = $0.id { id.rawValue == event } else { false } })
        else {
            return nil
        }
        return timeline.table.rect(ofRow: index).minY - clip.documentVisibleRect.minY
    }

    /// Where the rows of events sit: each one's top as an offset from the viewport's top and its height, for the rows on
    /// screen (or every row).
    func eventPlaces(onScreenOnly: Bool = true) -> [String: EventRowPlace] {
        guard let clip else {
            return [:]
        }
        let viewport = clip.documentVisibleRect
        var places: [String: EventRowPlace] = [:]
        for (index, item) in timeline.displayed.enumerated() {
            guard case .item(.event(let id)) = item.id else {
                continue
            }
            let rect = timeline.table.rect(ofRow: index)
            if onScreenOnly, !rect.intersects(viewport) {
                continue
            }
            places[id.rawValue] = EventRowPlace(offset: rect.minY - viewport.minY, height: rect.height)
        }
        return places
    }

    /// What moved between `before` (rows on screen) and `after` (every row), as a reader sees it: a row that kept its
    /// height must keep its top; a row whose height changed (a message that joined the run above it and lost its sender
    /// line) must keep its bottom when it lies right above a row that kept its place. Empty when nothing moved; also says
    /// so when no row on screen kept its height, which would leave nothing to compare.
    static func moves(from before: [String: EventRowPlace], to after: [String: EventRowPlace]) -> [String] {
        var found: [String] = []
        var kept = 0
        for (event, was) in before {
            guard let now = after[event] else {
                continue
            }
            if abs(now.height - was.height) < 0.5 {
                kept += 1
                if abs(now.offset - was.offset) > 0.5 {
                    found.append("\(event) kept its height and moved from \(was.offset) to \(now.offset)")
                }
            } else if let next = before.first(where: { abs($0.value.offset - (was.offset + was.height)) < 0.5 }),
                let nextNow = after[next.key], abs(nextNow.height - next.value.height) < 0.5,
                abs((now.offset + now.height) - (was.offset + was.height)) > 0.5
            {
                found.append("\(event) changed height and its bottom moved from \(was.offset + was.height) to \(now.offset + now.height)")
            }
        }
        if kept == 0 {
            found.append("no row on screen kept its height")
        }
        return found
    }

    /// The index of the first gap row shown.
    var firstGapRow: Int? {
        timeline.displayed.firstIndex { if case .gap = $0.content { true } else { false } }
    }

    /// Scrolls `row` into view, which asks for a gap row's history when it is one.
    func reveal(row: Int) {
        timeline.table.scrollRowToVisible(row)
        layout()
        recordLoadedRows()
    }

    /// Scrolls through the whole table from top to bottom a screen at a time, recording every row's view.
    func scrollThrough() {
        guard let clip else {
            return
        }
        var y: CGFloat = 0
        repeat {
            clip.scroll(to: NSPoint(x: 0, y: y))
            layout()
            recordLoadedRows()
            y += max(clip.bounds.height, 1)
        } while y < timeline.table.bounds.height
    }

    /// The event IDs of the event rows shown, in order.
    var shownEvents: [String] {
        timeline.displayed.compactMap { item in
            if case .item(.event(let event)) = item.id { event.rawValue } else { nil }
        }
    }

    /// The gap rows shown.
    var shownGaps: Int {
        timeline.displayed.filter { if case .gap = $0.content { true } else { false } }.count
    }

    /// Whether the viewport's bottom is at the last row.
    var isAtBottom: Bool {
        guard let clip else {
            return false
        }
        return clip.documentVisibleRect.maxY >= timeline.table.bounds.height - 2
    }

    /// Closes the window.
    func close() {
        timeline.hide()
        window.close()
    }

    /// Lays the window out as a display pass would.
    private func layout() {
        window.layoutIfNeeded()
        timeline.view.layoutSubtreeIfNeeded()
    }

    /// Records every loaded row view: its row, its height and its accessibility label.
    private func recordLoadedRows() {
        timeline.table.enumerateAvailableRowViews { view, _ in
            guard let row = view as? TimelineRowView, let item = row.item else {
                return
            }
            rendered[item.id] = RenderedRow(content: item.content, height: row.frame.height, label: row.accessibilityLabel() ?? "")
        }
    }
}

/// One row as the table rendered it.
struct RenderedRow {
    /// What it showed.
    let content: TimelineItemContent
    /// Its height.
    let height: CGFloat
    /// What VoiceOver reads for it.
    let label: String

    /// Whether it rendered as an unsupported row.
    var isUnsupported: Bool {
        if case .unsupported = content { true } else { false }
    }
}

/// A frame source driven by hand, standing in for the display link.
@MainActor
final class TimelineUIFrames: FrameSource {
    /// The scheduler's handler.
    private var handler: (@MainActor () -> Void)?
    /// Whether refreshes are wanted.
    private var running = false
    /// Tests waiting for a request.
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// A paused source.
    init() {}

    /// Keeps the handler.
    func connect(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    /// Refreshes are wanted.
    func resume() {
        running = true
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting {
            waiter.resume()
        }
    }

    /// Ends the waits for a refresh without marking refreshes wanted: what a run waits for changed without a frame being
    /// asked for (a held report), so the run looks again. Marking the source running here instead would keep it running
    /// while its scheduler counts it paused, and a run would refresh in a loop that never lets the main actor's other work
    /// (a query's read job starting) run.
    func wake() {
        let waiting = waiters
        waiters.removeAll()
        for waiter in waiting {
            waiter.resume()
        }
    }

    /// No refresh is wanted.
    func pause() {
        running = false
    }

    /// One refresh.
    func refresh() {
        handler?()
    }

    /// Suspends until a refresh is wanted, or the test's time limit cancels it.
    func untilRunning() async {
        guard !running, !Task.isCancelled else {
            return
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiters.append($0) }
        } onCancel: {
            Task { @MainActor in self.resume() }
        }
    }
}

/// Accessibility posts, kept.
@MainActor
final class TimelineUIPoster: AccessibilityPosting {
    /// Announcements made.
    private(set) var announcements: [String] = []

    /// A poster.
    init() {}

    /// Ignored.
    func post(_ notification: NSAccessibility.Notification, for element: any NSAccessibilityElementProtocol) {}

    /// Kept.
    func announce(_ text: String, priority: VoiceOverPriority, from element: any NSAccessibilityElementProtocol) {
        announcements.append(text)
    }
}

/// No screen reader runs.
@MainActor
final class TimelineUINoScreenReader: ScreenReaderStatus {
    /// The status.
    init() {}

    /// Not running.
    var state: ScreenReaderState {
        .notRunning
    }
}

/// Published attention, discarded.
@MainActor
final class TimelineUIAttentionSink: AttentionSink {
    /// A sink.
    init() {}

    /// Discards.
    func publish(_ facts: AttentionFacts) {}
}

/// Row actions, ignored.
@MainActor
final class TimelineUIActions: TimelineActionHandling {
    /// A handler.
    init() {}

    /// Ignored.
    func perform(_ action: TimelineRowAction, on item: TimelineItem, in timeline: TimelineKey) {}

    /// Ignored.
    func open(_ target: RegionTarget, in timeline: TimelineKey) {}
}

/// A loader stand-in for histories whose rows quote no missing event: a fetch stores nothing and answers that the
/// event is not available.
struct TimelineUINoFetches: EventFetching {
    /// Nothing is fetched.
    func fetch(_ event: EventId, in room: RoomId) async -> EventLoad {
        .unavailable(.ownershipLost)
    }
}

/// No outgoing items.
struct TimelineUINoEchoes: EchoSource {
    /// None.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        []
    }
}

/// An echo clock only a test moves: `advance(by:)` moves its reading and wakes every sleeper whose instant it reached, in
/// the test's own step, with no other clock or activity involved.
final class HandEchoClock: EchoClock, Sendable {
    /// The reading and the sleepers.
    private let state = Mutex(HandEchoState())

    /// A clock reading a fixed instant.
    init() {}

    /// The reading.
    func now() -> ServerInstant {
        state.withLock { $0.now }
    }

    /// Returns once the clock reads `instant` or later; throws when the task is cancelled first.
    func sleep(until instant: ServerInstant) async throws {
        let ticket = state.withLock { state -> UInt64 in
            state.lastTicket &+= 1
            return state.lastTicket
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let due = state.withLock { state -> Bool in
                    guard state.now < instant else {
                        return true
                    }
                    state.sleepers[ticket] = (instant, continuation)
                    return false
                }
                if due {
                    continuation.resume()
                }
            }
        } onCancel: {
            let sleeper = state.withLock { $0.sleepers.removeValue(forKey: ticket) }
            sleeper?.1.resume(throwing: CancellationError())
        }
    }

    /// Moves the reading by `duration` and wakes the sleepers it reached.
    func advance(by duration: Duration) {
        let woken = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.now = state.now.advanced(by: duration)
            let reached = state.sleepers.filter { $0.value.0 <= state.now }
            for key in reached.keys {
                state.sleepers[key] = nil
            }
            return reached.values.map(\.1)
        }
        for continuation in woken {
            continuation.resume()
        }
    }
}

/// A hand echo clock's reading and sleepers.
private struct HandEchoState {
    /// The reading.
    var now = ServerInstant(milliseconds: 1_700_000_000_000)
    /// The last sleeper's number.
    var lastTicket: UInt64 = 0
    /// The sleepers by number: each one's instant and continuation.
    var sleepers: [UInt64: (ServerInstant, CheckedContinuation<Void, any Error>)] = [:]
}

/// Where a row sits in the list: its top's distance from the viewport's top, and its height.
struct EventRowPlace: Equatable {
    /// The offset of its top.
    let offset: CGFloat
    /// Its height.
    let height: CGFloat
}
