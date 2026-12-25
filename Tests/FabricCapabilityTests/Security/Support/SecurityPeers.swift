import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// The other devices of a security capability test (PLAN W15.2): nio clients with EI's drivers loaded
/// (`Tests/Peers/EI`, the spec composed over vodozemac and nio's Olm without Fabric's code), each a new person or another
/// device of one, logged in straight at tuwunel. `run` wraps `CapabilityScenario.run` and stops every peer it started
/// once the body ended, whatever it did.
///
/// ```swift
/// try await SecurityPeers.run { scenario, peers in
///     let bob = try await peers.person(prefix: "bob")
///     let phone = try await peers.anotherDevice(of: bob.account)
/// }
/// ```
@MainActor
final class SecurityPeers {
    /// The server the peers log in to.
    let server: CapabilityServer
    /// The peers started, stopped when the scenario ends.
    private var started: [NioPeer] = []

    /// No peer yet.
    private init(server: CapabilityServer) {
        self.server = server
    }

    /// Runs `body` in a capability scenario of the calling test with a peer set over its server, then stops the peers.
    static func run(
        test: String = #function, file: String = #fileID, on homeserver: HomeserverKind = .tuwunel,
        _ body: (CapabilityScenario, SecurityPeers) async throws -> Void
    ) async throws {
        try await CapabilityScenario.run(test: test, file: file, on: homeserver) { scenario in
            let peers = SecurityPeers(server: scenario.server)
            let outcome: Result<Void, any Error>
            do {
                try await body(scenario, peers)
                outcome = .success(())
            } catch {
                outcome = .failure(error)
            }
            for peer in peers.started {
                await peer.stop()
            }
            try outcome.get()
        }
    }

    /// A new person: a user of the tenant and their first nio device, its keys uploaded. With `keyDelivery`, the device
    /// also loads the sync engine's key-delivery commands (`Tests/Peers/sync/ext_sync_keys.py`): a send that keeps a
    /// session's key from one device, and that key's late release.
    func person(prefix: String, keyDelivery: Bool = false) async throws -> SecurityPeer {
        try await device(try await server.registerUser(prefix: prefix), keyDelivery: keyDelivery)
    }

    /// Another device of `account`'s user: a password login straight at tuwunel, then its nio client with its keys
    /// uploaded.
    func anotherDevice(of account: TestAccount, keyDelivery: Bool = false) async throws -> SecurityPeer {
        let path = "/_matrix/client/v3/login"
        let body: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)],
            "password": .string(account.password),
        ]
        let response = try await server.tenant.request(RawAdminRequest(method: .post, path: path, body: body), as: nil)
            .requiring(status: 200..<300, path: path)
        let root = try response.document().root
        let login = try SecurityDecoding.decoded("the login answer") { () throws(JSONDecodingError) in
            (try root.decode(DeviceId.self, at: "device_id"), try root.decode(String.self, at: "access_token"))
        }
        return try await device(
            TestAccount(userID: account.userID, deviceID: login.0, accessToken: login.1, password: account.password), keyDelivery: keyDelivery)
    }

    /// Starts nio with EI's drivers (and the key-delivery commands with `keyDelivery`) as `account`, uploads its keys
    /// and lets the driver capture to-device events.
    private func device(_ account: TestAccount, keyDelivery: Bool = false) async throws -> SecurityPeer {
        let peers = HarnessEnvironment.current.peersDirectory
        let extensions = [peers.appending(path: "EI", directoryHint: .isDirectory)]
            + (keyDelivery ? [peers.appending(path: "sync", directoryHint: .isDirectory)] : [])
        let nio = try await NioPeer.start(account: account, homeserver: server.tenant.serverURL, extensions: extensions)
        started.append(nio)
        try await nio.syncOnce()
        _ = try await nio.peer.send("ext_ei_verify_drain")
        return SecurityPeer(nio: nio, server: server)
    }
}

/// One device of a person in a security capability test: a nio client with EI's drivers, talking to tuwunel straight.
struct SecurityPeer: Sendable {
    let nio: NioPeer
    let server: CapabilityServer

    /// The account and device it acts as.
    var account: TestAccount {
        nio.account
    }

    var user: UserId {
        nio.account.userID
    }

    var device: DeviceId {
        nio.account.deviceID
    }

    /// This device's Ed25519 key, unpadded Base64.
    func deviceKey() async throws -> String {
        let result = try await nio.peer.send("ext_ei_verify_device_key")
        return try SecurityDecoding.decoded("the device's key") { () throws(JSONDecodingError) in try result.decode(String.self, at: "key") }
    }

    /// Syncs once without waiting, uploading, querying and claiming keys as nio needs.
    func sync() async throws {
        try await nio.syncOnce()
    }

    /// A new device uses the end of the first sync's HTTP Date second as its
    /// history boundary. The peer and its homeserver use real time, independent
    /// of the app's manual clock. Send in a subsequent server second.
    func waitForNextServerSecond() async throws {
        let start = try await OtherClientVerification.serverMilliseconds(server, as: account)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        repeat {
            try await clock.sleep(for: .milliseconds(100))
            if try await OtherClientVerification.serverMilliseconds(server, as: account) > start { return }
        } while clock.now < deadline
        throw HarnessFailure.malformed(what: "the test server's clock", reason: "Date did not advance")
    }

    /// Publishes a new cross-signing identity from this device (master, self-signing and user-signing keys made by EI's
    /// driver, answering the server's password stage when it asks) and signs this device with it: the user's identity
    /// as another client sets it up, or resets it.
    @discardableResult
    func publishIdentity() async throws -> PublishedIdentity {
        let result = try await nio.peer.send("ext_ei_verify_identity", ["password": .string(account.password)])
        return try SecurityDecoding.decoded("the published identity") { () throws(JSONDecodingError) in
            PublishedIdentity(
                master: try result.decode(String.self, at: "master"), selfSigning: try result.decode(String.self, at: "self_signing"),
                userSigning: try result.decode(String.self, at: "user_signing"))
        }
    }

    /// Creates a room (`encryption` as asked) with `members` invited and joined straight at tuwunel.
    func createRoom(named name: String, encryption: TestRoomEncryption, members: [TestAccount]) async throws -> RoomId {
        let room = try await nio.createRoom(name: name, encryption: encryption, invite: members.map(\.userID))
        for member in members {
            try await server.join(member, to: room)
        }
        try await nio.syncOnce()
        return room
    }

    /// Sends a text message, encrypted when the room is, to every device nio knows; its event.
    func sendText(_ body: String, to room: RoomId) async throws -> EventId {
        try await nio.sendText(body, to: room)
    }

    /// Syncs once and returns every event of `room` nio received so far, oldest first: the messages it decrypted or
    /// received in the clear, and the encrypted ones it could not decrypt.
    func received(in room: RoomId) async throws -> [NioReceived] {
        try await nio.syncOnce()
        var received: [NioReceived] = []
        for event in nio.peer.events where event.name == "room_message" || event.name == "undecryptable" {
            let data = event.data
            guard (try? data.decode(String.self, at: "room_id")) == room.rawValue else {
                continue
            }
            received.append(
                try SecurityDecoding.decoded("nio's \(event.name)") { () throws(JSONDecodingError) in
                    NioReceived(
                        event: try data.decode(EventId.self, at: "event_id"), sender: try data.decode(UserId.self, at: "sender"),
                        body: event.name == "room_message" ? try data.decodeIfPresent(String.self, at: "body") : nil,
                        decrypted: try data.decode(Bool.self, at: "decrypted"))
                })
        }
        return received
    }

    /// The room-key withheld notices nio received so far (`m.room_key.withheld`, sent in the clear): for each, the
    /// room, the code and the sender's device.
    func withheldNotices() -> [WithheldNotice] {
        nio.peer.events(named: "to_device").compactMap { event in
            guard let source = event.data["source"], (try? source.decode(String.self, at: "type")) == "m.room_key.withheld",
                let content = source["content"]
            else {
                return nil
            }
            return try? WithheldNotice(
                sender: source.decode(UserId.self, at: "sender"), room: content.decodeIfPresent(RoomId.self, at: "room_id"),
                code: content.decode(String.self, at: "code"), fromDevice: content.decodeIfPresent(String.self, at: "from_device"))
        }
    }

    // MARK: nio's own SAS (N1)

    /// Queries `user`'s devices into nio's store; the devices nio now knows.
    @discardableResult
    func track(_ user: UserId) async throws -> [DeviceId] {
        let result = try await nio.peer.send("ext_ei_nio_track", ["user": .string(user.rawValue)])
        return try SecurityDecoding.decoded("nio's tracked devices") { () throws(JSONDecodingError) in
            try result.decode([DeviceId].self, at: "devices")
        }
    }

    /// nio starts its request-less SAS with `device` of `user`; the flow's transaction.
    func startSas(with user: UserId, device: DeviceId) async throws -> String {
        let result = try await nio.peer.send("ext_ei_nio_sas_start", ["user": .string(user.rawValue), "device": .string(device.rawValue)])
        return try SecurityDecoding.decoded("nio's SAS start") { () throws(JSONDecodingError) in try result.decode(String.self, at: "txn") }
    }

    /// nio syncs once without waiting, reacts to what the flow's messages say, and sends what it queued.
    func stepSas() async throws {
        _ = try await nio.peer.send("ext_ei_nio_sas_sync", ["timeout_s": 0])
    }

    /// The three numbers nio shows for flow `txn`.
    func sasNumbers(_ txn: String) async throws -> [Int] {
        let result = try await nio.peer.send("ext_ei_nio_sas_codes", ["txn": .string(txn)])
        return try SecurityDecoding.decoded("nio's SAS numbers") { () throws(JSONDecodingError) in
            try result.decode([Int64].self, at: "decimals").map(Int.init)
        }
    }

    /// nio confirms the numbers of flow `txn` and sends its MAC.
    func confirmSas(_ txn: String) async throws {
        _ = try await nio.peer.send("ext_ei_nio_sas_confirm", ["txn": .string(txn)])
    }

    /// Where nio's side of flow `txn` stands.
    func sasState(_ txn: String) async throws -> NioSasState {
        let result = try await nio.peer.send("ext_ei_nio_sas_state", ["txn": .string(txn)])
        return try SecurityDecoding.decoded("nio's SAS state") { () throws(JSONDecodingError) in
            guard try result.decode(Bool.self, at: "known") else {
                return NioSasState(verified: false, canceled: false, deviceVerified: false)
            }
            return NioSasState(
                verified: try result.decode(Bool.self, at: "verified"), canceled: try result.decode(Bool.self, at: "canceled"),
                deviceVerified: try result.decode(Bool.self, at: "device_verified"))
        }
    }

    /// Syncs once more with this device's token and returns the error code tuwunel answers, or nil when the sync
    /// worked: a signed-out device's token is refused (`M_UNKNOWN_TOKEN`).
    func syncRefusal() async -> String? {
        do throws(HarnessFailure) {
            try await nio.syncOnce()
            return nil
        } catch {
            return "\(error)"
        }
    }
}

/// The public keys of a cross-signing identity EI's driver published, unpadded Base64.
struct PublishedIdentity: Sendable, Equatable {
    /// The master key.
    let master: String
    /// The self-signing key.
    let selfSigning: String
    /// The user-signing key.
    let userSigning: String
}

/// One room event as nio received it.
struct NioReceived: Sendable, Equatable {
    let event: EventId
    let sender: UserId
    /// The text nio read, when it is a message nio could read.
    let body: String?
    let decrypted: Bool
}

/// One `m.room_key.withheld` notice as nio received it.
struct WithheldNotice: Sendable, Equatable {
    /// The device's owner that withheld the key.
    let sender: UserId
    /// The room of the withheld session.
    let room: RoomId?
    /// The code (`m.unverified`, `m.blacklisted`, ...).
    let code: String
    /// The sending device, when the notice names it.
    let fromDevice: String?
}

/// nio's view of one SAS flow.
struct NioSasState: Sendable, Equatable {
    /// nio's SAS checked the other side's MAC.
    let verified: Bool
    /// The flow was cancelled.
    let canceled: Bool
    /// nio marked the other device verified.
    let deviceVerified: Bool
}
