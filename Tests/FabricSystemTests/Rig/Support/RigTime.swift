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
///   only something outside it ends) and the server's activity is quiescent, all at one moment: a pass that finds any
///   of them moved since it settled settles again. It follows every stimulus a test gives (an answer, a peer send, a
///   relayed signal), and the advances end with it.
/// - A paused member's clocks move with the rest, but their wakeups are held (`ManualTimeSource.holdWakeups()`), as a
///   stopped process's timers fire only once it is continued; `RigHost.resume()` delivers them.
/// - The self-check: once a `settle` or an advance returned, nothing may happen until the next stimulus, since every
///   stimulus is a test action. A member request on the wire before one fails the rig at once; a crash point reached
///   (every commit passes one), a write outside the member's crash scope, or any task of a member or of the server
///   that ran, is found at the next stimulus the rig sees, the next `settle` or advance, or the teardown. Each is a
///   `RigSettleViolation`; from the first one on, every `settle` and advance throws `RigFailure.activityAfterSettle`,
///   and so does the rig's teardown. A violation is a quiescence bug (a wait the activity does not track, a settle that
///   returned early), never a reason to settle again. The stimuli the rig sees are its own entry points (`launch`, a
///   member's lines, quit, signals, abandonment, `RigSignalBus.inject`) and the server's (a request of a peer, an
///   answer, failure or standing answer of the test, an `update`); any other one (a call straight into a member's
///   environment) is declared with `stimulus()`.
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

    /// The time of a rig over `server` and the members in `directory`.
    init(server: MemoryHomeserver, directory: RigDirectory) {
        self.server = server
        self.directory = directory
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

    /// The command-line arguments that start a member's clocks on the rig's machine: `--clock-epoch` at the machine's
    /// elapsed time, so the receipts of members launched at different times compare as one machine's.
    var launchArguments: [String] {
        let elapsed = machineElapsed.components
        let nanoseconds = elapsed.seconds * 1_000_000_000 + elapsed.attoseconds / 1_000_000_000
        return ["--clock-epoch", String(nanoseconds)]
    }

    // MARK: Driving

    /// Awake time for the whole rig: the server's clocks and both clocks of every member move by `duration`, waking the
    /// due sleepers one at a time across all of them, `order` within a deadline, each followed by `settle()`. Fails
    /// with `RigFailure.activityAfterSettle` once the self-check found a violation.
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

    /// Returns once every member and the server are settled at one moment; call it after a stimulus and before asserting
    /// an absence.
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
        guard let mark = state.withLock({ $0.mark }) else {
            return
        }
        let answered = ServerStimuli(server)
        guard answered == mark.server else {
            // A peer's request or the test's answer reached the server since the settle: this request follows from it.
            state.withLock { _ = $0.takeMark() }
            return
        }
        let breach = RigSettleBreach.request("\(request.method.rawValue) \(request.url.path(percentEncoded: true))")
        state.withLock { state in
            guard state.mark != nil else {
                return
            }
            state.mark = nil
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

    /// The server awake and every member as `motion` says.
    private func moves(members motion: ClockMotion) -> [TimelineMove] {
        [TimelineMove(server.time, .awake)] + directory.members.map { TimelineMove($0.time, motion) }
    }

    /// Starts a driving call: checks the last settle and fails when the self-check has found anything so far.
    private func enter() throws(RigFailure) {
        stimulus()
        let found = violations
        guard found.isEmpty else {
            throw .activityAfterSettle(found)
        }
    }

    /// Settles every member and the server until one pass finds all of them settled with none moved since it settled:
    /// a member's work can make another busy (a request a route answers into another member's long poll, a signal), so
    /// a single pass could end with an earlier one busy again. Each member settles as `RigHost.settle()` does, without
    /// a pending wait of its own: the driving call holds one for the whole rig, so a wake costs no journal line. Each
    /// wait is event-driven; a pass repeats only when something ran, which needs work to have been left. Throws
    /// `HarnessFailure.cancelled` when the calling task is cancelled first.
    private func settleEverything() async throws {
        let members = directory.members
        while true {
            var settled: [ParticipantReading] = []
            for member in members {
                guard case .reached = await member.time.activity.quiescent(waitingOnlyOn: HostQuiescence.outsideWaits) else {
                    throw HarnessFailure.cancelled(what: "the rig to settle")
                }
                settled.append(ParticipantReading(member.time))
            }
            await server.time.settle()
            settled.append(ParticipantReading(server.time))
            let now = members.map { ParticipantReading($0.time) } + [ParticipantReading(server.time)]
            let outsideOnly = members.allSatisfy { member in
                member.time.activity.snapshot?.external.allSatisfy(HostQuiescence.outsideWaits.contains) ?? true
            }
            if now == settled, now.allSatisfy({ $0.busy == 0 }), outsideOnly {
                return
            }
        }
    }

    /// Records the moment after a settle: the server's stimuli first, so a request from here on is checked at once, then
    /// what every participant has done so far.
    private func markSettled() {
        let answered = ServerStimuli(server)
        state.withLock { $0.mark = SettleMark(server: answered, members: [:], serverActivity: nil) }
        let members = Dictionary(uniqueKeysWithValues: directory.members.map { ($0.name, MemberReading($0)) })
        let serverActivity = ParticipantReading(server.time)
        state.withLock { state in
            guard state.mark != nil else {
                // A request went on the wire already, and was recorded.
                return
            }
            state.mark = SettleMark(server: answered, members: members, serverActivity: serverActivity)
        }
    }

    /// What happened since `mark`: nothing when the server shows a stimulus of its own, otherwise one finding per
    /// participant that did something.
    private func findings(since mark: SettleMark) -> [RigSettleViolation] {
        guard ServerStimuli(server) == mark.server else {
            return []
        }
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
        if let before = mark.serverActivity, ParticipantReading(server.time) != before {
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

/// What a source's activity has done: a task that ran since moved the quiescence count, one still running is busy.
private struct ParticipantReading: Equatable {
    /// How many times the busy count fell to zero.
    let quiescences: Int
    /// The tasks busy now.
    let busy: Int

    /// The reading of `source` now.
    init(_ source: ManualTimeSource) {
        let snapshot = source.activity.snapshot
        quiescences = snapshot?.quiescences ?? 0
        busy = snapshot?.busy ?? 0
    }
}

/// What a member has done: its activity and its crash world's reaches and faults.
private struct MemberReading: Equatable {
    /// Its activity.
    let activity: ParticipantReading
    /// Crash points its world reached.
    let boundaries: Int
    /// Writes under its world's root from outside its scope.
    let faults: Int

    /// The reading of `member` now.
    init(_ member: RigHost) {
        activity = ParticipantReading(member.time)
        boundaries = member.scope.boundaries.count
        faults = member.scope.faults.count
    }
}

/// The server's stimuli as its request log shows them: every request logged (a peer's is a stimulus; a member's after a
/// settle is caught on the wire first) and every exchange the test ended (`answer`, `fail`, a standing answer, `update`).
private struct ServerStimuli: Equatable {
    /// Requests logged.
    let logged: Int
    /// Exchanges the test or a stimulus ended.
    let ended: Int

    /// The reading of `server` now.
    init(_ server: MemoryHomeserver) {
        let exchanges = server.exchanges
        logged = exchanges.count
        ended = exchanges.count { exchange in
            switch exchange.disposition {
            case .answered(_, let source), .failed(_, let source):
                switch source {
                case .test, .standing, .stimulus: true
                case .queued, .route, .longPollTimeout, .shutDown: false
                }
            case .parked, .withdrawn, .undeliverable:
                false
            }
        }
    }
}

/// The moment after a settle, as the self-check compares with it.
private struct SettleMark {
    /// The server's stimuli then.
    let server: ServerStimuli
    /// Every member's reading then, by name.
    let members: [String: MemberReading]
    /// The server's activity then; absent while the mark is being taken.
    let serverActivity: ParticipantReading?
}

/// A rig's time state.
private struct RigTimeState {
    /// How far the members' machine clocks have moved.
    var machineElapsed = Duration.zero
    /// The last settle's mark, absent once a stimulus came.
    var mark: SettleMark?
    /// What the self-check found.
    var violations: [RigSettleViolation] = []

    /// Takes the mark: the self-check of it runs now, and nothing more is checked until the next settle.
    mutating func takeMark() -> SettleMark? {
        defer { mark = nil }
        return mark
    }
}
