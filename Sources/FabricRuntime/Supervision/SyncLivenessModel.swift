package import FabricAPI

/// The watchdog's judgement of one sync loop (backbone 6.4, PN 1.10.2), as a pure value over awake-time readings:
/// whether the loop must be restarted, and the delivery health its progress implies.
///
/// Progress is the latest of a committed segment, a completed request, or response bytes received, so a response
/// that is still arriving is never cut (attack R1-P2): the loop is restarted only when none of these happened for
/// twice the current request's deadline (its first-byte deadline before the first byte, its idle deadline after)
/// of awake time on a satisfied path, or for twice the idle deadline while a received response is being applied.
/// Between requests (backoff, blocked) nothing is restarted: the engine's own deadlines and `RetryPolicy` govern
/// those waits.
///
/// `syncStalled` needs 10 minutes of awake time on a satisfied path without a committed segment or received
/// bytes. Time in which a computed request (skeleton, `timeout = 0`, bootstrap chunk) waits inside its first-byte
/// deadline is excluded, up to 30 minutes of such waiting per run of computed attempts; a long poll is never
/// excluded, however long its escalated deadline (round 3: R3-PERFORMANCE-01). A response whose bytes have been
/// arriving for `slowLinkAfter` of satisfied time without completing is `catchingUp(.slowLink)`, and a computed request
/// inside its deadline is `catchingUp(.serverPreparing)`: progress, never a problem (round 2: R2-PERFORMANCE-12).
///
/// A slow link is judged over a window of time, never from one moment of one answer: a long poll waiting for news has
/// received nothing and is no slow link, and an answer that completes within `slowLinkAfter`, whatever its size, never
/// makes the link slow. Every small long-poll answer passes through `receiving` for a millisecond or so between its
/// first byte and its completion, and a link counted slow there flipped the health to catching up and back hundreds
/// of times an hour on a server answering in a third of a second (2026-11-13).
///
/// Every reading is the awake clock's duration since the watchdog opened it; time while the path is unsatisfied
/// counts for nothing.
///
/// ```swift
/// var model = SyncLivenessModel(at: awake.elapsed())
/// model.requestStarted(.longPoll(serverTimeout: .seconds(30), attempt: 0), at: awake.elapsed())
/// if case .restart = model.verdict(at: awake.elapsed()).restart { restartLoop() }
/// ```
package struct SyncLivenessModel: Sendable, Equatable {
    /// The awake time without a commit or received bytes after which sync counts as stalled.
    package static let stallThreshold: Duration = .seconds(600)
    /// The most computed first-byte waiting a run of computed attempts may exclude from the stall time.
    package static let computedExclusionCap: Duration = .seconds(1_800)
    /// The idle deadline a response being applied is held to (ES 1.2.1).
    package static let applyIdleDeadline: Duration = .seconds(60)
    /// How long a response's bytes must have been arriving, without the response completing, before the link counts as
    /// slow: catching up measurably behind, not one answer's last millisecond.
    package static let slowLinkAfter: Duration = .seconds(5)

    /// The path's state and the satisfied-time bookkeeping.
    private var path: PathClock
    /// What the loop is doing, in satisfied time.
    private var phase = WatchedPhase.idle
    /// Satisfied time of the last unit of any progress (commit, completed request, bytes, a request start).
    private var lastProgress: Duration
    /// Satisfied time of the last commit or received bytes (the stall rule's progress).
    private var lastStallProgress: Duration
    /// Computed first-byte waiting closed since the last stall progress.
    private var computedWaiting: Duration = .zero

    /// A model opened at awake reading `at`, on a satisfied path, before any request.
    package init(at reading: Duration) {
        path = PathClock(openedAt: reading)
        lastProgress = .zero
        lastStallProgress = .zero
    }

    /// The path changed at `reading`.
    package mutating func pathChanged(_ availability: PathAvailability, at reading: Duration) {
        path.change(to: availability, at: reading)
    }

    /// A request with `profile` started at `reading`.
    package mutating func requestStarted(_ profile: TimeoutProfile, at reading: Duration) {
        let now = path.satisfied(at: reading)
        closeComputedWait(at: now)
        let kind: WatchedRequestKind =
            switch profile {
            case .computed: .computed
            case .longPoll, .standard, .transfer, .discovery, .tokenRotation: .other
            }
        phase = .awaitingFirstByte(
            WaitingRequest(kind: kind, startedAt: now, firstByteDeadline: profile.firstByteDeadline, idleDeadline: profile.idleDeadline))
        lastProgress = now
    }

    /// The request in flight received response bytes at `reading`.
    package mutating func responseBytes(at reading: Duration) {
        let now = path.satisfied(at: reading)
        closeComputedWait(at: now)
        switch phase {
        case .awaitingFirstByte(let request):
            phase = .receiving(ReceivingResponse(idleDeadline: request.idleDeadline, since: now))
        case .receiving, .applying, .idle:
            // Bytes while applying or between requests are the late count of an answer that already completed (the totals
            // reach the watch through a task of their own) or of a read the watch does not follow: progress, never a
            // response in flight.
            break
        }
        lastProgress = now
        lastStallProgress = now
        computedWaiting = .zero
    }

    /// The request in flight completed (answered or failed) at `reading`; what follows is its application or the
    /// engine's backoff, which `applying(at:)` and `idle(at:)` tell apart.
    package mutating func requestCompleted(at reading: Duration) {
        let now = path.satisfied(at: reading)
        closeComputedWait(at: now)
        phase = .applying(since: now)
        lastProgress = now
    }

    /// A unit committed at `reading`.
    package mutating func segmentCommitted(at reading: Duration) {
        let now = path.satisfied(at: reading)
        if case .applying = phase {
            phase = .applying(since: now)
        }
        lastProgress = now
        lastStallProgress = now
        computedWaiting = .zero
    }

    /// The engine waits between requests (backoff, blocked on the path, credentials or storage) from `reading`.
    package mutating func idle(at reading: Duration) {
        let now = path.satisfied(at: reading)
        closeComputedWait(at: now)
        phase = .idle
    }

    /// The watchdog restarted the loop at `reading`: the new instance starts with fresh expectations, while the
    /// stall time keeps running (a restart is not progress).
    package mutating func restarted(at reading: Duration) {
        let now = path.satisfied(at: reading)
        closeComputedWait(at: now)
        phase = .idle
        lastProgress = now
    }

    /// The verdict at `reading`.
    package func verdict(at reading: Duration) -> LivenessVerdict {
        let now = path.satisfied(at: reading)
        let restart: RestartDecision =
            switch restartInstant() {
            case .some(let instant) where now >= instant: .restart
            case .some, .none: .keepRunning
            }
        let stalled = (now - lastStallProgress) - excludedComputed(at: now) >= Self.stallThreshold
        let health: WatchedHealth
        if stalled {
            health = .stalled
        } else {
            switch phase {
            case .receiving(let receiving) where now - receiving.since >= Self.slowLinkAfter: health = .catchingUp(.slowLink)
            case .awaitingFirstByte(let request) where request.kind == .computed && now - request.startedAt < request.firstByteDeadline:
                health = .catchingUp(.serverPreparing)
            case .receiving, .awaitingFirstByte, .applying, .idle: health = .progressing
            }
        }
        return LivenessVerdict(restart: restart, health: health)
    }

    /// The next awake reading at which a restart becomes due, absent while nothing can become due (between requests
    /// or on an unsatisfied path).
    package func nextRestartReading(after reading: Duration) -> Duration? {
        guard path.isSatisfied, let instant = restartInstant() else {
            return nil
        }
        let now = path.satisfied(at: reading)
        return reading + max(instant - now, .zero)
    }

    /// The next awake reading at which the verdict's health can change with time alone: when a response that is still
    /// arriving reaches `slowLinkAfter`, or a computed request leaves its first-byte deadline; absent while neither can
    /// happen (or on an unsatisfied path, where time does not count).
    package func nextHealthReading(after reading: Duration) -> Duration? {
        guard path.isSatisfied else {
            return nil
        }
        let now = path.satisfied(at: reading)
        let instant: Duration? =
            switch phase {
            case .receiving(let receiving) where now - receiving.since < Self.slowLinkAfter: receiving.since + Self.slowLinkAfter
            case .awaitingFirstByte(let request) where request.kind == .computed && now - request.startedAt < request.firstByteDeadline:
                request.startedAt + request.firstByteDeadline
            case .receiving, .awaitingFirstByte, .applying, .idle: nil
            }
        return instant.map { reading + ($0 - now) }
    }

    /// The satisfied-time instant at which the current phase is silent for twice its deadline.
    private func restartInstant() -> Duration? {
        switch phase {
        case .awaitingFirstByte(let request): max(lastProgress, request.startedAt) + request.firstByteDeadline * 2
        case .receiving(let receiving): lastProgress + receiving.idleDeadline * 2
        case .applying(let since): max(lastProgress, since) + Self.applyIdleDeadline * 2
        case .idle: nil
        }
    }

    /// The computed first-byte waiting excluded from the stall time at `now`, capped per run.
    private func excludedComputed(at now: Duration) -> Duration {
        var open = Duration.zero
        if case .awaitingFirstByte(let request) = phase, request.kind == .computed {
            open = min(now - request.startedAt, request.firstByteDeadline)
        }
        return min(computedWaiting + open, Self.computedExclusionCap)
    }

    /// Adds the waiting of a computed request awaiting its first byte, up to its deadline, to the run's total.
    private mutating func closeComputedWait(at now: Duration) {
        guard case .awaitingFirstByte(let request) = phase, request.kind == .computed else {
            return
        }
        computedWaiting += min(now - request.startedAt, request.firstByteDeadline)
    }
}

/// What the watchdog concluded at one reading.
package struct LivenessVerdict: Sendable, Equatable {
    /// Whether to restart the loop.
    package let restart: RestartDecision
    /// The health the loop's progress implies.
    package let health: WatchedHealth
}

/// Whether a silent loop is restarted.
package enum RestartDecision: Sendable, Equatable {
    /// The loop is making progress, or its silence is within twice its deadline.
    case keepRunning
    /// Silent for twice its deadline of awake time on a satisfied path: restart it (a `fault` log).
    case restart
}

/// The delivery health a sync loop's progress implies.
package enum WatchedHealth: Sendable, Equatable {
    /// Requests and commits come as expected.
    case progressing
    /// Progress without a commit yet: shown as progress.
    case catchingUp(CatchUpProgress)
    /// `syncStalled`.
    case stalled
}

/// Whether the network path lets requests through (`SystemEvent.path`).
package enum PathAvailability: Sendable, Equatable {
    /// Satisfied.
    case satisfied
    /// Unsatisfied: time does not count.
    case unsatisfied
}

/// Awake time minus the time the path was unsatisfied.
private struct PathClock: Sendable, Equatable {
    /// The awake reading the model was opened at.
    let openedAt: Duration
    /// Unsatisfied time closed so far.
    var unsatisfiedTotal: Duration = .zero
    /// The awake reading the current unsatisfied period began at, while the path is unsatisfied.
    var unsatisfiedSince: Duration?

    /// Whether the path is satisfied now.
    var isSatisfied: Bool {
        unsatisfiedSince == nil
    }

    /// A clock opened at `reading`.
    init(openedAt reading: Duration) {
        openedAt = reading
    }

    /// Records a change at `reading`.
    mutating func change(to availability: PathAvailability, at reading: Duration) {
        switch (availability, unsatisfiedSince) {
        case (.unsatisfied, .none):
            unsatisfiedSince = reading
        case (.satisfied, .some(let since)):
            unsatisfiedTotal += max(reading - since, .zero)
            unsatisfiedSince = nil
        case (.unsatisfied, .some), (.satisfied, .none):
            break
        }
    }

    /// The satisfied time at awake reading `reading`.
    func satisfied(at reading: Duration) -> Duration {
        let open = unsatisfiedSince.map { max(reading - $0, .zero) } ?? .zero
        return max(reading - openedAt - unsatisfiedTotal - open, .zero)
    }
}

/// What the watched loop is doing.
private enum WatchedPhase: Sendable, Equatable {
    /// Between requests.
    case idle
    /// A request waits for its first byte.
    case awaitingFirstByte(WaitingRequest)
    /// A response is arriving.
    case receiving(ReceivingResponse)
    /// A received response is being applied, since this satisfied time.
    case applying(since: Duration)
}

/// A request awaiting its first byte.
private struct WaitingRequest: Sendable, Equatable {
    /// Computed or not (the stall exclusion).
    let kind: WatchedRequestKind
    /// When it started, in satisfied time.
    let startedAt: Duration
    /// Its first-byte deadline.
    let firstByteDeadline: Duration
    /// Its idle deadline once bytes flow.
    let idleDeadline: Duration
}

/// A response receiving bytes.
private struct ReceivingResponse: Sendable, Equatable {
    /// Its idle deadline.
    let idleDeadline: Duration
    /// When its first byte arrived, in satisfied time.
    let since: Duration
}

/// Whether a request computes on the server (its first-byte wait is excluded from the stall time).
private enum WatchedRequestKind: Sendable, Equatable {
    /// `TimeoutProfile.computed`.
    case computed
    /// Any other profile, the long poll included.
    case other
}
