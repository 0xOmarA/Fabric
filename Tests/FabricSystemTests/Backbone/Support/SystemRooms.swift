import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Rooms the system tests build at the server directly.
extension SystemScenario {
    /// The state events of `room` as the server answers `/state` to `user`.
    func roomState(_ room: RoomId, as user: TestAccount) async throws -> [JSONView] {
        try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state"), as: user)
            .requiring(status: 200..<300, path: "state").document().root.elements()
    }

    /// A room `creator` creates at the server with `invitee` invited.
    func createRoom(named name: String, by creator: TestAccount, inviting invitee: TestAccount) async throws -> RoomId {
        let created = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(name), "invite": [.string(invitee.userID.rawValue)]]),
            as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        return try created.document().root.decode(RoomId.self, at: "room_id")
    }

    /// An encrypted room (`m.room.encryption` with Megolm in its initial state) `creator` creates at the server with
    /// `invitee` invited.
    func createEncryptedRoom(named name: String, by creator: TestAccount, inviting invitee: TestAccount) async throws -> RoomId {
        let created = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom",
                body: [
                    "name": .string(name), "invite": [.string(invitee.userID.rawValue)],
                    "initial_state": [["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]],
                ]),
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
