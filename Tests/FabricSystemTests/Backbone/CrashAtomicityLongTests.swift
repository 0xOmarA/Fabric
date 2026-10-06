import FabricCore
import FabricJSON
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Kills at every named crash point of the sync and crypto pipelines across `FabricHost` processes (backbone 2.2, 2.4,
/// 11; EI 1.2 E2, 1.16; C10, C18, C25). These run 1,200 and 1,000 kill-and-restart rounds, so they are a Long suite:
/// `scripts/test.sh long` runs them, never the system suite.
@Suite(.serialized, .scratchDirectory)
struct CrashAtomicityLongTests {
    /// BB-A4 (system variant): 200 rounds at each of `sync.afterParse`, `e2ee.afterToDevice(k)`, `sync.afterSegment(k)`,
    /// `sync.afterStatePart(k)`, `sync.beforeCommit` and `sync.afterCommitBeforePublish`. In each round, with no host
    /// running, nio changes the room's topic and sends three messages, each in a new Megolm session; an app host armed
    /// at the round's point applies the batch and dies there, and the next app host applies it again. Every message
    /// decrypts and is placed exactly once, and each is shown once (the shared center holds one alerting add per
    /// message). The stored position is the one the next host continues from, so a position ahead of its effects would
    /// lose messages and one behind them would place them twice; both are what the counts catch.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(180)))
    func syncBatchIsAtomicAtEveryCrashPoint() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let fixture = try await CrashFixture.start(scenario, prefix: "atomic")
            let points = ["sync.afterParse", "e2ee.afterToDevice(1)", "sync.afterSegment(0)", "sync.afterStatePart(0)", "sync.beforeCommit", "sync.afterCommitBeforePublish"]
            var crashes: [String: Int] = [:]
            var sent: [EventId] = []

            // Act
            for round in 0..<(200 * points.count) {
                let point = points[round % points.count]
                try await fixture.changeTopic(round)
                sent.append(contentsOf: try await fixture.sendRotated(3, label: "bb-a4 \(round)"))
                if try await fixture.crash(at: point) {
                    crashes[point, default: 0] += 1
                }
                try await fixture.settle(sent.suffix(3))
            }
            let outcome = try await fixture.outcome(of: sent)

            // Assert
            #expect(points.allSatisfy { (crashes[$0] ?? 0) > 0 })
            #expect(outcome.missing.isEmpty)
            #expect(outcome.duplicatePlacements.isEmpty)
            #expect(outcome.alertCounts.allSatisfy { $0 == 1 })
        }
    }

    /// C10: 1,000 rounds; in each, with no host running, nio sends a random batch (zero to three messages, a random half
    /// of them in a new Megolm session), the account writes one message to its inbox, and an app host armed at a random
    /// crash point of EI and the send path (`e2ee.afterToDevice(k)`, `e2ee.afterOlmSuccessorBeforeCommit`,
    /// `e2ee.afterShareCommitBeforePut`, `e2ee.afterToDevicePutBeforeRecord`, `e2ee.afterKeyBatchGenerated`,
    /// `e2ee.afterKeyUploadPutBeforeRecord`, `send.afterFreezeBeforePut`, `send.afterPutBeforeRecord`) dies there or
    /// finishes; the next host completes the round. Every nio message is decrypted and placed once (position equals
    /// applied effects), nio decrypts every one of the account's messages exactly once (Olm and Megolm agree with nio,
    /// no event went out without its keys), and no send intent is left live.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(180)))
    func cryptoEffectsAndPositionAtomicAtEveryKillPoint() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let fixture = try await CrashFixture.start(scenario, prefix: "effects")
            let points = [
                "e2ee.afterToDevice(0)", "e2ee.afterOlmSuccessorBeforeCommit", "e2ee.afterShareCommitBeforePut", "e2ee.afterToDevicePutBeforeRecord",
                "e2ee.afterKeyBatchGenerated", "e2ee.afterKeyUploadPutBeforeRecord", "send.afterFreezeBeforePut", "send.afterPutBeforeRecord",
            ]
            var generator = SeededGenerator(seed: 0xC10)
            var sent: [EventId] = []
            var written: [String] = []

            // Act
            for round in 0..<1_000 {
                let count = Int.random(in: 0...3, using: &generator)
                for index in 0..<count {
                    let rotate = Bool.random(using: &generator)
                    sent.append(contentsOf: try await fixture.send(label: "c10 \(round).\(index)", rotating: rotate))
                }
                let body = "c10 account \(round)"
                try await fixture.writeToInbox(body)
                written.append(body)
                _ = try await fixture.crash(at: points[Int.random(in: 0..<points.count, using: &generator)])
                try await fixture.settle(Array(sent.suffix(count)))
                try await fixture.waitUntilPeerDecrypts(body)
            }
            let outcome = try await fixture.outcome(of: sent)
            let decryptedByPeer = fixture.peerBodies(from: fixture.account.user.userID)

            // Assert
            #expect(outcome.missing.isEmpty)
            #expect(outcome.duplicatePlacements.isEmpty)
            #expect(written.allSatisfy { body in decryptedByPeer.filter { $0 == body }.count == 1 })
            #expect(outcome.liveSends.isEmpty)
        }
    }
}

/// An account in an encrypted room with nio, driven through crash-and-restart rounds of app hosts.
private struct CrashFixture {
    /// The scenario.
    let scenario: SystemScenario
    /// The account.
    let account: SystemAccount
    /// nio.
    let bob: NioPeer
    /// The room.
    let room: RoomId
    /// The journal of the shared center.
    let journal: NotificationJournal
    /// The host that reads the store between rounds.
    let reader: SystemHost

    /// An account sharing an encrypted room with a syncing nio, with no host owning it.
    static func start(_ scenario: SystemScenario, prefix: String) async throws -> CrashFixture {
        let first = try await scenario.launch(.app)
        let account = try await scenario.signIn(prefix, through: first)
        try await first.waitForOwning(account.key)
        let bob = try await scenario.peer("bob")
        let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
        _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
        let opening = try await bob.sendText("opening", to: room)
        try await scenario.waitForDecrypted(opening, in: room, account: account, through: first)
        try await first.quit()
        let reader = try await scenario.launch(.agent, arguments: ["--runtime", "held"])
        return CrashFixture(
            scenario: scenario, account: account, bob: bob, room: room, journal: NotificationJournal(file: scenario.center), reader: reader)
    }

    /// nio changes the room's topic (a state part for the next batch).
    func changeTopic(_ round: Int) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.topic/", body: ["topic": .string("round \(round)")]),
            as: bob.account
        ).requiring(status: 200..<300, path: "topic")
    }

    /// nio sends `count` messages, each in a new Megolm session.
    func sendRotated(_ count: Int, label: String) async throws -> [EventId] {
        var sent: [EventId] = []
        for index in 0..<count {
            sent.append(contentsOf: try await send(label: "\(label).\(index)", rotating: true))
        }
        return sent
    }

    /// nio sends one message, first rotating its Megolm session when asked.
    func send(label: String, rotating: Bool) async throws -> [EventId] {
        if rotating {
            _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
        }
        return [try await bob.sendText(label, to: room)]
    }

    /// Writes a message of the account to the inbox through the reader (whose runtime is held, so it owns nothing).
    func writeToInbox(_ body: String) async throws {
        try await reader.submitText(body, to: room, account: account.key)
    }

    /// Starts an app host armed at `point`; true when it died there, false when it finished without reaching it.
    func crash(at point: String) async throws -> Bool {
        let rules = try CrashPoints.parse(point + "=terminate")
        let doomed = try await scenario.launch(.app, crashPoints: rules)
        return try await doomed.waitForCrashPoint(timeout: .seconds(20))
    }

    /// Starts an app host, waits until `events` are decrypted and its pending sends are out, and quits it.
    func settle(_ events: [EventId]) async throws {
        let host = try await scenario.launch(.app)
        try await host.waitForOwning(account.key)
        for event in events {
            try await scenario.waitForDecrypted(event, in: room, account: account, through: host)
        }
        try await eventually("the account's sends are out", timeout: .seconds(60), interval: .milliseconds(100)) {
            !(try await host.liveIntentKinds(of: account.key).contains("sync.sendRoomEvent"))
        }
        try await host.quit()
    }

    /// Waits until nio decrypted the account's message `body`.
    func waitUntilPeerDecrypts(_ body: String) async throws {
        try await eventually("nio decrypts \(body)", timeout: .seconds(60), interval: .milliseconds(100)) {
            peerBodies(from: account.user.userID).contains(body)
        }
    }

    /// The bodies nio decrypted from `user`, duplicates included.
    func peerBodies(from user: UserId) -> [String] {
        bob.peer.events(named: "room_message").compactMap { event in
            guard (try? event.data.decode(String.self, at: "sender")) == user.rawValue, (try? event.data.decode(Bool.self, at: "decrypted")) == true
            else {
                return nil
            }
            return try? event.data.decode(String.self, at: "body")
        }
    }

    /// What the store and the center hold of `sent`, read once every round is done.
    func outcome(of sent: [EventId]) async throws -> CrashOutcome {
        try await reader.command("start")
        try await reader.waitForOwning(account.key)
        let timeline = try await reader.timeline(of: room, account: account.key)
        let missing = sent.filter { event in !timeline.contains { $0.event == event.rawValue && $0.body != nil } }
        let duplicates = sent.filter { event in timeline.filter { $0.event == event.rawValue }.count > 1 }
        var alerts: [Int] = []
        for entry in timeline where sent.contains(where: { $0.rawValue == entry.event }) {
            alerts.append(try journal.alertingAdds(mentioning: entry.body ?? entry.event).count)
        }
        return CrashOutcome(
            missing: missing, duplicatePlacements: duplicates, alertCounts: alerts,
            liveSends: try await reader.liveIntentKinds(of: account.key).filter { $0 == "sync.sendRoomEvent" })
    }
}

/// What the rounds left.
private struct CrashOutcome {
    /// Sent events the store does not hold decrypted.
    let missing: [EventId]
    /// Sent events placed more than once.
    let duplicatePlacements: [EventId]
    /// The alerting adds per placed event.
    let alertCounts: [Int]
    /// Send intents still live.
    let liveSends: [String]
}
