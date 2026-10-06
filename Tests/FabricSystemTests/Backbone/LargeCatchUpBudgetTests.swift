import FabricCore
import FabricJSON
import FabricNotify
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A large catch-up applied by the agent role in bounded segments and state parts (backbone 2.1, 9.1; DC 6.3, 6.4; EI
/// 1.14; C18, C20, C25, C53, C76; attacks R1-P1, R1-P2, R1-P3). It asserts the 200 ms transaction budget and the agent's
/// 40 MB footprint, so it is a Budget suite: `scripts/test.sh bench` runs it alone from a release build.
@Suite(.serialized, .scratchDirectory)
struct LargeCatchUpBudgetTests {
    /// BB-A22 (moved here from W6.1: it needs the agent role, the watchdog, the ledger and the poster). While no host
    /// runs, 1,500 rooms get 20 messages each, nio sends 3,000 messages each in a new Megolm session (3,000 room keys
    /// waiting as to-device messages), a second device of the user joins a room (with 25 messages of history, so the
    /// join's timeline is limited and its state comes in a section of its own) whose join the proxy inflates to 40,000
    /// synthetic members (a weaker oracle for the server, exact for Fabric's bounds), and the user mutes one of the
    /// rooms (a push-rule change in the same batch). The first agent is killed after segment 2 and the second after its
    /// first state part, and the stored position is the one from before the catch-up after each kill; the third applies
    /// everything. Every `store.transaction` signpost of the agents is under 200 ms and the third agent's footprint
    /// stays under 40 MB; the muted room's messages are never presented while other rooms' are; the newest messages of
    /// nio's room decrypt; no message is placed twice; the joined room holds its 40,000 members. Not covered here: the
    /// body reordered so `rooms` precedes `to_device` (the fault proxy rewrites values, not key order), the bootstrap
    /// chunk inflated to five 5,000-member rooms (the agent role never bootstraps), and the app launch during the join
    /// (the conditional handover budget is BB-A33's, `HandoverBudgetTests`).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(90)))
    func largeCatchUpIsAppliedInBoundedSegmentsAndResumesAfterKill() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let creator = try await scenario.instance.registerUser(prefix: "creator")
            let user = try await scenario.instance.registerUser(prefix: "catchup")
            let rooms = try await CatchUpRooms.create(1_500, scenario: scenario, creator: creator, user: user)
            let first = try await scenario.launch(.agent)
            let account = try await first.provision(user, homeserver: scenario.homeserver)
            try await first.waitForOwning(account.key)
            try await eventually("the skeleton is applied", timeout: .seconds(600), interval: .seconds(1)) {
                (try? await first.syncToken(of: account.key)) != nil
            }
            let bob = try await scenario.peer("bob")
            let encrypted = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let opening = try await bob.sendText("opening", to: encrypted)
            try await scenario.waitForDecrypted(opening, in: encrypted, account: account, through: first)
            let joinRoom = try await scenario.createRoom(named: "inflated join", by: creator, inviting: user)
            try await CatchUpRooms.send(25, to: [joinRoom], scenario: scenario, creator: creator)
            try await first.quit()
            try await CatchUpRooms.send(20, to: rooms, scenario: scenario, creator: creator)
            var keyed: [EventId] = []
            for index in 0..<3_000 {
                _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(encrypted.rawValue)])
                keyed.append(try await bob.sendText("keyed \(index)", to: encrypted))
            }
            let second = try await scenario.logIn(again: user)
            try await scenario.join(joinRoom, user: second)
            try await scenario.mute(rooms[0], as: second)
            let reader = try await scenario.launch(.app, arguments: ["--runtime", "held"])
            let before = try await reader.syncToken(of: account.key)
            try await reader.quit()
            let signposts = try await SignpostCapture.start(folder: scenario.folder)

            // Act
            try await CatchUpRooms.inflateJoin(joinRoom, members: 40_000, scenario: scenario)
            let segmentKill = try await scenario.launch(.agent, crashPoints: [CrashPointRule(name: "sync.afterSegment", index: .exactly(2), action: .terminate)])
            let killedAfterSegment = try await segmentKill.waitForCrashPoint(timeout: .seconds(600))
            let afterSegmentKill = try await CatchUpRooms.storedToken(of: account, scenario: scenario)
            try await CatchUpRooms.inflateJoin(joinRoom, members: 40_000, scenario: scenario)
            let partKill = try await scenario.launch(.agent, crashPoints: [CrashPointRule(name: "sync.afterStatePart", index: .exactly(1), action: .terminate)])
            let killedAfterPart = try await partKill.waitForCrashPoint(timeout: .seconds(600))
            let afterPartKill = try await CatchUpRooms.storedToken(of: account, scenario: scenario)
            try await CatchUpRooms.inflateJoin(joinRoom, members: 40_000, scenario: scenario)
            let last = try await scenario.launch(.agent)
            let sampler = FootprintSampler()
            let sampling = RunFlag()
            let footprint = Task { try await sampler.sample(last.pid, every: .milliseconds(500), while: sampling) }
            try await last.waitForOwning(account.key)
            try await eventually("the catch-up is applied", timeout: .seconds(1_800), interval: .seconds(2)) {
                guard let state = try? await last.probe("room", account: account.key, room: joinRoom),
                    (try? state.decode(Int64.self, at: "joined")) ?? 0 >= 40_000
                else {
                    return false
                }
                return await scenario.holdsDecrypted(Array(keyed.suffix(20)), in: encrypted, account: account, through: last)
            }
            await sampling.stop()
            try await footprint.value
            let transactions = [segmentKill.pid, partKill.pid, last.pid].flatMap { signposts.intervals(named: "store.transaction", of: $0) }
            await signposts.stop()
            let samples = try await CatchUpRooms.timelines(of: Array(rooms.prefix(20)), account: account, through: last)
            let encryptedTimeline = try await last.timeline(of: encrypted, account: account.key)
            let journal = NotificationJournal(file: scenario.center)
            let mutedAdds = try journal.adds().filter { $0.content.body.contains("room 0 message") }
            let otherAdds = try journal.adds().filter { $0.content.body.contains("message") && !$0.content.body.contains("room 0 message") }
            let peak = await sampler.peak

            // Assert
            #expect(killedAfterSegment)
            #expect(killedAfterPart)
            #expect(afterSegmentKill == before)
            #expect(afterPartKill == before)
            #expect(!transactions.isEmpty)
            #expect(transactions.allSatisfy { $0 < .milliseconds(200) }, "slowest transaction: \(transactions.max() ?? .zero)")
            #expect(peak > 0)
            #expect(peak < 40 * 1_024 * 1_024, "peak footprint: \(peak) bytes")
            #expect(mutedAdds.isEmpty)
            #expect(!otherAdds.isEmpty)
            #expect(samples.allSatisfy { Set($0.map(\.event)).count == $0.count })
            #expect(Set(encryptedTimeline.map(\.event)).count == encryptedTimeline.count)
        }
    }
}

/// The rooms and traffic of BB-A22.
private enum CatchUpRooms {
    /// `count` rooms `creator` creates with `user` invited and joined, one at a time (tuwunel refuses some room
    /// creations of one user made in parallel).
    static func create(_ count: Int, scenario: SystemScenario, creator: TestAccount, user: TestAccount) async throws -> [RoomId] {
        try await parallel(count, width: 1) { index in
            let room = try await scenario.createRoom(named: "catch-up \(index)", by: creator, inviting: user)
            try await scenario.join(room, user: user)
            return room
        }
    }

    /// `creator` sends `count` messages `room <i> message <k>` to each of `rooms`, eight rooms at a time.
    static func send(_ count: Int, to rooms: [RoomId], scenario: SystemScenario, creator: TestAccount) async throws {
        _ = try await parallel(rooms.count, width: 8) { index in
            for message in 0..<count {
                _ = try await scenario.instance.request(
                    RawAdminRequest(
                        method: .put, path: "/_matrix/client/v3/rooms/\(rooms[index].rawValue)/send/m.room.message/catchup-\(index)-\(message)",
                        body: ["msgtype": "m.text", "body": .string("room \(index) message \(message)")]),
                    as: creator
                ).requiring(status: 200..<300, path: "send")
            }
            return rooms[index]
        }
    }

    /// Runs `body` for `0..<count` with `width` at a time; returns the results in index order.
    private static func parallel<Value: Sendable>(_ count: Int, width: Int, _ body: @escaping @Sendable (Int) async throws -> Value) async throws -> [Value] {
        var results: [Int: Value] = [:]
        try await withThrowingTaskGroup(of: Indexed<Value>.self) { group in
            var next = 0
            while next < min(width, count) {
                let index = next
                group.addTask { Indexed(index: index, value: try await body(index)) }
                next += 1
            }
            while let finished = try await group.next() {
                results[finished.index] = finished.value
                if next < count {
                    let launched = next
                    group.addTask { Indexed(index: launched, value: try await body(launched)) }
                    next += 1
                }
            }
        }
        return (0..<count).compactMap { results[$0] }
    }

    /// Makes the next `/sync` continuation carry `members` synthetic members in `room`'s state.
    static func inflateJoin(_ room: RoomId, members: Int, scenario: SystemScenario) async throws {
        let values: [JSONValue] = (0..<members).map { index in
            let member = JSONValue.string("@join-\(index):fabric.test")
            return [
                "type": "m.room.member", "state_key": member, "sender": member, "content": ["membership": "join"],
                "event_id": .string("$join-\(index)"), "origin_server_ts": 1_700_000_000_000,
            ]
        }
        let rewrites: [JSONRewrite] = ["state", "state_after"].map { section in .append(path: "rooms/join/\(room.rawValue)/\(section)/events", values: values) }
        try await scenario.proxy.addRule(SystemSync.continuation, .rewrite(rewrites), times: 1)
    }

    /// The stored position, read by an app host whose runtime is held (it owns nothing).
    static func storedToken(of account: SystemAccount, scenario: SystemScenario) async throws -> String? {
        let reader = try await scenario.launch(.app, arguments: ["--runtime", "held"])
        let token = try await reader.syncToken(of: account.key)
        try await reader.quit()
        return token
    }

    /// The timelines of `rooms`.
    static func timelines(of rooms: [RoomId], account: SystemAccount, through host: SystemHost) async throws -> [[TimelineEntry]] {
        var timelines: [[TimelineEntry]] = []
        for room in rooms {
            timelines.append(try await host.timeline(of: room, account: account.key))
        }
        return timelines
    }
}

/// A result of the parallel builder with the index it belongs to.
private struct Indexed<Value: Sendable>: Sendable {
    /// The index.
    let index: Int
    /// The result.
    let value: Value
}

extension SystemScenario {
    /// Whether the store, read through `host`, holds every one of `events` of `room` decrypted.
    func holdsDecrypted(_ events: [EventId], in room: RoomId, account: SystemAccount, through host: SystemHost) async -> Bool {
        let timeline = (try? await host.timeline(of: room, account: account.key)) ?? []
        return events.allSatisfy { event in timeline.contains { $0.event == event.rawValue && $0.body != nil } }
    }

    /// Mutes `room` for `user` at the server (a room push rule without actions).
    func mute(_ room: RoomId, as user: TestAccount) async throws {
        _ = try await instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/pushrules/global/room/\(room.rawValue)", body: ["actions": []]), as: user
        ).requiring(status: 200..<300, path: "pushrules")
    }
}
