import FabricCore
@testable import FabricHostKit
import FabricNet
import FabricTestServer
import FabricTestTime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// `RigTime`'s own checks (docs/TESTING.md 2 "Processes"; PN 4.4; BB CR-W13-97): the members' clocks and the server's
/// move as one timeline, waking sleepers in one deadline order with every clock at the woken instant; two simulated
/// hours of an owning member's long polls are exactly one answered poll per 30 s; and a request that leaves a member
/// through a wait the rig does not track after a settle fails the rig at once.
@Suite(.scratchDirectory)
struct RigTimeTests {
    /// Sleepers of two members and of the server wake earliest deadline first across all three, a tie going to the
    /// server before the members (the other way under `.reverse`), and when each resumes every clock of the rig reads
    /// its deadline; the advance ends with every clock at its end and the self-check clean.
    @Test(arguments: [
        RigOrderCase(order: .registration, journal: ["app+5", "server+10", "agent+10", "agent+25", "app+40"]),
        RigOrderCase(order: .reverse, journal: ["app+5", "agent+10", "server+10", "agent+25", "app+40"]),
    ])
    func sleepersWakeInDeadlineOrderAcrossMembersAndTheServer(_ scenario: RigOrderCase) async throws {
        try await HostRig.with(named: "rig-time-order") { rig in
            // Arrange
            let app = try await rig.launch(.app)
            let agent = try await rig.launch(.agent)
            let clocks = RigClocks(server: rig.serverTime, app: app.time, agent: agent.time)
            let journal = RigWakeJournal()
            let plans = [
                RigSleeperPlan(name: "agent+25", source: agent.time, after: .seconds(25)),
                RigSleeperPlan(name: "app+40", source: app.time, after: .seconds(40)),
                RigSleeperPlan(name: "agent+10", source: agent.time, after: .seconds(10)),
                RigSleeperPlan(name: "server+10", source: rig.serverTime, after: .seconds(10)),
                RigSleeperPlan(name: "app+5", source: app.time, after: .seconds(5)),
            ]
            for plan in plans {
                let deadline = ManualClock.Instant(offset: plan.source.continuous.now.offset + plan.after)
                plan.source.activity.root(plan.name) {
                    try? await plan.source.continuous.sleep(until: deadline, tolerance: nil)
                    journal.append(RigWake(name: plan.name, clocks: clocks.elapsed))
                }
            }
            try await rig.time.settle()

            // Act
            try await rig.time.advance(by: .seconds(50), order: scenario.order)

            // Assert
            #expect(journal.wakes.map(\.name) == scenario.journal)
            #expect(journal.wakes.map(\.clocks) == ["5s", "10s", "10s", "25s", "40s"].map { "server=\($0) app=\($0) agent=\($0)" })
            #expect(clocks.elapsed == "server=50s app=50s agent=50s")
            #expect(app.time.suspending.now.offset == agent.time.suspending.now.offset)
            #expect(rig.time.machineElapsed == .seconds(50))
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// An agent owning an account, its long poll parked at the server, idles for two simulated hours: the server answers
    /// exactly 240 long polls empty at their 30 s timeout, never more than one at a time, every one of them from that
    /// agent, and no member deadline fires first (none is answered any other way); the self-check stays clean.
    @Test func twoIdleHoursAreExactlyOneLongPollAnsweredPerThirtySeconds() async throws {
        try await HostRig.with(named: "rig-time-idle") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("alice", through: agent)
            _ = try await agent.waitForOwning(account.key)
            try await rig.time.settle()
            let before = rig.server.exchanges(matching: .sync).count
            let parkedBefore = rig.server.parked.filter { RequestPattern.sync.matches($0.request) }.count

            // Act
            try await rig.time.advance(by: .seconds(7_200))

            // Assert
            let polls = rig.server.exchanges(matching: .sync).dropFirst(before)
            let timedOut = rig.server.exchanges(matching: .sync).filter { $0.disposition == .answered(status: 200, by: .longPollTimeout) }
            #expect(parkedBefore == 1)
            #expect(polls.count == 240)
            #expect(timedOut.count == 240)
            #expect(rig.server.peakInFlight(matching: .sync) == 1)
            #expect(rig.server.parked.filter { RequestPattern.sync.matches($0.request) }.count == 1)
            #expect(rig.wire.counts.unrouted == 0)
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// A fixture member whose `/sync` requests pass a gate the rig does not track (a hop no activity counts) settles
    /// while its next long poll is held there, since a request on the wire is an outside wait. Opened after the settle, the gate
    /// sends that request with no stimulus: the self-check records it at that instant, the next settle fails with it,
    /// and so does the rig's teardown.
    @Test func aRequestLeavingThroughAnUntrackedWaitAfterASettleFailsTheRigAtOnce() async throws {
        let gate = UntrackedRequestGate()
        let breach = RigSettleViolation(participant: "agent-1", breach: .request("GET /_matrix/client/v3/sync"))
        await #expect(throws: RigFailure.activityAfterSettle([breach])) {
            try await HostRig.with(named: "rig-time-untracked") { rig in
                // Arrange
                let agent = try await rig.launch(.agent, [], through: { gate.transport(over: $0) })
                let account = try await rig.signIn("bob", through: agent)
                _ = try await agent.waitForOwning(account.key)
                try await rig.time.settle()
                gate.close(holding: "/_matrix/client/v3/sync")
                try await rig.time.advance(by: .seconds(30))
                let held = gate.heldCount
                let cleanBefore = rig.time.violations.isEmpty

                // Act
                let released = gate.open()
                let found = rig.time.violations
                var refusal: RigFailure?
                do {
                    try await rig.time.settle()
                } catch let failure as RigFailure {
                    refusal = failure
                }

                // Assert
                #expect(held == 1)
                #expect(cleanBefore)
                #expect(released == 1)
                #expect(found == [breach])
                #expect(refusal == .activityAfterSettle([breach]))
            }
        }
    }
}

/// One wake order and the sleepers' names in the order they woke.
struct RigOrderCase: Sendable, CustomTestStringConvertible {
    /// The order of same-deadline sleepers.
    let order: WakeOrder
    /// The sleepers' names in wake order.
    let journal: [String]

    /// The order, as the test list shows it.
    var testDescription: String {
        "\(order)"
    }
}

/// One fixture sleeper's wake: its name and every clock's reading then.
private struct RigWake: Sendable, Equatable {
    /// The sleeper's name.
    let name: String
    /// `server=5s app=5s agent=5s`.
    let clocks: String
}

/// The wakes of a test's fixture sleepers, in the order they happened.
private final class RigWakeJournal: Sendable {
    /// The wakes.
    private let state = Mutex([RigWake]())

    /// An empty journal.
    init() {}

    /// Records `wake`.
    func append(_ wake: RigWake) {
        state.withLock { $0.append(wake) }
    }

    /// The wakes so far.
    var wakes: [RigWake] {
        state.withLock { $0 }
    }
}

/// A fixture sleeper: its name, the clocks it sleeps on and how far from now.
private struct RigSleeperPlan: Sendable {
    /// Its task's label.
    let name: String
    /// The source whose continuous clock it sleeps on.
    let source: ManualTimeSource
    /// How far from that clock's position it wakes.
    let after: Duration
}

/// The continuous clocks of the server and of two members, read as the time each moved since the test began.
private struct RigClocks: Sendable {
    /// The server's clocks.
    let server: ManualTimeSource
    /// The app member's clocks.
    let app: ManualTimeSource
    /// The agent member's clocks.
    let agent: ManualTimeSource
    /// Where each started.
    let starts: [Duration]

    /// The three sources, read from where they are now.
    init(server: ManualTimeSource, app: ManualTimeSource, agent: ManualTimeSource) {
        self.server = server
        self.app = app
        self.agent = agent
        starts = [server, app, agent].map(\.continuous.now.offset)
    }

    /// `server=5s app=5s agent=5s`: how far each moved.
    var elapsed: String {
        let moved = zip([server, app, agent], starts).map { "\(($0.continuous.now.offset - $1).components.seconds)s" }
        return "server=\(moved[0]) app=\(moved[1]) agent=\(moved[2])"
    }
}

/// A gate between one member and the rig's wire that no activity tracks: while closed it holds the member's requests,
/// and `open()` sends them on from the caller, standing for a hop (a callback, a detached task) that hands a request
/// over later without the member's activity counting it.
private final class UntrackedRequestGate: Sendable {
    /// Which requests it holds, and what it holds.
    private let state = Mutex(GateState())

    /// An open gate.
    init() {}

    /// The member's transport through the gate, over its wire to the rig.
    func transport(over wire: RigMemberWire) -> any HTTPTransport {
        GatedTransport(gate: self, wire: wire)
    }

    /// Holds every later request for `path` until `open()`; others pass.
    func close(holding path: String) {
        state.withLock { $0.holding = path }
    }

    /// The requests held now.
    var heldCount: Int {
        state.withLock { $0.held.count }
    }

    /// Opens the gate and sends every held request on to the rig's wire from the calling task; returns how many.
    func open() -> Int {
        let held = state.withLock { state -> [HeldRequest] in
            state.holding = nil
            defer { state.held = [] }
            return state.held
        }
        for request in held {
            request.handle.started(request.wire.start(request.request, observer: request.observer))
        }
        return held.count
    }

    /// Hands `request` to `wire` now, or holds it when the gate holds its path.
    fileprivate func start(_ request: TransportRequest, observer: any TransportObserver, wire: RigMemberWire) -> any TransportHandle {
        let handle = GatedHandle()
        let holding = state.withLock { state -> Bool in
            guard let path = state.holding, request.url.path(percentEncoded: true) == path else {
                return false
            }
            state.held.append(HeldRequest(request: request, observer: observer, wire: wire, handle: handle))
            return true
        }
        if !holding {
            handle.started(wire.start(request, observer: observer))
        }
        return handle
    }
}

/// What a gate holds.
private struct GateState {
    /// The path of the requests it holds; absent while it is open.
    var holding: String?
    /// The requests held, oldest first.
    var held: [HeldRequest] = []
}

/// A request a gate holds, with where it goes on to.
private struct HeldRequest: Sendable {
    /// The request.
    let request: TransportRequest
    /// Its observer.
    let observer: any TransportObserver
    /// The member's wire to the rig.
    let wire: RigMemberWire
    /// The handle its sender holds.
    let handle: GatedHandle
}

/// A member's transport through an `UntrackedRequestGate`.
private struct GatedTransport: HTTPTransport {
    /// The gate.
    let gate: UntrackedRequestGate
    /// The member's wire to the rig.
    let wire: RigMemberWire

    /// Hands `request` to the gate.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        gate.start(request, observer: observer, wire: wire)
    }

    /// Nothing is pooled.
    func flushConnections() async {}
}

/// The handle of a gated request: cancels the wire's handle once the request went on, or cancels it on its way.
private final class GatedHandle: TransportHandle {
    /// The wire's handle, once the request went on, and whether its sender cancelled first.
    private let state = Mutex(GatedHandleState())

    /// A handle of a request not yet sent on.
    init() {}

    /// The request went on with `handle`; a cancellation that came first cancels it now.
    func started(_ handle: any TransportHandle) {
        let cancelled = state.withLock { state -> Bool in
            state.inner = handle
            return state.cancelled
        }
        if cancelled {
            handle.cancel()
        }
    }

    /// Cancels the request on the wire, or once it goes on.
    func cancel() {
        let inner = state.withLock { state -> (any TransportHandle)? in
            state.cancelled = true
            return state.inner
        }
        inner?.cancel()
    }
}

/// A gated handle's state.
private struct GatedHandleState {
    /// The wire's handle, once the request went on.
    var inner: (any TransportHandle)?
    /// Whether the sender cancelled.
    var cancelled = false
}
