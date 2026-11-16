import AppKit
import FabricCore
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricSync
import FabricTextLayout
import FabricTestTime
import FabricUI
import Foundation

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

    /// A window over `store` whose publisher publishes into `sink`, timed by `time`, with media interest registered
    /// through `media` and inline images asked for through `inlineImages` when given, whose models read through
    /// `reader` when given and the store's readers otherwise, whose text layout counts its work on `meter`, and whose
    /// timeline counts its tasks in `census`. With `holding: .threadCard` the window's content is a thread card
    /// (`ThreadCardController`, as the main window's right card holds it) whose timeline is built over the same services.
    init(
        store: ListsStore, time: ManualTimeSource = ManualTimeSource(), sink: (any AttentionSink)? = nil, media: TimelineMediaInterest? = nil,
        inlineImages: TimelineInlineImages? = nil, reader: (any SnapshotReading)? = nil, meter: any LayoutWorkMeter = UnmeteredLayout(),
        today: any TranscriptDayReading = UnknownTranscriptDay(), census: ResourceCensus = .standalone(), holding: TimelineWindowContent = .timeline,
        previews: TimelineLinkPreviews? = nil
    ) {
        _ = NSApplication.shared
        self.store = store
        self.reader = reader ?? store.readers
        self.time = time
        let clock = TimeSourceInstantClock(time.timeSource)
        self.clock = clock
        let recorder = sink ?? RecordingAttentionSink()
        self.sink = recorder
        scheduler = FrameScheduler(source: frames)
        publisher = AttentionPublisher(scheduler: scheduler, clock: clock, sink: recorder)
        announcer = NewMessageAnnouncer(clock: clock, screenReader: RunningScreenReader(), poster: poster)
        let layout = TimelineTextLayout(heights: heights, prepared: prepared, names: NoMentionNames(), style: .standard, meter: meter)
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
    /// window's frames, opened at `anchor`.
    func model(
        of room: RoomId, thread: ThreadSelection = .main, warm: WarmTimelines = WarmTimelines(), anchor: TimelineAnchor = .liveEnd,
        echoes: any EchoSource = ListsNoEchoes(), clock: any EchoClock = SystemEchoClock()
    ) -> TimelineModel {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let context = TimelineContext(
            account: ListsStore.account, ownUser: ListsStore.me, ownDevice: try! DeviceId("LISTS"), reader: reader, feed: store.feed,
            scheduler: scheduler,
            pagination: pagination, events: ListsNoFetches(), retryClock: time.timeSource.continuous, echoes: echoes, freshness: FreshnessBoard(), warm: warm,
            formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")), clock: clock)
        return TimelineModel(context: context, room: room, thread: thread, anchor: anchor)
    }

    /// Shows `room`'s timeline and runs frames until its rows are on the table.
    func show(_ room: RoomId) async -> TimelineModel {
        let model = model(of: room)
        timeline.show(model, history: pagination)
        await frames.run { !timeline.displayed.isEmpty }
        layout()
        return model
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

    /// Closes the window.
    func close() {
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
