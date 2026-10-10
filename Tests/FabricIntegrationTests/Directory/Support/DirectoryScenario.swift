import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricSync
import FabricTestHarness
import Foundation

/// A tuwunel with two users and a reader for each, for the directory tests that need no account store: Alice and
/// Bob sign in as themselves, each reader sends for its own user, and the executor creates the rooms the tests
/// read.
struct DirectoryScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The first user.
    let alice: TestAccount
    /// The second user, who is never in a room unless the test joins them.
    let bob: TestAccount
    /// Raw access to the typed endpoints.
    let executor: EndpointExecutor
    /// Alice's reader.
    let aliceReader: DirectoryReader
    /// Bob's reader.
    let bobReader: DirectoryReader

    /// Runs `body` against a fresh server that loads `appservice`.
    static func with<Value: Sendable>(
        suite: String, appservice: AppserviceSupport = .none, _ body: @Sendable (DirectoryScenario) async throws -> Value
    ) async throws -> Value {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: suite, appservice: appservice)) { instance in
            let alice = try await instance.registerUser(prefix: "alice")
            let bob = try await instance.registerUser(prefix: "bob")
            let key = try AccountKey("00112233445566778899aabbccddeeff")
            return try await body(
                DirectoryScenario(
                    instance: instance, alice: alice, bob: bob, executor: try EndpointExecutor(instance: instance),
                    aliceReader: DirectoryReader(
                        device: OwnDevice(user: alice.userID, device: alice.deviceID, account: key), sender: try AccountSender(instance: instance, account: alice)),
                    bobReader: DirectoryReader(
                        device: OwnDevice(user: bob.userID, device: bob.deviceID, account: key), sender: try AccountSender(instance: instance, account: bob))))
        }
    }

    /// The name of the server.
    var serverName: ServerName {
        get throws { try ServerName(instance.serverName) }
    }

    /// Creates a public room as Alice, optionally readable without joining and with an alias.
    func createPublicRoom(name: String, topic: String? = nil, alias: String? = nil, worldReadable: Bool = false) async throws -> RoomId {
        var state: [CreateRoomRequestInitialState] = []
        if worldReadable {
            state.append(
                CreateRoomRequestInitialState(
                    type: "m.room.history_visibility", stateKey: "", content: JSONObject(members: [JSONObject.Member(key: "history_visibility", value: "world_readable")])))
        }
        let request = CreateRoomRequest(visibility: .public, roomAliasName: alias, name: name, topic: topic, initialState: state, preset: .publicChat)
        return try await executor.expect(CreateRoom(request: request), as: alice).roomId
    }

    /// Sends a text message into `room` as `account`.
    @discardableResult
    func say(_ text: String, in room: RoomId, as account: TestAccount) async throws -> EventId {
        let content = JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(text))])
        return try await executor.expect(
            SendMessage(roomId: room, eventType: try EventType("m.room.message"), txnId: .generate(), content: content), as: account
        ).eventId
    }

    /// Makes `account` join `room`.
    func join(_ room: RoomId, as account: TestAccount) async throws {
        _ = try await executor.expect(JoinRoom(roomIdOrAlias: .room(room), via: nil, request: JoinRoomRequest(reason: nil)), as: account)
    }

    /// The failure `operation` ends with, `nil` when it succeeds.
    static func failure(_ operation: () async throws(NetworkFailure) -> Void) async -> NetworkFailure? {
        do {
            try await operation()
            return nil
        } catch {
            return error
        }
    }
}
