import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Every writer that can first place an event, racing the long poll (PN 1.7.3 "the one rule", 1.7.7; PN-S45 to
/// PN-S47; attacks R1-IC-01, R1-B14): each mention is a candidate and a notification exactly once, whichever writer
/// placed it.
@Suite(.serialized, .scratchDirectory)
struct PlacementRaceSystemTests {
    /// PN-S45: a fresh login of a 60-room account; the proxy holds the bootstrap chunk requests (fresh `/sync` requests
    /// after the skeleton) while nio sends a mention into every room, then lets them through, so each mention reaches
    /// the app through a chunk and through the long poll: each mention has exactly one candidate and one notification
    /// identifier, added with an alert at most once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func mentionRacingBootstrapChunkIsNotifiedOnce() async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let user = try await scenario.registerUser("bootstrap")
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let rooms = try await scenario.groupRooms(60, named: "Chunk", by: bob.account, members: [user, carol])
            let chunks = try await scenario.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .delay(.seconds(3_600), at: .request))
            let account = try await app.provision(user, homeserver: scenario.homeserver)
            try await app.waitForOwning(account.key)
            try await eventually("the skeleton is committed", timeout: .seconds(90), interval: .milliseconds(50)) {
                if (try? await app.syncToken(of: account.key)) != nil {
                    return true
                }
                if !(try await scenario.proxy.pending().waitingMilliseconds.isEmpty) {
                    try await scenario.proxy.advanceClock(by: .seconds(3_600))
                }
                return false
            }
            try await eventually("a bootstrap chunk is held", timeout: .seconds(60), interval: .milliseconds(50)) {
                !(try await scenario.proxy.pending().waitingMilliseconds.isEmpty)
            }

            // Act
            var mentions: [EventId] = []
            for (index, room) in rooms.enumerated() {
                mentions.append(try await scenario.sendDirect(
                    "m.room.message",
                    ["msgtype": "m.text", "body": .string("\(user.userID.rawValue) \(BurstText.text("chunk-s45", index))"),
                        "m.mentions": ["user_ids": [.string(user.userID.rawValue)]]], to: room, as: bob.account))
            }
            try await scenario.proxy.removeRule(chunks)
            try await scenario.proxy.advanceClock(by: .seconds(3_600))
            try await scenario.waitForPlaced(mentions, account: account, through: app, timeout: .seconds(180))
            let posted = try await CenterRecords(file: scenario.center).waitForEvents((0..<60).map { BurstText.text("chunk-s45", $0) }, timeout: .seconds(180))
            let store = StoreRows(account, in: scenario)

            // Assert
            #expect(try store.candidateCount(of: mentions) == 60)
            #expect(posted.values.allSatisfy { $0.identifiers.count == 1 })
            #expect(posted.values.allSatisfy { $0.alerting.count <= 1 })
        }
    }

    /// PN-S46, one scenario per run. `quarantinedMention`: a delta carrying a mention is quarantined (the proxy makes
    /// it defective, and stops before a later message, draining the long poll it would still rewrite): one
    /// `quarantinedActivity` alert; the quarantine gap's fill places the mention at its server
    /// position, notified exactly once; the gap work ends; the alert is withdrawn when repair verifies. `noFurtherBatch`:
    /// the room gets nothing after the quarantined delta, and the fill alone places its message, notified once.
    /// `readInQuarantinedDelta`: the quarantined delta carries the second session's `m.read` covering its first 12
    /// messages, none of which is notified when the fill places them. `repairAndVisibleGapRace`: repair (an injected
    /// projection mismatch) and a visible-gap page race the long poll and a coalescing live-end gap while nio sends
    /// mentions, each notified once (it drives the host's `repair` and `paginate` lines).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)), arguments: QuarantineRun.allCases)
    func mentionRacingRepairAndVisibleGapIsNotifiedOnce(run: QuarantineRun) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("quarantine", through: agent)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let room = try await scenario.groupRoom(named: "Quarantined", by: bob.account, members: [account.user, carol])
            try await scenario.waitForJoined([room], account: account, through: agent)
            try await bob.syncOnce()

            // Act
            let outcome = try await run.run(scenario: scenario, account: account, agent: agent, bob: bob, room: room)

            // Assert
            #expect(outcome.alerts == run.expectedAlerts)
            #expect(outcome.notifiedOnce)
            #expect(outcome.readNotified == 0)
            #expect(outcome.gapWorkLeft == 0)
        }
    }

    /// PN-S47. The user paginates an old room's history back (150 messages sent before the user joined, behind the gap
    /// of the join's limited batch; the host's `paginate` line), and DC evicts a range of it (the host's `evict` line: a
    /// 1-byte budget, the newest 20 events kept, every room evictable, DC 16), while a notification gap fill pending in
    /// another room (30 messages while offline, a mention among the ten behind the reconnecting batch's gap, its
    /// `/messages` request held in flight) waits. The user paginates the evicted range back again: none of the history
    /// gets a candidate (it lies below the horizon the eviction moved, PN 1.7.3); the other room's pending fill is never
    /// evicted, keeps its work, and once its page goes through it notifies its mention exactly once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func evictedAndRepaginatedHistoryNeverNotifies() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("evict", through: app)
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let store = StoreRows(account, in: scenario)
            let old = try await scenario.historyRoom(named: "Old", by: bob.account, members: [carol], invited: account.user)
            var history: [EventId] = []
            for index in 0..<150 {
                history.append(try await scenario.sendDirect("m.room.message", ["msgtype": "m.text", "body": .string(BurstText.text("old-s47", index))], to: old, as: bob.account))
            }
            try await scenario.join(old, as: account)
            try await scenario.waitForJoined([old], account: account, through: app)
            try await eventually("the join's gap work ends", timeout: .seconds(120), interval: .milliseconds(200)) { try store.gapWork(in: old).isEmpty }
            try await app.command("paginate", ["account": .string(account.key.rawValue), "room": .string(old.rawValue), "pages": 10])
            try await scenario.waitForPlaced(history, account: account, through: app, timeout: .seconds(120))
            let other = try await scenario.groupRoom(named: "Other", by: bob.account, members: [account.user, carol])
            try await scenario.waitForJoined([other], account: account, through: app)
            let network = try await Offline.begin(scenario, account: account, through: app) {
                try await scenario.sendDirect("m.room.message", ["msgtype": "m.text", "body": "flush-s47"], to: other, as: bob.account)
            }
            var offline: [EventId] = []
            for index in 0..<30 {
                let body = BurstText.text("other-s47", index)
                let content: JSONValue =
                    index == 3
                    ? ["msgtype": "m.text", "body": .string("\(account.user.userID.rawValue) \(body)"), "m.mentions": ["user_ids": [.string(account.user.userID.rawValue)]]]
                    : ["msgtype": "m.text", "body": .string(body)]
                offline.append(try await scenario.sendDirect("m.room.message", content, to: other, as: bob.account))
            }
            let fill = try await scenario.proxy.addRule(ProxyMatch(path: "/messages$"), .hold(name: "s47-fill", until: .release), times: 1)
            try await network.end(waking: [app])
            try await eventually("the other room's fill is held in flight", timeout: .seconds(60), interval: .milliseconds(50)) {
                let held = !(try await scenario.proxy.pending().holds.isEmpty)
                return try held && !store.gapWork(in: other).isEmpty
            }
            let otherPlacedBefore = try store.placedCount(of: offline)

            // Act
            let eviction = try await app.command(
                "evict", ["account": .string(account.key.rawValue), "budgetBytes": 1, "keptNewestEvents": 20, "everyRoom": true])
            let historyPlacedAfterEviction = try store.placedCount(of: history)
            let otherPlacedAfterEviction = try store.placedCount(of: offline)
            let fillPendingAfterEviction = try !store.gapWork(in: other).isEmpty
            let pages = try await app.command("paginate", ["account": .string(account.key.rawValue), "room": .string(old.rawValue), "pages": 10])
            try await scenario.waitForPlaced(history, account: account, through: app, timeout: .seconds(120))
            try await scenario.proxy.removeRule(fill)
            _ = try await scenario.proxy.release(name: "s47-fill")
            try await scenario.waitForPlaced(offline, account: account, through: app, timeout: .seconds(120))
            let mention = try await CenterRecords(file: scenario.center).waitForEvents([BurstText.text("other-s47", 3)], timeout: .seconds(120))
            try await eventually("the other room's gap work ends", timeout: .seconds(120), interval: .milliseconds(200)) { try store.gapWork(in: other).isEmpty }

            // Assert
            #expect(try eviction.decode(Int64.self, at: "chunks") > 0)
            #expect(historyPlacedAfterEviction < 150)
            #expect(otherPlacedAfterEviction == otherPlacedBefore)
            #expect(fillPendingAfterEviction)
            #expect(try pages.member("demands").elements().contains { ((try? $0.decode(Int64.self, at: "placed")) ?? 0) > 0 })
            #expect(try store.candidateCount(of: history) == 0)
            #expect(try store.candidateCount(of: [offline[3]]) == 1)
            #expect(mention[BurstText.text("other-s47", 3)]?.identifiers.count == 1)
        }
    }
}

extension SystemScenario {
    /// A plain group room `creator` creates with `members` joined and `invited` invited but not joined, so messages sent
    /// before `invited` joins are history its store has never held (PN-S47).
    func historyRoom(named name: String, by creator: TestAccount, members: [TestAccount], invited: TestAccount) async throws -> RoomId {
        let room = try await groupRoom(named: name, by: creator, members: members)
        _ = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/invite", body: ["user_id": .string(invited.userID.rawValue)]), as: creator
        ).requiring(status: 200..<300, path: "invite")
        return room
    }
}

/// The runs of PN-S46.
enum QuarantineRun: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// A quarantined delta with a mention, then more messages.
    case quarantinedMention
    /// A quarantined delta and no further batch for the room.
    case noFurtherBatch
    /// A quarantined delta carrying a receipt over its first 12 messages.
    case readInQuarantinedDelta
    /// Repair and a visible-gap page racing the long poll.
    case repairAndVisibleGapRace

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The alerts the run expects.
    var expectedAlerts: Int {
        switch self {
        case .quarantinedMention, .noFurtherBatch, .readInQuarantinedDelta: 1
        case .repairAndVisibleGapRace: 0
        }
    }

    /// Runs the case.
    func run(scenario: SystemScenario, account: SystemAccount, agent: SystemHost, bob: NioPeer, room: RoomId) async throws -> QuarantineOutcome {
        let center = CenterRecords(file: scenario.center)
        let store = StoreRows(account, in: scenario)
        switch self {
        case .quarantinedMention, .noFurtherBatch:
            let flushRoom = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let fault = try await Quarantine.inject(into: room, in: scenario) { try await bob.sendText("flush-s46", to: flushRoom) }
            let mention = try await bob.sendMention("quarantined-s46", of: account.user.userID, to: room)
            try await center.waitForAdd("the quarantine alert") { $0.kind == .quarantineAlert }
            try await fault.stop { try await bob.sendText("drain-s46", to: flushRoom) }
            if case .quarantinedMention = self {
                try await bob.sendText("later-s46", to: room)
            }
            try await scenario.waitForPlaced([mention], account: account, through: agent, timeout: .seconds(120))
            let posted = try await center.waitForEvents(["quarantined-s46"])
            try await eventually("the gap work ends", timeout: .seconds(120), interval: .milliseconds(200)) {
                try store.gapWorkCount() == 0
            }
            guard let alert = try center.adds(of: .quarantineAlert).first else {
                throw HarnessFailure.malformed(what: "the center", reason: "no quarantine alert")
            }
            try await eventually("the alert is withdrawn after repair", timeout: .seconds(120), interval: .milliseconds(200)) {
                try !center.state().isDelivered(alert.request.identifier)
            }
            let candidates = try store.candidateCount(of: [mention])
            return QuarantineOutcome(
                alerts: try center.adds(of: .quarantineAlert).identifiers.count,
                notifiedOnce: posted["quarantined-s46"]?.identifiers.count == 1 && candidates == 1, readNotified: 0, gapWorkLeft: try store.gapWorkCount())
        case .readInQuarantinedDelta:
            let gate = try await Offline.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s46", to: room) }
            let events = try await bob.sendBurst(15, prefix: "read-s46", to: room)
            try await SecondSession.login(account.user, in: scenario).receipt(events[11], in: room)
            let fault = try await Quarantine.inject(into: room, in: scenario)
            try await gate.end(waking: [agent])
            try await center.waitForAdd("the quarantine alert") { $0.kind == .quarantineAlert }
            try await fault.stop()
            try await scenario.waitForPlaced(events, account: account, through: agent, timeout: .seconds(120))
            let unread = try await center.waitForEvents((12..<15).map { BurstText.text("read-s46", $0) })
            try await eventually("the gap work ends", timeout: .seconds(120), interval: .milliseconds(200)) {
                try store.gapWorkCount() == 0
            }
            let readNotified = try center.eventAdds(byText: (0..<12).map { BurstText.text("read-s46", $0) }).count
            return QuarantineOutcome(
                alerts: try center.adds(of: .quarantineAlert).identifiers.count, notifiedOnce: unread.values.allSatisfy { $0.identifiers.count == 1 },
                readNotified: readNotified, gapWorkLeft: try store.gapWorkCount())
        case .repairAndVisibleGapRace:
            let gate = try await Offline.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-race-s46", to: room) }
            let events = try await bob.sendBurst(40, prefix: "race-s46", to: room)
            try await gate.end(waking: [agent])
            try await agent.command("repair", ["account": .string(account.key.rawValue), "room": .string(room.rawValue)])
            try await agent.command("paginate", ["account": .string(account.key.rawValue), "room": .string(room.rawValue), "pages": 1])
            var mentions: [EventId] = []
            for index in 0..<5 {
                mentions.append(try await bob.sendMention(BurstText.text("racing-s46", index), of: account.user.userID, to: room))
            }
            try await scenario.waitForPlaced(events + mentions, account: account, through: agent, timeout: .seconds(120))
            let posted = try await center.waitForEvents((0..<5).map { BurstText.text("racing-s46", $0) })
            // Gap work is deleted in the ledger pass of the transaction that closes its gap (PN 1.7.7). When the long poll or
            // the repair placed a gap's events first, the gap stays open until one more page closes it, so every event being
            // placed does not mean the work has ended: the run waits for it, as the other runs do.
            try await eventually("the gap work ends", timeout: .seconds(120), interval: .milliseconds(200)) {
                try store.gapWorkCount() == 0
            }
            let candidates = try store.candidateCount(of: mentions)
            return QuarantineOutcome(
                alerts: 0, notifiedOnce: posted.values.allSatisfy { $0.identifiers.count == 1 } && candidates == 5, readNotified: 0,
                gapWorkLeft: try store.gapWorkCount())
        }
    }
}

/// What a PN-S46 run observed.
struct QuarantineOutcome: Sendable {
    /// Distinct quarantine alerts.
    let alerts: Int
    /// The run's messages were notified exactly once.
    let notifiedOnce: Bool
    /// Notifications for messages the second session had read.
    let readNotified: Int
    /// Gap-work rows left.
    let gapWorkLeft: Int64
}
