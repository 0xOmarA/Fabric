/// Raw attention facts published by the app (backbone 2.3; FabricUI's `AttentionPublisher` writes them,
/// FabricRuntime carries them).
///
/// Recency is never published: consumers evaluate `isFocused` and `isSeen` against their own clock
/// reading, so a fact can never go stale because nothing republished it (attack R1-B2). Before it
/// evaluates, each consumer refreshes `lastInput` from the system-wide `InputIdleSource`
/// (`refreshingLastInput`, PN 1.3.6).
///
/// ```swift
/// let facts = published.refreshingLastInput(idle: idleSource.idleNow(), at: now)
/// let suppress = facts.isFocused(account: account, room: room, thread: .main, at: now)
/// ```
package enum AttentionFacts: Sendable, Equatable {
    /// No app UI in this process (the agent and the host's agent role).
    case none
    /// The app's window, session, input and timeline facts.
    case app(AppAttention)
}

/// The two attention predicates and the input refresh every consumer applies before evaluating.
extension AttentionFacts {
    /// Input recency within which a visible live conversation counts as focused (PN 1.7.9).
    package static let focusInputRecency: Duration = .seconds(300)
    /// Input recency within which a displayed row can be seen (PN 1.11.3).
    package static let seenInputRecency: Duration = .seconds(120)
    /// How long a row must be at least half visible without interruption to be seen (PN 1.11.3).
    package static let seenDwell: Duration = .seconds(1)

    /// Focus suppression (PN 1.7.9, DESIGN.md 3.27.5): the window is key and visible, the session active, the last
    /// input less than 5 minutes before `now`, and one of the timelines the window shows is this account's room and
    /// thread at its live edge: the conversation card's history, the thread card's thread or the search preview's
    /// conversation. Evaluated against the caller's clock, never a published conclusion.
    package func isFocused(account: AccountKey, room: RoomId, thread: ThreadSelection, at now: ContinuousClock.Instant) -> Bool {
        guard case .app(let app) = self, app.window == .keyAndVisible, app.session == .active,
            case .last(let input) = app.lastInput, now - input < Self.focusInputRecency
        else {
            return false
        }
        return app.shownTimelines.contains { timeline in
            timeline.account == account && timeline.room == room && timeline.thread == thread && timeline.liveEdge == .visible
        }
    }

    /// Whether a visible row has been seen by an attentive user (PN 1.11.3): the window is key and
    /// visible, the session active, the last input less than 120 s before `now`, and the row has been at
    /// least half visible for 1 s.
    package func isSeen(row: VisibleRowFact, at now: ContinuousClock.Instant) -> Bool {
        guard case .app(let app) = self, app.window == .keyAndVisible, app.session == .active,
            case .last(let input) = app.lastInput
        else {
            return false
        }
        return now - input < Self.seenInputRecency && now - row.visibleSince >= Self.seenDwell
    }

    /// The facts with `lastInput` refreshed to the later of the published instant and `now − idle`,
    /// where `idle` is the system-wide time since the last input (`InputIdleSource.idleNow()`).
    package func refreshingLastInput(idle: Duration, at now: ContinuousClock.Instant) -> AttentionFacts {
        guard case .app(let app) = self else {
            return self
        }
        let systemInput = now - max(idle, .zero)
        let refreshed: ContinuousClock.Instant =
            switch app.lastInput {
            case .none: systemInput
            case .last(let published): max(published, systemInput)
            }
        return .app(
            AppAttention(
                window: app.window, session: app.session, lastInput: .last(refreshed), timeline: app.timeline, alsoShown: app.alsoShown,
                previewed: app.previewed))
    }
}

/// The app's attention facts.
package struct AppAttention: Sendable, Equatable {
    /// App active, main window key, not occluded, not miniaturised.
    package let window: WindowAttention
    /// Login session active and unlocked, and at least one display awake (`SessionAttention.inactive`
    /// covers a locked or switched-away session and every display asleep).
    package let session: SessionAttention
    /// The last user input anywhere in the login session, refreshed by the consumer from
    /// `InputIdleSource` (not only input in a Fabric window).
    package let lastInput: InputHistory
    /// The conversation card's history, if the window shows it (its Messages tab chosen).
    package let timeline: TimelineView
    /// The other timelines the window shows beside it (DESIGN.md 3.27.5, 4.4's H1): the thread card's thread. The focus
    /// rule reads them with `timeline`; the receipt gate reads `timeline` and the thread card's thread.
    package let alsoShown: [VisibleTimeline]
    /// The timelines shown only as a preview of a search result, by the arrow keys or one click on it: the person looked,
    /// and nothing another person sees may follow from looking. The focus rule reads them (a conversation on screen is
    /// not notified); the receipt gate never does, so they send no read receipt and move no read marker. A result opened
    /// for real (Return, a double click) is shown as `timeline` again.
    package let previewed: [VisibleTimeline]

    /// Facts as published.
    package init(
        window: WindowAttention, session: SessionAttention, lastInput: InputHistory, timeline: TimelineView, alsoShown: [VisibleTimeline] = [],
        previewed: [VisibleTimeline] = []
    ) {
        self.window = window
        self.session = session
        self.lastInput = lastInput
        self.timeline = timeline
        self.alsoShown = alsoShown
        self.previewed = previewed
    }

    /// Every timeline the window shows: the conversation card's history first, then the others, then the previews.
    package var shownTimelines: [VisibleTimeline] {
        switch timeline {
        case .none: alsoShown + previewed
        case .showing(let shown): [shown] + alsoShown + previewed
        }
    }
}

/// Last user input in the login session.
package enum InputHistory: Sendable, Equatable {
    /// No input since launch.
    case none
    /// The instant of the last input event.
    case last(ContinuousClock.Instant)
}

/// System-wide time since the last user input in this login session (declared beside `AttentionFacts`;
/// FabricPlatform's `SystemInputIdle` implements it over `CGEventSource`, which needs no permission;
/// tests drive a double). Read by each attention consumer at evaluation (PN 1.3.6).
package protocol InputIdleSource: Sendable {
    /// Time since the last keyboard, pointer or trackpad input anywhere in the session, read now.
    func idleNow() -> Duration
}

/// What timeline the key window shows.
package enum TimelineView: Sendable, Equatable {
    /// No timeline visible.
    case none
    /// One account's room timeline or thread, with its live-edge state and visible rows.
    case showing(VisibleTimeline)
}

/// A visible timeline (rows at least 50% inside the viewport).
package struct VisibleTimeline: Sendable, Equatable {
    /// Account, room and thread shown.
    package let account: AccountKey
    /// The room.
    package let room: RoomId
    /// The thread or main timeline.
    package let thread: ThreadSelection
    /// Whether the newest row of the timeline is visible.
    package let liveEdge: LiveEdgeVisibility
    /// Each visible row with the instant it became at least half visible without interruption.
    package let rows: [VisibleRowFact]

    /// A visible timeline.
    package init(
        account: AccountKey, room: RoomId, thread: ThreadSelection, liveEdge: LiveEdgeVisibility, rows: [VisibleRowFact]
    ) {
        self.account = account
        self.room = room
        self.thread = thread
        self.liveEdge = liveEdge
        self.rows = rows
    }
}

/// The same account, room and thread identify a transcript, its draft and its read position.
nonisolated package struct TimelineKey: Sendable, Hashable {
    /// The account.
    package let account: AccountKey
    /// The room.
    package let room: RoomId
    /// The timeline of the room.
    package let thread: ThreadSelection

    /// A key from its parts.
    package init(account: AccountKey, room: RoomId, thread: ThreadSelection) {
        self.account = account
        self.room = room
        self.thread = thread
    }
}

/// Which timeline of a room.
package enum ThreadSelection: Sendable, Hashable {
    /// The main timeline.
    case main
    /// One thread.
    case thread(root: EventId)
}

/// Main window state (PN 1.11.3).
package enum WindowAttention: Sendable, Equatable {
    /// App active, window key, not occluded, not miniaturised.
    case keyAndVisible
    /// Any other state.
    case notAttended
}

/// Session state (PN 1.11.3).
package enum SessionAttention: Sendable, Equatable {
    /// Active and unlocked, at least one display awake.
    case active
    /// Locked, switched away, or every display asleep.
    case inactive
}

/// Whether the newest row of a visible timeline is on screen.
package enum LiveEdgeVisibility: Sendable, Equatable {
    /// The newest row is at least half visible.
    case visible
    /// The timeline is scrolled away from its newest row.
    case scrolledAway
}

/// One visible row.
package struct VisibleRowFact: Sendable, Equatable {
    /// The event.
    package let event: EventKey
    /// When the row became at least 50% visible without interruption (`ContinuousClock`).
    package let visibleSince: ContinuousClock.Instant
    /// Whether the user sent it.
    package let authorship: Authorship

    /// A visible row.
    package init(event: EventKey, visibleSince: ContinuousClock.Instant, authorship: Authorship) {
        self.event = event
        self.visibleSince = visibleSince
        self.authorship = authorship
    }
}

/// Who sent an event, as far as receipts care.
package enum Authorship: Sendable, Equatable {
    /// The signed-in user (any of their devices).
    case ownEvent
    /// Anyone else.
    case otherUser
}
