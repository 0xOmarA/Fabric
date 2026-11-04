import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricTestDoubles
import FabricTestServer
import FabricTestTime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-S28 (PN 1.15, MP14, Law 20; backbone 6.4, 9.1 "Agent memory"; docs/TESTING.md rule 3): handovers between the
/// agent and the app leave nothing of the lease that ended, however much of the owner each lease used. A production
/// agent and app are composed in the test process on one root (`HostRig`) against `MemoryHomeserver`, with Bob as an
/// `InProcessPeer` in an encrypted room with Alice; the shipped agent's footprint over the same kind of schedule is the
/// report `AgentSoakReportTests` (backbone 9.1).
@Suite(.scratchDirectory)
struct HandoverResidueSystemTests {
    /// Twenty rounds, each touching every owner component (Bob's encrypted message synced, decrypted, indexed and
    /// notified, Alice's reply queued, encrypted and sent, which reads the room and withdraws the notification, and a
    /// handover to a newly launched app member and back): after every handover the agent's lease census holds the one
    /// current lease and no ended lease with a component alive, and after round 20 the agent's census, armed timers,
    /// locks and leases are exactly those after round 10, its armed timers exactly an owner's idle wakeups, and its
    /// store has gained only the rows of the twenty messages in between.
    @Test func handoversLeaveNoResidue() async throws {
        try await HostRig.with(named: "handovers") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            try await agent.command("setAuthorization", ["value": "authorized"])
            let account = try await rig.signIn("alice", through: agent)
            var generation = try await agent.waitForOwning(account.key)
            let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
            try await bob.uploadKeys()
            let room = try await bob.createRoom(inviting: [account.user.userId], encrypted: true)
            try await rig.time.settle()
            try await agent.command(
                "submit", ["account": .string(account.key.rawValue), "membership": ["room": .string(room.rawValue), "action": "join"]])
            try await rig.time.settle()
            _ = try await bob.sync()
            var rounds = HandoverRounds(agent: agent, account: account, rig: rig, bob: bob, room: room)
            var leases: [MemberResidue] = []
            for _ in 0..<10 {
                generation = try await rounds.round(after: generation)
                leases.append(try await MemberResidue.read(agent, account: account.key, rig: rig))
            }
            let tenth = try await MemberResidue.read(agent, account: account.key, rig: rig)

            // Act
            for _ in 0..<10 {
                generation = try await rounds.round(after: generation)
                leases.append(try await MemberResidue.read(agent, account: account.key, rig: rig))
            }
            let twentieth = try await MemberResidue.read(agent, account: account.key, rig: rig)

            // Assert
            let center = try agent.member.environment.center.state()
            let replies = await bob.messages(in: room).compactMap(\.body).filter { $0.hasPrefix("from alice ") }
            #expect(leases.map(\.leaseSurvivors) == Array(repeating: [], count: 20))
            #expect(leases.map(\.currentLeases) == Array(repeating: 1, count: 20))
            #expect(twentieth.census == tenth.census)
            #expect(twentieth.sleepers.sorted() == tenth.sleepers.sorted())
            #expect(twentieth.sleepers.sorted() == HandoverRounds.ownerWakeups.sorted())
            #expect(twentieth.heldLocks == tenth.heldLocks)
            #expect(twentieth.rowGrowth(since: tenth) == HandoverRounds.rowsOfTenRounds)
            #expect(center.adds.count == 20)
            #expect(center.delivered.isEmpty)
            #expect(replies == (1...20).map { "from alice \($0)" })
            #expect(rig.members.count == 21)
            #expect(rig.time.violations == [])
        }
    }
}

/// One round of PN-S28's handovers: Bob sends a message the agent receives, decrypts and notifies, 30 simulated seconds
/// pass, Alice replies from the agent, Bob receives the reply, and the account goes to a newly launched app member and
/// back when it quits.
struct HandoverRounds {
    /// The rows ten rounds add to the account store: per message (ten of Bob's, ten of Alice's) its event, reference,
    /// effective and thread rows, its decryption and the Megolm index it used, its timeline item and its search
    /// document with the full-text index's rows for it; per own send its transaction; per message of Bob's its
    /// notification candidate, history and presentation; and the full-text index's segment and index rows, which its
    /// merge policy grows by five over these twenty documents. No table grows with the handovers themselves.
    static let rowsOfTenRounds = [
        "decrypted_event": 20, "event": 20, "event_effective": 20, "event_ref": 20, "event_thread": 20, "event_txn": 10, "megolm_index_use": 20,
        "notify_candidate": 10, "notify_history": 10, "notify_presented": 10, "search_doc": 20, "search_fts": 20, "search_fts_data": 5,
        "search_fts_docsize": 20, "search_fts_idx": 5, "timeline_item": 20,
    ]

    /// The agent's armed timers once it owns the account again after a round, each as `label on clock in distance` (in
    /// any order: timers due at one instant wake in registration order): an owner's idle wakeups and nothing else. The
    /// owner loop's pause after the last answer, the long poll's 30 s timeout and the coordinator's first-byte deadline
    /// 15 s behind it, the process's safety pass and the importer's and the reconciler's 5-minute safety nets, and the
    /// new lease's hourly restriction probe.
    static let ownerWakeups = [
        "ownerLoop on continuous in 0.1 seconds", "ownerLoop.deadline on suspending in 30.0 seconds",
        "net.exchange.deadlines on continuous in 45.0 seconds", "process.safetyPasses on suspending in 300.0 seconds",
        "work.import.safetyNet on continuous in 300.0 seconds", "notify.reconcile.loop.deadline on suspending in 300.0 seconds",
        "loop.restrictionRelease.deadline on continuous in 3600.0 seconds",
    ]

    /// The agent.
    let agent: RigHost
    /// Its account.
    let account: RigAccount
    /// The rig.
    let rig: HostRig
    /// Alice's counterpart.
    let bob: InProcessPeer
    /// Their encrypted room.
    let room: RoomId
    /// Rounds run so far.
    private(set) var count = 0

    /// A round with the agent owning at `generation`; returns its generation once it owns the account again.
    mutating func round(after generation: Int64) async throws -> Int64 {
        count += 1
        _ = try await bob.send(text: "from bob \(count)", in: room)
        try await rig.time.settle()
        try await rig.time.advance(by: .seconds(30))
        _ = try await agent.submitText("from alice \(count)", to: room, account: account.key)
        try await rig.time.settle()
        _ = try await bob.sync()
        try await rig.time.settle()
        let app = try await rig.launch(.app)
        let appGeneration = try await app.waitForOwning(account.key, after: generation)
        try await rig.time.settle()
        try await app.quit()
        let back = try await agent.waitForOwning(account.key, after: appGeneration)
        try await rig.time.settle()
        return back
    }
}
