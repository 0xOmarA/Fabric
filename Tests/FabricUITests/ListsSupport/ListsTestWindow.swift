import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTextLayout
import FabricTestTime
@testable import FabricUI
import Foundation
import Testing

/// A real window holding a timeline controller over a `ListsStore`, with every window service the timeline uses:
/// a hand-driven frame scheduler, a manual clock, the attention publisher, the announcer, and recorders for posts
/// and actions.
///
/// The window is never ordered on screen: AppKit lays out its tables and builds their accessibility tree in process
/// (ES E8) without showing anything or asking the user for anything.
@MainActor
final class TimelineWindow {
    /// The window's content size.
    static let size = NSSize(width: 800, height: 600)

    /// The store read.
    let store: ListsStore
    /// What the window's models read through: the store's readers, or a wrapper a test holds reads in.
    let reader: any SnapshotReading
    /// The frame source the test drives.
    let frames = HandFrameSource()
    /// The scheduler over it.
    let scheduler: FrameScheduler
    /// The manual time the test moves.
    let time: ManualTimeSource
    /// Its continuous clock as the window's instant clock.
    let clock: TimeSourceInstantClock
    /// Where the publisher's facts go.
    let sink: any AttentionSink
    /// The attention publisher.
    let publisher: AttentionPublisher
    /// Recorded accessibility posts.
    let poster = RecordingPoster()
    /// Recorded row actions.
    let actions = RecordingTimelineActions()
    /// The announcer.
    let announcer: NewMessageAnnouncer
    /// The pagination recorder.
    let pagination = ListsPagination()
    /// The window.
    let window: NSWindow
    /// The timeline controller: the window's own, or the thread card's.
    let timeline: TimelineViewController
    /// The thread card the window holds in place of a timeline of its own (`holding: .threadCard`), whose timeline is
    /// `timeline`; nil for a conversation's window.
    let card: ThreadCardController?
    /// The measured heights the timeline's text layout caches.
    let heights = HeightCache()
    /// The typeset lines it caches.
    let prepared = PreparedTextCache()
    /// The timeline's text layout, which a test restyles as the window does on a change of text size or appearance.
    let textLayout: TimelineTextLayout

    /// Called by `untilQuiet()` each time it finds the window's work busy, before it waits: a test of the rig releases
    /// a read it holds here, so the release provably comes while a settle waits for it.
    var whileBusy: (@MainActor () -> Void)?

    /// A window over `store` whose publisher publishes into `sink`, timed by `time` (the store's own by default), with
    /// media interest registered through `media` and inline images asked for through `inlineImages` when given, whose
    /// models read through `reader` when given and the store's readers otherwise, whose text layout counts its work on
    /// `meter`, and whose timeline counts its tasks in `census` (the store's feed's, whose activity `settle` waits on, by
    /// default). With `holding: .threadCard` the window's content is a thread card (`ThreadCardController`, as the main
    /// window's right card holds it) whose timeline is built over the same services.
    init(
        store: ListsStore, time: ManualTimeSource? = nil, sink: (any AttentionSink)? = nil, media: TimelineMediaInterest? = nil,
        inlineImages: TimelineInlineImages? = nil, reader: (any SnapshotReading)? = nil, meter: any LayoutWorkMeter = UnmeteredLayout(),
        today: any TranscriptDayReading = UnknownTranscriptDay(), census: ResourceCensus? = nil, holding: TimelineWindowContent = .timeline,
        previews: TimelineLinkPreviews? = nil
    ) {
        _ = NSApplication.shared
        self.store = store
        self.reader = reader ?? store.readers
        let time = time ?? store.time
        let census = census ?? store.feed.census
        self.time = time
        let clock = TimeSourceInstantClock(time.timeSource)
        self.clock = clock
        let recorder = sink ?? RecordingAttentionSink()
        self.sink = recorder
        scheduler = FrameScheduler(source: frames)
        publisher = AttentionPublisher(scheduler: scheduler, clock: clock, sink: recorder)
        announcer = NewMessageAnnouncer(clock: clock, screenReader: RunningScreenReader(), poster: poster)
        let layout = TimelineTextLayout(heights: heights, prepared: prepared, style: .standard, meter: meter)
        textLayout = layout
        let publisher = publisher
        let announcer = announcer
        let poster = poster
        let scheduler = scheduler
        let environment = { (actions: any TimelineActionHandling, typing: @escaping (NSEvent) -> TypingDisposition) in
            TimelineEnvironment(
                scheduler: scheduler, textLayout: layout, publisher: publisher, clock: clock, announcer: announcer, poster: poster,
                actions: actions, media: media, inlineImages: inlineImages, locale: Locale(identifier: "en_US_POSIX"), typing: typing,
                census: census, today: today, previews: previews)
        }
        window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        switch holding {
        case .timeline:
            timeline = TimelineViewController(environment: environment(actions) { _ in .notHandled })
            card = nil
            window.contentViewController = timeline
        case .threadCard:
            let card = ThreadCardController { actions, typing in TimelineViewController(environment: environment(actions, typing)) }
            timeline = card.timeline
            self.card = card
            card.hostWindow = window
            window.contentViewController = card
        }
        window.setContentSize(Self.size)
        window.layoutIfNeeded()
    }

    /// A timeline model of `room` (its main timeline, or the thread `thread` names) over the store, reading at this
    /// window's frames, opened at `anchor`, leaving out the activity lines `visibility` hides, its window capped at
    /// `storedRowCap` through the context, as a test copy's `FABRIC_SUITE_WINDOW_CAP` reaches the app's.
    func model(
        of room: RoomId, thread: ThreadSelection = .main, warm: WarmTimelines = WarmTimelines(), anchor: TimelineAnchor = .liveEnd,
        echoes: any EchoSource = ListsNoEchoes(), clock: any EchoClock = SystemEchoClock(), visibility: ActivityLineVisibility = .everything,
        storedRowCap: Int = TimelineRows.storedCap, events: any EventFetching = ListsNoFetches()
    ) -> TimelineModel {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let context = TimelineContext(
            account: ListsStore.account, ownUser: ListsStore.me, ownDevice: try! DeviceId("LISTS"), reader: reader, feed: store.feed,
            scheduler: scheduler,
            pagination: pagination, events: events, retryClock: time.timeSource.continuous, echoes: echoes, freshness: FreshnessBoard(), warm: warm,
            formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")), clock: clock, storedRowCap: storedRowCap)
        return TimelineModel(context: context, room: room, thread: thread, anchor: anchor, visibility: visibility)
    }

    /// Shows `room`'s timeline, runs frames until its rows are on the table, and settles: it returns once every read the
    /// window makes on opening has landed (the rows, the room's rules, the echoes), so no test measures a frame in which
    /// an opening read arrives.
    func show(_ room: RoomId) async -> TimelineModel {
        let model = model(of: room)
        timeline.show(model, history: pagination)
        await frames.run { !timeline.displayed.isEmpty }
        _ = await settle(model)
        layout()
        return model
    }

    /// Returns once none of the window's work is busy: every listener of every model over the store has parked (a
    /// commit's record keeps the one it woke busy until it has asked for its frame), every read job has handed its
    /// result back, and the list's own tasks have returned. Reads a test holds on purpose park as external waits
    /// (`GatedReader`) and do not count. Calls `whileBusy` first when there is work to wait for.
    func untilQuiet() async {
        let activity = trackedActivity()
        if (activity.snapshot?.busy ?? 0) > 0 {
            whileBusy?()
        }
        await activity.quiescent()
        await timeline.tasks.untilRunning(atMost: 0)
    }

    /// The activity the window's models count their tasks in: the store's feed's. A feed built outside
    /// `ListsStore.make(time:)` counts nothing, so `settle` could not see a commit or an opening read; that records an
    /// issue at once instead of letting a test read early under load.
    private func trackedActivity() -> Activity {
        let activity = store.feed.census.activity
        if activity.snapshot == nil {
            Issue.record("the store's change feed is not tracked: the window cannot wait for its models' work (build the store with ListsStore.make)")
        }
        return activity
    }

    /// Runs frames until `done` holds.
    func run(until done: () -> Bool) async {
        await frames.run(until: done)
        layout()
    }

    /// Lays the window's views out, as a display pass would.
    func layout() {
        window.layoutIfNeeded()
        timeline.view.layoutSubtreeIfNeeded()
    }

    /// The loaded row views of the timeline, by row index.
    func rowViews() -> [Int: TimelineRowView] {
        var views: [Int: TimelineRowView] = [:]
        timeline.table.enumerateAvailableRowViews { view, index in
            if let row = view as? TimelineRowView {
                views[index] = row
            }
        }
        return views
    }

    /// Gives the list the frames it asks for, up to `bound`, and records every update it applies: its set of rows and
    /// where the rows on screen sat. Settled when it asks for no frame and none of the window's work is busy
    /// (`untilQuiet()`): no commit on its way to a model's listener, no read of any model running (the rows, the room's
    /// rules, the echoes), no task of the list running. A list that keeps swapping windows with nothing arriving never
    /// settles. Any test that opens or moves a conversation can call it and check `TimelineSettling.problems` (the
    /// standing guard against a list that keeps changing without input).
    func settle(_ model: TimelineModel, bound: Int = 80) async -> TimelineSettling {
        var updates: [TimelineSettling.Update] = []
        var applications = timeline.statistics.applications
        var before = visibleOffsets()
        var pinnedBefore = timeline.isPinnedToLiveEdge
        var newestBefore = timeline.displayed.last?.id
        for _ in 0..<bound {
            await untilQuiet()
            if scheduler.state == .paused {
                return TimelineSettling(settled: true, updates: updates)
            }
            frames.refresh()
            layout()
            if timeline.statistics.applications != applications {
                applications = timeline.statistics.applications
                let after = visibleOffsets(onScreenOnly: false)
                updates.append(
                    TimelineSettling.Update(
                        rows: timeline.displayed.map(\.id), before: before, after: after, pinnedBefore: pinnedBefore, pinned: timeline.isPinnedToLiveEdge,
                        newestChanged: TimelineSettling.newestChanged(from: newestBefore, to: timeline.displayed.last?.id)))
                before = visibleOffsets()
            } else {
                before = visibleOffsets()
            }
            pinnedBefore = timeline.isPinnedToLiveEdge
            newestBefore = timeline.displayed.last?.id
        }
        return TimelineSettling(settled: false, updates: updates)
    }

    /// The rows on screen (or every row) with the distance of each one's top from the top of the list's pane (its clip
    /// view's bounds, so a row of a list shorter than the pane is measured where the pane shows it), and its height.
    func visibleOffsets(onScreenOnly: Bool = true) -> [TimelineRowID: TimelineSettling.Place] {
        let clip = timeline.scrollView.contentView
        let viewport = clip.documentVisibleRect
        let range = onScreenOnly ? timeline.table.rows(in: viewport) : NSRange(location: 0, length: timeline.table.numberOfRows)
        var offsets: [TimelineRowID: TimelineSettling.Place] = [:]
        for index in range.lowerBound..<range.upperBound where timeline.displayed.indices.contains(index) {
            let rect = timeline.table.rect(ofRow: index)
            offsets[timeline.displayed[index].id] = TimelineSettling.Place(offset: rect.minY - clip.bounds.minY, height: rect.height)
        }
        return offsets
    }

    /// The transcript's alarms the test expects to fire (`TranscriptAlarm`); any other fails the test at `close()`.
    var expectedAlarms: Set<TranscriptAlarm> = []

    /// Closes the window, and fails the test when the transcript raised an alarm it did not expect: a guard repairs or
    /// stops a fault the app should never have, and must never hide it from the tests.
    func close(sourceLocation: SourceLocation = #_sourceLocation) {
        let unexpected = timeline.alarms.filter { !expectedAlarms.contains($0) }
        if !unexpected.isEmpty {
            Issue.record("the transcript's guards fired: \(unexpected)", sourceLocation: sourceLocation)
        }
        card?.clear()
        timeline.hide()
        window.close()
    }
}

/// What a `TimelineWindow` holds.
enum TimelineWindowContent {
    /// A timeline of its own, as the conversation card holds one.
    case timeline
    /// A thread card, as the main window's right card holds one.
    case threadCard
}

extension TimelineViewController {
    /// Whether the rows shown were configured with the room's rules read (`RoomCapabilitiesModel`'s first read, which
    /// lands after the rows): what the rows offer that the rules decide (Delete, Pin, a preview's fetch) is decided.
    var roomRulesRead: Bool {
        guard case .read(let rules) = shownRoomCapabilities else {
            return false
        }
        return rules != RoomCapabilities.notRead(user: rules.user)
    }
}

/// What a list did while `TimelineWindow.settle(_:bound:)` gave it frames.
struct TimelineSettling {
    /// Where a row on screen sat.
    struct Place {
        /// The distance of its top from the viewport's top.
        let offset: CGFloat
        /// Its height.
        let height: CGFloat
    }

    /// One update the list applied.
    struct Update {
        /// The rows it showed after.
        let rows: [TimelineRowID]
        /// The rows on screen before, with their places.
        let before: [TimelineRowID: Place]
        /// Every row after, with its place (a row pushed off screen is a row moved).
        let after: [TimelineRowID: Place]
        /// Whether the list was at its newest row before.
        let pinnedBefore: Bool
        /// Whether the list was at its newest row after.
        let pinned: Bool
        /// Whether the update changed the newest row (a row arrived below, or the newest row took a new identity).
        let newestChanged: Bool
    }

    /// Whether it stopped asking for frames within the bound.
    let settled: Bool
    /// The updates it applied, in order.
    let updates: [Update]

    /// What went wrong, one sentence each, empty when nothing did: `swaps` and `moves` together.
    var problems: [String] {
        swaps + moves
    }

    /// The list did not settle, or showed a set of rows it had shown before (a swap back).
    var swaps: [String] {
        var found: [String] = []
        let sets = updates.map(\.rows)
        if !settled {
            found.append("the list kept asking for frames: \(sets.count) updates, \(Set(sets).count) different sets of rows")
        }
        if Set(sets).count != sets.count {
            found.append("a set of rows came back: \(sets.count) updates, \(Set(sets).count) different sets")
        }
        return found
    }

    /// An update moved a row that stayed on screen with its height, one sentence per update; except where the list
    /// follows its newest row (at its newest row before and after an update that changed the newest row: what arrives
    /// below pushes up). A row whose own height changed (a message that joined the run above and lost its sender line)
    /// cannot keep both its top and its bottom, and is not counted. A folded line is named by its first change, so a
    /// window growing older through it renames it: when exactly one folded line is on screen before and after, it is
    /// the same line whatever its name.
    var moves: [String] {
        var found: [String] = []
        for (number, update) in updates.enumerated() where !(update.pinnedBefore && update.pinned && update.newestChanged) {
            for (row, place) in update.before {
                guard let moved = update.after[row] ?? Self.renamedFoldedLine(row, before: update.before, after: update.after), abs(moved.height - place.height) < 0.5, abs(moved.offset - place.offset) > 0.5 else {
                    continue
                }
                let shown = number > 0 ? updates[number - 1].rows.count : -1
                found.append(
                    "update \(number + 1) (\(shown) to \(update.rows.count) rows, first rows \(update.rows.prefix(2))) moved the row \(row) on screen from \(place.offset) to \(moved.offset)"
                )
                break
            }
        }
        return found
    }

    /// Whether a row arrived below: the newest row is another one, not the same folded line renamed (a window growing
    /// older through it names it by an older first change).
    static func newestChanged(from before: TimelineRowID?, to after: TimelineRowID?) -> Bool {
        if case .collapsed = before, case .collapsed = after {
            return false
        }
        return before != after
    }

    /// The place after an update of `row`, the only folded line on screen before, when exactly one folded line is on
    /// screen after under another name.
    static func renamedFoldedLine(_ row: TimelineRowID, before: [TimelineRowID: Place], after: [TimelineRowID: Place]) -> Place? {
        func folded(_ places: [TimelineRowID: Place]) -> [(TimelineRowID, Place)] {
            places.filter { if case .collapsed = $0.key { true } else { false } }.map { ($0.key, $0.value) }
        }
        guard case .collapsed = row, folded(before).count == 1, let only = folded(after).first, folded(after).count == 1 else {
            return nil
        }
        return only.1
    }
}
