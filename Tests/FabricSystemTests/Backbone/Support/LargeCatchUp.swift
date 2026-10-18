import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// BB-A22's catch-up, built while no host runs (backbone 2.1; DC 6.3, 6.4): 1,500 rooms with 20 new messages each,
/// 3,000 messages of nio's encrypted room each in a new Megolm session (3,000 room keys waiting as to-device messages),
/// a second device of the user joining a room with 25 messages of history (so the join's timeline is limited and its
/// state comes in a section of its own, which the proxy inflates with 40,000 synthetic members: a weaker oracle for the
/// server, exact for Fabric's bounds) and a push-rule change muting the first of the rooms. Five encrypted rooms the
/// user joined before the first skeleton wait for the app's bootstrap, whose chunks the proxy inflates to 5,000
/// synthetic members each (`CatchUpRooms.inflateBootstrap`).
struct LargeCatchUp: Sendable {
    /// The account.
    let account: SystemAccount
    /// The 1,500 rooms; the first is muted.
    let rooms: [RoomId]
    /// The five encrypted rooms of the bootstrap.
    let bootstrapRooms: [RoomId]
    /// nio's encrypted room.
    let encrypted: RoomId
    /// The room the second device joins.
    let joinRoom: RoomId
    /// nio's 3,000 messages.
    let keyed: [EventId]
    /// The stored position before the catch-up.
    let before: String?

    /// Builds the catch-up in `scenario` and leaves no host running.
    static func prepare(_ scenario: SystemScenario) async throws -> LargeCatchUp {
        let creator = try await scenario.instance.registerUser(prefix: "creator")
        let user = try await scenario.instance.registerUser(prefix: "catchup")
        var bootstrapRooms: [RoomId] = []
        for index in 0..<5 {
            let room = try await scenario.createEncryptedRoom(named: "bootstrap \(index)", by: creator, inviting: user)
            try await scenario.join(room, user: user)
            bootstrapRooms.append(room)
        }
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
        return LargeCatchUp(
            account: account, rooms: rooms, bootstrapRooms: bootstrapRooms, encrypted: encrypted, joinRoom: joinRoom, keyed: keyed,
            before: try await CatchUpRooms.storedToken(of: account, scenario: scenario))
    }

    /// Waits until `host` applied the whole catch-up: the joined room holds its 40,000 members and the newest of nio's
    /// messages decrypt.
    func waitUntilApplied(by host: SystemHost, scenario: SystemScenario) async throws {
        try await eventually("the catch-up is applied", timeout: .seconds(1_800), interval: .seconds(2)) {
            guard let state = try? await host.probe("room", account: account.key, room: joinRoom),
                (try? state.decode(Int64.self, at: "joined")) ?? 0 >= 40_000
            else {
                return false
            }
            return await scenario.holdsDecrypted(Array(keyed.suffix(20)), in: encrypted, account: account, through: host)
        }
    }
}

/// The rooms and traffic of BB-A22.
enum CatchUpRooms {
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

    /// Makes the next `times` `/sync` continuations carry `members` synthetic members in `room`'s state.
    static func inflateJoin(_ room: RoomId, members: Int, scenario: SystemScenario, times: Int = 1) async throws {
        try await scenario.proxy.addRule(SystemSync.continuation, .rewrite(memberRewrites(of: room, members: members, prefix: "join")), times: times)
    }

    /// Makes every bootstrap chunk (a `/sync` without `since`) that holds one of `rooms` carry `members` synthetic members
    /// in that room's state, with event IDs of its own per room; a chunk asked for again is inflated again, alike.
    static func inflateBootstrap(_ rooms: [RoomId], members: Int, scenario: SystemScenario) async throws {
        let initial = ProxyMatch(path: SystemSync.any.path, since: .absent)
        for (index, room) in rooms.enumerated() {
            try await scenario.proxy.addRule(initial, .rewrite(memberRewrites(of: room, members: members, prefix: "boot-\(index)")))
        }
    }

    /// Delivers every `/sync` continuation with its `rooms` ahead of `to_device` and `account_data` (BB-A22).
    static func roomsFirst(scenario: SystemScenario) async throws {
        try await scenario.proxy.addRule(SystemSync.continuation, .rewrite([.keysFirst(["rooms"])]))
    }

    /// Appends `members` joined members `@<prefix>-<i>:fabric.test` to both state sections of `room` in a response.
    private static func memberRewrites(of room: RoomId, members: Int, prefix: String) -> [JSONRewrite] {
        let values: [JSONValue] = (0..<members).map { index in
            let member = JSONValue.string("@\(prefix)-\(index):fabric.test")
            return [
                "type": "m.room.member", "state_key": member, "sender": member, "content": ["membership": "join"],
                "event_id": .string("$\(prefix)-\(index)"), "origin_server_ts": 1_700_000_000_000,
            ]
        }
        guard !HarnessEnvironment.current.profileSweep.runs(.specMinimum) else {
            // `spec-minimum` drops `use_state_after`, so the chunk carries legacy `state` only, and a small room's
            // whole state fits its timeline: the empty `state` it then leaves out is created for the members.
            return [.appendCreating(path: "rooms/join/\(room.rawValue)/state/events", values: values)]
        }
        return ["state", "state_after"].map { section in .append(path: "rooms/join/\(room.rawValue)/\(section)/events", values: values) }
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
        let states = (try? await host.eventStates(events, account: account.key)) ?? []
        return states.count == events.count && states.allSatisfy { $0.placements >= 1 && $0.body != nil }
    }

    /// Mutes `room` for `user` at the server (a room push rule without actions).
    func mute(_ room: RoomId, as user: TestAccount) async throws {
        _ = try await instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/pushrules/global/room/\(room.rawValue)", body: ["actions": []]), as: user
        ).requiring(status: 200..<300, path: "pushrules")
    }
}
