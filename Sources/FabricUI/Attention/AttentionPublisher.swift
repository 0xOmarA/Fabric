package import FabricCore
package import FabricPlatform
package import FabricPresentation
package import FabricRuntime

/// The app's attention publisher (ES 1.8.12, backbone 2.3, PN 1.11.3): it keeps the raw `AttentionFacts` of the
/// main window and hands them to the process's sinks (the runtime's `AttentionSource` and the receipt gate's driver)
/// at most once per frame, and only when they changed.
///
/// It publishes facts with instants, never conclusions: `lastInput` is the instant of the last input event in
/// Fabric's windows, read from the injected clock, and each visible row carries the instant it became at least half
/// visible. Consumers judge recency against their own clock and refresh the input instant from the system-wide idle
/// source, so a user who walks away stops being focused after 5 minutes and stops producing receipts after 120 s
/// with no further event, frame or publication (attack R1-B2, C5).
///
/// A row that was in the viewport while the window was not attended or the session was inactive is reported as
/// visible only from the instant attention returned, so a message scrolled past behind another window, or left on
/// screen while the session was locked, never counts as seen without a full dwell in front of the user (C5).
///
/// ```swift
/// let publisher = AttentionPublisher(scheduler: scheduler, clock: TimeSourceInstantClock(time), sink: AttentionFanOut([source, gate]))
/// publisher.observe(systemEvents)
/// publisher.windowChanged(tracker.current)
/// publisher.timelineChanged(.showing(visible))
/// publisher.timelineChanged(.showing(thread), in: .thread)
/// ```
///
/// The window, session and input facts pass through the process's `AttentionReading` as they are published: as
/// observed in every bundle but a test copy started with a stand-in (`FABRIC_SUITE_ATTENTION`), whose switches the
/// publisher treats as a change of the window and the session.
///
/// The window can show several timelines at once (DESIGN.md 3.27.5, 4.4's H1): the conversation card's history, the
/// thread card's thread and the search preview card's conversation each report into their own slot, and the focus rule
/// reads every slot.
package final class AttentionPublisher: FrameClient {
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The continuous clock input instants are read from.
    private let clock: any InstantClock
    /// Where facts go.
    private let sink: any AttentionSink
    /// Where the window, session and input facts come from: as observed, or a test copy's stand-in.
    private let reading: AttentionReading
    /// The session-event listener.
    private let tasks = ModelTasks()
    /// The window's state as the tracker observed it.
    private var window = WindowAttention.notAttended
    /// The login session and displays as observed.
    private var session = SessionAttentionState()
    /// The last input in Fabric's windows.
    private var lastInput = InputHistory.none
    /// The visible timelines as their controllers reported them, by slot.
    private var timelines: [TimelineSlot: VisibleTimeline] = [:]
    /// Since when the window has been attended with the session active.
    private var attentive = Attentiveness.notAttentive
    /// Whether the conversation card and the thread card show a search result chosen by the arrow keys or one click,
    /// beside the results: a preview. Their timelines are then published as `previewed`, which the receipt gate never
    /// reads, so looking through results sends no read receipt and moves no read marker. When the preview ends (the
    /// result opened for real with Return or a double click, or the results closed), the rows still shown count from
    /// then, as when attention returns: a row seen only while previewed has not been on screen for its second.
    package var showsSearchPreview = false {
        didSet {
            guard showsSearchPreview != oldValue else {
                return
            }
            if !showsSearchPreview, case .since = attentive {
                attentive = .since(clock.now())
            }
            changed()
        }
    }
    /// Whether the conversation card shows a conversation the app opened by itself (the one last open on this Mac,
    /// shown again at launch) in which the person has not yet scrolled, clicked or typed, nor gone anywhere else. Its
    /// timeline is then published as `previewed`, as a search preview is, so showing it sends no read receipt, moves no
    /// read marker and leaves its row unread (DECISIONS rule 3). When the person acts in it, the rows still shown count
    /// from then, as when attention returns.
    package var showsUnchosenConversation = false {
        didSet {
            guard showsUnchosenConversation != oldValue else {
                return
            }
            if !showsUnchosenConversation, case .since = attentive {
                attentive = .since(clock.now())
            }
            changed()
        }
    }
    /// What hears `isAttended` change, in the order they asked.
    private var attendanceObservers: [@MainActor (Bool) -> Void] = []
    /// What was published last.
    private var published = Publication.nothing
    /// Whether a frame is asked for.
    private var frameRequest = PublisherFrameRequest.idle
    /// Publications handed to the sink (tests and diagnostics).
    package private(set) var publications = 0

    /// A publisher that publishes into `sink` at `scheduler`'s frames, reading input instants from `clock` and the window,
    /// session and input facts through `reading`. Nothing is published until the first change.
    package init(scheduler: any FrameScheduling, clock: any InstantClock, sink: any AttentionSink, reading: AttentionReading = .observed) {
        self.scheduler = scheduler
        self.clock = clock
        self.sink = sink
        self.reading = reading
        if case .standIn(let standIn) = reading {
            standIn.observe { [weak self] _ in
                self?.readingChanged()
            }
            attentionMayHaveReturned()
        }
    }

    /// The main window's state as last reported, through the reading (the timeline announces new messages only while it
    /// is attended).
    package var windowState: WindowAttention {
        reading.window(observed: window)
    }

    /// Whether the person may be reading the window now: it is key and visible (the app active, not occluded, not
    /// miniaturised) and the session active (unlocked, a display awake), through the reading.
    package var isAttended: Bool {
        if case .since = attentive { true } else { false }
    }

    /// Calls `observer` with `isAttended` each time it changes (the timelines' New line holds only while the person
    /// may be reading, R10), for the publisher's lifetime.
    package func observeAttendance(_ observer: @escaping @MainActor (Bool) -> Void) {
        attendanceObservers.append(observer)
    }

    /// The session's state through the reading.
    private var sessionState: SessionAttention {
        reading.session(observed: session.attention)
    }

    /// The facts as they stand now (what the next frame publishes when they differ from the last publication).
    package var facts: AttentionFacts {
        // While a search result is previewed, the conversation card and the thread card show it: every slot is a preview.
        // A conversation the app opened by itself is previewed too, until the person acts in it.
        var previews: [TimelineSlot] = showsSearchPreview ? [.conversation, .thread, .searchPreview] : [.searchPreview]
        if showsUnchosenConversation, !previews.contains(.conversation) {
            previews.append(.conversation)
        }
        let conversation = previews.contains(.conversation) ? .none : timelines[.conversation].map { TimelineView.showing(attended($0)) } ?? .none
        let others = previews.contains(.thread) ? [] : [timelines[.thread]].compactMap { $0.map(attended) }
        let previewed = previews.compactMap { timelines[$0].map(attended) }
        return .app(
            AppAttention(
                window: windowState, session: sessionState, lastInput: reading.lastInput(observed: lastInput), timeline: conversation,
                alsoShown: others, previewed: previewed))
    }

    /// `shown` with each row's instant moved to when attention last returned, if later.
    private func attended(_ shown: VisibleTimeline) -> VisibleTimeline {
        guard case .since(let returned) = attentive else {
            return shown
        }
        let rows = shown.rows.map { row in
            VisibleRowFact(event: row.event, visibleSince: max(row.visibleSince, returned), authorship: row.authorship)
        }
        return VisibleTimeline(account: shown.account, room: shown.room, thread: shown.thread, liveEdge: shown.liveEdge, rows: rows)
    }

    /// Listens to `events` for session locks, user switches and display sleep for the publisher's lifetime.
    package func observe(_ events: any SystemEvents) {
        let stream = events.events()
        tasks.spawn { [weak self] in
            for await event in stream {
                self?.apply(event)
            }
        }
    }

    /// Applies one operating-system event; only session and display events change the facts.
    package func apply(_ event: SystemEvent) {
        let before = sessionState
        session.apply(event)
        if sessionState != before {
            attentionMayHaveReturned()
            changed()
        }
    }

    /// The main window's state changed (activation, key status, occlusion, miniaturisation).
    package func windowChanged(_ attention: WindowAttention) {
        guard attention != window else {
            return
        }
        let before = windowState
        window = attention
        guard windowState != before else {
            return
        }
        attentionMayHaveReturned()
        changed()
    }

    /// The stand-in switched: the window, session and input facts may all have changed.
    private func readingChanged() {
        attentionMayHaveReturned()
        changed()
    }

    /// An input event reached one of Fabric's windows now.
    package func recordInput() {
        lastInput = .last(clock.now())
        changed()
    }

    /// The conversation card's timeline changed: another room, the live edge, or which rows are at least half visible.
    package func timelineChanged(_ view: TimelineView) {
        timelineChanged(view, in: .conversation)
    }

    /// The timeline of `slot` changed; `.none` when that card is closed or shows no timeline (another tab, the photo
    /// grid).
    package func timelineChanged(_ view: TimelineView, in slot: TimelineSlot) {
        let shown: VisibleTimeline? =
            switch view {
            case .none: nil
            case .showing(let timeline): timeline
            }
        guard shown != timelines[slot] else {
            return
        }
        timelines[slot] = shown
        changed()
    }

    /// Publishes the facts when they differ from the last publication.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        let current = facts
        if case .facts(let last) = published, last == current {
            return
        }
        published = .facts(current)
        publications += 1
        sink.publish(current)
    }

    /// Starts or ends the attentive period after a window or session change, telling the attendance observers when
    /// `isAttended` changed.
    private func attentionMayHaveReturned() {
        let before = isAttended
        defer {
            if isAttended != before {
                let attended = isAttended
                for observer in attendanceObservers {
                    observer(attended)
                }
            }
        }
        switch (windowState, sessionState, attentive) {
        case (.keyAndVisible, .active, .notAttentive): attentive = .since(clock.now())
        case (.keyAndVisible, .active, .since): return
        case (.notAttended, _, _), (_, .inactive, _): attentive = .notAttentive
        }
    }

    /// Asks for one frame unless one is asked for.
    private func changed() {
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        scheduler.requestFrame(for: self)
    }
}

/// What a publisher handed its sink last.
nonisolated private enum Publication {
    /// Nothing yet.
    case nothing
    /// These facts.
    case facts(AttentionFacts)
}

/// Whether the user can be attending to the window: it is key and visible and the session is active.
nonisolated private enum Attentiveness {
    /// The window is not attended or the session is inactive.
    case notAttentive
    /// Attended with the session active since this instant.
    case since(ContinuousClock.Instant)
}

/// Whether the publisher asked for a frame that has not run.
nonisolated private enum PublisherFrameRequest {
    /// No frame is pending.
    case idle
    /// A frame was asked for.
    case pending
}

/// Where a timeline the window shows sits (DESIGN.md 3.27.5).
package enum TimelineSlot: Sendable, Hashable, CaseIterable {
    /// The conversation card's history, while its Messages tab is chosen.
    case conversation
    /// The thread card's thread.
    case thread
    /// The search preview card's conversation.
    case searchPreview

}
