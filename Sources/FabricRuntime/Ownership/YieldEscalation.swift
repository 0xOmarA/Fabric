/// When the app escalates a yield it asked for (backbone 3.3 "Agent does not yield", PN 1.3.3), as a pure value
/// over awake-time readings (`SuspendingClock`, so a sleep in between never triggers it).
///
/// The clock runs from the yielding owner's last liveness, never from the request: the `yieldRequested` post
/// itself, each change of `agent_account.yield_liveness` (a response byte or a committed segment of the response
/// the agent finishes), and each commit observed in the account store. The threshold is twice the idle deadline
/// (2 × 60 s) while the agent finishes a response that is receiving bytes, and 10 s otherwise, since a yielding
/// agent keeps no request without a byte. Past it, the app confirms the holder and sends `SIGTERM`; a stopped
/// holder handles it only when continued, so no timeout ever transfers ownership from a live holder (C11).
///
/// ```swift
/// var escalation = YieldEscalation(requestedAt: awake.elapsed())
/// escalation.observed(.responseProgress, at: awake.elapsed())
/// if case .escalate = escalation.decision(at: awake.elapsed()) { terminateHolder() }
/// ```
package struct YieldEscalation: Sendable, Equatable {
    /// The threshold while nothing shows a response being finished.
    package static let idleThreshold: Duration = .seconds(10)
    /// The threshold while the agent finishes a response that is receiving bytes: twice the idle deadline.
    package static let flowingThreshold: Duration = .seconds(120)

    /// The awake reading of the last liveness.
    private var lastLiveness: Duration
    /// Whether the yielding owner showed it is finishing a response.
    private var finishing = FinishingEvidence.none

    /// An escalation whose clock starts at the `yieldRequested` post.
    package init(requestedAt reading: Duration) {
        lastLiveness = reading
    }

    /// Records liveness at `reading`.
    package mutating func observed(_ liveness: YieldLiveness, at reading: Duration) {
        lastLiveness = max(lastLiveness, reading)
        if case .responseProgress = liveness {
            finishing = .finishingResponse
        }
    }

    /// The threshold now in force.
    package var threshold: Duration {
        switch finishing {
        case .none: Self.idleThreshold
        case .finishingResponse: Self.flowingThreshold
        }
    }

    /// Whether to escalate at `reading`, or how long to wait.
    package func decision(at reading: Duration) -> EscalationDecision {
        let due = lastLiveness + threshold
        return reading >= due ? .escalate : .waitUntil(due)
    }
}

/// One sign of a yielding owner's liveness.
package enum YieldLiveness: Sendable, Equatable {
    /// `agent_account.yield_liveness` changed: a byte or a segment of the response being finished.
    case responseProgress
    /// A commit appeared in the account store.
    case commit
}

/// What the escalation rule says.
package enum EscalationDecision: Sendable, Equatable {
    /// Wait until this awake reading (unless new liveness arrives).
    case waitUntil(Duration)
    /// Confirm the holder and send `SIGTERM`.
    case escalate
}

/// Whether the yielding owner showed it is finishing a response.
private enum FinishingEvidence: Sendable, Equatable {
    /// No sign yet.
    case none
    /// `yield_liveness` moved: a response is being finished.
    case finishingResponse
}
