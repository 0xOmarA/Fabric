import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricNet
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization

/// The time of a `HostRig` (docs/TESTING.md 2 "Processes"; PN 4.4; BB CR-W13-97): every member's own manual clocks and
/// the server's clock, moved as one discrete-event timeline, and the rig's self-check of its own settle.
///
/// - Each member is on a `ManualTimeSource` of its own (`--clock manual`), as a process is on its own clocks, and the
///   server on the rig's `serverTime`. `advance(by:)` steps all of them together (`ManualTimeline`): it moves every
///   clock to the earliest deadline of any of them, wakes that one sleeper, settles everything, and repeats, so a
///   member's timer runs with the server's clock and every other member's at the same instant, and one sleeper wakes at
///   a time across the whole rig. Same-deadline sleepers wake server first, then members in launch order (`.reverse`:
///   the other way). `sleepMachine(for:)` is the members' machine asleep: their continuous clocks move and their
///   suspending clocks stand still, while the server, another machine, runs on. `advance(member:by:)` moves one member's
///   clocks alone (a clock that jumps on one machine).
/// - `settle()` returns once every member is settled as its own `settle` is (no task busy, every external wait one
///   only something outside it ends) and the server's activity is quiescent, all at one moment (`RigSettle`): a pass
///   that finds any of them moved since it settled settles again. It follows every stimulus a test gives (an answer, a
///   peer send, a relayed signal), each wake of an advance is followed by it, and the advances end with it.
/// - The rest rule (CR-W13-168): a member counts as settled while its requests are on the wire (`net.exchange`), so at
///   that moment every member's exchanges on the wire must be exactly the requests the server holds of it
///   (`RigHost.exchanges`). The rig's wire hands a request to the server on the task that sends it and the server
///   answers on the task that acts, so nothing is in transit at rest: a difference is a request FabricNet started that
///   has not reached the server (a hand-off the member's activity does not track) or an answer that has not reached
///   FabricNet, and the settle, or the advance it belongs to, throws `RigFailure.exchangesUnmatched` naming each such
///   member instead of declaring rest.
/// - A paused member's clocks move with the rest, but their wakeups are held (`ManualTimeSource.holdWakeups()`), as a
///   stopped process's timers fire only once it is continued; `RigHost.resume()` delivers them.
/// - The self-check: once a `settle` or an advance returned, nothing may happen until the next stimulus, since every
///   stimulus is a test action. A member request on the wire before one fails the rig at once; a crash point reached
///   (every commit passes one), a write outside the member's crash scope, or any task of a member or of the server
///   that ran, is found at the next stimulus the rig sees, the next `settle` or advance, or the teardown. Each is a
///   `RigSettleViolation`; from the first one on, every `settle` and advance throws `RigFailure.activityAfterSettle`,
///   and so does the rig's teardown. A violation is a quiescence bug (a wait the activity does not track, a settle that
///   returned early), never a reason to settle again. The stimuli the rig sees are its own entry points (`launch`, a
///   member's lines, quit, signals, abandonment, `RigSignalBus.inject`) and the server's, which tells the rig of each
///   before it acts (`MemoryHomeserver.observeStimuli`: a request of a peer, an answer, failure or standing answer of
///   the test, an `update`, the shutdown); each is checked first, so work before it is found at it. Any other one (a
///   call straight into a member's environment) is declared with `stimulus()`.
///
/// ```swift
/// try await HostRig.with(named: "idle") { rig in
///     let agent = try await rig.launch(.agent)
///     let account = try await rig.signIn("alice", through: agent)
///     _ = try await agent.waitForOwning(account.key)
///     try await rig.time.settle()
///     try await rig.time.advance(by: .seconds(7_200))   // 240 long polls, each answered empty at its timeout
/// }
/// ```
final class RigTime: Sendable {
    /// The server, whose clock (`server.time`) is the rig's server clock.
    let server: MemoryHomeserver
    /// The members.
    private let directory: RigDirectory
    /// How far the members' machine clocks have moved, the settle mark and the violations.
    private let state = Mutex(RigTimeState())

    /// The participant name of the server in violations and deadlines.
    static let serverName = "server"

    /// The time of a rig over `server` and the members in `directory`; the server tells it of every stimulus the test
    /// gives the server, before the stimulus acts.
    init(server: MemoryHomeserver, directory: RigDirectory) {
        self.server = server
        self.directory = directory
        server.observeStimuli { [weak self] in
            self?.stimulus()
        }
    }

    // MARK: Reading

    /// How far the machine's continuous clock has moved since the rig started (awake time and machine sleep): a member
    /// launched now starts its clocks there, stamping its receipts from that epoch (`launchArguments`).
    var machineElapsed: Duration {
        state.withLock { $0.machineElapsed }
    }

    /// The deadline an awake advance reaches first across the server and every member, absent when nothing sleeps;
    /// a tie goes to the server, then to the member launched first.
    var nextDeadline: RigDeadline? {
        var best: RigDeadline?
        for participant in participants {
            guard let next = participant.source.nextDeadline else {
                continue
            }
            if let current = best, current.deadline.after <= next.after {
                continue
            }
            best = RigDeadline(participant: participant.name, deadline: next)
        }
        return best
    }

    /// The tasks parked on the server's clock and on every member's.
    var sleeperCount: Int {
        participants.reduce(0) { $0 + $1.source.sleeperCount }
    }

    /// The self-check's findings so far, in the order they were found.
    var violations: [RigSettleViolation] {
        state.withLock { $0.violations }
    }

    /// How many whole-rig settles have run: one per `settle()`, one after each wake of an advance and one at each
    /// advance's end. A settle of one member alone is not one.
    var settleCount: Int {
        state.withLock { $0.settles }
    }

    /// How many whole-rig settles have begun, counted as each starts and waited on by a test that releases work it
    /// holds only once the rig waits for it (`CountWaiters.wait(atLeast:)`).
    let settlesBegun = CountWaiters()

    /// The command-line arguments that start a member's clocks on the rig's machine: `--clock-epoch` at the machine's
    /// elapsed time, so the receipts of members launched at different times compare as one machine's.
    var launchArguments: [String] {
        let elapsed = machineElapsed.components
        let nanoseconds = elapsed.seconds * 1_000_000_000 + elapsed.attoseconds / 1_000_000_000
        return ["--clock-epoch", String(nanoseconds)]
    }

    // MARK: Driving

    /// Awake time for the whole rig: once the rig settled (`ManualTimeline` settles before its first step), the server's
    /// clocks and both clocks of every member move by `duration`, waking the due sleepers one at a time across all of
    /// them, `order` within a deadline, each followed by `settle()`: a stop's local work (its store writes on their own
    /// threads) ends before any clock moves, so its stop bound comes due only for a stop that waits on its clock. Fails
    /// with `RigFailure.activityAfterSettle` once the self-check found a violation, and with
    /// `RigFailure.exchangesUnmatched` at the first wake whose rest breaks the rest rule.
    func advance(by duration: Duration, order: WakeOrder = .registration) async throws {
        try enter()
        try await PendingWaits.shared.awaiting("the rig to advance by \(duration)") { () async throws in
            try await ManualTimeline.advance(moves(members: .awake), by: duration, order: order) { () async throws in
                try await settleEverything()
            }
        }
        state.withLock { $0.machineElapsed += max(duration, .zero) }
        markSettled()
    }

    /// The members' machine asleep for `duration`: their continuous clocks move and their suspending clocks stand
    /// still, the server's clocks move (it runs on), and the due sleepers wake as `advance(by:order:)` wakes them.
    func sleepMachine(for duration: Duration, order: WakeOrder = .registration) async throws {
        try enter()
        try await PendingWaits.shared.awaiting("the rig's machine to sleep for \(duration)") { () async throws in
            try await ManualTimeline.advance(moves(members: .asleep), by: duration, order: order) { () async throws in
                try await settleEverything()
            }
        }
        state.withLock { $0.machineElapsed += max(duration, .zero) }
        markSettled()
    }

    /// Awake time for `member` alone: its clocks move by `duration` and no one else's, its due sleepers wake one at a
    /// time, each followed by `settle()` of the whole rig, since what it does reaches the others.
    func advance(member: RigHost, by duration: Duration, order: WakeOrder = .registration) async throws {
        try enter()
        try await PendingWaits.shared.awaiting("the rig to advance \(member.name) by \(duration)") { () async throws in
            try await ManualTimeline.advance([TimelineMove(member.time, .awake)], by: duration, order: order) { () async throws in
                try await settleEverything()
            }
        }
        markSettled()
    }

    /// Returns once every member and the server are settled at one moment with every member's exchanges held by the
    /// server (the rest rule, else `RigFailure.exchangesUnmatched`); call it after a stimulus and before asserting an
    /// absence.
    func settle() async throws {
        try enter()
        try await PendingWaits.shared.awaiting("the rig to settle") { () async throws in
            try await settleEverything()
        }
        markSettled()
    }

    // MARK: Self-check

    /// Declares a stimulus the rig does not see (a call straight into a member's environment, a crash pause let go):
    /// the self-check first checks that nothing happened since the last settle, then stops checking until the next
    /// one. The rig's own entry points call it before what they are about to do.
    func stimulus() {
        guard let mark = state.withLock({ $0.takeMark() }) else {
            return
        }
        let found = findings(since: mark)
        if !found.isEmpty {
            state.withLock { $0.violations += found }
        }
    }

    /// The self-check of a member request about to go on the wire: a request after a settle and before any stimulus is
    /// a violation, found here at once. Called by the rig's wire from the task that sends it.
    func checkRequest(_ request: TransportRequest, from member: String) {
        let breach = RigSettleBreach.request("\(request.method.rawValue) \(request.url.path(percentEncoded: true))")
        state.withLock { state in
            guard state.takeMark() != nil else {
                return
            }
            state.violations.append(RigSettleViolation(participant: member, breach: breach))
        }
    }

    /// The end of the rig: the self-check of the last settle, then every violation as one failure, absent when there
    /// were none. The rig's teardown calls it first.
    func conclude() -> RigFailure? {
        stimulus()
        let found = violations
        return found.isEmpty ? nil : .activityAfterSettle(found)
    }

    // MARK: Private

    /// The server first, then every member in launch order.
    private var participants: [RigParticipant] {
        [RigParticipant(name: Self.serverName, source: server.time)] + directory.members.map { RigParticipant(name: $0.name, source: $0.time) }
    }

    /// The server awake and every member that can still act as `motion` says.
    private func moves(members motion: ClockMotion) -> [TimelineMove] {
        [TimelineMove(server.time, .awake)] + acting.map { TimelineMove($0.time, motion) }
    }

    /// The members that can still act: all but those whose run ended and that have no task left. Such a member's
    /// controller refuses every line and nothing of it can wake, so moving its clocks and settling it costs a long run
    /// (an hourly schedule launches and quits a member every 2 minutes) time for every past member at every wake and
    /// finds nothing; the self-check still reads every member, so a retired member that ran would still be found.
    private var acting: [RigHost] {
        directory.members.filter { member in
            !(member.hasRunEnded && member.time.activity.snapshot?.live == 0)
        }
    }

    /// Starts a driving call: checks the last settle and fails when the self-check has found anything so far.
    private func enter() throws(RigFailure) {
        stimulus()
        let found = violations
        guard found.isEmpty else {
            throw .activityAfterSettle(found)
        }
    }

    /// Settles every member and then the server as one fixpoint (`RigSettle`): a member's work can make another busy (a
    /// request a route answers into another member's long poll, a signal), so a single pass could end with an earlier
    /// one busy again. Each member settles as `RigHost.settle()` does, without a pending wait of its own: the driving
    /// call holds one for the whole rig, so a wake costs no journal line. Then the rest rule: every member's exchanges
    /// on the wire, the retired ones' too, are the requests the server holds of it, read while nothing of the rig runs.
    /// Throws `HarnessFailure.cancelled` when the calling task is cancelled first, `RigFailure.exchangesUnmatched` when
    /// the rest rule fails.
    private func settleEverything() async throws {
        settlesBegun.increment()
        let participants: [any RigSettleParticipant] = acting.map(RigMemberSettling.init) + [RigServerSettling(time: server.time)]
        _ = try await RigSettle.fixpoint(participants, what: "the rig to settle")
        let unmatched = directory.members.map(\.exchanges).filter { $0.match == .unmatched }
        guard unmatched.isEmpty else {
            throw RigFailure.exchangesUnmatched(unmatched)
        }
        state.withLock { $0.settles += 1 }
    }

    /// Records the moment after a settle: an empty mark first, so a request from here on is caught at once, then what
    /// every participant has done so far.
    private func markSettled() {
        state.withLock { $0.mark = SettleMark(members: [:], server: nil) }
        let members = Dictionary(uniqueKeysWithValues: directory.members.map { ($0.name, MemberReading($0)) })
        let serverActivity = RigServerSettling(time: server.time).reading
        state.withLock { state in
            guard state.mark != nil else {
                // A request went on the wire already, and was recorded.
                return
            }
            state.mark = SettleMark(members: members, server: serverActivity)
        }
    }

    /// What happened since `mark`: one finding per participant that did something.
    private func findings(since mark: SettleMark) -> [RigSettleViolation] {
        var found: [RigSettleViolation] = []
        for member in directory.members {
            guard let before = mark.members[member.name] else {
                continue
            }
            let now = MemberReading(member)
            if now.boundaries > before.boundaries {
                let reached = member.scope.boundaries.dropFirst(before.boundaries).map(\.text)
                found.append(RigSettleViolation(participant: member.name, breach: .crashPoints(reached)))
            }
            if now.faults > before.faults {
                found.append(RigSettleViolation(participant: member.name, breach: .outOfScopeWrites(now.faults - before.faults)))
            }
            if now.activity != before.activity {
                let running = member.time.activity.snapshot?.running ?? []
                found.append(RigSettleViolation(participant: member.name, breach: .tasksRan(running)))
            }
        }
        if let before = mark.server, RigServerSettling(time: server.time).reading != before {
            let running = server.time.activity.snapshot?.running ?? []
            found.append(RigSettleViolation(participant: Self.serverName, breach: .tasksRan(running)))
        }
        return found
    }
}

/// The deadline an awake advance of a rig reaches first: whose it is and the clock's own deadline.
struct RigDeadline: Sendable, Equatable {
    /// `server`, or the member's name.
    let participant: String
    /// The deadline on that participant's clocks.
    let deadline: ManualDeadline
}

/// One finding of a rig's self-check: something a participant did after a settle and before the next stimulus.
struct RigSettleViolation: Sendable, Equatable, CustomStringConvertible {
    /// `server`, or the member's name.
    let participant: String
    /// What it did.
    let breach: RigSettleBreach

    /// `agent-1: request GET /_matrix/client/v3/sync`, for the failure's message.
    var description: String {
        "\(participant): \(breach)"
    }
}

/// What a participant did after a settle with no stimulus.
enum RigSettleBreach: Sendable, Equatable, CustomStringConvertible {
    /// A member put this request (method and path) on the wire.
    case request(String)
    /// A member reached these crash points (every commit passes one), in reach order.
    case crashPoints([String])
    /// A member's store was written this many times from a task outside its crash scope.
    case outOfScopeWrites(Int)
    /// A task ran: these are the ones still busy (none when it parked again).
    case tasksRan([String])

    /// The breach in a failure's message.
    var description: String {
        switch self {
        case .request(let request): "request \(request)"
        case .crashPoints(let points): "crash points \(points.joined(separator: ", "))"
        case .outOfScopeWrites(let count): "\(count) writes outside its crash scope"
        case .tasksRan(let running): "tasks ran (busy now: \(running.isEmpty ? "none" : running.joined(separator: ", ")))"
        }
    }
}

/// One clock source of a rig, named.
private struct RigParticipant {
    /// `server`, or the member's name.
    let name: String
    /// Its clocks.
    let source: ManualTimeSource
}

/// What a member has done: its activity and its crash world's reaches and faults.
private struct MemberReading: Equatable {
    /// Its activity.
    let activity: RigSettleReading
    /// Crash points its world reached.
    let boundaries: Int
    /// Writes under its world's root from outside its scope.
    let faults: Int

    /// The reading of `member` now.
    init(_ member: RigHost) {
        activity = RigMemberSettling(member).reading
        boundaries = member.scope.boundaries.count
        faults = member.scope.faults.count
    }
}

/// The moment after a settle, as the self-check compares with it.
private struct SettleMark {
    /// Every member's reading then, by name; empty while the mark is being taken.
    let members: [String: MemberReading]
    /// The server's activity then; absent while the mark is being taken.
    let server: RigSettleReading?
}

/// A rig's time state.
private struct RigTimeState {
    /// How far the members' machine clocks have moved.
    var machineElapsed = Duration.zero
    /// The last settle's mark, absent once a stimulus came.
    var mark: SettleMark?
    /// What the self-check found.
    var violations: [RigSettleViolation] = []
    /// Whole-rig settles so far.
    var settles = 0

    /// Takes the mark: the self-check of it runs now, and nothing more is checked until the next settle.
    mutating func takeMark() -> SettleMark? {
        defer { mark = nil }
        return mark
    }
}
