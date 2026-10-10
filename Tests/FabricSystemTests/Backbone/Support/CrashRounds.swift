import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import Foundation

/// The kill-and-restart rounds of BB-A4's system variant and of C10 (backbone 2.2, 2.4, 11; EI 1.2 E2, 1.16), shared by
/// the system suite, which runs a few rounds at every point, and the long suite, which runs the 1,200- and 1,000-round
/// soaks of the same rounds (CR-W10-8).
///
/// ```swift
/// let fixture = try await CrashFixture.start(scenario, prefix: "atomic", rotation: .roomDefault)
/// let run = try await fixture.syncBatchRounds(perPoint: 2)
/// ```
struct CrashFixture {
    /// BB-A4's points: every step of applying one `/sync` batch.
    static let syncBatchPoints = [
        "sync.afterParse", "e2ee.afterToDevice(1)", "sync.afterSegment", "sync.afterStatePart", "sync.beforeCommit", "sync.afterCommitBeforePublish",
    ]
    /// C10's points: EI's ingest, Olm, key-share and key-upload steps and the send path.
    static let effectsPoints = [
        inboundKeyPoint, "e2ee.afterOlmSuccessorBeforeCommit", "e2ee.afterShareCommitBeforePut", "e2ee.afterToDevicePutBeforeRecord",
        "e2ee.afterKeyBatchGenerated", "e2ee.afterKeyUploadPutBeforeRecord", "send.afterFreezeBeforePut", "send.afterPutBeforeRecord",
    ]
    /// The point reached only when the batch carries a to-device message: a round there has nio send at least one
    /// message in a new Megolm session, whose room key comes to-device.
    static let inboundKeyPoint = "e2ee.afterToDevice(0)"
    /// The points reached only when a key upload runs: a round there first claims enough of the account's one-time keys
    /// that the next `/sync` reports fewer than EI 1.13's 25.
    static let keyUploadPoints: Set<String> = ["e2ee.afterKeyBatchGenerated", "e2ee.afterKeyUploadPutBeforeRecord"]
    /// The intent kinds whose live rows mean a host has not finished a round: the account's room send, the to-device
    /// requests carrying its key shares, and a key upload.
    static let roundKinds: Set<String> = ["sync.sendRoomEvent", "e2ee.sendToDevice", "e2ee.uploadKeys"]
    /// The kinds that send something of the account; one left live after the rounds is a lost send.
    static let sendKinds: Set<String> = ["sync.sendRoomEvent", "e2ee.sendToDevice"]

    /// The scenario.
    let scenario: SystemScenario
    /// The account.
    let account: SystemAccount
    /// nio.
    let bob: NioPeer
    /// The room nio writes in, whose messages the account is notified of.
    let room: RoomId
    /// The room the account writes in: `room` itself when the account writes nothing, a second room otherwise, since
    /// the account's own message reads its room up to it (PN 1.8.3 withdraws what it covers), which would withdraw
    /// nio's messages of the round before or after the reconciler added them.
    let ownRoom: RoomId
    /// The journal of the shared center.
    let journal: NotificationJournal
    /// The host that reads the store between rounds.
    let reader: SystemHost

    /// An account sharing an encrypted room with a syncing nio (and, when the account writes, a second encrypted room
    /// whose outbound Megolm session rotates as `rotation` says), with no host owning it.
    static func start(_ scenario: SystemScenario, prefix: String, rotation: OutboundRotation) async throws -> CrashFixture {
        let first = try await scenario.launch(.app)
        let account = try await scenario.signIn(prefix, through: first)
        try await first.waitForOwning(account.key)
        let bob = try await scenario.peer("bob")
        let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
        let ownRoom: RoomId
        switch rotation {
        case .roomDefault:
            ownRoom = room
        case .everyMessage:
            ownRoom = try await scenario.rotatingRoom(account, with: bob)
        }
        _ = try await bob.peer.send("start_sync", ["timeout_ms": 1_000])
        let opening = try await bob.sendText("opening", to: room)
        try await scenario.waitForDecrypted(opening, in: room, account: account, through: first)
        try await first.quit()
        let reader = try await scenario.launch(.agent, arguments: ["--runtime", "held"])
        return CrashFixture(
            scenario: scenario, account: account, bob: bob, room: room, ownRoom: ownRoom, journal: NotificationJournal(file: scenario.center),
            reader: reader)
    }

    /// BB-A4: `perPoint` rounds at each of `syncBatchPoints`, in turn. In each round, with no host running, nio changes
    /// the room's topic and sends three messages, each in a new Megolm session (and, in the state-part rounds, the
    /// account joins a new room whose state in the batch the proxy extends with 2,500 synthetic members, so it is
    /// applied in state parts of at most 2,000 events); an app host armed at the round's point applies the batch and
    /// dies there, and the next app host applies it again.
    func syncBatchRounds(perPoint: Int) async throws -> CrashRun {
        let points = Self.syncBatchPoints
        var crashes: [String: Int] = [:]
        var sent: [EventId] = []
        for round in 0..<(perPoint * points.count) {
            let point = points[round % points.count]
            try await changeTopic(round)
            if point == "sync.afterStatePart" {
                try await joinInflatedRoom(round, members: 2_500)
            }
            sent.append(contentsOf: try await sendRotated(3, label: "bb-a4 \(round)"))
            let round3 = Array(sent.suffix(3))
            if try await crash(at: point, done: { host in await holdsDecrypted(round3, through: host) }) {
                crashes[point, default: 0] += 1
            }
            try await settle(sent.suffix(3))
        }
        return CrashRun(crashes: crashes, outcome: try await outcome(of: sent), written: [], decryptedByPeer: [])
    }

    /// C10: `rounds` rounds. In each, with no host running, nio sends a random batch (zero to three messages, a random
    /// half of them in a new Megolm session; at least one in a new session when the round's point is the to-device
    /// ingest), a round at a key-upload point drains the account's one-time keys, the account writes one message to its
    /// inbox for `ownRoom`, and an app host armed at the round's point (`choice` picks it) dies there or finishes; the next host
    /// completes the round and nio decrypts the account's message.
    func effectsRounds(_ rounds: Int, choosing choice: PointChoice, seed: UInt64) async throws -> CrashRun {
        let points = Self.effectsPoints
        var generator = SeededGenerator(seed: seed)
        var crashes: [String: Int] = [:]
        var sent: [EventId] = []
        var written: [String] = []
        for round in 0..<rounds {
            let point: String
            switch choice {
            case .cycling: point = points[round % points.count]
            case .seeded: point = points[Int.random(in: 0..<points.count, using: &generator)]
            }
            let drawn = Int.random(in: 0...3, using: &generator)
            let count = point == Self.inboundKeyPoint ? max(drawn, 1) : drawn
            for index in 0..<count {
                let rotate = Bool.random(using: &generator)
                sent.append(contentsOf: try await send(label: "c10 \(round).\(index)", rotating: rotate || (index == 0 && point == Self.inboundKeyPoint)))
            }
            if Self.keyUploadPoints.contains(point) {
                try await claimOneTimeKeys(KeyUploadTrigger.claims)
            }
            let body = "c10 account \(round)"
            try await writeToInbox(body)
            written.append(body)
            if try await crash(at: point, done: { _ in peerBodies(from: account.user.userID).contains(body) }) {
                crashes[point, default: 0] += 1
            }
            try await settle(Array(sent.suffix(count)))
            try await waitUntilPeerDecrypts(body)
        }
        return CrashRun(
            crashes: crashes, outcome: try await outcome(of: sent), written: written, decryptedByPeer: peerBodies(from: account.user.userID))
    }

    /// nio changes the room's topic (a state part for the next batch).
    private func changeTopic(_ round: Int) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.topic/", body: ["topic": .string("round \(round)")]),
            as: bob.account
        ).requiring(status: 200..<300, path: "topic")
    }

    /// nio creates a room with the account invited and sends 25 messages, the account joins it (so the join's timeline
    /// is limited to 20 events and the room's state comes in a `state` section, or `state_after` when the request asks
    /// for it), and the proxy adds `members` synthetic member events to that section in the next `/sync` continuation.
    private func joinInflatedRoom(_ round: Int, members: Int) async throws {
        let joined = try await bob.createRoom(name: "state parts \(round)", invite: [account.user.userID])
        for index in 0..<25 {
            try await bob.sendText("history \(round).\(index)", to: joined)
        }
        try await scenario.join(joined, as: account)
        let values: [JSONValue] = (0..<members).map { index in
            let user = JSONValue.string("@state-part-\(index):fabric.test")
            return [
                "type": "m.room.member", "state_key": user, "sender": user, "content": ["membership": "join"],
                "event_id": .string("$state-part-\(round)-\(index)"), "origin_server_ts": 1_700_000_000_000,
            ]
        }
        let rewrites: [JSONRewrite] = ["state", "state_after"].map { section in
            .append(path: "rooms/join/\(joined.rawValue)/\(section)/events", values: values)
        }
        try await scenario.proxy.addRule(SystemSync.continuation, .rewrite(rewrites), times: 1)
    }

    /// nio sends `count` messages, each in a new Megolm session.
    private func sendRotated(_ count: Int, label: String) async throws -> [EventId] {
        var sent: [EventId] = []
        for index in 0..<count {
            sent.append(contentsOf: try await send(label: "\(label).\(index)", rotating: true))
        }
        return sent
    }

    /// nio sends one message, first rotating its Megolm session when asked.
    private func send(label: String, rotating: Bool) async throws -> [EventId] {
        if rotating {
            _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
        }
        return [try await bob.sendText(label, to: room)]
    }

    /// nio claims `count` one-time keys of the account's device at the server, one per request (a claim hands out the
    /// fallback key once none is left), so the next `/sync` of the account reports a count below the low watermark.
    private func claimOneTimeKeys(_ count: Int) async throws {
        let body: JSONValue = ["one_time_keys": [JSONKey(account.user.userID.rawValue): [JSONKey(account.user.deviceID.rawValue): "signed_curve25519"]]]
        for _ in 0..<count {
            _ = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/claim", body: body), as: bob.account)
                .requiring(status: 200..<300, path: "keys/claim")
        }
    }

    /// Writes a message of the account in `ownRoom` to the inbox through the reader (whose runtime is held, so it owns
    /// nothing).
    private func writeToInbox(_ body: String) async throws {
        try await reader.submitText(body, to: ownRoom, account: account.key)
    }

    /// Starts an app host armed at `point`; true when it died there, false when it owned the account, committed a batch,
    /// finished every round intent and `done` holds, without reaching the point (it is then quit).
    private func crash(at point: String, done: @escaping @Sendable (SystemHost) async -> Bool) async throws -> Bool {
        let before = try await reader.syncToken(of: account.key)
        let rules = try CrashPoints.parse(point + "=terminate")
        let doomed = try await scenario.launch(.app, crashPoints: rules)
        let deadline = ContinuousClock.now + .seconds(60)
        while ContinuousClock.now < deadline {
            if doomed.hasExited {
                return try await doomed.waitForCrashPoint(timeout: .seconds(5))
            }
            if try await isSettled(doomed, after: before), await done(doomed) {
                try await doomed.quit()
                return false
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return try await doomed.waitForCrashPoint(timeout: .seconds(1))
    }

    /// Whether `host` owns the account, shows a committed catch-up, has stored a position other than `before` (so it
    /// committed a batch of its own, whose one-time key count starts any key upload in the same transaction), and has
    /// no live round intent.
    private func isSettled(_ host: SystemHost, after before: String?) async throws -> Bool {
        guard host.ownership(of: account.key).last?.state == "owning", host.channel.events(named: "health").contains(where: { event in
            (try? event.data.decode(String.self, at: "health")) == "healthy"
        }) else {
            return false
        }
        guard let token = try? await host.syncToken(of: account.key), token != before else {
            return false
        }
        guard let live = try? await host.liveIntentKinds(of: account.key) else {
            return false
        }
        return Self.roundKinds.isDisjoint(with: live)
    }

    /// Whether the store, read through `host`, holds every one of `events` decrypted.
    private func holdsDecrypted(_ events: [EventId], through host: SystemHost) async -> Bool {
        await scenario.holdsDecrypted(events, in: room, account: account, through: host)
    }

    /// Starts an app host, waits until `events` are decrypted and its round intents are done, and quits it.
    private func settle(_ events: [EventId]) async throws {
        let host = try await scenario.launch(.app)
        try await host.waitForOwning(account.key)
        for event in events {
            try await scenario.waitForDecrypted(event, in: room, account: account, through: host)
        }
        try await eventually("the account's round intents are done", timeout: .seconds(60), interval: .milliseconds(100)) {
            Self.roundKinds.isDisjoint(with: try await host.liveIntentKinds(of: account.key))
        }
        try await host.quit()
    }

    /// Waits until nio decrypted the account's message `body`.
    private func waitUntilPeerDecrypts(_ body: String) async throws {
        try await eventually("nio decrypts \(body)", timeout: .seconds(60), interval: .milliseconds(100)) {
            peerBodies(from: account.user.userID).contains(body)
        }
    }

    /// The bodies nio decrypted from `user`, duplicates included.
    private func peerBodies(from user: UserId) -> [String] {
        bob.peer.events(named: "room_message").compactMap { event in
            guard (try? event.data.decode(String.self, at: "sender")) == user.rawValue, (try? event.data.decode(Bool.self, at: "decrypted")) == true
            else {
                return nil
            }
            return try? event.data.decode(String.self, at: "body")
        }
    }

    /// What the store and the center hold of `sent`, read once every round is done.
    private func outcome(of sent: [EventId]) async throws -> CrashOutcome {
        try await reader.command("start")
        try await reader.waitForOwning(account.key)
        let timeline = try await reader.timeline(of: room, account: account.key)
        let missing = sent.filter { event in !timeline.contains { $0.event == event.rawValue && $0.body != nil } }
        let duplicates = sent.filter { event in timeline.filter { $0.event == event.rawValue }.count > 1 }
        var alerts: [Int] = []
        var presentations: [Int] = []
        let adds = try journal.adds()
        for entry in timeline where sent.contains(where: { $0.rawValue == entry.event }) {
            let body = entry.body ?? entry.event
            let matching = adds.filter { $0.content.body.contains(body) }
            alerts.append(matching.filter(NotificationJournal.alerts).count)
            presentations.append(matching.count)
        }
        let shares = try await reader.probe("keyShares", account: account.key).member("states").elements().map { try $0.decode(Int64.self) }
        return CrashOutcome(
            missing: missing, duplicatePlacements: duplicates, alertCounts: alerts, presentations: presentations,
            liveSends: try await reader.liveIntentKinds(of: account.key).filter(Self.sendKinds.contains),
            openShares: shares.filter { !KeyShareCode.settled.contains($0) })
    }
}

/// Where the account writes and how its outbound Megolm session rotates there.
enum OutboundRotation {
    /// The account writes nothing (BB-A4): one room with the spec's rotation defaults.
    case roomDefault
    /// The account writes in a second room stating `rotation_period_msgs` 1: every message of the account starts a new
    /// session and shares it with nio over Olm, so every round reaches the share and to-device points.
    case everyMessage
}

/// How a C10 round picks its kill point.
enum PointChoice {
    /// Every point in turn, so a few rounds reach each.
    case cycling
    /// A point drawn from the round's seeded generator.
    case seeded
}

/// The one-time key claims that start a key upload.
enum KeyUploadTrigger {
    /// The owner keeps 50 keys published and uploads below 25 (EI 1.13), so 26 claims leave at most 24.
    static let claims = 26
}

/// `key_share.state` codes (EI's `ShareState`).
enum KeyShareCode {
    /// `sent` (3) and `withheld` (4): nothing more is owed for the row. `pending` (1), `encrypted` (2) and
    /// `withheldRetrying` (5) still need a to-device request; one left after every round is done is an orphan share.
    static let settled: Set<Int64> = [3, 4]
}

/// What the rounds did and left.
struct CrashRun {
    /// The rounds that died at each point.
    let crashes: [String: Int]
    /// What the store and the center hold.
    let outcome: CrashOutcome
    /// The account's messages, in order.
    let written: [String]
    /// The account's messages nio decrypted, duplicates included.
    let decryptedByPeer: [String]

    /// Whether every point of `points` killed a host at least once.
    func diedAtEvery(_ points: [String]) -> Bool {
        points.allSatisfy { (crashes[$0] ?? 0) > 0 }
    }

    /// Whether nio decrypted each of the account's messages exactly once.
    var peerDecryptedEachOnce: Bool {
        written.allSatisfy { body in decryptedByPeer.filter { $0 == body }.count == 1 }
    }
}

/// What the rounds left.
struct CrashOutcome {
    /// Sent events the store does not hold decrypted.
    let missing: [EventId]
    /// Sent events placed more than once.
    let duplicatePlacements: [EventId]
    /// The alerting adds per placed event.
    let alertCounts: [Int]
    /// The adds of any kind per placed event.
    let presentations: [Int]
    /// Send intents still live.
    let liveSends: [String]
    /// The states of `key_share` rows still owing a to-device request.
    let openShares: [Int64]
}

extension SystemScenario {
    /// A room `peer` created at the server, encrypted with `rotation_period_msgs` 1, with `account` invited and joined,
    /// once `account`'s device keys are published, and synced by the peer so it knows the room and the device.
    func rotatingRoom(_ account: SystemAccount, with peer: NioPeer) async throws -> RoomId {
        try await waitForDeviceKeys(of: account)
        let created = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom",
                body: [
                    "name": "Rotating", "invite": [.string(account.user.userID.rawValue)],
                    "initial_state": [
                        ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2", "rotation_period_msgs": 1]]
                    ],
                ]),
            as: peer.account
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try created.document().root.decode(RoomId.self, at: "room_id")
        try await join(room, as: account)
        _ = try await peer.syncOnce()
        return room
    }
}
