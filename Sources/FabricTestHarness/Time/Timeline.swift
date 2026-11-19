/// The one time of a test whose hosts are real `FabricHost` processes on manual clocks and whose server is tuwunel behind
/// proxy listeners on virtual clocks (docs/TESTING.md 2 "Processes"; PN 4.4; ES 1.13.8): it settles them together and
/// moves their clocks together, so nothing a test asserts depends on how fast the machine ran.
///
/// Each host joins with the listener its requests go through (`join(_:through:)`). The timeline also carries the
/// hosts' signals: a host on `--signals relay` writes each post as a `signal` event, and the timeline delivers it to
/// every other host of the same root as a `signal` line.
///
/// **Settling.** A host's `settle` answers when no task of it is busy and it waits only on what something outside the
/// process ends, a request on the wire among them; a listener's `await_parked` answers when every request it has open
/// is parked on its virtual clock (or a hold, a black hole, a freeze). Neither alone says the whole is still: a request
/// can be on its way to the listener, or tuwunel's answer on its way to the host, while both sides look settled. So
/// `settle()` repeats rounds until one shows, for every running host, that the exchanges its coordinator has on the
/// wire are exactly the requests its listener holds parked for a client still connected, with the listener's reading
/// unchanged across the round and no relayed signal left to deliver:
///
/// ```
/// round:  each running host's listener: await_parked            → open == parked == p, abandoned a, received r
///         each running host: settle                             → exchangesInFlight e
///         deliver every signal posted since the last round      → any delivered: next round
///         e != p − a for a host                                 → next round (a request or an answer in transit)
///         each listener again: pending                          → (p, p, a, r) unchanged: settled; else next round
/// ```
///
/// A request its host cancelled while the listener held it parked (a yield cancels the parked long poll) is abandoned:
/// the host no longer counts it, and the listener keeps it parked until its own clock or the server ends it, as a
/// server ends a long poll whose client left. So it counts on neither side, and the host is settled without it.
///
/// A request in transit counts at its host and not yet at its listener; an answer in transit has left the listener
/// and still counts at its host. Either ends on its own without any clock moving, so the next round reads both sides
/// again (each read answers at once when its condition holds, or waits for it); a response tuwunel delivers between two
/// advances is such a stimulus, and the host consumes it before the timeline moves a clock.
///
/// **Writes.** tuwunel answers a parked long poll when a write gives its user news, and that answer leaves for the
/// listener a while after the write, which tuwunel answered first. So a listener counts a virtual long poll as parked
/// only while tuwunel's last empty answer to it was built after every write tuwunel had answered so far (CR-W13-165,
/// `LongPollMode.virtual`): the writes the hosts send through their listeners (a sign-in's key uploads and account
/// data among them) and those the test notes. A test writes straight at tuwunel too (a message bob sends), so
/// `settle()` and `advance(by:)` begin by noting a write at every running host's listener (`noteWrite`), and every
/// parked long poll asks tuwunel again before the first round reads it. So once a settle returns, every write made
/// before it was consumed, and only a later act ends a parked long poll: the test's next write, whose answer a test
/// may wait for at the listener (`FaultProxy.finishedLog`) and the next `settle` consumes, or the next advance. Two
/// writes are not seen: a counterpart that writes on its own while a settle runs, and a presence refresh tuwunel makes
/// at a `/sync` of the listener's own once the user's presence is 30 s old in real time (tuwunel 1.9.3's
/// `maybe_ping_presence`; a long poll is not woken for presence, but an ask sent after the refresh carries it). The
/// refresh reaches only a host whose filter keeps presence: the listener passes no presence on to the agent, whose
/// filter asks for none (`LongPollMode.virtual`).
///
/// **Advancing.** `advance(by:)` moves every clock in one global order of deadlines. Each step goes to the earliest
/// deadline among the running hosts and their listeners (or the end of the advance), settling around every move:
///
/// ```
/// step to now + d:   hosts      advanceClock(d − 1 ms)   nothing of theirs is due yet
///                    settle
///                    listeners  advance_clock(d)         the server's timers due at now + d run first
///                    settle                              their answers are consumed
///                    hosts      advanceClock(1 ms)       the hosts' timers due at now + d
///                    settle
/// ```
///
/// So a server timer and a host timer due at the same instant run server first (a long poll ends before the client's
/// first-byte deadline for it, which is later anyway), and a request a host sends after the step registers at its
/// listener at the step's instant, never earlier. `sleepMachine(for:)` steps the same way with the hosts' continuous
/// clocks only (`asleep`), bounded only by continuous deadlines; the listeners move, as the server's time passes while
/// the Mac sleeps.
///
/// When one running host's next deadline comes before every other host's and every listener's, that host advances
/// alone through its own deadlines (`advanceClock` with `untilOutside`) with its listener frozen, up to the next other
/// deadline or the end: it stops after the first wake that starts or ends an exchange or posts a signal, every other
/// clock then moves to the instant it reached, and only then does its listener let the parked request go on. So a host
/// polling a lock every second for two hours costs one line, not 7,200 steps, and still meets every other clock at
/// the instant it first does anything the others could see.
///
/// A host the test stopped (`SIGSTOP`, `stopped(_:)`) is neither settled nor advanced until `resumed(_:)`: its clocks
/// stand still while it is stopped, as its runtime sees no time pass, and the signals posted to it wait for its
/// resume. Its listener keeps moving with the others. A host whose process ended is left out for good; its listener
/// keeps moving too, so the requests it left parked end on its clock.
///
/// The timeline has one caller, the test: its methods must not run concurrently with each other.
///
/// ```swift
/// let timeline = Timeline()
/// let agent = await timeline.join(agentChannel, through: agentListener)
/// try await timeline.settle()
/// try await timeline.advance(by: .seconds(30))
/// ```
package actor Timeline {
    /// How far the timeline has advanced since it began.
    package private(set) var now: Duration = .zero
    /// What the timeline did so far, for the rig's launch-phase report.
    package private(set) var statistics = TimelineStatistics()
    /// Every host that joined, in join order.
    private var members: [Member] = []

    /// An empty timeline at time zero.
    package init() {}

    /// Adds a running `host` whose requests go through `listener`; the next `settle()` includes it.
    package func join(_ host: any TimelineHost, through listener: any TimelineListener) -> TimelineMember {
        members.append(Member(host: host, listener: listener, listenerOwner: nil))
        return TimelineMember(index: members.count - 1)
    }

    /// Adds a running `host` whose requests go through the listener `earlier` joined through (the agent alone after the
    /// app quit, through the app's listener): the listener stays one clock, moved once per step for both members, never
    /// once per member that ever used it, so it keeps the time of every other clock.
    package func join(_ host: any TimelineHost, sharingListenerOf earlier: TimelineMember) throws(TimelineFailure) -> TimelineMember {
        try requireMember(earlier)
        let owner = members[earlier.index].listenerOwner ?? earlier.index
        members.append(Member(host: host, listener: members[owner].listener, listenerOwner: owner))
        return TimelineMember(index: members.count - 1)
    }

    /// Leaves `member`'s host out of settling and advancing from now on: the test stopped its process.
    package func stopped(_ member: TimelineMember) throws(TimelineFailure) {
        try requireMember(member)
        if case .running = members[member.index].phase {
            members[member.index].phase = .stopped
        }
    }

    /// Takes `member`'s host back into settling and advancing: the test resumed its process. Its clocks still read the
    /// time it was stopped at, and the signals posted to it meanwhile are delivered by the next `settle()`.
    package func resumed(_ member: TimelineMember) throws(TimelineFailure) {
        try requireMember(member)
        if case .stopped = members[member.index].phase {
            members[member.index].phase = .running
        }
    }

    /// Notes a write at every running host's listener, so the writes the test made straight at the server are seen,
    /// then returns once every running host and its listener are settled together and no relayed signal waits to be
    /// delivered to a running host (see the type's documentation).
    package func settle() async throws(TimelineFailure) {
        try await noteWrites()
        try await settleRounds()
    }

    /// Repeats settle rounds until one shows the whole settled.
    private func settleRounds() async throws(TimelineFailure) {
        statistics.settles += 1
        while true {
            statistics.rounds += 1
            if case .settled = try await round() {
                return
            }
        }
    }

    /// Notes at every running host's listener that the test may have written at the server outside every listener:
    /// each long poll a listener holds parked asks the server again before it counts as parked. The advance steps'
    /// own settles skip it, as the test does nothing while an advance runs.
    private func noteWrites() async throws(TimelineFailure) {
        markEnded()
        for index in members.indices where members[index].phase == .running {
            try await listenerCommand(of: index) { listener throws(HarnessFailure) in try await listener.noteWrite() }
            statistics.notedWrites += 1
        }
    }

    /// Moves every clock by `duration` (whole milliseconds), step by step in deadline order, settling around every step.
    package func advance(by duration: Duration) async throws(TimelineFailure) {
        try await move(by: duration, asleep: false)
    }

    /// Moves every clock by `duration` (whole milliseconds) as a sleeping Mac sees it: the hosts' continuous clocks and
    /// the listeners' clocks, step by step in the order of the continuous deadlines and the listeners'.
    package func sleepMachine(for duration: Duration) async throws(TimelineFailure) {
        try await move(by: duration, asleep: true)
    }

    /// The earliest deadline of any running host or listener as the last settle read them, and whose it is; `nil` when
    /// nothing anywhere is due. A wait whose condition needs another member's time to pass (the background part's
    /// hand-over of an account, a long poll's end on its listener's clock) moves to it, not only to its own host's.
    package var nextDue: TimelineDue? {
        dues.min { $0.after < $1.after }
    }

    /// Every running host's and listener's next deadline as the last settle read them, earliest first: what a wait's
    /// report names when it stops.
    package var dues: [TimelineDue] {
        var dues: [TimelineDue] = []
        for (index, member) in members.enumerated() where member.phase == .running {
            if let deadline = member.reading?.nextDeadline {
                dues.append(TimelineDue(after: deadline.after, owner: member.host.name))
            }
            if member.listenerOwner == nil, let deadline = member.listenerReading?.nextDeadline {
                dues.append(TimelineDue(after: deadline, owner: listenerName(of: index)))
            }
        }
        return dues.sorted { $0.after < $1.after }
    }

    // MARK: Settling

    /// One settle round: whether it showed the whole settled.
    private func round() async throws(TimelineFailure) -> RoundOutcome {
        markEnded()
        let running = members.indices.filter { members[$0].phase == .running }
        var parked: [Int: ListenerReading] = [:]
        for index in running {
            parked[index] = try await parkedReading(of: index)
        }
        var readings: [Int: HostClockReading] = [:]
        for index in running {
            guard let reading = try await hostAnswer(of: index, { () async throws(HarnessFailure) in try await members[index].host.settle() }) else {
                return .moved
            }
            readings[index] = reading
        }
        if try await relaySignals() {
            return .moved
        }
        guard running.allSatisfy({ readings[$0]?.exchangesInFlight == parked[$0]?.connected }) else {
            statistics.transits += 1
            return .moved
        }
        for index in running {
            let current = try await currentReading(of: index)
            guard current == parked[index] else {
                statistics.transits += 1
                return .moved
            }
        }
        for index in running {
            members[index].reading = readings[index]
            members[index].listenerReading = parked[index]
        }
        return .settled
    }

    /// Delivers every signal a running host has waiting and every signal a host posted since the last round to the
    /// other hosts of its root (a stopped one queues it, an ended one drops it); whether anything was delivered.
    private func relaySignals() async throws(TimelineFailure) -> Bool {
        var delivered = false
        for index in members.indices where members[index].phase == .running && !members[index].queued.isEmpty {
            let queued = members[index].queued
            members[index].queued = []
            for signal in queued {
                delivered = try await deliver(signal, to: index) || delivered
            }
        }
        for poster in members.indices {
            let posted = members[poster].host.postedSignals()
            guard posted.count > members[poster].relayed else {
                continue
            }
            let fresh = posted[members[poster].relayed...]
            members[poster].relayed = posted.count
            let scope = members[poster].host.signalScope
            for signal in fresh {
                for receiver in members.indices where receiver != poster && members[receiver].host.signalScope == scope {
                    switch members[receiver].phase {
                    case .running: delivered = try await deliver(signal, to: receiver) || delivered
                    case .stopped: members[receiver].queued.append(signal)
                    case .ended: break
                    }
                }
            }
        }
        return delivered
    }

    /// Delivers `signal` to the host of `index`; `false` when that host has ended meanwhile.
    private func deliver(_ signal: RelayedSignal, to index: Int) async throws(TimelineFailure) -> Bool {
        let answered: Void? = try await hostAnswer(of: index) { () async throws(HarnessFailure) in try await members[index].host.deliver(signal) }
        guard answered != nil else {
            return false
        }
        statistics.signalsRelayed += 1
        return true
    }

    /// Leaves out every host whose process has ended.
    private func markEnded() {
        for index in members.indices where members[index].phase != .ended && members[index].host.hasEnded {
            members[index].phase = .ended
            members[index].queued = []
        }
    }

    // MARK: Advancing

    /// Moves every clock by `duration`, waking the hosts' and listeners' sleepers in one global deadline order.
    private func move(by duration: Duration, asleep: Bool) async throws(TimelineFailure) {
        guard duration >= .zero else {
            throw .backwards(duration)
        }
        guard Duration.milliseconds(duration.wholeMilliseconds) == duration else {
            throw .subMillisecond(duration)
        }
        var remaining = duration
        try await settle()
        while remaining > .zero {
            statistics.steps += 1
            if let lone = loneHost(within: remaining, asleep: asleep) {
                let advanced = try await advanceAlone(lone, asleep: asleep)
                now += advanced
                remaining -= advanced
                continue
            }
            let step = nextStep(within: remaining, asleep: asleep)
            if step > Self.tick {
                try await advanceHosts(by: step - Self.tick, asleep: asleep)
                try await settleRounds()
            }
            for index in members.indices where members[index].listenerOwner == nil {
                try await advanceListener(of: index, by: step)
            }
            try await settleRounds()
            try await advanceHosts(by: Self.tick, asleep: asleep)
            try await settleRounds()
            now += step
            remaining -= step
        }
    }

    /// The smallest move a step makes: the hosts' readings are in whole milliseconds, rounded up.
    private static let tick = Duration.milliseconds(1)

    /// The next step within `remaining`: to the earliest deadline of a running host (a continuous one while the machine
    /// sleeps) or of its listener, read at the last settle, and at least one tick.
    private func nextStep(within remaining: Duration, asleep: Bool) -> Duration {
        var step = remaining
        for member in members where member.phase == .running {
            if let deadline = member.reading?.nextDeadline, !asleep || deadline.clock == .continuous {
                step = min(step, deadline.after)
            }
            if let deadline = member.listenerReading?.nextDeadline {
                step = min(step, deadline)
            }
        }
        return max(step, Self.tick)
    }

    /// The running host whose next deadline comes before every other running host's and every listener's, with how
    /// far it may advance alone: to the end of the advance when nothing else is due by then, else to one tick before
    /// the next other deadline (that instant is a shared step's). `nil` when no host is alone that way.
    private func loneHost(within remaining: Duration, asleep: Bool) -> LoneHost? {
        let deadlines = members.indices.compactMap { index -> HostDue? in
            guard members[index].phase == .running, let deadline = members[index].reading?.nextDeadline,
                !asleep || deadline.clock == .continuous
            else {
                return nil
            }
            return HostDue(index: index, after: deadline.after)
        }
        guard let first = deadlines.min(by: { $0.after < $1.after }) else {
            return nil
        }
        var others = deadlines.filter { $0.index != first.index }.map(\.after)
        for member in members where member.phase == .running {
            if let deadline = member.listenerReading?.nextDeadline {
                others.append(deadline)
            }
        }
        let span = others.filter { $0 <= remaining }.min().map { $0 - Self.tick } ?? remaining
        guard span >= first.after, span > .zero else {
            return nil
        }
        return LoneHost(index: first.index, span: span)
    }

    /// Advances `lone`'s host alone with its listener frozen, then every other clock to the instant it reached, then
    /// lets its listener go on and settles; how far the clocks moved (nothing when the host ended on the way).
    private func advanceAlone(_ lone: LoneHost, asleep: Bool) async throws(TimelineFailure) -> Duration {
        try await listenerCommand(of: lone.index) { listener throws(HarnessFailure) in try await listener.freeze() }
        let moved = try await hostAnswer(of: lone.index) { () async throws(HarnessFailure) in
            try await members[lone.index].host.advanceAlone(by: lone.span, asleep: asleep)
        }
        let advanced = moved?.advanced ?? .zero
        if advanced > .zero {
            markEnded()
            for index in members.indices where index != lone.index && members[index].phase == .running {
                _ = try await hostAnswer(of: index) { () async throws(HarnessFailure) in
                    try await members[index].host.advanceClock(by: advanced, asleep: asleep)
                }
            }
            for index in members.indices where members[index].listenerOwner == nil {
                try await advanceListener(of: index, by: advanced)
            }
        }
        try await listenerCommand(of: lone.index) { listener throws(HarnessFailure) in try await listener.thaw() }
        statistics.loneAdvances += 1
        try await settleRounds()
        return advanced
    }

    /// Advances every running host's clocks by `duration`.
    private func advanceHosts(by duration: Duration, asleep: Bool) async throws(TimelineFailure) {
        markEnded()
        for index in members.indices where members[index].phase == .running {
            _ = try await hostAnswer(of: index) { () async throws(HarnessFailure) in
                try await members[index].host.advanceClock(by: duration, asleep: asleep)
            }
        }
    }

    // MARK: Failures

    /// Runs a host's line; `nil` when it failed because the host ended (the host is left out from then on), a failure
    /// of a running host otherwise.
    private func hostAnswer<Answer: Sendable>(
        of index: Int, _ line: () async throws(HarnessFailure) -> Answer
    ) async throws(TimelineFailure) -> Answer? {
        do {
            return try await line()
        } catch {
            guard members[index].host.hasEnded else {
                throw .counterpart(name: members[index].host.name, failure: error)
            }
            members[index].phase = .ended
            members[index].queued = []
            return nil
        }
    }

    /// The reading of `index`'s listener once every request it has open is parked.
    private func parkedReading(of index: Int) async throws(TimelineFailure) -> ListenerReading {
        let listener = members[index].listener
        do {
            return try await listener.parkedReading()
        } catch {
            throw .counterpart(name: listenerName(of: index), failure: error)
        }
    }

    /// The reading of `index`'s listener now.
    private func currentReading(of index: Int) async throws(TimelineFailure) -> ListenerReading {
        let listener = members[index].listener
        do {
            return try await listener.currentReading()
        } catch {
            throw .counterpart(name: listenerName(of: index), failure: error)
        }
    }

    /// Moves the clock of `index`'s listener by `duration`.
    private func advanceListener(of index: Int, by duration: Duration) async throws(TimelineFailure) {
        let listener = members[index].listener
        do {
            try await listener.advanceClock(by: duration)
        } catch {
            throw .counterpart(name: listenerName(of: index), failure: error)
        }
    }

    /// Runs `command` on `index`'s listener.
    private func listenerCommand(
        of index: Int, _ command: (any TimelineListener) async throws(HarnessFailure) -> Void
    ) async throws(TimelineFailure) {
        let listener = members[index].listener
        do {
            try await command(listener)
        } catch {
            throw .counterpart(name: listenerName(of: index), failure: error)
        }
    }

    /// The name of `index`'s listener in failures.
    private func listenerName(of index: Int) -> String {
        "the listener of \(members[index].host.name)"
    }

    /// Fails for a member this timeline never handed out.
    private func requireMember(_ member: TimelineMember) throws(TimelineFailure) {
        guard members.indices.contains(member.index) else {
            throw .unknownMember
        }
    }
}

/// The next deadline of one member of a `Timeline`: how far off it is, and whose clock it is on.
package struct TimelineDue: Sendable, Equatable, CustomStringConvertible {
    /// How far from the timeline's now.
    package let after: Duration
    /// The host, or the listener, whose deadline it is.
    package let owner: String

    /// The deadline and whose it is, as a report line names it.
    package var description: String {
        "\(owner) in \(after)"
    }
}

/// A host of a `Timeline`, as `join(_:through:)` returned it.
package struct TimelineMember: Sendable, Hashable {
    /// Its place in join order.
    fileprivate let index: Int
}

/// What a `Timeline` did so far: reported by the rig, never asserted against a budget.
package struct TimelineStatistics: Sendable, Equatable {
    /// `settle()` calls, the advances' own included.
    package var settles = 0
    /// Writes noted at listeners (`TimelineListener.noteWrite()`): one per running host at each `settle()` and at the
    /// start of each advance.
    package var notedWrites = 0
    /// Settle rounds: one per settle when nothing was in transit.
    package var rounds = 0
    /// Rounds that found a request or an answer in transit, or the listener moved during the round.
    package var transits = 0
    /// Advance steps.
    package var steps = 0
    /// Signals delivered to hosts.
    package var signalsRelayed = 0
    /// Steps in which one host advanced alone through its own deadlines.
    package var loneAdvances = 0

    /// No settle, round, step or signal yet.
    package init() {}
}

/// Why a `Timeline` failed.
package enum TimelineFailure: Error, Sendable, Equatable {
    /// A running host's line or a listener's command failed.
    case counterpart(name: String, failure: HarnessFailure)
    /// An advance by a negative duration: clocks only move forward.
    case backwards(Duration)
    /// An advance by a duration that is not whole milliseconds, which the clocks' lines cannot carry.
    case subMillisecond(Duration)
    /// A member this timeline never handed out.
    case unknownMember
}

/// One host of the timeline and what the timeline knows of it.
private struct Member {
    /// The host.
    let host: any TimelineHost
    /// The listener its requests go through.
    let listener: any TimelineListener
    /// The earlier member whose listener this one shares, which moves it; nil when the member moves its own.
    let listenerOwner: Int?
    /// Whether it is settled and advanced.
    var phase = MemberPhase.running
    /// How many of its posted signals were already relayed.
    var relayed = 0
    /// Signals posted to it while it was stopped.
    var queued: [RelayedSignal] = []
    /// Its reading at the last settle.
    var reading: HostClockReading?
    /// Its listener's reading at the last settle.
    var listenerReading: ListenerReading?
}

/// Where a host stands on the timeline.
private enum MemberPhase: Equatable {
    /// Settled and advanced with the others.
    case running
    /// Stopped by the test: neither settled nor advanced, its signals queued.
    case stopped
    /// Its process ended: left out for good.
    case ended
}

/// A running host's next deadline.
private struct HostDue {
    /// The host's place in join order.
    let index: Int
    /// The advance that wakes its first sleeper.
    let after: Duration
}

/// A host that may advance alone, and how far.
private struct LoneHost {
    /// The host's place in join order.
    let index: Int
    /// How far it may advance before anything else is due.
    let span: Duration
}

/// What one settle round showed.
private enum RoundOutcome {
    /// Every running host and its listener agree and nothing moved during the round.
    case settled
    /// Something was in transit, moved or was delivered: another round.
    case moved
}
