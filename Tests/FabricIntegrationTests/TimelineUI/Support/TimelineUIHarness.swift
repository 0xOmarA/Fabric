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

/// The production timeline view in a real window (never ordered on screen) over an account store that tuwunel's
/// responses fill: `TimelineViewController` over `TimelineModel`, with the real pagination controller behind the
/// model, frames driven by hand so the test counts them, and the attention publisher, the timeline and the announcer on
/// one manual clock that nobody advances: their readings never move, so no dwell or announcement delay ends by itself.
@MainActor
final class TimelineUIHarness {
    /// The frame source the test drives.
    let frames = TimelineUIFrames()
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
    init(readers: ReaderPool, feed: ChangeFeed, pagination: any PaginationRequesting, account: AccountKey, me: UserId, room: RoomId) {
        _ = NSApplication.shared
        scheduler = FrameScheduler(source: frames)
        let poster = TimelineUIPoster()
        let instants = TimeSourceInstantClock(ManualTimeSource().timeSource)
        let publisher = AttentionPublisher(scheduler: scheduler, clock: instants, sink: TimelineUIAttentionSink())
        let environment = TimelineEnvironment(
            scheduler: scheduler,
            textLayout: TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), names: NoMentionNames(), style: .standard),
            publisher: publisher, clock: instants,
            announcer: NewMessageAnnouncer(clock: instants, screenReader: TimelineUINoScreenReader(), poster: poster), poster: poster,
            actions: TimelineUIActions(), media: nil, locale: Locale(identifier: "en_US_POSIX"), typing: { _ in .notHandled })
        timeline = TimelineViewController(environment: environment)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let context = TimelineContext(
            account: account, ownUser: me, ownDevice: try! DeviceId("TIMELINEUI"), reader: readers, feed: feed, scheduler: scheduler, pagination: pagination, events: TimelineUINoFetches(),
            echoes: TimelineUINoEchoes(),
            freshness: FreshnessBoard(), warm: WarmTimelines(), formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")))
        model = TimelineModel(context: context, room: room, thread: .main)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = timeline
        window.setContentSize(NSSize(width: 800, height: 600))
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
