/// Several manual time sources moved as one timeline (backbone 3.7, docs/TESTING.md 2 "Processes"): the members of an
/// in-process rig, each on a source of its own as a process is on its own clocks, and the server they talk to.
///
/// One source's `advance` wakes only its own sleepers and awaits only its own activity, so moving several sources one
/// after the other would run one member's timer while another member's clock, or the server's, still read the time
/// before it, and two members woken in one source's advance would run at once. A timeline instead steps them together:
///
/// ```
/// await `settle`
/// while some sleeper of any source is due within what is left of the advance:
///     move every clock that moves to that sleeper's deadline; wake that one sleeper; await `settle`
/// move every clock the rest of the way; await `settle`
/// ```
///
/// so every clock reads the woken deadline when its sleeper resumes, one sleeper wakes at a time across all sources,
/// and `settle` (the caller's quiescence of every source, which a source's own activity cannot see) holds before the
/// next one wakes. Each step reads the due sleepers and moves the clocks in one exclusive section over every source
/// (`ClockSteps`), so a sleeper that arrives meanwhile is never passed. Sleepers wake earliest deadline first, measured from each clock's own position; within one deadline
/// the source listed first wakes first (`.reverse`: last), and within a source registration order applies as in
/// `ManualTimeSource.advance(by:order:)`. A sleeper a woken task registers inside the advance, on any source, wakes in
/// the same call in its turn.
///
/// ```swift
/// let moves = [TimelineMove(server, .awake), TimelineMove(app, .asleep)]
/// try await ManualTimeline.advance(moves, by: .seconds(30), order: .registration) { try await rig.settleEverything() }
/// ```
package enum ManualTimeline {
    /// Moves every source of `moves` by `duration` as its motion says (a negative duration moves nothing), waking the
    /// due sleepers one at a time across all of them, and awaits `settle` before the first step, after each wake and
    /// once at the end. The first failure of `settle` ends the advance where it is. Call it from an untracked task (the
    /// test).
    ///
    /// Every step starts once `settle` returned, the first one too, as a source's own advance starts at quiescence
    /// (`ManualTimeSource.advance(by:order:)`): work a stimulus started just before (an in-process member's stop path,
    /// its store writes on their own threads) reaches the waits `settle` counts as rest, and arms the timers it arms,
    /// while every clock still reads the time it started at, never at whatever point of the advance its tasks ran.
    package static func advance<Failure: Error>(
        _ moves: [TimelineMove], by duration: Duration, order: WakeOrder,
        settle: () async throws(Failure) -> Void
    ) async throws(Failure) {
        var remaining = max(duration, .zero)
        let clocks = moves.flatMap(\.clocks)
        try await settle()
        while true {
            await ClockSteps.probe(clocks)
            let step = ClockSteps.step(over: clocks, within: remaining) { nextDue(in: moves, within: remaining, order: order) }
            remaining -= step.moved
            guard let next = step.due else {
                break
            }
            let woken = next.clock.wake(next.ticket)
            if woken != nil {
                try await settle()
            }
            next.clock.drive.enter(.idle)
        }
        clocks.forEach { $0.drive.enter(.settling) }
        try await settle()
        for move in moves {
            move.clocks.forEach { $0.drive.enter(.idle) }
        }
    }

    /// The sleeper that wakes first within `limit` across `moves`: the earliest distance, then the source listed first
    /// (`.reverse`: last), then the source's own order.
    private static func nextDue(in moves: [TimelineMove], within limit: Duration, order: WakeOrder) -> DueSleeper? {
        let listed: [TimelineMove] =
            switch order {
            case .registration: moves
            case .reverse: moves.reversed()
            }
        var best: DueSleeper?
        for move in listed {
            guard let due = move.clocks.compactMap({ $0.nextDue(within: limit, order: order) }).min(by: order.sleeperOrder.precedes) else {
                continue
            }
            if let current = best, current.distance <= due.distance {
                continue
            }
            best = due
        }
        return best
    }
}

/// One source of a timeline step and how its clocks move.
package struct TimelineMove: Sendable {
    /// The source.
    package let source: ManualTimeSource
    /// Whether it is awake for the step (both clocks move) or its machine sleeps (only the continuous clock moves).
    package let motion: ClockMotion

    /// `source` moving as `motion` says.
    package init(_ source: ManualTimeSource, _ motion: ClockMotion) {
        self.source = source
        self.motion = motion
    }

    /// The clocks that move.
    var clocks: [ManualClock] {
        switch motion {
        case .awake: [source.continuous, source.suspending]
        case .asleep: [source.continuous]
        }
    }
}

/// How a source's clocks move in a timeline step (backbone 3.7).
package enum ClockMotion: Sendable, Hashable {
    /// Its machine runs: both clocks move.
    case awake
    /// Its machine sleeps: only the continuous clock moves, so awake-time staleness stays put.
    case asleep
}
