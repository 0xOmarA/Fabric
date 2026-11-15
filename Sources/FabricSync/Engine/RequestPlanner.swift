internal import FabricAPI
internal import FabricCore
internal import FabricStore

/// The next `/sync` request (DC 6.3 steps 1 to 3).
///
/// `since` comes from the stored position read in a snapshot for every request, never from memory (backbone 2.6).
/// The skeleton and the first request after acquisition, wake or connectivity regain ask the server not to wait
/// (`timeout = 0`) and use `TimeoutProfile.computed`, whose first-byte deadline covers a server that computes the
/// whole response before its first byte (tuwunel, backbone F21); every other request is a long poll of
/// `SyncTiming.pollTimeout` (30 s). A request whose first byte did not arrive within its deadline is repeated from
/// the same position in the same class with the next attempt's longer deadline: a long poll stays a long poll for
/// epochs, yields and health (attacks R2-PERFORMANCE-01, R3-PERFORMANCE-01).
struct RequestPlan: Sendable, Equatable {
    /// The position the request is planned from.
    let planned: PlannedPosition
    /// Which request of the stream it is.
    let kind: RequestKind
    /// The filter.
    let filter: SyncFilter
    /// The `timeout` parameter.
    let serverTimeout: Duration
    /// The deadlines.
    let profile: TimeoutProfile
    /// `set_presence`.
    let presence: SyncSetPresence
    /// The store's commit when the request is issued (EI R6, DC 6.5 "stream wins").
    let issuedAt: CommitSeq

    /// The `/sync` endpoint of the plan.
    var endpoint: Sync {
        Sync(
            filter: filter.text, since: planned.since, setPresence: presence, serverTimeout: serverTimeout, useStateAfter: true, profile: profile)
    }

    /// The phase activity reports.
    var phase: SyncPhase {
        switch kind {
        case .skeleton: .skeleton
        case .incremental: .incremental
        }
    }

    /// The batch kind of the response, with the observation window measured at its receipt (backbone 2.3).
    func batchKind(window: ObservationWindow) -> SyncBatchKind {
        switch kind {
        case .skeleton(let skeleton): .skeleton(skeleton)
        case .incremental: .incremental(window)
        }
    }

    /// Whether the request asked the server to wait.
    var isLongPoll: Bool {
        serverTimeout > .zero
    }
}

/// Which request of the acknowledging stream a plan is.
enum RequestKind: Sendable, Equatable {
    /// A request without `since` that starts a stream.
    case skeleton(SkeletonKind)
    /// A request carrying the stored `since`.
    case incremental
}

/// The timeout class state across requests of one engine instance.
struct RequestTiming: Sendable, Equatable {
    /// The long poll's server timeout (`SyncTiming.pollTimeout`).
    let pollTimeout: Duration

    /// Whether the next request asks the server not to wait: after acquisition (engine start), wake or connectivity
    /// regain.
    var immediateNext = true
    /// Consecutive first-byte timeouts of long polls from the current position.
    var longPollAttempt = 0
    /// Consecutive first-byte timeouts of computed requests, reset by any success.
    var computedAttempt = 0

    /// The state of a new engine instance, whose long polls ask the server to wait `timing.pollTimeout`.
    init(_ timing: SyncTiming) {
        pollTimeout = timing.pollTimeout
    }

    /// The plan from `position`, for a store in `lifecycle`, in `role`, issued at `issuedAt`, for a user who chose
    /// `chosen` as their presence and whose `attendance` is as given.
    func plan(
        _ position: StoredStreamPosition, lifecycle: StoreLifecycle, role: SyncRole, chosen: OwnPresence, attendance: Attendance, issuedAt: CommitSeq
    ) -> RequestPlan {
        let planned = position.planned
        let presence = Self.setPresence(role: role, chosen: chosen, attendance: attendance)
        switch planned {
        case .skeleton:
            let kind: SkeletonKind = lifecycle == .initialized ? .afterContinuityLoss : .initialLogin
            return RequestPlan(
                planned: planned, kind: .skeleton(kind), filter: .skeleton(kind), serverTimeout: .zero, profile: .computed(attempt: computedAttempt),
                presence: presence, issuedAt: issuedAt)
        case .incremental:
            let immediate = immediateNext
            return RequestPlan(
                planned: planned, kind: .incremental, filter: .live(role), serverTimeout: immediate ? .zero : pollTimeout,
                profile: immediate ? .computed(attempt: computedAttempt) : .longPoll(serverTimeout: pollTimeout, attempt: longPollAttempt),
                presence: presence, issuedAt: issuedAt)
        }
    }

    /// `set_presence` of a request (DC 6.3 step 2). The person's own choice wins: hidden (`offline`) or away
    /// (`unavailable`) is sent as chosen, so syncing never makes them look online against it. Without such a choice the
    /// app sends `online` only while the person is at the Mac (`PresenceAttendance`: input within ten minutes, the
    /// screen unlocked, the Mac awake) and `unavailable` while they are away, so Fabric left running with nobody at the
    /// Mac does not keep them online. The background part runs while nobody uses Fabric: it sends `unavailable` for a
    /// person who shows when they are online, and their choice otherwise, never `online`.
    static func setPresence(role: SyncRole, chosen: OwnPresence, attendance: Attendance) -> SyncSetPresence {
        switch (role, chosen, attendance) {
        case (_, .offline, _): .offline
        case (_, .unavailable, _): .unavailable
        case (.agent, .online, _), (.app, .online, .away): .unavailable
        case (.app, .online, .present): .online
        }
    }

    /// A request answered: the next request is a long poll at its first deadline.
    mutating func answered() {
        immediateNext = false
        longPollAttempt = 0
        computedAttempt = 0
    }

    /// A request's first byte did not arrive within its deadline: repeat it in the same class, one attempt later.
    mutating func firstByteTimedOut(_ plan: RequestPlan) {
        if plan.isLongPoll {
            longPollAttempt = min(longPollAttempt + 1, 16)
        } else {
            computedAttempt = min(computedAttempt + 1, 16)
        }
    }

    /// The path came back or the machine woke: the next request asks the server not to wait.
    mutating func connectivityRegained() {
        immediateNext = true
        longPollAttempt = 0
    }
}
