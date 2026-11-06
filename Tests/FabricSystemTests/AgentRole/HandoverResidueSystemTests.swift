import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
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
    /// Ten rounds, each touching every owner component (Bob's encrypted message synced, decrypted, indexed and
    /// notified, Alice's reply queued, encrypted and sent, which reads the room and withdraws the notification, and a
    /// handover to a newly launched app member and back); in round 8 the handover back carries a catch-up of 80 to-device
    /// messages of 60 KB that waited behind the app's held long poll, so the agent's next lease starts on a `/sync`
    /// response of more than 4 MiB, which spills to `staging/spill/sync.json` (the rig's wire collects answers as URL
    /// loading does). After every handover the agent's lease census holds the one current lease and no ended lease with
    /// a component alive and the server holds no to-device message for Alice; the agent's peak of response bytes held in
    /// memory passes the threshold in round 8 and never by more than one delivery; after round 10 the agent's census (its
    /// open files included), armed timers, locks and leases are exactly those after round 5, its armed timers exactly an
    /// owner's idle wakeups, and its store has gained only the rows of the ten messages in between.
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
            var catchUps: [CatchUpReading] = []
            for _ in 0..<HandoverRounds.half {
                generation = try await rounds.round(after: generation)
                leases.append(try await MemberResidue.read(agent, account: account.key, rig: rig))
                catchUps.append(rounds.catchUpReading)
            }
            let middle = try await MemberResidue.read(agent, account: account.key, rig: rig)

            // Act
            for _ in 0..<HandoverRounds.half {
                generation = try await rounds.round(after: generation)
                leases.append(try await MemberResidue.read(agent, account: account.key, rig: rig))
                catchUps.append(rounds.catchUpReading)
            }
            let last = try await MemberResidue.read(agent, account: account.key, rig: rig)

            // Assert
            let center = try agent.member.environment.center.state()
            let replies = await bob.messages(in: room).compactMap(\.body).filter { $0.hasPrefix("from alice ") }
            let count = 2 * HandoverRounds.half
            #expect(leases.map(\.leaseSurvivors) == Array(repeating: [], count: count))
            #expect(leases.map(\.currentLeases) == Array(repeating: 1, count: count))
            #expect(catchUps.map(\.passedThreshold) == (1...count).map { $0 >= HandoverRounds.catchUpRound })
            #expect(catchUps.allSatisfy { $0.peakBodyBytes <= HandoverRounds.spillThreshold + AnswerCollection.deliveryBytes })
            #expect(catchUps.map(\.queuedToDevice) == Array(repeating: 0, count: count))
            #expect(last.census == middle.census)
            #expect(last.sleepers.sorted() == middle.sleepers.sorted())
            #expect(last.sleepers.sorted() == HandoverRounds.ownerWakeups.sorted())
            #expect(last.heldLocks == middle.heldLocks)
            #expect(last.rowGrowth(since: middle) == HandoverRounds.rowsOfHalfTheRounds)
            #expect(center.adds.count == count)
            #expect(center.delivered.isEmpty)
            #expect(replies == (1...count).map { "from alice \($0)" })
            #expect(rig.members.count == 1 + count)
            #expect(rig.time.violations == [])
        }
    }
}

/// One round of PN-S28's handovers: Bob sends a message the agent receives, decrypts and notifies, a simulated minute
/// passes (five rounds are the process safety pass's 5-minute period, so the readings after rounds 5 and 10 meet it at
/// the same phase), Alice replies from the agent, Bob receives the reply, and the account goes to a newly launched app member and
/// back when it quits. In round `catchUpRound` the server holds Alice's long polls once the app owns the account (the
/// app's poll stays parked), Bob sends `catchUpEvents` to-device messages of `catchUpEventBytes` each to Alice's device,
/// the app quits (its yield cancels the held poll, which has no response byte) and the server lets go once the agent's
/// first poll of its new lease is parked, so that poll's answer carries the whole catch-up in its `to_device` section,
/// more than the 4 MiB above which a `/sync` body spills (backbone 2.1). The catch-up is to-device and not room events:
/// `ServerModel` gives a room at most its last 10 events per `/sync` (a gap beyond them would send the owner to `GET
/// /messages`, which it has no route for), and 10 events of at most 64 KiB stay under the threshold.
struct HandoverRounds {
    /// The size above which a `/sync` body spills (`SpillLocation.threshold`, backbone 2.1).
    static let spillThreshold = 4 * 1_024 * 1_024

    /// The rounds before the first reading, and between it and the second.
    static let half = 5
    /// The simulated time between Bob's message and Alice's reply in each round: `half` rounds make 5 minutes, the
    /// process safety pass's period.
    static let roundPause = Duration.seconds(60)
    /// The round whose handover back carries the spilled catch-up: one of the rounds between the two readings, so an
    /// open spill file, a response collector or a staging entry its lease kept shows in the census at the last round.
    static let catchUpRound = 8
    /// The catch-up's to-device messages: few and large, so the body passes the threshold with little work per message.
    static let catchUpEvents = 80
    /// The size of each catch-up message's text, under 64 KiB as an event is.
    static let catchUpEventBytes = 60_000
    /// The catch-up messages' event type: one no Fabric component handles, so each is read from the spilled body and
    /// dropped, and the catch-up adds no row.
    static let catchUpType = "app.fabric.test.catchup"

    /// The rows the second half of the rounds adds to the account store: per message (five of Bob's, five of Alice's)
    /// its event, reference, effective and thread rows, its decryption and the Megolm index it used, its timeline item
    /// and its search document with the full-text index's rows for it; per own send its transaction; per message of
    /// Bob's its notification candidate, history and presentation; and the full-text index's segment and index rows,
    /// which its merge policy shrinks by five over these ten documents (one merge of the segments the first half left). No table grows with the handovers themselves.
    static let rowsOfHalfTheRounds = [
        "decrypted_event": 10, "event": 10, "event_effective": 10, "event_ref": 10, "event_thread": 10, "event_txn": 5, "megolm_index_use": 10,
        "notify_candidate": 5, "notify_history": 5, "notify_presented": 5, "search_doc": 10, "search_fts": 10, "search_fts_data": -5,
        "search_fts_docsize": 10, "search_fts_idx": -5, "timeline_item": 10,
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

    /// The agent's response bodies and Alice's waiting to-device messages now.
    var catchUpReading: CatchUpReading {
        CatchUpReading(
            peakBodyBytes: agent.member.environment.runtime.resources.snapshot().peak(of: CensusName("net.responseBody")),
            queuedToDevice: rig.model.queuedToDevice(for: account.user))
    }

    /// A round with the agent owning at `generation`; returns its generation once it owns the account again.
    mutating func round(after generation: Int64) async throws -> Int64 {
        count += 1
        _ = try await bob.send(text: "from bob \(count)", in: room)
        try await rig.time.settle()
        try await rig.time.advance(by: Self.roundPause)
        _ = try await agent.submitText("from alice \(count)", to: room, account: account.key)
        try await rig.time.settle()
        _ = try await bob.sync()
        try await rig.time.settle()
        let app = try await rig.launch(.app)
        let appGeneration = try await app.waitForOwning(account.key, after: generation)
        try await rig.time.settle()
        guard count == Self.catchUpRound else {
            try await app.quit()
            let back = try await agent.waitForOwning(account.key, after: appGeneration)
            try await rig.time.settle()
            return back
        }
        rig.model.holdSyncs(of: account.user)
        queueCatchUp()
        try await rig.time.settle()
        try await app.quit()
        let back = try await agent.waitForOwning(account.key, after: appGeneration)
        try await rig.time.settle()
        rig.model.releaseSyncs(of: account.user)
        try await rig.time.settle()
        return back
    }

    /// Bob's catch-up to-device messages for Alice's device, queued at the server.
    private func queueCatchUp() {
        let text = String(repeating: "x", count: Self.catchUpEventBytes)
        for index in 0..<Self.catchUpEvents {
            rig.model.deliverToDevice(
                type: Self.catchUpType, content: ["index": .number(JSONNumber(Int64(index))), "text": .string(text)], from: bob.userId,
                to: account.user)
        }
    }
}

/// What the agent did with response bodies so far (backbone 2.1, 6.4).
struct CatchUpReading: Sendable, Equatable {
    /// The most body bytes it held in memory at once (`net.responseBody`'s peak): a body that spills is held only up to
    /// the delivery that passes the threshold, so a peak above the threshold and at most one delivery beyond it is
    /// the mark of a body that passed the threshold and went to the spill file, and a body kept in memory whole would
    /// leave the catch-up's whole size.
    let peakBodyBytes: Int
    /// Alice's to-device messages the server still holds for her device: zero once a `/sync` from a later position
    /// acknowledged the catch-up, which the agent sends only after it committed the response.
    let queuedToDevice: Int

    /// Whether a body passed the spill threshold.
    var passedThreshold: Bool {
        peakBodyBytes > HandoverRounds.spillThreshold
    }
}
