package import FabricCore
internal import FabricJSON
package import Foundation

/// A matrix-nio client driven from a test: one independent user on one device (ES 1.13.2).
///
/// nio is the oracle for everything Fabric sends and receives: it is a different implementation, written by
/// different people, with its own vodozemac-backed crypto. The peer logs in with a `TestAccount` the harness
/// registered, so a test never depends on nio's registration, which fails on tuwunel.
///
/// Every nio peer of a test process runs on the one process-wide `PeerHost` (its own client and store folder in
/// one shared Python interpreter); a test that must end the peer's process opens it on a host of its own
/// (`start(account:homeserver:extensions:on:)` with `PeerHost.launch()`).
///
/// ```swift
/// let bob = try await NioPeer.start(account: bobAccount, homeserver: instance.baseURL)
/// let room = try await bob.createRoom(name: "Test", encryption: .encrypted, invite: [alice.userID])
/// let event = try await bob.sendText("hi", to: room)
/// ```
package struct NioPeer: Sendable {
    /// The JSON-line connection; tests use it for commands this wrapper does not name.
    package let peer: JSONLinePeer
    /// The account the peer acts as.
    package let account: TestAccount
    /// Where the peer runs: its name on its host, the host's process, its store folder.
    package let placement: PeerPlacement

    /// Opens a nio peer on the process-wide `PeerHost` and logs it in as `account` on `homeserver`. Folders in
    /// `extensions` are searched for `ext_<owner>_*.py` modules that add commands to the peer (ES 1.13.2).
    package static func start(
        account: TestAccount, homeserver: URL, extensions: [URL] = []
    ) async throws(HarnessFailure) -> NioPeer {
        try await start(account: account, homeserver: homeserver, extensions: extensions, on: try await PeerHost.shared())
    }

    /// Opens a nio peer on `host` and logs it in as `account` on `homeserver`, as `start(account:homeserver:extensions:)`
    /// does on the shared host.
    package static func start(
        account: TestAccount, homeserver: URL, extensions: [URL] = [], on host: PeerHost
    ) async throws(HarnessFailure) -> NioPeer {
        let opened = try await host.open(label: account.userID.rawValue, extensions: extensions)
        let peer = opened.peer
        do {
            _ = try await peer.send(
                "login",
                [
                    "homeserver": .string(homeserver.absoluteString),
                    "user_id": .string(account.userID.rawValue),
                    "device_id": .string(account.deviceID.rawValue),
                    "access_token": .string(account.accessToken),
                ])
        } catch {
            await peer.stop()
            throw error
        }
        return NioPeer(peer: peer, account: account, placement: opened.placement)
    }

    /// Runs one `/sync` and the key upload, query and claim steps nio's plain sync leaves out, so encrypted
    /// rooms work.
    @discardableResult
    package func syncOnce(timeout: Duration = .zero) async throws(HarnessFailure) -> NioSync {
        let result = try await peer.send("sync_once", ["timeout_ms": .number(JSONNumber(timeout.wholeMilliseconds))])
        return try Self.decoded("sync result") { () throws(JSONDecodingError) in
            NioSync(
                nextBatch: try result.decode(String.self, at: "next_batch"),
                joined: try result.decode([String].self, at: "joined"),
                invited: try result.decode([String].self, at: "invited"))
        }
    }

    /// Creates a room and returns its ID.
    package func createRoom(
        name: String? = nil, encryption: RoomEncryption = .plain, invite: [UserId] = []
    ) async throws(HarnessFailure) -> RoomId {
        let members =
            [
                JSONObject.Member(key: "encrypted", value: .bool(encryption == .encrypted)),
                JSONObject.Member(key: "invite", value: .array(invite.map { .string($0.rawValue) })),
            ] + (name.map { [JSONObject.Member(key: "name", value: .string($0))] } ?? [])
        let result = try await peer.send("create_room", .object(JSONObject(members: members)))
        return try Self.decoded("create_room result") { () throws(JSONDecodingError) in
            try result.decode(RoomId.self, at: "room_id")
        }
    }

    /// Joins `room` and syncs once so the peer knows the room's state.
    package func join(_ room: RoomId) async throws(HarnessFailure) {
        _ = try await peer.send("join", ["room": .string(room.rawValue)])
    }

    /// Invites `user` to `room`.
    package func invite(_ user: UserId, to room: RoomId) async throws(HarnessFailure) {
        _ = try await peer.send("invite", ["room": .string(room.rawValue), "user_id": .string(user.rawValue)])
    }

    /// Leaves `room`.
    package func leave(_ room: RoomId) async throws(HarnessFailure) {
        _ = try await peer.send("leave", ["room": .string(room.rawValue)])
    }

    /// Removes (kicks) `user` from `room`, stating `reason` when given.
    package func kick(_ user: UserId, from room: RoomId, reason: String? = nil) async throws(HarnessFailure) {
        _ = try await peer.send("kick", Self.membershipArguments(user, room: room, reason: reason))
    }

    /// Bans `user` from `room`, stating `reason` when given.
    package func ban(_ user: UserId, from room: RoomId, reason: String? = nil) async throws(HarnessFailure) {
        _ = try await peer.send("ban", Self.membershipArguments(user, room: room, reason: reason))
    }

    /// Lifts `user`'s ban in `room`.
    package func unban(_ user: UserId, in room: RoomId) async throws(HarnessFailure) {
        _ = try await peer.send("unban", ["room": .string(room.rawValue), "user_id": .string(user.rawValue)])
    }

    /// The arguments of a kick or a ban.
    private static func membershipArguments(_ user: UserId, room: RoomId, reason: String?) -> JSONValue {
        let members =
            [
                JSONObject.Member(key: "room", value: .string(room.rawValue)),
                JSONObject.Member(key: "user_id", value: .string(user.rawValue)),
            ] + (reason.map { [JSONObject.Member(key: "reason", value: .string($0))] } ?? [])
        return .object(JSONObject(members: members))
    }

    /// Sends a plain text message, encrypted when the room is, and returns its event ID.
    @discardableResult
    package func sendText(_ body: String, to room: RoomId) async throws(HarnessFailure) -> EventId {
        let result = try await peer.send("send_text", ["room": .string(room.rawValue), "body": .string(body)])
        return try Self.decoded("send_text result") { () throws(JSONDecodingError) in
            try result.decode(EventId.self, at: "event_id")
        }
    }

    /// Waits for a `room_message` event whose body is `body`, decrypted by nio if the room is encrypted; there is
    /// no deadline (`JSONLinePeer.waitForEvent(named:where:)`).
    package func waitForMessage(body: String) async throws(HarnessFailure) -> PeerEvent {
        try await peer.waitForEvent(named: "room_message") { data in
            (try? data.decode(String.self, at: "body")) == body
        }
    }

    /// Closes the peer on its host: its client stops and its store folder goes; the host runs on.
    package func stop() async {
        await peer.stop()
    }

    /// Runs a decoding closure and maps its error to a harness failure naming `what`.
    private static func decoded<Value>(
        _ what: String, _ body: () throws(JSONDecodingError) -> Value
    ) throws(HarnessFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .malformed(what: what, reason: "\(error)")
        }
    }
}

/// Whether a room is created with end-to-end encryption enabled.
package enum RoomEncryption: Sendable, Equatable {
    /// No `m.room.encryption` state.
    case plain
    /// Megolm encryption from the first event on.
    case encrypted
}

/// What one `sync_once` of a nio peer returned.
package struct NioSync: Sendable, Equatable {
    /// The `next_batch` token.
    package let nextBatch: String
    /// IDs of the rooms the peer is in.
    package let joined: [String]
    /// IDs of the rooms the peer is invited to.
    package let invited: [String]
}
