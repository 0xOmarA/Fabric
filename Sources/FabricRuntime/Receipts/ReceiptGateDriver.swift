package import FabricCore

/// Turns attention facts into receipt decisions; app only, main actor (PN 1.11.3, C5, attack R1-B2).
///
/// It re-evaluates on every published fact change and at the next instant at which a predicate can change without
/// any new fact (`ReceiptGate`'s wake: a row finishing its 1 s dwell, `lastInput + 120 s`, and every 5 s while
/// rows are unseen only because the user is idle), refreshing `lastInput` from the system-wide `InputIdleSource`
/// before each evaluation. So a message that arrives in an open room is receipted 1 s after it became visible even
/// if no further frame comes, an idle user stops producing receipts at `lastInput + 120 s` exactly, and the first
/// input anywhere in the session receipts every row still visible within 5 s.
///
/// Per timeline it sends at most one receipt per second, never the same event twice and never an event displayed
/// before the last one it receipted; the read marker (`m.fully_read`) moves only forward, to a target displayed
/// after the marker it last set in the same contiguous view. The wait is a child of `run()`, which the app's
/// composition root runs for the life of the UI and cancels when it ends.
///
/// It also reports each room the user opens (PN 1.11.3 "Marked unread"): when a room's timeline, main or a thread,
/// becomes the one shown in a key, visible window of an active session, once per showing, so the app resets the
/// room's `m.marked_unread` flag (spec, unread markers). Leaving the window or the session keeps the room open; only
/// showing another room or no timeline ends the showing, so a room the user marks unread while it stays shown keeps
/// its flag until it is opened again.
///
/// ```swift
/// let driver = ReceiptGateDriver(idle: SystemInputIdle(), clock: TimeSourceInstantClock(time), sink: receipts)
/// group.addTask { await driver.run() }
/// driver.factsChanged(facts)
/// ```
@MainActor
package final class ReceiptGateDriver {
    /// The shortest interval between two receipts of one timeline (PN 1.11.3 "Rate").
    package static let receiptInterval: Duration = .seconds(1)

    /// System-wide input idle time.
    private let idle: any InputIdleSource
    /// The clock facts' instants are on.
    private let clock: any InstantClock
    /// Where decisions go.
    private let sink: any ReceiptSink
    /// Woken by every published fact.
    private let changed = WakeSignal()
    /// The facts as last published.
    private var facts = AttentionFacts.none
    /// The last receipt per timeline.
    private var receipts: [TimelineKey: Receipted] = [:]
    /// The event the read marker was last moved to, per room.
    private var markers: [RoomId: EventId] = [:]
    /// The room whose opening was last reported, while its timeline stays shown; nil once no timeline is shown.
    private var opened: RoomOpening?

    /// A driver reading `idle`, timed by `clock`, deciding into `sink`.
    package init(idle: any InputIdleSource, clock: any InstantClock, sink: any ReceiptSink) {
        self.idle = idle
        self.clock = clock
        self.sink = sink
    }

    /// Records newly published facts and wakes the evaluation loop.
    package func factsChanged(_ facts: AttentionFacts) {
        self.facts = facts
        changed.notify()
    }

    /// Evaluates now and at every wake until the calling task is cancelled.
    package func run() async {
        while !Task.isCancelled {
            let generation = changed.generation
            let wake = await evaluate()
            await wait(since: generation, wake: wake)
        }
    }

    /// One evaluation: decides, hands the decision to the sink, and returns when to evaluate again.
    private func evaluate() async -> GateWake {
        let now = clock.now()
        let refreshed = facts.refreshingLastInput(idle: idle.idleNow(), at: now)
        let evaluation = ReceiptGate.evaluate(refreshed, at: now)
        var decision = GateDecision(openedRoom: opening(in: refreshed), receipts: [], readMarkers: [])
        var wake = evaluation.wake
        if case .event(let target) = evaluation.target, case .app(let app) = refreshed, case .showing(let timeline) = app.timeline {
            switch admission(of: target, rows: timeline.rows, at: now) {
            case .admitted:
                receipts[TimelineKey(target)] = Receipted(event: target.event.event, at: now)
                decision.receipts.append(target)
                if let move = markerMove(for: target, rows: timeline.rows) {
                    markers[target.event.room] = target.event.event
                    decision.readMarkers.append(move)
                }
            case .deferred(let until):
                wake = earlier(wake, .at(until))
            case .alreadyReceipted, .behindLastReceipt:
                break
            }
        }
        // A thread shown beside the conversation (the thread card) is judged as its own timeline: its seen replies get a
        // receipt for that thread, and never move the room's read marker, which follows the main timeline.
        if case .app(let app) = refreshed {
            for shown in app.alsoShown {
                guard case .thread = shown.thread else {
                    continue
                }
                let alone = AttentionFacts.app(
                    AppAttention(window: app.window, session: app.session, lastInput: app.lastInput, timeline: .showing(shown)))
                let threadEvaluation = ReceiptGate.evaluate(alone, at: now)
                wake = earlier(wake, threadEvaluation.wake)
                guard case .event(let target) = threadEvaluation.target else {
                    continue
                }
                switch admission(of: target, rows: shown.rows, at: now) {
                case .admitted:
                    receipts[TimelineKey(target)] = Receipted(event: target.event.event, at: now)
                    decision.receipts.append(target)
                case .deferred(let until):
                    wake = earlier(wake, .at(until))
                case .alreadyReceipted, .behindLastReceipt:
                    break
                }
            }
        }
        await sink.gateDecided(decision)
        return wake
    }

    /// The room the user has just opened, if the shown timeline's room is newly displayed to an attending user; keeps
    /// track of the room shown so each showing is reported once.
    private func opening(in facts: AttentionFacts) -> RoomOpening? {
        guard case .app(let app) = facts, case .showing(let timeline) = app.timeline else {
            opened = nil
            return nil
        }
        let shown = RoomOpening(account: timeline.account, room: timeline.room)
        guard shown != opened, app.window == .keyAndVisible, app.session == .active else {
            return nil
        }
        opened = shown
        return shown
    }

    /// Whether `target` may be receipted now: not the event last receipted in its timeline, not displayed before
    /// it, and at least a second after the timeline's last receipt.
    private func admission(of target: ReceiptTarget, rows: [VisibleRowFact], at now: ContinuousClock.Instant) -> Admission {
        guard let last = receipts[TimelineKey(target)] else {
            return .admitted
        }
        if last.event == target.event.event {
            return .alreadyReceipted
        }
        if let lastIndex = rows.firstIndex(where: { $0.event.event == last.event }),
            let targetIndex = rows.firstIndex(where: { $0.event == target.event }), lastIndex > targetIndex
        {
            return .behindLastReceipt
        }
        let allowed = last.at + Self.receiptInterval
        return now >= allowed ? .admitted : .deferred(until: allowed)
    }

    /// The read-marker move to `target`, when it is forward: no marker set yet by this driver in the room, or the
    /// last marker displayed before the target in the same view (so every row between was displayed contiguously).
    private func markerMove(for target: ReceiptTarget, rows: [VisibleRowFact]) -> ReadMarkerMove? {
        let move = ReadMarkerMove(account: target.account, event: target.event)
        guard let marker = markers[target.event.room] else {
            return move
        }
        guard marker != target.event.event, let markerIndex = rows.firstIndex(where: { $0.event.event == marker }),
            let targetIndex = rows.firstIndex(where: { $0.event == target.event }), markerIndex < targetIndex
        else {
            return nil
        }
        return move
    }

    /// Waits for a fact published after `generation`, or `wake`, whichever comes first. The driver holds an
    /// `InstantClock`, not a `TimeSource`, so the race runs in the activity of the task that runs `run()`
    /// (`Activity.current`): a tracked caller parks at `next()` while both children wait.
    private func wait(since generation: Int, wake: GateWake) async {
        let changed = changed
        let clock = clock
        switch wake {
        case .onChange:
            await changed.wait(since: generation)
        case .at(let instant):
            await withTrackedTaskGroup(in: Activity.current, of: Void.self) { group in
                group.addTask("receiptGate.change") { await changed.wait(since: generation) }
                group.addTask("receiptGate.wake") { try? await clock.sleep(until: instant) }
                await group.next()
                group.cancelAll()
            }
        }
    }

    /// The earlier of two wakes.
    private func earlier(_ lhs: GateWake, _ rhs: GateWake) -> GateWake {
        switch (lhs, rhs) {
        case (.onChange, let other), (let other, .onChange): other
        case (.at(let left), .at(let right)): .at(min(left, right))
        }
    }
}

/// What the driver decided in one evaluation; empty decisions are reported too, so the sink sees every
/// evaluation (the app ignores them).
package struct GateDecision: Sendable, Equatable {
    /// The room just opened for display, whose marked-unread flag the app resets (PN 1.11.3), if any.
    package fileprivate(set) var openedRoom: RoomOpening?
    /// Receipts to send, at most one per timeline.
    package fileprivate(set) var receipts: [ReceiptTarget]
    /// Read-marker moves.
    package fileprivate(set) var readMarkers: [ReadMarkerMove]
}

/// A room the user opened: its timeline became the one shown to an attending user (PN 1.11.3 "Marked unread").
package struct RoomOpening: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// The room.
    package let room: RoomId
}

/// One forward move of a room's `m.fully_read` marker.
package struct ReadMarkerMove: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// The room and the event the marker moves to.
    package let event: EventKey
}

/// Where the driver's decisions go: the app submits DC's marked-unread reset for each opened room, then the mark-read
/// and read-marker commands, with the receipt visibility read at that moment (PN 1.11.3 "Type", "Marked unread").
package protocol ReceiptSink: Sendable {
    /// One evaluation's decision.
    func gateDecided(_ decision: GateDecision) async
}

/// The continuous clock the attention facts' instants are on, injected so tests drive dwell and idle times.
package protocol InstantClock: Sendable {
    /// The instant now.
    func now() -> ContinuousClock.Instant
    /// Sleeps until `deadline`; throws when the calling task is cancelled.
    func sleep(until deadline: ContinuousClock.Instant) async throws
}

/// The continuous clock of a `TimeSource` as an `InstantClock` (backbone 3.7, CR-W6-4): a process whose clocks are
/// injected (a test host) judges attention facts on the clock its commit contexts read, so a jump of that clock moves
/// dwell and idle times as it moves every other instant.
package struct TimeSourceInstantClock: InstantClock {
    /// The clocks.
    private let time: TimeSource

    /// The continuous clock of `time`.
    package init(_ time: TimeSource) {
        self.time = time
    }

    /// The continuous clock's reading as a `ContinuousClock` instant.
    package func now() -> ContinuousClock.Instant {
        time.continuousNow
    }

    /// Sleeps on the continuous clock for the distance to `deadline`; returns at once when it has passed.
    package func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await time.continuous.sleep(for: time.continuousNow.duration(to: deadline))
    }
}

/// A receipt the driver sent.
private struct Receipted: Sendable, Equatable {
    /// The event.
    let event: EventId
    /// When.
    let at: ContinuousClock.Instant
}

/// One timeline of one account.
private struct TimelineKey: Sendable, Hashable {
    /// The account.
    let account: AccountKey
    /// The room.
    let room: RoomId
    /// Main or a thread.
    let thread: ThreadSelection

    /// The timeline of `target`.
    init(_ target: ReceiptTarget) {
        account = target.account
        room = target.event.room
        thread = target.thread
    }
}

/// Whether a target may be receipted now.
private enum Admission: Sendable, Equatable {
    /// Yes.
    case admitted
    /// Already the timeline's last receipt.
    case alreadyReceipted
    /// Displayed before the timeline's last receipt: never backwards.
    case behindLastReceipt
    /// Within a second of the timeline's last receipt: at this instant.
    case deferred(until: ContinuousClock.Instant)
}
