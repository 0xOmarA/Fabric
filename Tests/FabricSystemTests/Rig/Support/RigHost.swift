import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization

/// One member of a `HostRig`: a production host (`HostMember`: its `HostEnvironment`, `ProcessRuntime` and
/// `HostController`) composed in the test process on the rig's platform, standing for one `FabricHost` process
/// (docs/TESTING.md 2 "Processes"; PN 4.4).
///
/// - Control lines go straight to the member's controller and its answers and events land in memory (`MemberLines`);
///   it is a `HostEndpoint`, so tests wait for its events as they wait for a process's.
/// - It has its own stand-in pid and instance (`ProcessIdentity`), its own manual clocks (`--clock manual`), its own
///   census and its own crash world (`scope`, bound to the rig root): its run, its control lines and its stop all run
///   inside that scope, so a point armed for one member never fires in another.
/// - `pause()` and `resume()` are the rig's `SIGSTOP` and `SIGCONT`: the app's probe finds a paused member stopped,
///   and its signals are held until it resumes. `signalTerminate()` is `SIGTERM`: the member's own stop path.
/// - `abandon()` stands for the process's death (after an injected `fail`, or while a point is paused): from that
///   instant its world is dead (every later crash point fails, the homeserver drops its calls, the shared keychain and
///   notification-center files refuse its calls, a paused point fails when let go), its lock files are released
///   (`MemberFiles`), its signals and lines go nowhere, and its run is brought to its end on its own clock; a task
///   parked at an outside wait only another member ends (an agent standing by on the app's `app.lock`) stays parked,
///   inert, until the rig's teardown ends it. A process's tasks die with it; a member's cannot be cut off from outside,
///   so its run is ended by its own stop path, which runs in the dead world and so changes nothing another member sees.
///
/// ```swift
/// let agent = try await rig.launch(.agent)
/// let account = try await rig.signIn("alice", through: agent)
/// let generation = try await agent.waitForOwning(account.key)
/// try await agent.abandon()
/// ```
final class RigHost: HostEndpoint {
    /// `app-1`, `agent-2`: the role and the launch number.
    let name: String
    /// The member's role.
    let role: HostRole
    /// The member's stand-in pid and instance.
    let identity: ProcessIdentity
    /// The composed host.
    let member: HostMember
    /// What it wrote.
    let lines: MemberLines
    /// Its manual clocks.
    let time: ManualTimeSource
    /// Its crash world, bound to the rig root.
    let scope: CrashScope
    /// The files it holds.
    let files: MemberFiles
    /// The rig's signal bus.
    private let bus: RigSignalBus
    /// The rig's time, told of every stimulus this member is given.
    private let timeline: RigTime
    /// The rig's wire, which knows how many of the member's requests the server holds.
    private let wire: RigWire
    /// Where it is in its life.
    private let life = Mutex(MemberLife())

    /// The most clock steps `bringToEnd(_:)` takes to bring an abandoned member's run to its end: a run that still has a
    /// deadline after that many steps keeps scheduling work for good, which is a defect to report, not to wait out.
    static let abandonSteps = 1_000

    /// A member over its composed parts, sending through `wire`; `start()` runs it.
    init(
        name: String, role: HostRole, identity: ProcessIdentity, member: HostMember, lines: MemberLines, time: ManualTimeSource, scope: CrashScope,
        bus: RigSignalBus, timeline: RigTime, wire: RigWire
    ) {
        self.name = name
        self.role = role
        self.identity = identity
        self.member = member
        self.lines = lines
        self.time = time
        self.scope = scope
        self.bus = bus
        self.timeline = timeline
        self.wire = wire
        files = MemberFiles(scope: scope, census: member.environment.runtime.resources)
    }

    /// The member's exchanges now: what its coordinator has on the wire (`net.inFlight`) and how many of its requests
    /// the rig's server holds unanswered. At a rest of the whole rig both are equal (`RigTime`'s rest rule).
    var exchanges: RigExchanges {
        RigExchanges(member: name, onTheWire: member.environment.exchanges.current, heldByServer: wire.heldByServer(of: name))
    }

    /// Runs the member as a tracked root of its own activity, inside its crash world, until it ends.
    func start() {
        let member = member
        let scope = scope
        time.activity.root("rig.\(name)") {
            let ending = await CrashPoints.withScope(scope) {
                await member.run()
            }
            self.ran(ending)
        }
    }

    // MARK: HostEndpoint

    /// Sends a control line to the member's controller inside its crash world and returns the result of its answer.
    @discardableResult
    func command(_ command: String, _ arguments: JSONValue) async throws -> JSONView {
        try requireRunning(for: "the \(command) line")
        timeline.stimulus()
        let identifier = lines.nextIdentifier()
        let line: JSONValue = ["id": .number(JSONNumber(identifier)), "cmd": .string(command), "args": arguments]
        let text = String(decoding: line.encoded(), as: UTF8.self)
        let controller = member.controller
        await CrashPoints.withScope(scope) {
            await controller.handle(line: text)
        }
        guard let answer = lines.answer(to: identifier) else {
            throw RigFailure.unanswered(member: name, command: command)
        }
        return try Self.result(of: answer, command: command, member: name)
    }

    /// Every event named `name` the member wrote so far.
    func events(named name: String) -> [PeerEvent] {
        lines.events(named: name)
    }

    /// The first event named `name` whose data satisfies `predicate`, waiting for it; the member's end fails the wait.
    func next(event name: String, where predicate: (JSONView) -> Bool) async throws -> PeerEvent {
        var position = 0
        while true {
            let arrival = await PendingWaits.shared.awaiting("\(self.name) event \(name) (from event \(position))") {
                await lines.next(event: name, from: position)
            }
            switch arrival {
            case .arrived(let event, let index):
                if predicate(event.data) {
                    return event
                }
                position = index + 1
            case .ended(let end):
                throw RigFailure.memberEnded(member: self.name, end: end, waitingFor: "event \(name)")
            case .cancelled:
                throw HarnessFailure.cancelled(what: "\(self.name) event \(name)")
            }
        }
    }

    // MARK: Life

    /// Asks the member to quit, as a `quit` line or the end of a process's standard input does, and returns once its run
    /// ended: every account yielded and every lease ended (an agent standing by on `app.lock` ends only once the app
    /// member quit, as the processes do).
    @discardableResult
    func quit() async throws -> MemberEnd {
        try requireRunning(for: "quit")
        timeline.stimulus()
        let member = member
        await CrashPoints.withScope(scope) {
            await member.quit()
        }
        return MemberEnd(await runEnded())
    }

    /// Delivers the rig's `SIGTERM`: the member runs its own stop path (`HostMember.terminate()`) in a tracked task of
    /// its activity, inside its crash world, and this returns at once, as `kill(2)` does. A paused member gets it when
    /// it resumes; an ended or abandoned one gets nothing.
    func signalTerminate() {
        let deliver = life.withLock { life -> Bool in
            switch life.phase {
            case .running where life.ran == nil:
                return true
            case .paused:
                life.pendingTerminate = true
                return false
            case .running, .abandoned:
                return false
            }
        }
        guard deliver else {
            return
        }
        timeline.stimulus()
        let member = member
        let scope = scope
        time.activity.root("rig.\(name).sigterm") {
            await CrashPoints.withScope(scope) {
                await member.terminate()
            }
        }
    }

    /// The rig's `SIGSTOP`: the app's probe finds the member stopped from now on, its signals are held, its clocks'
    /// wakeups are held (they move with the rig's, but a stopped process's timers fire only once it is continued), and
    /// it takes no control line until `resume()`. A test pauses a member that has settled, since a member's tasks cannot
    /// be frozen in place; with every stimulus held, a settled member does nothing.
    func pause() throws {
        try life.withLock { life throws(RigFailure) in
            guard case .running = life.phase, life.ran == nil else {
                throw .memberNotRunning(member: name, doing: "pause")
            }
            life.phase = .paused
        }
        time.holdWakeups()
        bus.pause(identity.pid)
    }

    /// The rig's `SIGCONT`. A `SIGTERM` that came while paused goes first, as the kernel delivers a pending signal when it
    /// continues a process, before the process reads a timer, a socket or a notification: the member's stop path runs
    /// until the member settles. Then the wakeups held while it was stopped are delivered one at a time in the order they
    /// became due (`ManualTimeSource.releaseWakeups()`), then held signals in order.
    func resume() async throws {
        let pendingTerminate = try life.withLock { life throws(RigFailure) -> Bool in
            guard case .paused = life.phase else {
                throw .memberNotRunning(member: name, doing: "resume")
            }
            life.phase = .running
            defer { life.pendingTerminate = false }
            return life.pendingTerminate
        }
        timeline.stimulus()
        if pendingTerminate {
            signalTerminate()
            try await settle()
        }
        await time.releaseWakeups()
        bus.resume(identity.pid)
    }

    /// Abandons the member: it stands for a process that died here (`sever()`), and its run is then brought as far
    /// towards its end as it can go on its own clocks (`bringToEnd(.leave)`). Abandoning a member twice, or one whose
    /// run ended, does nothing more.
    func abandon() async throws {
        sever()
        try await bringToEnd(.leave)
    }

    /// The instant of the member's death. From here its crash world is dead (every later point fails, so no store of it
    /// commits again; the homeserver closes the requests it had parked, as a server sees a dead process's connections
    /// close, so none stays in flight beside a successor's, drops its later calls and never delivers an answer to it;
    /// the shared keychain and notification-center files refuse its calls; a point parked at a pause fails once let
    /// go), its lock files are released (`files.heldLocks` is 0, so another member takes `app.lock`, `agent.lock` and
    /// `owner.lock` at once), its signals reach no one and nothing reaches it, and its later lines are dropped (its
    /// events kept apart for `lines.droppedEvents(named:)`). A keychain read held for the user (`awaitingUser`), the
    /// dialog of a process that is gone, answers "not available" and its lane ends. Its tasks are still there, running
    /// on in the dead world, until `bringToEnd(_:)`.
    func sever() {
        timeline.stimulus()
        life.withLock { $0.phase = .abandoned }
        lines.end(.abandoned)
        bus.remove(identity.pid)
        scope.abandon()
        timeline.server.closeConnections(of: scope)
        member.environment.keychain.releaseReadsOfDeadWorld()
    }

    /// Ends a severed member's run: it is asked to stop inside its dead world, as `SIGTERM` asks (an agent then ends at
    /// most `agentStopBound` later), and its clocks, which nothing else reads, advance from deadline to deadline.
    ///
    /// Some of its tasks may be parked at an external wait that only another member ends: an agent standing by on
    /// `app.lock` blocks in `flock` until the app lets go, and its run returns only after that. With `.leave` the call
    /// returns once nothing is left but such waits, each on one of `HostQuiescence.outsideWaits` (a local wait, a
    /// keychain lane, ends on its own and is waited for, as `settle()` does); the tasks are inert in the dead world, and
    /// the rig's teardown ends them. With `.await`, which the teardown uses once every member is severed and the server
    /// is shut down, it waits for each of them, event-driven (`Activity.idle()`), until the run returned. Fails when the
    /// run has neither a deadline nor an outside wait left and has not ended, or still schedules work after
    /// `abandonSteps` steps.
    func bringToEnd(_ outsideWaits: OutsideWaits) async throws {
        timeline.stimulus()
        // A member severed while paused still holds its clocks' wakeups; its tasks need them to unwind.
        await time.releaseWakeups()
        let stop = life.withLock { life -> Bool in
            guard !life.stopping, life.ran == nil else {
                return false
            }
            life.stopping = true
            return true
        }
        if stop {
            let member = member
            let scope = scope
            time.activity.root("rig.\(name).abandon") {
                await CrashPoints.withScope(scope) {
                    await member.terminate()
                }
            }
        }
        for _ in 0..<Self.abandonSteps {
            switch outsideWaits {
            case .await: _ = await time.activity.idle()
            case .leave: try await settle()
            }
            if hasRunEnded {
                return
            }
            if let deadline = time.nextDeadline {
                await time.advance(by: deadline.after)
                continue
            }
            if case .leave = outsideWaits, let snapshot = time.activity.snapshot, !snapshot.external.isEmpty {
                guard snapshot.busy == 0, snapshot.external.allSatisfy(HostQuiescence.outsideWaits.contains) else {
                    // A task became busy again after the settle: settle again.
                    continue
                }
                return
            }
            throw RigFailure.abandonedMemberDidNotEnd(member: name, report: String(describing: time.report))
        }
        throw RigFailure.abandonedMemberDidNotEnd(member: name, report: String(describing: time.report))
    }

    /// Whether the member's run returned.
    var hasRunEnded: Bool {
        life.withLock { $0.ran != nil }
    }

    /// Returns once the member is settled as a host's `settle` line settles it (`HostQuiescence`): no tracked task is
    /// busy and every external wait it is parked at is one only something outside it ends (`HostQuiescence.outsideWaits`:
    /// a request on the wire, a standby on `app.lock`, a lease waiting for another holder's `owner.lock`). A local
    /// external wait (a keychain lane, a lease's first lock attempt) ends on its own and makes the member busy again, so
    /// a member is not settled while one runs; once it is, it does nothing more without a stimulus, which is what
    /// `pause()` needs. Throws `HarnessFailure.cancelled` when the calling task is cancelled before it settles. The wait
    /// is a pending wait of the test ("<member> to settle"), so a local wait that never ends is named in a hang report.
    ///
    /// A request on the wire is one of those outside waits, so the settle also holds the member's own rest rule
    /// (CR-W13-168): once the member and the server's activity are quiet, and the member stayed quiet while both counts
    /// were read, the member must not have more exchanges on the wire than the server holds of its wire, else it throws
    /// `RigFailure.exchangesUnmatched` naming the member: a request FabricNet started that has not reached the server,
    /// which a test moving the member's clock next (`HostPair.present(on:)`) could carry past its deadline.
    func settle() async throws {
        try await settle(waitingOnlyOn: HostQuiescence.outsideWaits, what: "\(name) to settle")
    }

    /// `settle()` with `sources` the external waits a settled member may be parked at (`HostQuiescence.outsideWaits`,
    /// with a crash pause's listing when a test cut the member there, `HostPair`), `what` naming the pending wait and a
    /// cancellation.
    ///
    /// The member's own rest rule is one-sided, unlike the whole rig's (`RigTime`): other members and the server's clock
    /// may run beside a member's settle, and an answer handed back on their task leaves FabricNet's count before the
    /// wire's (`MemoryTransport.heldByServers` lets go only once FabricNet heard it), so the server may hold one more of
    /// the member's requests than it has on the wire for a moment, never one fewer. A member's requests start on its own
    /// tracked tasks, and an answer to a caller still waiting counts that caller busy before FabricNet lets the exchange
    /// go, so a reading taken while the member's activity did not move (its reading equal before and after, settled)
    /// sees no request of it in transit: more on the wire than at the server then is a request no tracked task carries.
    func settle(waitingOnlyOn sources: Set<String>, what: String) async throws {
        let activity = time.activity
        let server = timeline.server.time.activity
        let settled = ActivityCondition.quiescentWaitingOnlyOn(sources)
        let book = OwnerLockBook.process
        let identity = identity
        try await PendingWaits.shared.awaiting(what) { () async throws in
            while true {
                let locks = book.changes.generation
                guard case .reached = await activity.quiescent(waitingOnlyOn: sources) else {
                    throw HarnessFailure.cancelled(what: what)
                }
                // A wait for an owner lock is the member's own while no other identity holds the lock (RigMemberSettling).
                if sources.contains(FileLeaseAcquirer.holderWaitSource), !RigMemberSettling.onlyOthersHold(book.waits(of: identity)) {
                    await book.changes.wait(since: locks)
                    if Task.isCancelled {
                        throw HarnessFailure.cancelled(what: what)
                    }
                    continue
                }
                await server.quiescent()
                let before = RigSettleReading(activity.reading(settled))
                let exchanges = self.exchanges
                let after = RigSettleReading(activity.reading(settled))
                let lockWaitsOutside = !sources.contains(FileLeaseAcquirer.holderWaitSource) || RigMemberSettling.onlyOthersHold(book.waits(of: identity))
                guard before == after, after.state == .settled, lockWaitsOutside else {
                    // The member ran, or a lock it waits for was let go, while the counts were read: settle it again.
                    continue
                }
                guard exchanges.onTheWire <= exchanges.heldByServer else {
                    throw RigFailure.exchangesUnmatched([exchanges])
                }
                return
            }
        }
    }

    /// How the member's run ended, waiting for it to return: the instant `probedProcess` finds the member gone. Its
    /// `exited` line comes before that, written by the run itself, so a test that reads what the end changed waits here.
    func runEnd() async -> MemberEnd {
        MemberEnd(await runEnded())
    }

    /// How the member's run ended, absent while it runs.
    var ending: MemberEnd? {
        lines.ending
    }

    /// What the app's probe finds member's pid to be.
    var probedProcess: ProbedProcess {
        life.withLock { life in
            switch life.phase {
            case .abandoned:
                return .notRunning
            case .paused:
                return .unconfirmed
            case .running where life.ran != nil:
                return .notRunning
            case .running:
                switch role {
                case .agent: return .headlessRole
                case .app: return .uiRole
                }
            }
        }
    }

    // MARK: Private

    /// Records that the run returned `ending`: the waits on the member's lines end, the bus forgets it and `quit` returns.
    private func ran(_ ending: HostEnding) {
        let waiters = life.withLock { life -> [TrackedResumer<HostEnding, Never>] in
            life.ran = ending
            defer { life.runWaiters = [] }
            return life.runWaiters
        }
        lines.end(MemberEnd(ending))
        bus.remove(identity.pid)
        for waiter in waiters {
            _ = waiter.resume(returning: ending)
        }
    }

    /// How the run ended, waiting for its end.
    private func runEnded() async -> HostEnding {
        await TrackedContinuation.wait { (resumer: TrackedResumer<HostEnding, Never>) in
            let ended = life.withLock { life -> HostEnding? in
                guard let ran = life.ran else {
                    life.runWaiters.append(resumer)
                    return nil
                }
                return ran
            }
            if let ended {
                _ = resumer.resume(returning: ended)
            }
        }
    }

    /// Fails unless the member runs and is not paused.
    private func requireRunning(for doing: String) throws(RigFailure) {
        let running = life.withLock { life -> Bool in
            guard case .running = life.phase else {
                return false
            }
            return life.ran == nil
        }
        guard running else {
            throw .memberNotRunning(member: name, doing: doing)
        }
    }

    /// The `result` of a successful answer line, or the failure of an unsuccessful one, as `JSONLinePeer` reads them.
    private static func result(of answer: JSONDocument, command: String, member: String) throws -> JSONView {
        let root = answer.root
        do {
            if try root.member("ok").bool() {
                return try root.member("result")
            }
            let error = try root.member("error")
            throw HarnessFailure.counterpart(
                CounterpartFailure(
                    kind: CounterpartFailure.Kind(wire: try error.decode(String.self, at: "kind")),
                    message: (try? error.decode(String.self, at: "message")) ?? "",
                    errcode: try? error.decode(String.self, at: "errcode"),
                    status: (try? error.member("status").int64()).map(Int.init)))
        } catch let failure as HarnessFailure {
            throw failure
        } catch {
            throw HarnessFailure.malformed(what: "\(member)'s answer to \(command)", reason: "\(error)")
        }
    }
}

/// Why a rig or one of its members could not do what a test asked.
enum RigFailure: Error, Equatable {
    /// The rig's self-check found work after a settle and before the next stimulus (`RigTime`): a quiescence bug.
    case activityAfterSettle([RigSettleViolation])
    /// The rig came to rest with these members' exchanges unmatched: a member's coordinator has a different number on
    /// the wire than the server holds of its requests. Both sides of the rig's wire run on the thread that acts, so
    /// nothing is in transit at rest: a request FabricNet started that never reached the server (a hand-off on a context
    /// the member's activity does not track), or an answer the server gave that never reached FabricNet (CR-W13-168).
    /// A member's own settle (`RigHost.settle()`, `HostPair`'s settles of one member) throws it with that member alone,
    /// and only when the member has more on the wire than the server holds.
    case exchangesUnmatched([RigExchanges])
    /// The member ended (or was abandoned) while a test waited for something of it.
    case memberEnded(member: String, end: MemberEnd, waitingFor: String)
    /// The member is paused, ended or abandoned, so it takes no control line, quit, pause or resume.
    case memberNotRunning(member: String, doing: String)
    /// The member's controller wrote no answer to a command.
    case unanswered(member: String, command: String)
    /// An abandoned member's run did not end: no deadline was left, or it kept scheduling work; its clock's report.
    case abandonedMemberDidNotEnd(member: String, report: String)
    /// A member could not be composed: the host's failure.
    case launchFailed(role: String, reason: String)
    /// A member runs on the system clocks, which a rig cannot move.
    case systemClocks(member: String)
}

/// One member's exchanges at a moment (`RigHost.exchanges`): what its coordinator has on the wire and how many of its
/// requests the rig's server holds unanswered.
struct RigExchanges: Sendable, Equatable, CustomStringConvertible {
    /// The member's name.
    let member: String
    /// The exchanges its coordinator has on the wire (`net.inFlight` of its census).
    let onTheWire: Int
    /// Its requests the server received and has not answered back.
    let heldByServer: Int

    /// Whether every exchange on the wire is a request the server holds, and the other way round.
    var match: RigExchangeMatch {
        onTheWire == heldByServer ? .matched : .unmatched
    }

    /// `agent-1: 1 on the wire, 0 held by the server`, for a failure's message.
    var description: String {
        "\(member): \(onTheWire) on the wire, \(heldByServer) held by the server"
    }
}

/// Whether a member's exchanges on the wire and the requests the server holds of it agree.
enum RigExchangeMatch: Sendable, Equatable {
    /// They are equal.
    case matched
    /// They differ.
    case unmatched
}

/// What `RigHost.bringToEnd(_:)` does with tasks parked at an external wait that only another member ends.
enum OutsideWaits: Sendable, Equatable {
    /// Leave them parked: the member is dead, so they are inert, and the rig's teardown ends them.
    case leave
    /// Wait for each to end: every member is severed and the server shut down, so each one does.
    case await
}

/// Where a member is in its life.
private enum MemberPhase: Equatable {
    /// It runs (its run may have ended since; `MemberLife.ran` says).
    case running
    /// The rig's `SIGSTOP` holds it.
    case paused
    /// The rig abandoned it.
    case abandoned
}

/// A member's life: its phase, a `SIGTERM` held while it is paused, and its run's end.
private struct MemberLife {
    /// Where it is.
    var phase = MemberPhase.running
    /// A `SIGTERM` arrived while it was paused.
    var pendingTerminate = false
    /// `bringToEnd()` asked the abandoned member to stop.
    var stopping = false
    /// How its run ended, absent while it runs.
    var ran: HostEnding?
    /// The callers waiting for the run's end.
    var runWaiters: [TrackedResumer<HostEnding, Never>] = []
}
