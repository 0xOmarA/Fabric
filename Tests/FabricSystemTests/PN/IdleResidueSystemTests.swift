import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestServer
import FabricTestTime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-S28c (PN 1.15, MP14; backbone 6.4, 9.1 "Agent memory" and "Agent idle wakeups"; docs/TESTING.md rule 3): an
/// agent member that owns an account idles for two simulated hours through PN-S28b's path changes and machine sleep
/// every 2 minutes, with a handover to the app and back every 10 minutes, and nothing the schedule does leaves anything
/// behind: its resource census, its armed timers, its account store's rows per table,
/// its open files and its lease census after hour 2 are exactly those after hour 1, and the requests of hour 2 are
/// exactly the schedule's. The scope is the runtime, sync, ledger and reconciler logic of a production host composed
/// in the test process (`HostRig`, `RecordingPresenter` over the rig's notification center, `MemoryHomeserver`); the
/// shipped presenter's objects and the agent role's run loop and pools are `PresenterCallbackCensusTests` (PN-S28b),
/// the control loop's answered lines `ControlLoopTests`.
@Suite(.scratchDirectory)
struct IdleResidueSystemTests {
    /// Every 2 simulated minutes the path changes twice and the machine sleeps for 30 s in between, and every fifth
    /// such cycle starts with a handover to a newly launched app member and back when it quits; the long polls are
    /// answered empty at their timeout, and the safety passes run on their own. After 30 such cycles (hour 1) and 30
    /// more (hour 2) the agent holds the same census, store rows, locks and leases, with exactly the idle-wakeup row's
    /// timers armed, and hour 2's requests are exactly each acquisition's discovery and the schedule's polls; at no moment of
    /// the two hours does a member have two `/sync` requests on the wire, take-overs included (row I5, 2026-11-17).
    @Test func idleHoursLeaveNoResidue() async throws {
        try await HostRig.with(named: "idle-hours") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let requests = MemberRequests()
            let agent = try await rig.launch(.agent, [], through: { requests.transport(over: $0) })
            let account = try await rig.signIn("alice", through: agent)
            var generation = try await agent.waitForOwning(account.key)
            for index in 0..<IdleSchedule.cyclesPerHour {
                generation = try await IdleSchedule.cycle(index, agent: agent, account: account, rig: rig, requests: requests, after: generation)
            }
            let hourOne = try await MemberResidue.read(agent, account: account.key, rig: rig)
            let agentMark = requests.sent(by: agent.name).count
            let appMark = rig.members.count

            // Act
            for index in 0..<IdleSchedule.cyclesPerHour {
                generation = try await IdleSchedule.cycle(index, agent: agent, account: account, rig: rig, requests: requests, after: generation)
            }
            let hourTwo = try await MemberResidue.read(agent, account: account.key, rig: rig)

            // Assert
            let agentRequests = IdleSchedule.tally(requests.sent(by: agent.name).dropFirst(agentMark))
            let appRequests = IdleSchedule.tally(rig.members.dropFirst(appMark).flatMap { requests.sent(by: $0.name) })
            #expect(hourTwo.changes(since: hourOne) == [])
            #expect(hourOne.sleepers == IdleSchedule.idleWakeups)
            #expect(hourOne.currentLeases == 1)
            #expect(hourOne.leaseSurvivors == [])
            #expect(hourOne.heldLocks == 2)
            #expect(agentRequests == IdleSchedule.agentRequestsPerHour)
            #expect(appRequests == IdleSchedule.appRequestsPerHour)
            let agentMostSyncs = requests.mostSyncsAtOnce(by: agent.name)
            let membersOverOne = rig.members.filter { member in requests.mostSyncsAtOnce(by: member.name) > 1 }.map { member in member.name }
            #expect(agentMostSyncs == 1, "an owner keeps one long poll open (ES-B12)")
            #expect(membersOverOne == [], "an app member keeps one at most")
            #expect(rig.members.count == 1 + 2 * IdleSchedule.handoversPerHour)
            #expect(rig.time.violations == [])
        }
    }
}

/// PN-S28c's schedule in a `HostRig`: 2-minute cycles of two path changes and 30 s of machine sleep, 30 cycles a
/// simulated hour, the last cycle of every five starting with a handover to a newly launched app member and back. The
/// handovers are PN-S28b's, at a fifth of its rate: each launches a production app composition, which is most of a
/// cycle's work, and the residue of handovers is PN-S28's own subject (`handoversLeaveNoResidue`); here they only make
/// sure an idle hour includes leases that ended. A handover in the last cycle of each five leaves the agent's new lease
/// exactly one cycle old at the end of every hour, so both readings meet its timers at the same phase.
enum IdleSchedule {
    /// Cycles in a simulated hour.
    static let cyclesPerHour = 30
    /// Cycles from one handover to the next.
    static let handoverPeriod = 5
    /// Handovers in a simulated hour.
    static let handoversPerHour = cyclesPerHour / handoverPeriod

    /// The agent's armed timers at the end of a cycle, each as `label on clock in distance`: backbone 9.1's idle
    /// wakeups of an owner and nothing else. The owner loop's pause after the last answer and the network epoch's
    /// debounce follow the path change that ends the cycle; then the long poll (its 30 s timeout and the coordinator's
    /// first-byte deadline 15 s behind it), the importer's and the reconciler's 5-minute safety nets and the process's
    /// safety pass, each at its point in its own period, and the hourly restriction probe.
    static let idleWakeups = [
        "ownerLoop on continuous in 0.1 seconds", "net.epoch.debounce on continuous in 2.0 seconds",
        "ownerLoop.deadline on suspending in 30.0 seconds", "net.exchange.deadlines on continuous in 45.0 seconds",
        "work.import.safetyNet on continuous in 180.0 seconds", "notify.reconcile.loop.deadline on suspending in 270.05 seconds",
        "process.safetyPasses on suspending in 300.0 seconds", "loop.restrictionRelease.deadline on continuous in 3480.0 seconds",
    ]

    /// The discovery reads of one acquisition of the account (EI 1.33, ES 1.2): the versions, the capabilities, the
    /// OAuth metadata, the media limits and the backup version.
    static let discovery = [
        "GET /_matrix/client/versions", "GET /_matrix/client/v3/capabilities", "GET /_matrix/client/v1/auth_metadata",
        "GET /_matrix/client/v1/media/config", "GET /_matrix/client/v3/room_keys/version",
    ]

    /// The agent's requests in a simulated hour of the schedule: one discovery per acquisition, 11 `/sync` in a cycle
    /// with a handover and 9 in one without, and nothing else. A handover's cycle starts on the acquisition: 4 catch-ups
    /// (`timeout=0`: the acquisition's, one for each path change's new network epoch and the wake's), each followed by a
    /// long poll, and 3 long polls after polls answered empty at their 30 s timeout (30 s, 60 s and 120 s in). Any other
    /// cycle starts on the long poll the last path change left: 3 catch-ups with their polls and the same 3 polls after
    /// timeouts. A catch-up withdraws the poll before it, and the machine's sleep withdraws one.
    static let agentRequestsPerHour = Dictionary(uniqueKeysWithValues: discovery.map { ($0, handoversPerHour) })
        .merging(["GET /_matrix/client/v3/sync": 11 * handoversPerHour + 9 * (cyclesPerHour - handoversPerHour)]) { $1 }

    /// The app members' requests in a simulated hour: each member's discovery and its two `/sync` (its catch-up and the
    /// long poll its quit withdraws), and nothing else.
    static let appRequestsPerHour = Dictionary(uniqueKeysWithValues: discovery.map { ($0, handoversPerHour) })
        .merging(["GET /_matrix/client/v3/sync": 2 * handoversPerHour]) { $1 }

    /// Cycle `index` of an hour from an agent that owns `account` at `generation`: in the last cycle of every
    /// `handoverPeriod`, an app member launched once the rig settled first takes the account with the next generation
    /// and quits, and the agent owns it again; then the rig advances 30 s, changes the path, advances 30 s, sleeps for
    /// 30 s, wakes, advances 30 s and changes the path back. Returns the agent's generation.
    static func cycle(
        _ index: Int, agent: RigHost, account: RigAccount, rig: HostRig, requests: MemberRequests, after generation: Int64
    ) async throws -> Int64 {
        try await rig.time.settle()
        var back = generation
        if index % handoverPeriod == handoverPeriod - 1 {
            let app = try await rig.launch(.app, [], through: { requests.transport(over: $0) })
            let appGeneration = try await app.waitForOwning(account.key, after: generation)
            try await rig.time.settle()
            try await app.quit()
            back = try await agent.waitForOwning(account.key, after: appGeneration)
            try await rig.time.settle()
        }
        try await rig.time.advance(by: .seconds(30))
        try await agent.command("path", ["interface": "en1"])
        try await rig.time.settle()
        try await rig.time.advance(by: .seconds(30))
        try await agent.command("sleep")
        try await rig.time.settle()
        try await rig.time.sleepMachine(for: .seconds(30))
        try await agent.command("wake")
        try await rig.time.settle()
        try await rig.time.advance(by: .seconds(30))
        try await agent.command("path", ["interface": "en0"])
        try await rig.time.settle()
        return back
    }

    /// `requests` (`METHOD path`) with how often each was made.
    static func tally(_ requests: some Sequence<String>) -> [String: Int] {
        requests.reduce(into: [:]) { tally, request in
            tally[request, default: 0] += 1
        }
    }
}
