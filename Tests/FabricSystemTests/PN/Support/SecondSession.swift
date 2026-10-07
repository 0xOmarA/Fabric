import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A second device of Fabric's user, logged in at tuwunel with the user's password (PN 4.1: "a second session logged
/// in as Fabric's user for read-elsewhere, answers and rejects"). Its receipts and read markers are what "read on
/// another device" means to Fabric; it never runs Fabric code.
struct SecondSession: Sendable {
    /// The scenario's server.
    let scenario: SystemScenario
    /// The user with this session's device and token.
    let account: TestAccount

    /// Logs a new device of `user` in.
    static func login(_ user: TestAccount, in scenario: SystemScenario) async throws -> SecondSession {
        let response = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)],
                    "password": .string(user.password), "initial_device_display_name": "second session",
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        let account = TestAccount(
            userID: user.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"), accessToken: try root.decode(String.self, at: "access_token"),
            password: user.password)
        return SecondSession(scenario: scenario, account: account)
    }

    /// Sends a read receipt of `type` (`m.read` or `m.read.private`) for `event`, unthreaded unless `thread` names a
    /// thread root (`main` for the main timeline).
    func receipt(_ event: EventId, in room: RoomId, type: String = "m.read", thread: String? = nil) async throws {
        let body: JSONValue = thread.map { ["thread_id": .string($0)] } ?? [:]
        _ = try await scenario.instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/receipt/\(type)/\(event.rawValue)", body: body), as: account
        ).requiring(status: 200..<300, path: "receipt")
    }

    /// Moves `m.fully_read` (and the public receipt) to `event`.
    func readMarkers(_ event: EventId, in room: RoomId) async throws {
        _ = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/read_markers",
                body: ["m.fully_read": .string(event.rawValue), "m.read": .string(event.rawValue)]),
            as: account
        ).requiring(status: 200..<300, path: "read_markers")
    }

    /// Joins `room` as the user.
    func join(_ room: RoomId) async throws {
        try await scenario.join(room, user: account)
    }

    /// Sends `content` as `type` into `room` as the user from this device (unencrypted); returns the event ID.
    @discardableResult
    func send(_ type: String, _ content: JSONValue, to room: RoomId) async throws -> EventId {
        try await scenario.sendDirect(type, content, to: room, as: account)
    }
}

/// The events and their receipts as the server returns them: what reached tuwunel from Fabric.
extension SystemScenario {
    /// The own `m.read` (or `type`) receipt event ID of `user` in `room`, read from `/sync` as `observer` (another
    /// device of the user, so the receipt EDU is included); `nil` when the server holds none.
    func ownReceipt(of user: UserId, in room: RoomId, observer: TestAccount, type: String = "m.read") async throws -> EventId? {
        let response = try await instance.request(
            RawAdminRequest(
                method: .get, path: "/_matrix/client/v3/sync",
                query: ["filter": #"{"room":{"timeline":{"limit":1},"rooms":["\#(room.rawValue)"]}}"#, "timeout": "0"]),
            as: observer
        ).requiring(status: 200..<300, path: "sync")
        let root = try response.document().root
        guard let ephemeral = try? root.member("rooms").member("join").member(JSONKey(room.rawValue)).member("ephemeral").member("events").elements()
        else {
            return nil
        }
        for event in ephemeral where (try? event.decode(String.self, at: "type")) == "m.receipt" {
            let content = try event.member("content")
            for member in try content.members() {
                if let readers = try? member.value.member(JSONKey(type)), readers[JSONKey(user.rawValue)] != nil {
                    return try EventId(member.key.rawValue)
                }
            }
        }
        return nil
    }
}
