import FabricCore
import FabricNet
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestTime
import Foundation
import Synchronization

/// The app composed in this process as one host of the capability server's `Timeline` (docs/TESTING.md 2 "Processes";
/// ES 1.13.8): the same settle and advance a `FabricHost` on `--clock manual` answers over its control lines, read from
/// the composition's own clock, activity, frames and census instead.
///
/// A settle returns once no tracked task of the composition is busy, every external wait it parks at is one only
/// something outside the process ends (`outsideWaits`), the window's scheduler wants no frame (the host runs each one it
/// asks for, as a tracked task, up to `framesAtRest` in a row), the main queue ran what was queued on it without moving
/// anything, and the coordinator's exchanges on the wire were read while all of that held. A main queue that keeps
/// moving the composition (work that queues more work at every turn) fails the settle after `churnLimit` hops, as a
/// window that keeps asking for frames does: the bound counts hops, never time, so the settle fails at the same hop
/// however fast the Mac runs the main queue. The timeline then compares
/// those exchanges with the requests the listener holds (the rest rule, CR-W13-168) and settles again until they
/// match, so a request or an answer still in a socket is never mistaken for rest.
///
/// The app's process signals reach only the Mac's agent, in this process (`MacSignals`), and the shared clock's settle
/// waits for each delivery, so the host relays none through the timeline. The agent runs on the same clock and sends
/// through the same listener, so its exchanges on the wire count here too (`beside`).
final class ComposedAppHost: TimelineHost {
    /// The host's name in failures.
    let name: String
    /// The composition's data root: no other host shares it, so no signal is relayed to or from it.
    let signalScope: String
    /// The composition's clocks and the activity its tasks are counted in.
    let time: ManualTimeSource
    /// The coordinator's exchanges on the wire (the census's `net.inFlight`).
    let exchanges: LiveCounter
    /// The window's frames.
    let frames: HandFrames
    /// The external waits only something outside the process ends.
    let outsideWaits: Set<String>
    /// The exchanges on the wire of the compositions beside it on the same clock and listener (the Mac's agent).
    let beside: @Sendable () -> Int
    /// The most hops a settle repeats because the main queue moved the composition (`churnAtRest` unless a test of the
    /// bound sets fewer).
    let churnLimit: Int
    /// The settle's hop to the main queue, which returns once the work queued there before it ran: `hopToMainQueue()`
    /// unless a test of the bound stands in for the main queue and decides how much work each hop finds.
    let mainQueueHop: @Sendable () async -> Void
    /// Whether the composition has ended: the timeline leaves it out from then on.
    private let ended = Atomic(false)

    /// The most frames a settle runs in a row: a client that asks for a frame at every frame (a layout that never
    /// completes, an animation on a clock that does not move) fails the settle there.
    static let framesAtRest = 1_000
    /// The most main-queue hops or exchange reads a settle repeats because the composition moved meanwhile: main-queue
    /// work that re-queues itself at every turn fails the settle there instead of keeping it for ever.
    static let churnAtRest = 1_000

    /// The external waits of the app's composition that only something outside the process ends: a request on the wire
    /// (only the server's answer ends it), a lease acquisition blocked on another holder's lock, the agent's standby,
    /// and the waits of the interface doubles that only the test ends (the quit decision, an authentication stage, the
    /// browser sheet, the Mac's time-zone changes, an identity server's terms sheet).
    static let appOutsideWaits: Set<String> = [
        RequestCoordinator.exchangeWaitSource, FileLeaseAcquirer.holderWaitSource, RoleLock.appStandbyWaitSource, "app.quitDecision",
        "ui.uiaStage", "ui.webAuthentication", "settings.systemTimeZone", "ui.identityTerms",
    ]

    /// The host of a composition named `name` on `root`, read from `time`, `exchanges` and `frames`, with the
    /// exchanges of the compositions `beside` it on the same clock and listener added; a settle fails after `churnLimit`
    /// hops the main queue moved the composition in, each hop made through `mainQueueHop`.
    init(
        name: String, root: URL, time: ManualTimeSource, exchanges: LiveCounter, frames: HandFrames, outsideWaits: Set<String> = appOutsideWaits,
        beside: @escaping @Sendable () -> Int = { 0 }, churnLimit: Int = churnAtRest,
        mainQueueHop: @escaping @Sendable () async -> Void = { await ComposedAppHost.hopToMainQueue() }
    ) {
        self.name = name
        self.beside = beside
        self.churnLimit = churnLimit
        self.mainQueueHop = mainQueueHop
        signalScope = root.standardizedFileURL.path(percentEncoded: false)
        self.time = time
        self.exchanges = exchanges
        self.frames = frames
        self.outsideWaits = outsideWaits
    }

    /// Whether the composition ended.
    var hasEnded: Bool {
        ended.load(ordering: .acquiring)
    }

    /// Marks the composition ended (it quit): the timeline neither settles nor advances it any more.
    func end() {
        ended.store(true, ordering: .releasing)
    }

    /// Returns once the composition is settled (see the type's documentation), with its reading then.
    func settle() async throws(HarnessFailure) -> HostClockReading {
        var frames = 0
        var churn = 0
        while true {
            guard case .reached = await time.activity.quiescent(waitingOnlyOn: outsideWaits) else {
                throw .cancelled(what: "\(name) settle")
            }
            if await MainActor.run(body: { self.frames.frameWanted }) {
                frames += 1
                guard frames <= Self.framesAtRest else {
                    throw .malformed(what: "\(name) settle", reason: "the window asked for \(Self.framesAtRest) frames in a row at rest: \(time.report)")
                }
                await runFrame()
                continue
            }
            guard await mainQueueRanQuietly(), case .read(let count) = steadyCount() else {
                churn += 1
                guard churn <= churnLimit else {
                    throw .malformed(what: "\(name) settle", reason: "the main queue moved the composition \(churnLimit) times in a row at rest: \(time.report)")
                }
                continue
            }
            return reading(exchanges: count)
        }
    }

    /// Moves the clocks by `duration` (`asleep`: the continuous clock only) and settles.
    func advanceClock(by duration: Duration, asleep: Bool) async throws(HarnessFailure) -> HostClockReading {
        if asleep {
            await time.sleepMachine(for: duration)
        } else {
            await time.advance(by: duration)
        }
        return try await settle()
    }

    /// Moves the clocks deadline by deadline towards `duration`, settling after each wake, and stops after the first
    /// wake that left a different number of exchanges on the wire than the advance began with; how far the clocks moved,
    /// rounded up to a whole millisecond (`HostQuiescence.advanceAlone`'s rule).
    func advanceAlone(by duration: Duration, asleep: Bool) async throws(HarnessFailure) -> HostAdvance {
        var reading = try await settle()
        let before = reading.exchangesInFlight
        var moved = Duration.zero
        while moved < duration {
            let rest = duration - moved
            let step = nextWake(asleep: asleep).map { min(max($0, .nanoseconds(1)), rest) } ?? rest
            reading = try await advanceClock(by: step, asleep: asleep)
            moved += step
            if reading.exchangesInFlight != before {
                break
            }
        }
        let whole = min(duration, .milliseconds(Self.millisecondsReaching(moved)))
        if whole > moved {
            reading = try await advanceClock(by: whole - moved, asleep: asleep)
        }
        return HostAdvance(advanced: whole, reading: reading)
    }

    /// No signal leaves the process.
    func postedSignals() -> [RelayedSignal] {
        []
    }

    /// No signal of another host reaches this one: it shares its root with none.
    func deliver(_ signal: RelayedSignal) async throws(HarnessFailure) {}

    /// Runs one refresh of the newest window as a tracked task of the composition's clock, as a display link's callback
    /// runs inside the app, so what the frame starts belongs to the composition's activity.
    private func runFrame() async {
        let frames = frames
        let frame: @MainActor () async -> Void = { frames.refresh() }
        await time.activity.root("capability.frame", operation: frame).value
    }

    /// Whether the work already queued on the main actor ran without moving anything: a hop to the end of the main
    /// queue (`mainQueueHop`) lets every block queued before it run, and the rest stands only when, after the hop, no
    /// tracked task is busy and the activity passed through no further quiescence.
    private func mainQueueRanQuietly() async -> Bool {
        let before = time.activity.snapshot
        await mainQueueHop()
        let after = time.activity.snapshot
        return after?.busy == 0 && after?.quiescences == before?.quiescences
    }

    /// Returns once a block queued at the end of the main queue ran, so every block queued there before it ran too.
    static func hopToMainQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                continuation.resume()
            }
        }
    }

    /// The exchanges on the wire, read while the composition stays settled: the read counts only when activity snapshots
    /// before and after it show no busy task, only outside waits and the same number of quiescences.
    private func steadyCount() -> SteadyRead {
        let before = time.activity.snapshot
        let count = exchanges.current + beside()
        let after = time.activity.snapshot
        guard let before, let after else {
            return .read(count)
        }
        let steady = before.busy == 0 && after.busy == 0 && before.quiescences == after.quiescences
            && after.external.allSatisfy(outsideWaits.contains)
        return steady ? .read(count) : .moved
    }

    /// The advance that wakes the next sleeper that can wake: any while awake, a continuous one while the machine sleeps.
    private func nextWake(asleep: Bool) -> Duration? {
        guard asleep else {
            return time.nextDeadline?.after
        }
        return time.clock(of: .continuous).nextDeadline?.after
    }

    /// The clocks, the next deadline and `exchanges`, read now.
    private func reading(exchanges: Int) -> HostClockReading {
        let deadline = time.nextDeadline.map { next in
            HostDeadline(
                after: .milliseconds(Self.millisecondsReaching(next.after)),
                clock: next.clock == .continuous ? HostClockKind.continuous : HostClockKind.suspending)
        }
        return HostClockReading(
            continuous: time.continuous.now.offset, suspending: time.suspending.now.offset, nextDeadline: deadline, exchangesInFlight: exchanges)
    }

    /// `duration` in whole milliseconds, rounded up: the advance that reaches it.
    static func millisecondsReaching(_ duration: Duration) -> Int64 {
        let (seconds, attoseconds) = duration.components
        let nanoseconds = attoseconds / 1_000_000_000
        let whole = seconds * 1_000 + nanoseconds / 1_000_000
        return nanoseconds % 1_000_000 > 0 ? whole + 1 : whole
    }
}

/// What one consistent read of the exchange count found.
private enum SteadyRead {
    /// The composition stayed settled across the read: the count then.
    case read(Int)
    /// A task was busy around the read: settle again.
    case moved
}
