import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// nio peers that steer key delivery (`Tests/Peers/sync/ext_sync_keys.py` with the EI extensions), Alice's second
/// device, and the raw `/sync` bodies the key tests rewrite.
extension EngineFixture {
    /// Registers another user and starts a nio peer for them with the key-delivery extensions.
    func keyPeer(_ prefix: String) async throws -> NioPeer {
        try await keyPeer(account: try await net.server.registerUser(prefix: prefix))
    }

    /// Starts a nio peer as `account` with the key-delivery extensions.
    func keyPeer(account: TestAccount) async throws -> NioPeer {
        let peers = HarnessEnvironment.current.peersDirectory
        return try await NioPeer.start(
            account: account, homeserver: net.server.serverURL,
            extensions: [peers.appending(path: "sync", directoryHint: .isDirectory), peers.appending(path: "EI", directoryHint: .isDirectory)])
    }

    /// Logs Alice in again on the server: a second device of her account, which a nio peer can drive.
    func aliceSecondDevice() async throws -> TestAccount {
        let alice = net.alice
        let login = try await net.server.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(alice.userID.rawValue)],
                    "password": .string(alice.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: alice.userID, deviceID: try login.decode(DeviceId.self, at: "device_id"), accessToken: try login.decode(String.self, at: "access_token"),
            password: alice.password)
    }

    /// A direct `/sync` to tuwunel as Alice's device after `since`, bypassing the proxy: the body the next request
    /// of her engine would receive, with the same to-device events, which tuwunel deletes only once a later `since`
    /// acknowledges them.
    func directSync(after since: SyncToken) async throws -> JSONDocument {
        let response = try await net.server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["since": since.rawValue, "timeout": "0"]), as: net.alice
        ).requiring(status: 200..<300, path: "sync")
        return try response.document()
    }
}

/// A message nio sent in a Megolm session whose key it kept from one device.
struct WithheldMessage: Sendable, Equatable {
    /// The event.
    let event: EventId
    /// The Megolm session's ID.
    let session: String
}

/// The key-delivery commands of `ext_sync_keys.py` and the cross-signing commands of `ext_ei_trust.py`.
extension NioPeer {
    /// Sends `bodies` into `room`, `perSession` in each session (a new session every `perSession` bodies), whose key
    /// nio shares with every device of the room except `device` of `user`, mentioning `mentions`.
    func sendWithheld(
        _ bodies: [String], mentions: [UserId] = [], perSession: Int = 1, to room: RoomId, withholdingFrom device: DeviceId, of user: UserId
    ) async throws -> [WithheldMessage] {
        let result = try await peer.send(
            "ext_sync_send_withheld",
            [
                "room": .string(room.rawValue), "count": .number(JSONNumber(bodies.count)), "bodies": .array(bodies.map { .string($0) }),
                "mentions": .array(mentions.map { .string($0.rawValue) }), "user_id": .string(user.rawValue), "device_id": .string(device.rawValue),
                "per_session": .number(JSONNumber(perSession)),
            ])
        return try result.member("sent").elements().map { sent throws in
            WithheldMessage(event: try sent.decode(EventId.self, at: "event_id"), session: try sent.decode(String.self, at: "session_id"))
        }
    }

    /// Sends the kept room keys of `sessions` to `device` of `user`; returns how many went out.
    @discardableResult
    func releaseHeld(_ sessions: [String], to device: DeviceId, of user: UserId) async throws -> Int {
        let result = try await peer.send(
            "ext_sync_release_held",
            ["session_ids": .array(sessions.map { .string($0) }), "user_id": .string(user.rawValue), "device_id": .string(device.rawValue)])
        return try result.decode(Int.self, at: "released")
    }

    /// Marks `device` of `user` verified in nio's store, so nio forwards keys to it.
    func verify(_ device: DeviceId, of user: UserId) async throws {
        _ = try await peer.send("ext_sync_verify_device", ["user_id": .string(user.rawValue), "device_id": .string(device.rawValue)])
    }

    /// Answers key requests from this user's other devices until `count` were answered (nio long-polls the server for
    /// them, with no deadline of its own); returns how many were answered.
    func answerKeyRequests(expecting count: Int) async throws -> Int {
        let result = try await peer.send("ext_sync_answer_key_requests", ["expect": .number(JSONNumber(count))])
        return try result.decode(Int.self, at: "answered")
    }

    /// Uploads a fresh cross-signing identity for this peer's user and signs this peer's device with it.
    func crossSignOwnDevice() async throws {
        _ = try await peer.send("ext_ei_xsign_bootstrap", ["password": .string(account.password)])
        _ = try await peer.send("ext_ei_xsign_sign_device", ["device_id": .string(account.deviceID.rawValue)])
    }

    /// Signs `device`, another device of this peer's user, with the identity `crossSignOwnDevice` uploaded: that device
    /// is then verified, as a phone makes a new Mac verified, and its key requests are answered.
    func crossSign(_ device: DeviceId) async throws {
        _ = try await peer.send("ext_ei_xsign_sign_device", ["device_id": .string(device.rawValue)])
    }
}
