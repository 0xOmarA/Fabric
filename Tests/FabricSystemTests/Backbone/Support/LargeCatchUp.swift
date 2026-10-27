import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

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

    /// Delivers every `/sync` continuation with its `rooms` ahead of `to_device` and `account_data` (BB-A22).
    static func roomsFirst(scenario: SystemScenario) async throws {
        try await scenario.proxy.addRule(SystemSync.continuation, .rewrite([.keysFirst(["rooms"])]))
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

    /// Mutes `room` for `user` at the server (a room push rule without actions).
    func mute(_ room: RoomId, as user: TestAccount) async throws {
        _ = try await instance.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/pushrules/global/room/\(room.rawValue)", body: ["actions": []]), as: user
        ).requiring(status: 200..<300, path: "pushrules")
    }
}
