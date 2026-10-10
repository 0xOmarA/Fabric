import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// ES-B19 `system.wakeToLiveLargeAccount` (backbone 9.1, ES 1.10; attacks R2-PERFORMANCE-09, R3-PERFORMANCE-05; PLAN
/// W13.1): how fast the agent is live again after a long sleep on a large account. A reporting row: its times are
/// written to the run's reports and printed for the owner's sliding-sync decision, and never fail the build; what the
/// test does assert is that the run completes, every message is notified and the call is presented.
@Suite(.serialized, .scratchDirectory)
struct WakeToLiveSystemTests {
    /// The agent-role host owns the seeded large account (`LargeAccount`: 3,000 rooms, 200 encrypted rooms of 300
    /// members) and has caught up. The machine goes to sleep (the host hears `willSleep` and is stopped), and while it
    /// sleeps 20,000 events arrive in 1,500 rooms: 1,400 encrypted messages nio sends into 100 encrypted rooms and
    /// 18,600 messages the small rooms' members send. The machine wakes 48 hours later on the host's clocks; 30 s after
    /// the wake nio sends one message into each of the 20 direct rooms and a call invite (60 s lifetime). Reported: the
    /// p95 of the 20 messages' times from send to notification (budget 30 s) and the invite's lifetime left when it rang
    /// (budget at least 20 s). Asserted: all 20 are notified within 10 minutes, and the invite is presented as a ring or
    /// as a missed call.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(180)))
    func wakeToLiveLargeAccount() async throws {
        // Arrange
        let large = try await LargeAccount.prepare(suite: "system")

        // Act
        let run = try await SystemScenario.with(variant: large.variant) { scenario in
            try await WakeToLive.run(large.manifest, in: scenario)
        }
        try WakeToLiveReport.record(run)

        // Assert
        #expect(run.latencies.count == WakeToLive.measuredMessages, "notified: \(run.latencies.count) of \(WakeToLive.measuredMessages)")
        #expect(run.call != .neverPresented, "the call invite was neither rung nor reported missed: \(run.otherAdds), candidate \(run.inviteCandidateStates)")
    }
}

/// The ES-B19 scenario.
enum WakeToLive {
    /// Messages sent 30 s after the wake, one per direct room.
    static let measuredMessages = 20
    /// The call invite's lifetime (ES-B19).
    static let callLifetime = Duration.seconds(60)
    /// How long after the wake the measured traffic is sent.
    static let afterWake = Duration.seconds(30)
    /// How long the measured messages may take before the run counts them as never notified.
    static let notificationBound = Duration.seconds(600)
    /// Encrypted rooms of the backlog and messages nio sends into each.
    static let encryptedBacklog = BacklogShare(rooms: 100, perRoom: 14)
    /// Small rooms of the backlog; the first 400 get 14 messages, the other 1,000 get 13 (18,600 in all).
    static let smallBacklogRooms = 1_400

    /// Runs the scenario in `scenario`, whose server starts from the large-account template.
    static func run(_ manifest: LargeAccountManifest, in scenario: SystemScenario) async throws -> WakeToLiveRun {
        let agent = try await scenario.launch(.agent)
        let account = try await agent.provision(manifest.main, homeserver: scenario.homeserver)
        try await agent.waitForOwning(account.key, timeout: .seconds(600))
        try await LargeAccountPeer.allowCalls(from: manifest.peer, in: manifest.directRooms[0], by: manifest.main, scenario: scenario)
        let ready = try await scenario.sendDirect("m.room.message", ["msgtype": "m.text", "body": "caught up"], to: manifest.directRooms[0], as: manifest.peer)
        try await scenario.waitForPlaced([ready], account: account, through: agent, timeout: .seconds(1_200))
        let nio = try await LargeAccountPeer.start(manifest.peer, in: scenario)
        try await agent.command("sleep")
        try await agent.controller.stop()
        try await LargeAccountPeer.backlog(manifest, nio: nio, scenario: scenario)
        let wakeMark = try await scenario.proxy.log().count
        try await agent.controller.resume()
        try await agent.command("advanceClock", ["milliseconds": .number(JSONNumber(48 * 3_600 * 1_000)), "asleep": true])
        try await agent.command("wake")
        let wake = ContinuousClock.now
        try await Task.sleep(until: wake + afterWake, clock: .continuous)
        let nonce = UUID().uuidString.lowercased()
        let center = CenterRecords(file: scenario.center)
        var sent: [String: ContinuousClock.Instant] = [:]
        for (index, room) in manifest.directRooms.prefix(measuredMessages).enumerated() {
            let text = "wake-\(nonce)-\(index)"
            sent[text] = ContinuousClock.now
            _ = try await nio.sendText(text, to: room)
        }
        let inviteSent = ContinuousClock.now
        let invite = try await scenario.sendDirect(
            "m.call.invite", CallEvents.invite(callID: "wake-\(nonce)", lifetime: Int(callLifetime.components.seconds * 1_000)),
            to: manifest.directRooms[0], as: manifest.peer)
        let observed = try await WakeObservation.watch(
            center, texts: Array(sent.keys), bound: notificationBound, proxy: scenario.proxy, since: wakeMark, origin: wake)
        let inviteStates = try StoreRows(account, in: scenario).candidateStates(of: invite)
        let otherAdds = try center.adds().filter { $0.kind != .event }.map { "\($0.request.category) \($0.request.identifier.rawValue)" }
        let latencies = sent.compactMap { text, start in observed.events[text].map { start.duration(to: $0) } }.sorted()
        let call: CallPresentation =
            switch (observed.ring, observed.missedCall) {
            case (.some(let rang), _): .rang(lifetimeLeft: callLifetime - inviteSent.duration(to: rang))
            case (.none, true): .missed
            case (.none, false): .neverPresented
            }
        return WakeToLiveRun(
            latencies: latencies, call: call, inviteCandidateStates: inviteStates, otherAdds: otherAdds, catchUp: observed.catchUp)
    }
}

/// How many rooms of one kind a backlog covers and how many messages each gets.
struct BacklogShare: Sendable {
    /// Rooms.
    let rooms: Int
    /// Messages per room.
    let perRoom: Int
}

/// nio logged in as the large account's counterpart, with the soak's bulk-send command.
enum LargeAccountPeer {
    /// Starts nio as `peer` against the server and syncs once, so it knows the rooms and can encrypt for their members.
    static func start(_ peer: TestAccount, in scenario: SystemScenario) async throws -> NioPeer {
        let soak = HarnessEnvironment.current.peersDirectory.appending(path: "soak", directoryHint: .isDirectory)
        let nio = try await NioPeer.start(account: peer, homeserver: scenario.instance.baseURL, extensions: [soak])
        _ = try await nio.syncOnce()
        return nio
    }

    /// Lets `caller` place calls in `room`: the seed's public rooms give `m.call.invite` power level 50, so the room's
    /// creator, `creator`, raises the caller to 50 (a direct chat's members usually hold that much).
    static func allowCalls(from caller: TestAccount, in room: RoomId, by creator: TestAccount, scenario: SystemScenario) async throws {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.power_levels/"
        let current = try await scenario.instance.request(RawAdminRequest(method: .get, path: path), as: creator)
            .requiring(status: 200..<300, path: "power_levels").document().root
        var members = try current.members().filter { $0.key.rawValue != "users" }.map { JSONObject.Member(key: $0.key, value: try JSONValue(json: $0.value)) }
        var users = try current["users"]?.members().map { JSONObject.Member(key: $0.key, value: try JSONValue(json: $0.value)) } ?? []
        users.append(JSONObject.Member(key: JSONKey(caller.userID.rawValue), value: 50))
        members.append(JSONObject.Member(key: "users", value: .object(JSONObject(members: users))))
        _ = try await scenario.instance.request(RawAdminRequest(method: .put, path: path, body: .object(JSONObject(members: members))), as: creator)
            .requiring(status: 200..<300, path: "power_levels")
    }

    /// The 48-hour backlog of ES-B19: 20,000 events in 1,500 rooms, nio's encrypted share first, then the small
    /// rooms' members sending into their rooms, sixteen messages at a time.
    static func backlog(_ manifest: LargeAccountManifest, nio: NioPeer, scenario: SystemScenario) async throws {
        let encrypted = WakeToLive.encryptedBacklog
        _ = try await nio.peer.send(
            "ext_soak_send",
            [
                "rooms": .array(manifest.encryptedRooms.prefix(encrypted.rooms).map { .string($0.rawValue) }),
                "per_room": .number(JSONNumber(encrypted.perRoom)), "label": "asleep", "width": 8,
            ], timeout: .seconds(1_800))
        var sends: [SmallRoomSend] = []
        for index in 0..<WakeToLive.smallBacklogRooms {
            let count = index < 400 ? 14 : 13
            let members = manifest.smallRoomMembers[index]
            for message in 0..<count {
                sends.append(SmallRoomSend(room: manifest.smallRooms[index], sender: members[message % members.count], body: "asleep \(index) \(message)"))
            }
        }
        var next = 0
        while next < sends.count {
            let slice = sends[next..<min(next + 16, sends.count)]
            try await withThrowingTaskGroup(of: EventId.self) { group in
                for send in slice {
                    group.addTask {
                        try await scenario.sendDirect("m.room.message", ["msgtype": "m.text", "body": .string(send.body)], to: send.room, as: send.sender)
                    }
                }
                try await group.waitForAll()
            }
            next += slice.count
        }
    }
}

/// One message of the small rooms' backlog.
struct SmallRoomSend: Sendable {
    /// The room.
    let room: RoomId
    /// The member who sends it.
    let sender: TestAccount
    /// Its body.
    let body: String
}

/// When the measured notifications showed up in the shared center, polled every 100 ms.
struct WakeObservation: Sendable {
    /// When each text's event notification was first seen.
    let events: [String: ContinuousClock.Instant]
    /// When the ring was first seen.
    let ring: ContinuousClock.Instant?
    /// Whether a missed-call notification was seen instead.
    let missedCall: Bool
    /// The `/sync` traffic after the wake.
    let catchUp: CatchUpTraffic

    /// Polls `center` until every one of `texts` was notified and the call was presented, or `bound` passed, timing
    /// the `/sync` requests the proxy logged since `since` (the wake at `origin`) on the same polls.
    static func watch(
        _ center: CenterRecords, texts: [String], bound: Duration, proxy: FaultProxy, since: Int, origin: ContinuousClock.Instant
    ) async throws -> WakeObservation {
        let deadline = ContinuousClock.now + bound
        var events: [String: ContinuousClock.Instant] = [:]
        var ring: ContinuousClock.Instant?
        var missed = false
        var syncs = SyncTimeline(origin: origin)
        while ContinuousClock.now < deadline {
            let now = ContinuousClock.now
            syncs.observe(try await proxy.log(since: since).filter { $0.path == SystemSync.path }, at: now)
            let adds = try center.adds()
            for text in texts where events[text] == nil && adds.contains(where: { $0.kind == .event && $0.text.contains(text) }) {
                events[text] = now
            }
            if ring == nil, adds.contains(where: { $0.kind == .ring }) {
                ring = now
            }
            missed = missed || adds.contains { $0.request.category == .missedCall }
            if events.count == texts.count, ring != nil || missed {
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return WakeObservation(events: events, ring: ring, missedCall: missed, catchUp: syncs.summary)
    }
}

/// The `/sync` requests after the wake as the proxy logged them, sighted on each poll (100 ms apart at most).
struct SyncTimeline: Sendable {
    /// The wake.
    let origin: ContinuousClock.Instant
    /// When each request was first seen, by log index.
    private var started: [Int: ContinuousClock.Instant] = [:]
    /// When each request was first seen finished, by log index.
    private var finished: [Int: ContinuousClock.Instant] = [:]
    /// Response bytes by log index.
    private var bytes: [Int: Int] = [:]

    /// A timeline from the wake at `origin`.
    init(origin: ContinuousClock.Instant) {
        self.origin = origin
    }

    /// Notes `entries`, read at `now`.
    mutating func observe(_ entries: [ProxyLogEntry], at now: ContinuousClock.Instant) {
        for entry in entries {
            if started[entry.index] == nil {
                started[entry.index] = now
            }
            if entry.progress == .finished, finished[entry.index] == nil {
                finished[entry.index] = now
            }
            bytes[entry.index] = entry.bytesOut
        }
    }

    /// The requests' count, bytes, time waiting on the server, and when the first response after the wake finished.
    var summary: CatchUpTraffic {
        let waits = started.compactMap { index, start in finished[index].map { end in start.duration(to: end) } }
        let firstFinished = finished.values.min().map { origin.duration(to: $0) }
        return CatchUpTraffic(
            requests: started.count, responseBytes: bytes.values.reduce(0, +), serverWait: waits.reduce(.zero, +), firstResponse: firstFinished)
    }
}

/// What the agent fetched after the wake (ES-B19's diagnostics: server compute and transfer against client work).
struct CatchUpTraffic: Sendable {
    /// `/sync` requests sighted after the wake.
    let requests: Int
    /// Their response bytes.
    let responseBytes: Int
    /// The summed time between each request's first sighting and its last byte.
    let serverWait: Duration
    /// From the wake to the first `/sync` answer that finished, when one did.
    let firstResponse: Duration?
}

/// How the call invite was presented.
enum CallPresentation: Sendable, Equatable {
    /// It rang with this much of its lifetime left.
    case rang(lifetimeLeft: Duration)
    /// Its lifetime had passed: a missed call.
    case missed
    /// Neither.
    case neverPresented
}

/// What ES-B19 measured.
struct WakeToLiveRun: Sendable {
    /// The notified messages' times from send to notification, shortest first.
    let latencies: [Duration]
    /// How the invite was presented.
    let call: CallPresentation
    /// The ledger's candidate states of the invite at the end (diagnostics for the report).
    let inviteCandidateStates: [Int64]
    /// The center's adds that are not event notifications (diagnostics for the report).
    let otherAdds: [String]
    /// The `/sync` traffic after the wake (diagnostics for the report).
    let catchUp: CatchUpTraffic

    /// The nearest-rank p95 of `latencies`, `nil` when none was notified.
    var p95: Duration? {
        guard !latencies.isEmpty else {
            return nil
        }
        let rank = Int((Double(latencies.count) * 0.95).rounded(.up))
        return latencies[max(rank, 1) - 1]
    }
}

/// ES-B19's report: printed and written as `system.wakeToLiveLargeAccount.json` in the run's `reports` folder, with
/// each budget's verdict, for the owner (backbone 9.1: a miss is reported, never fails the build).
enum WakeToLiveReport {
    /// Records `run`.
    static func record(_ run: WakeToLiveRun) throws {
        let p95 = run.p95.map(milliseconds)
        let left: Int64? =
            switch run.call {
            case .rang(let lifetimeLeft): milliseconds(lifetimeLeft)
            case .missed, .neverPresented: nil
            }
        let messagesMet = p95.map { $0 <= 30_000 } ?? false
        let callMet = left.map { $0 >= 20_000 } ?? false
        let report: JSONValue = [
            "scenario": "system.wakeToLiveLargeAccount", "gateClass": "reporting",
            "notifiedMessages": .number(JSONNumber(run.latencies.count)),
            "messageP95Milliseconds": p95.map { .number(JSONNumber($0)) } ?? .null, "messageBudgetMilliseconds": 30_000,
            "messageBudgetMet": .bool(messagesMet),
            "callLifetimeLeftMilliseconds": left.map { .number(JSONNumber($0)) } ?? .null, "callBudgetMilliseconds": 20_000,
            "callBudgetMet": .bool(callMet),
            "inviteCandidateStates": .array(run.inviteCandidateStates.map { .number(JSONNumber($0)) }),
            "otherAdds": .array(run.otherAdds.map { .string($0) }),
            "syncRequestsAfterWake": .number(JSONNumber(run.catchUp.requests)),
            "syncResponseBytesAfterWake": .number(JSONNumber(run.catchUp.responseBytes)),
            "syncServerWaitMilliseconds": .number(JSONNumber(milliseconds(run.catchUp.serverWait))),
            "firstSyncAnswerAfterWakeMilliseconds": run.catchUp.firstResponse.map { .number(JSONNumber(milliseconds($0))) } ?? .null,
        ]
        let folder = try HarnessEnvironment.current.runDirectory().appending(path: "reports", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(report.encoded()).write(to: folder.appending(path: "system.wakeToLiveLargeAccount.json", directoryHint: .notDirectory))
        print("ES-B19 (reporting): \(String(decoding: report.encoded(), as: UTF8.self))")
    }

    /// `duration` in whole milliseconds.
    static func milliseconds(_ duration: Duration) -> Int64 {
        duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000
    }
}
