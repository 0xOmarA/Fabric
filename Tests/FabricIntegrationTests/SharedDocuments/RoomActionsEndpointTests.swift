import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The account's room actions Mark as Unread, Pin, Unpin, Move to Low Priority and Remove from Low Priority through
/// the production runtime (`ProcessRuntime` over tuwunel; `read_markers.md` "Unread markers", `tags.md`, `tags.yaml`):
/// `RoomActions` writes to the account's inbox, its owner imports and sends the edits, and tuwunel's copy, read straight
/// from the server, is the oracle of what landed; the proxy's log says which requests carried it.
@Suite(.serialized, .scratchDirectory)
struct RoomActionsEndpointTests {
    /// Mark as Unread lands `{"unread": true}` through `PUT .../account_data/m.marked_unread`; Pin at 0.25 lands
    /// `m.favourite` with that order; Move to Low Priority on the pinned room deletes `m.favourite` and puts
    /// `m.lowpriority`; Pin on that Low Priority room deletes `m.lowpriority` again; Remove from Low Priority and Unpin
    /// delete their tags; a removal of a tag the room does not hold sends no request.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func roomActionsReachTheTagAndMarkerEndpoints() async throws {
        try await RuntimeScenario.with(time: .system) { scenario in
            // Arrange
            let device = try await scenario.signIn("actions")
            let room = try await scenario.emojiRoom(as: device)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            let actions = RoomActions(
                user: device.user.userID, readers: owner.readers, commands: owner.submitter,
                sends: SendSubmitter(submitter: owner.submitter, submissions: OutgoingSubmissions()))
            let quarter = try TagOrder(try JSONNumber("0.25"))
            let half = try TagOrder(try JSONNumber("0.5"))
            try await scenario.waitUntilCounted(room, in: owner.readers, user: device.user.userID)

            // Act
            try await actions.markUnread(room)
            let marked = try await scenario.markedUnread(of: room, as: device, otherThan: nil)
            try await actions.pin(room, order: quarter)
            let pinned = try await scenario.roomTags(of: room, as: device, matching: ServerRoomTags(["m.favourite": 0.25]))
            try await actions.moveToLowPriority(room)
            let moved = try await scenario.roomTags(of: room, as: device, matching: ServerRoomTags(["m.lowpriority": nil]))
            try await actions.pin(room, order: half)
            let pinnedAgain = try await scenario.roomTags(of: room, as: device, matching: ServerRoomTags(["m.favourite": 0.5]))
            try await actions.unpin(room)
            let unpinned = try await scenario.roomTags(of: room, as: device, matching: ServerRoomTags([:]))
            try await actions.moveToLowPriority(room)
            _ = try await scenario.roomTags(of: room, as: device, matching: ServerRoomTags(["m.lowpriority": nil]))
            try await actions.removeFromLowPriority(room)
            let cleared = try await scenario.roomTags(of: room, as: device, matching: ServerRoomTags([:]))
            let requests = try await scenario.roomActionRequests(in: room, by: device)
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(marked?["unread"] == .bool(true))
            #expect(pinned == ServerRoomTags(["m.favourite": 0.25]))
            #expect(moved == ServerRoomTags(["m.lowpriority": nil]))
            #expect(pinnedAgain == ServerRoomTags(["m.favourite": 0.5]))
            #expect(unpinned == ServerRoomTags([:]))
            #expect(cleared == ServerRoomTags([:]))
            #expect(requests == ["PUT m.marked_unread": 1, "PUT m.favourite": 2, "DELETE m.favourite": 2, "PUT m.lowpriority": 2, "DELETE m.lowpriority": 2])
        }
    }
}

/// A room's tags as tuwunel's `GET .../tags` answers them: each tag's name and its `order`, when it has a number.
struct ServerRoomTags: Sendable, Equatable {
    /// The orders by tag name.
    let orders: [String: Double?]

    /// Tags from their orders.
    init(_ orders: [String: Double?]) {
        self.orders = orders
    }

    /// The tags of a `GET .../tags` body.
    init(body: JSONObject) {
        guard case .object(let tags)? = body["tags"] else {
            orders = [:]
            return
        }
        var orders: [String: Double?] = [:]
        for member in tags.members {
            guard case .object(let entry) = member.value, case .number(let order)? = entry["order"] else {
                orders[member.key.rawValue] = .some(nil)
                continue
            }
            orders[member.key.rawValue] = order.double()
        }
        self.orders = orders
    }
}

extension RuntimeScenario {
    /// Returns once `readers`' store counts `room`, so the account's owner has synced it.
    func waitUntilCounted(_ room: RoomId, in readers: ReaderPool, user: UserId) async throws {
        _ = try await eventuallyFinds("the store counts the room", timeout: .seconds(90), interval: .milliseconds(50)) {
            try await readers.read { snapshot throws(StoreFailure) -> Bool? in
                switch try UnreadRead.counts(of: room, account: user, in: snapshot) {
                case .counted: true
                case .notCounted: nil
                }
            }.value
        }
    }

    /// `device`'s user's tags on `room` as tuwunel holds them, read straight from the server, once they equal `expected`.
    func roomTags(of room: RoomId, as device: RuntimeDevice, matching expected: ServerRoomTags) async throws -> ServerRoomTags {
        let path = GetRoomTags(userId: device.user.userID, roomId: room).target
        return try await eventuallyFinds("tuwunel's tags become \(expected.orders)", timeout: .seconds(90), interval: .milliseconds(50)) {
            let response = try await instance.request(RawAdminRequest(method: .get, path: path), as: device.user)
            let tags = ServerRoomTags(body: try JSONObject(json: try response.requiring(status: 200..<300, path: path).document().root))
            return tags == expected ? tags : nil
        }
    }

    /// The tag and marked-unread writes of `device` on `room` that reached the server through the proxy with `device`'s
    /// own access token, counted by method and the path's last segment.
    func roomActionRequests(in room: RoomId, by device: RuntimeDevice) async throws -> [String: Int] {
        let user = device.user.userID.rawValue
        let base = "/_matrix/client/v3/user/\(user)/rooms/\(room.rawValue)/"
        var counts: [String: Int] = [:]
        for entry in try await proxy.log() where entry.accessToken == device.user.accessToken && entry.method != "GET" {
            guard let path = entry.path.removingPercentEncoding, path.hasPrefix(base) else {
                continue
            }
            let rest = path.dropFirst(base.count)
            guard rest.hasPrefix("tags/") || rest == "account_data/m.marked_unread" else {
                continue
            }
            let last = rest.split(separator: "/").last.map(String.init) ?? ""
            counts["\(entry.method) \(last)", default: 0] += 1
        }
        return counts
    }
}
