import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// ES-B19 `system.wakeToLiveLargeAccount` (backbone 9.1, ES 1.10; attacks R2-PERFORMANCE-09, R3-PERFORMANCE-05; PLAN
/// W13.1): how fast the agent is live again after a long sleep on a large account. A report suite (owner decision 18,
/// docs/TESTING.md rule 4): its times go into the release report (`ReportRun`) for the owner's sliding-sync decision
/// and never fail a run; only `scripts/test.sh report` runs it (`.reportRun`). What the test does assert is that the
/// run completes, every message is notified and the call is presented; PN-S54 (`LargeCatchUpNotificationSystemTests`)
/// and its replacements gate those properties at a small scale. It replaces the deleted `WakeToLiveSystemTests`
/// (wall-clock waits in the system suite).
@Suite(.serialized, .scratchDirectory, .reportRun)
struct WakeToLiveReportTests {
    /// The agent-role host owns the seeded large account (`LargeAccount`: 3,000 rooms, 200 encrypted rooms of 300
    /// members) and has caught up, on an `OwnedServerProcessRig` (manual clocks, one timeline; the prebuilt database is
    /// a server of the rig's own). The machine goes to sleep: the host hears `willSleep` and its listener holds every
    /// `/sync` answer from then on. While it sleeps 20,000 events arrive in 1,500 rooms: 1,400 encrypted messages nio
    /// sends into 100 encrypted rooms and 18,600 messages the small rooms' members send. The night lasts 48 hours of the
    /// rig's continuous clocks (`sleepMachine`), and the listener answers events' ages and its `Date` from its clock, so
    /// the night's events are as old as after a real night and the host classifies them by age. The rig steps the
    /// host's continuous deadlines through the night, so the host cuts and repeats its held `/sync` at each first-byte
    /// deadline (about 130 times; a real sleeping Mac runs none of them, and the last answer is what the host reads);
    /// stopping the host instead would keep its clocks still and its age reading young. The machine wakes: the host hears
    /// `didWake`, the held answers go, and 30 s of rig time later nio sends one message into each of the 20 direct rooms
    /// and a call invite (60 s lifetime). Reported: the
    /// p95 of the 20 messages' real times from send to notification (budget 30 s), the invite's lifetime left on the
    /// rig's clock when it rang (budget at least 20 s), and the real time the catch-up took. Asserted: all 20 are
    /// notified within 10 minutes of rig time, and the invite is presented as a ring or as a missed call.
    @Test
    func wakeToLiveLargeAccountReport() async throws {
        // Arrange
        let large = try await LargeAccount.prepare(suite: "system")

        // Act
        let run = try await OwnedServerProcessRig.with(variant: large.variant) { rig in
            try await WakeToLive.run(large.manifest, on: rig)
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
    /// How long the machine sleeps (ES-B19's 48 hours), on the rig's continuous clocks.
    static let night = Duration.seconds(172_800)
    /// How much rig time after the wake the measured traffic is sent.
    static let afterWake = Duration.seconds(30)
    /// How much rig time the measured messages may take before the run counts them as never notified.
    static let notificationBound = Duration.seconds(600)
    /// The rig time each observation step moves the clocks by.
    static let observationStep = Duration.seconds(1)
    /// Encrypted rooms of the backlog and messages nio sends into each.
    static let encryptedBacklog = BacklogShare(rooms: 100, perRoom: 14)
    /// Small rooms of the backlog; the first 400 get 14 messages, the other 1,000 get 13 (18,600 in all).
    static let smallBacklogRooms = 1_400
    /// The name of the listener hold that keeps the night's `/sync` answers from the sleeping host.
    static let nightHold = "es-b19-night"

    /// Runs the scenario on `rig`, whose server starts from the large-account template.
    static func run(_ manifest: LargeAccountManifest, on rig: OwnedServerProcessRig) async throws -> WakeToLiveRun {
        let agent = try await rig.launch(.agent)
        try await agent.listener.setServerTime(age: .fromVirtualClock, date: .fromVirtualClock)
        let account = try await rig.signIn(manifest.main, through: agent)
        try await agent.waitForOwning(account.key)
        try await rig.settle()
        try await rig.deliver(
            "m.room.message", ["msgtype": "m.text", "body": "caught up"], to: manifest.directRooms[0], as: manifest.peer, owner: agent)
        let beforeCalls = try await agent.parkedPoll()
        try await LargeAccountPeer.allowCalls(from: manifest.peer, in: manifest.directRooms[0], by: manifest.main, on: rig)
        try await agent.waitForAnswer(to: beforeCalls)
        try await rig.settle()
        let nio = try await LargeAccountPeer.start(manifest.peer, on: rig)
        do {
            let run = try await nightAndWake(manifest, account: account, agent: agent, nio: nio, on: rig)
            await nio.stop()
            return run
        } catch {
            await nio.stop()
            throw error
        }
    }

    /// The night, the wake and the measured traffic after it, with `nio` logged in as the peer.
    private static func nightAndWake(
        _ manifest: LargeAccountManifest, account: SystemAccount, agent: ProcessRigHost, nio: NioPeer, on rig: OwnedServerProcessRig
    ) async throws -> WakeToLiveRun {
        try await agent.command("sleep")
        let nightMark = try await agent.listener.logMark()
        let hold = try await agent.listener.addRule(SystemSync.any, .hold(name: nightHold, until: .release))
        try await rig.settle()
        try await LargeAccountPeer.backlog(manifest, nio: nio, rig: rig)
        try await rig.sleepMachine(for: night)
        let wakeMark = try await agent.listener.logMark()
        try await agent.listener.removeRule(hold)
        try await agent.command("wake")
        let wake = ContinuousClock.now
        let released = try await agent.listener.release(name: nightHold)
        try await rig.advance(by: afterWake)
        let catchUp = wake.duration(to: ContinuousClock.now)
        let pendingAfterWake = try await agent.listener.pending()
        let nightTrace =
            ["released \(released), after the wake's 30 s: in flight \(pendingAfterWake.inFlight), parked \(pendingAfterWake.parked), abandoned \(pendingAfterWake.abandoned)"]
            + (try await agent.listener.log(since: nightMark)).filter { $0.path == SystemSync.path }.map {
                "\($0.index) \($0.progress) \($0.status.map(String.init) ?? "-") \($0.bytesOut) B \($0.faults.joined(separator: ","))"
            }
        let nonce = UUID().uuidString.lowercased()
        let center = CenterRecords(file: rig.center)
        var sent: [String: ContinuousClock.Instant] = [:]
        for (index, room) in manifest.directRooms.prefix(measuredMessages).enumerated() {
            let text = "wake-\(nonce)-\(index)"
            sent[text] = ContinuousClock.now
            _ = try await nio.sendText(text, to: room)
        }
        let inviteSent = await rig.timeline.now
        let invite = try await rig.send(
            "m.call.invite", CallEvents.invite(callID: "wake-\(nonce)", lifetime: Int(callLifetime.components.seconds * 1_000)),
            to: manifest.directRooms[0], as: manifest.peer)
        let observed = try await WakeObservation.watch(
            center, texts: Array(sent.keys), on: rig, listener: agent.listener, since: wakeMark, origin: wake)
        let store = StoreRows(file: rig.root.appending(path: "accounts/\(account.key.rawValue)/store.sqlite", directoryHint: .notDirectory))
        let inviteStates = try store.candidateStates(of: invite)
        let otherAdds = try center.adds().filter { $0.kind != .event }.map { "\($0.request.category) \($0.request.identifier.rawValue)" }
        let latencies = sent.compactMap { text, start in observed.events[text].map { start.duration(to: $0) } }.sorted()
        let call: CallPresentation =
            switch (observed.ring, observed.missedCall) {
            case (.some(let rang), _): .rang(lifetimeLeft: callLifetime - (rang - inviteSent))
            case (.none, true): .missed
            case (.none, false): .neverPresented
            }
        return WakeToLiveRun(
            latencies: latencies, call: call, inviteCandidateStates: inviteStates, otherAdds: otherAdds, catchUp: observed.catchUp,
            catchUpTime: catchUp, nightTrace: nightTrace)
    }
}

extension ServedProcessRig where Server == OwnedRigServer {
    /// Sends an event as `sender` while `owner`'s long poll is parked, and returns once `owner` consumed the answer that
    /// carries it and the rig settled.
    @discardableResult
    fileprivate func deliver(_ type: String, _ content: JSONValue, to room: RoomId, as sender: TestAccount, owner: ProcessRigHost) async throws
        -> EventId
    {
        let poll = try await owner.parkedPoll()
        let event = try await send(type, content, to: room, as: sender)
        try await owner.waitForAnswer(to: poll)
        try await settle()
        return event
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
    /// Starts nio as `peer` against the rig's server and syncs once, so it knows the rooms and can encrypt for their
    /// members.
    static func start(_ peer: TestAccount, on rig: OwnedServerProcessRig) async throws -> NioPeer {
        let soak = HarnessEnvironment.current.peersDirectory.appending(path: "soak", directoryHint: .isDirectory)
        let nio = try await NioPeer.start(account: peer, homeserver: rig.instance.baseURL, extensions: [soak])
        _ = try await nio.syncOnce()
        return nio
    }

    /// Lets `caller` place calls in `room`: the seed's public rooms give `m.call.invite` power level 50, so the room's
    /// creator, `creator`, raises the caller to 50 (a direct chat's members usually hold that much).
    static func allowCalls(from caller: TestAccount, in room: RoomId, by creator: TestAccount, on rig: OwnedServerProcessRig) async throws {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.power_levels/"
        let current = try await rig.instance.request(RawAdminRequest(method: .get, path: path), as: creator)
            .requiring(status: 200..<300, path: "power_levels").document().root
        var members = try current.members().filter { $0.key.rawValue != "users" }.map { JSONObject.Member(key: $0.key, value: try JSONValue(json: $0.value)) }
        var users = try current["users"]?.members().map { JSONObject.Member(key: $0.key, value: try JSONValue(json: $0.value)) } ?? []
        users.append(JSONObject.Member(key: JSONKey(caller.userID.rawValue), value: 50))
        members.append(JSONObject.Member(key: "users", value: .object(JSONObject(members: users))))
        _ = try await rig.instance.request(RawAdminRequest(method: .put, path: path, body: .object(JSONObject(members: members))), as: creator)
            .requiring(status: 200..<300, path: "power_levels")
    }

    /// The 48-hour backlog of ES-B19: 20,000 events in 1,500 rooms, nio's encrypted share first, then the small
    /// rooms' members sending into their rooms, sixteen messages at a time.
    static func backlog(_ manifest: LargeAccountManifest, nio: NioPeer, rig: OwnedServerProcessRig) async throws {
        let encrypted = WakeToLive.encryptedBacklog
        _ = try await nio.peer.send(
            "ext_soak_send",
            [
                "rooms": .array(manifest.encryptedRooms.prefix(encrypted.rooms).map { .string($0.rawValue) }),
                "per_room": .number(JSONNumber(encrypted.perRoom)), "label": "asleep", "width": 8,
            ])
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
                        try await rig.send("m.room.message", ["msgtype": "m.text", "body": .string(send.body)], to: send.room, as: send.sender)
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

/// When the measured notifications showed up in the shared center: read after each settle of the rig, which moves its
/// clocks one `WakeToLive.observationStep` at a time until everything was presented or the bound passed.
struct WakeObservation: Sendable {
    /// When each text's event notification was first seen, in real time.
    let events: [String: ContinuousClock.Instant]
    /// When the ring was first seen, on the rig's clock.
    let ring: Duration?
    /// Whether a missed-call notification was seen instead.
    let missedCall: Bool
    /// The `/sync` traffic after the wake.
    let catchUp: CatchUpTraffic

    /// Settles `rig` and reads `center` until every one of `texts` was notified and the call was presented, moving the
    /// rig's clocks a step between the reads for at most `WakeToLive.notificationBound`; times the `/sync` requests
    /// `listener` logged since `since` (the wake at `origin`) on the same reads.
    static func watch(
        _ center: CenterRecords, texts: [String], on rig: OwnedServerProcessRig, listener: FaultProxy, since: Int, origin: ContinuousClock.Instant
    ) async throws -> WakeObservation {
        let start = await rig.timeline.now
        var events: [String: ContinuousClock.Instant] = [:]
        var ring: Duration?
        var missed = false
        var syncs = SyncTimeline(origin: origin)
        try await rig.settle()
        while true {
            let now = ContinuousClock.now
            let rigNow = await rig.timeline.now
            syncs.observe(try await listener.log(since: since).filter { $0.path == SystemSync.path }, at: now)
            let adds = try center.adds()
            for text in texts where events[text] == nil && adds.contains(where: { $0.kind == .event && $0.text.contains(text) }) {
                events[text] = now
            }
            if ring == nil, adds.contains(where: { $0.kind == .ring }) {
                ring = rigNow
            }
            missed = missed || adds.contains { $0.request.category == .missedCall }
            if events.count == texts.count, ring != nil || missed {
                break
            }
            guard rigNow - start < WakeToLive.notificationBound else {
                break
            }
            try await rig.advance(by: WakeToLive.observationStep)
        }
        return WakeObservation(events: events, ring: ring, missedCall: missed, catchUp: syncs.summary)
    }
}

/// The `/sync` requests after the wake as the listener logged them, sighted on each read of the observation.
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
    /// The real time from the wake to the end of the 30 s of rig time after it, in which the catch-up ran.
    let catchUpTime: Duration
    /// The listener's `/sync` requests from the night's start to the end of the 30 s after the wake, with the holds
    /// the wake released and what was still open then (diagnostics for the report).
    let nightTrace: [String]
}

/// ES-B19's figures in the release report: the 20 messages' times from send to notification against the p95 target
/// of 30 s, and the call invite's lifetime left when it rang, whose target is a lower bound (at least 20 s) the owner
/// reads beside it; the `/sync` traffic after the wake is printed as diagnostics.
enum WakeToLiveReport {
    /// The p95 target of the messages, in nanoseconds.
    static let messageTarget = FigureTarget(.p95, limit: 30_000_000_000)

    /// Records `run`.
    static func record(_ run: WakeToLiveRun) throws {
        if !run.latencies.isEmpty {
            try ReportRun.record(try ReportFigure(scenario: "system.wakeToLiveLargeAccount.messages", durations: run.latencies, target: messageTarget))
        }
        if case .rang(let lifetimeLeft) = run.call {
            try ReportRun.record(try ReportFigure(scenario: "system.wakeToLiveLargeAccount.callLifetimeLeft", durations: [lifetimeLeft]))
        }
        let diagnostics: JSONValue = [
            "notifiedMessages": .number(JSONNumber(run.latencies.count)),
            "call": .string(String(describing: run.call)),
            "inviteCandidateStates": .array(run.inviteCandidateStates.map { .number(JSONNumber($0)) }),
            "otherAdds": .array(run.otherAdds.map { .string($0) }),
            "syncRequestsAfterWake": .number(JSONNumber(run.catchUp.requests)),
            "syncResponseBytesAfterWake": .number(JSONNumber(run.catchUp.responseBytes)),
            "syncServerWait": .string(String(describing: run.catchUp.serverWait)),
            "firstSyncAnswerAfterWake": run.catchUp.firstResponse.map { .string(String(describing: $0)) } ?? .null,
            "catchUpRealTime": .string(String(describing: run.catchUpTime)),
            "nightTrace": .array(run.nightTrace.map { .string($0) }),
        ]
        FileHandle.standardOutput.write(Data(("ES-B19 diagnostics: " + String(decoding: diagnostics.encoded(), as: UTF8.self) + "\n").utf8))
    }
}
