import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Rooms the system tests build at the server directly.
extension SystemScenario {

    /// A room `creator` creates at the server with `invitee` invited.
    func createRoom(named name: String, by creator: TestAccount, inviting invitee: TestAccount) async throws -> RoomId {
        let created = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(name), "invite": [.string(invitee.userID.rawValue)]]),
            as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        return try created.document().root.decode(RoomId.self, at: "room_id")
    }
}

extension SystemScenario {
    /// Adds `count` state events of `type` (with state keys `0`, `1`, ...) of `size` bytes each to `room` as
    /// `creator`; `m.space.child` is among the skeleton's state types, the default type is not. Returns the events in
    /// the order sent, so a test can wait for the last one to be placed rather than for any event of the room.
    @discardableResult
    func fillState(of room: RoomId, by creator: TestAccount, count: Int, size: Int, type: String = "org.fabric.test.heavy") async throws
        -> [EventId]
    {
        let blob = String(repeating: "x", count: size)
        var events: [EventId] = []
        for index in 0..<count {
            let response = try await instance.request(
                RawAdminRequest(
                    method: .put, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/\(type)/\(index)",
                    body: ["via": ["fabric.test"], "blob": .string(blob)]),
                as: creator
            ).requiring(status: 200..<300, path: "state")
            events.append(try response.document().root.decode(EventId.self, at: "event_id"))
        }
        return events
    }
}

extension SystemScenario {
    /// The bodies of the `m.room.message` events `account`'s user sent to `room`, oldest first, as the server shows them
    /// to `viewer`.
    func sentBodies(in room: RoomId, by account: SystemAccount, viewer: TestAccount) async throws -> [String] {
        try await serverMessages(in: room, as: viewer).compactMap { event in
            guard (try? event.decode(String.self, at: "sender")) == account.user.userID.rawValue,
                (try? event.decode(String.self, at: "type")) == "m.room.message"
            else {
                return nil
            }
            return try? event.member("content").decode(String.self, at: "body")
        }
    }
}
