import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// One Fabric device in a verification: its host (an app host on its own Mac) and its account there.
struct SasParty: Sendable {
    /// The host that owns the account.
    let host: SystemHost
    /// The account.
    let account: AccountKey
    /// The user at tuwunel.
    let user: TestAccount
}

/// A SAS verification between two Fabric devices, driven as their users drive the verification sheet: the
/// `e2ee.verification` commands of EI 1.34 written to each owner's inbox, and the flows read back through the hosts'
/// `verificationFlows` probe (EI 1.24). Fabric runs on both sides, so the codes agreeing is a weaker oracle; the
/// tests judge the result by what tuwunel then publishes.
enum FabricSas {
    /// Verifies `responder` from `requester` with the start `target`: `["target": "legacyDevice", "user": id, "device":
    /// id]` for another user's device by a request-less to-device start (the requester must know the device: the two
    /// share an encrypted room), `["target": "user", "user": id]` in a new direct chat the test joins the responder to,
    /// or `["target": "ownDevices"]` for this user's other device by to-device messages; answers both sides' final phases
    /// once both flows ended.
    static func run(_ requester: SasParty, _ responder: SasParty, target: JSONValue, in scenario: SystemScenario) async throws -> SasOutcome {
        try await submit(requester, ["start": target])
        let kind = try? JSONDocument.parse(target.encoded()).root.decode(String.self, at: "target")
        if kind == "user" {
            let room: RoomId
            do {
                room = try await eventuallyFinds("the responder is invited to the verification's chat", timeout: .seconds(90), interval: .milliseconds(200)) {
                    try await invitedRoom(of: responder.user, in: scenario)
                }
            } catch {
                let intents = try await requester.host.probe("intents", account: requester.account)
                let imported = try await requester.host.probe("imported", account: requester.account)
                throw HarnessFailure.malformed(
                    what: "the verification's chat",
                    reason: "no invite (\(error)): flows \(try await flows(of: requester)), intents \(String(decoding: intents.raw.bytes, as: UTF8.self)), imported \(String(decoding: imported.raw.bytes, as: UTF8.self)), ownership \(requester.host.ownership(of: requester.account))")
            }
            try await scenario.join(room, user: responder.user)
        }
        let answering = try await eventuallyFinds("the responder sees the request", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await flows(of: responder).first { $0.role == "responder" && $0.peer == requester.user.userID.rawValue && $0.phase == "requested" }
        }
        try await submit(responder, ["flow": .string(answering.flow), "action": "accept"])
        let asking: FlowReading
        if kind == "legacyDevice" {
            asking = try await eventuallyFinds("the requester's start is answered", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await flows(of: requester).first { $0.role == "initiator" && $0.peer == responder.user.userID.rawValue && $0.phase == "sasComparing" }
            }
        } else {
            asking = try await eventuallyFinds("the requester's flow is ready", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await flows(of: requester).first { $0.role == "initiator" && $0.peer == responder.user.userID.rawValue && $0.phase == "ready" }
            }
            try await submit(requester, ["flow": .string(asking.flow), "action": "startSas"])
        }
        let shownByRequester = try await phase(of: asking.flow, at: requester, "sasComparing")
        let shownByResponder = try await phase(of: answering.flow, at: responder, "sasComparing")
        try await submit(requester, ["flow": .string(asking.flow), "action": "confirmSas"])
        try await submit(responder, ["flow": .string(answering.flow), "action": "confirmSas"])
        let requesterEnd: FlowReading
        do {
            requesterEnd = try await ended(asking.flow, at: requester)
        } catch {
            let requests = try await responder.host.probe("secretRequests", account: responder.account)
            let own = try await requester.host.probe("ownSecrets", account: requester.account)
            let answering = try await flows(of: responder)
            throw HarnessFailure.malformed(
                what: "the requester's flow",
                reason: "\(error); responder flows \(answering), secret requests \(String(decoding: requests.raw.bytes, as: UTF8.self)), requester's own \(String(decoding: own.raw.bytes, as: UTF8.self))")
        }
        let responderEnd = try await ended(answering.flow, at: responder)
        return SasOutcome(
            codesAgree: shownByRequester.codes != nil && shownByRequester.codes == shownByResponder.codes, requester: requesterEnd.phase,
            responder: responderEnd.phase)
    }

    /// The flows of `party`'s store.
    static func flows(of party: SasParty) async throws -> [FlowReading] {
        try await party.host.probe("verificationFlows", account: party.account).member("flows").elements().map { flow in
            FlowReading(
                flow: try flow.decode(String.self, at: "flow"), peer: try flow.decode(String.self, at: "peer"), role: try flow.decode(String.self, at: "role"),
                phase: try flow.decode(String.self, at: "phase"), codes: try? flow.decode(String.self, at: "codes"))
        }
    }

    /// Writes an `e2ee.verification` command with `payload` to `party`'s inbox.
    private static func submit(_ party: SasParty, _ payload: JSONValue) async throws {
        try await party.host.command(
            "submit", ["account": .string(party.account.rawValue), "raw": ["kind": "e2ee.verification", "payloadVersion": 1, "payload": payload]])
    }

    /// Waits until flow `flow` of `party` is in `phase`; returns it.
    private static func phase(of flow: String, at party: SasParty, _ phase: String) async throws -> FlowReading {
        try await eventuallyFinds("flow \(flow) reaches \(phase)", timeout: .seconds(90), interval: .milliseconds(200)) {
            try await flows(of: party).first { $0.flow == flow && $0.phase == phase }
        }
    }

    /// Waits until flow `flow` of `party` ended; returns it.
    private static func ended(_ flow: String, at party: SasParty) async throws -> FlowReading {
        do {
            return try await eventuallyFinds("flow \(flow) ends", timeout: .seconds(120), interval: .milliseconds(200)) {
                try await flows(of: party).first { $0.flow == flow && $0.phase.hasPrefix("done") }
            }
        } catch {
            throw HarnessFailure.malformed(what: "flow \(flow)", reason: "did not end (\(error)): \(try await flows(of: party))")
        }
    }

    /// A room `user` is invited to, read from tuwunel with the user's registration token.
    private static func invitedRoom(of user: TestAccount, in scenario: SystemScenario) async throws -> RoomId? {
        let response = try await scenario.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["timeout": "0"]), as: user)
            .requiring(status: 200..<300, path: "sync")
        guard let invited = try response.document().root["rooms"]?["invite"]?.members().first?.key.rawValue else {
            return nil
        }
        return try RoomId(invited)
    }
}

/// One flow as a host's `verificationFlows` probe reads it.
struct FlowReading: Sendable, Equatable {
    /// The flow ID.
    let flow: String
    /// The peer user.
    let peer: String
    /// `initiator` or `responder`.
    let role: String
    /// The phase by case name (`done.verified` and the other results).
    let phase: String
    /// The SAS shown while comparing.
    let codes: String?
}

/// How a verification ended on both sides.
struct SasOutcome: Sendable, Equatable {
    /// Whether both sides showed the same codes.
    let codesAgree: Bool
    /// The requester's final phase.
    let requester: String
    /// The responder's final phase.
    let responder: String
}

extension SystemScenario {
    /// An encrypted room `creator` makes with `joiner` invited and joined, through tuwunel directly, so the Fabric devices
    /// of both users track each other's device lists.
    func sharedEncryptedRoom(creator: TestAccount, joiner: TestAccount) async throws -> RoomId {
        let created = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/createRoom",
                body: [
                    "invite": [.string(joiner.userID.rawValue)], "preset": "private_chat",
                    "initial_state": [["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]],
                ]), as: creator
        ).requiring(status: 200..<300, path: "createRoom")
        let room = try RoomId(try created.document().root.decode(String.self, at: "room_id"))
        try await join(room, user: joiner)
        return room
    }

    /// Another session of `user` signed in with the password (`POST /login`): its device and token.
    func newDevice(of user: TestAccount, name: String) async throws -> TestAccount {
        let response = try await instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)], "password": .string(user.password),
                    "initial_device_display_name": .string(name),
                ]), as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        return TestAccount(
            userID: user.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"), accessToken: try root.decode(String.self, at: "access_token"),
            password: user.password)
    }

    /// `owner`'s master key as tuwunel's `/keys/query` returns it to `asking`, with the IDs of the keys of `signer`'s
    /// user that signed it.
    func masterSignatures(of owner: UserId, signedBy signer: UserId, asking: TestAccount) async throws -> MasterSignatures {
        let ownerKey = JSONKey(owner.rawValue)
        let response = try await instance.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [ownerKey: [], JSONKey(signer.rawValue): []]]), as: asking
        ).requiring(status: 200..<300, path: "keys/query")
        let root = try response.document().root
        let master = try root["master_keys"]?[ownerKey]?["keys"]?.members().first.map { try $0.value.string() }
        let signers = try root["master_keys"]?[ownerKey]?["signatures"]?[JSONKey(signer.rawValue)]?.members().map(\.key.rawValue) ?? []
        let userSigning = try root["user_signing_keys"]?[JSONKey(signer.rawValue)]?["keys"]?.members().first.map { try $0.value.string() }
        return MasterSignatures(master: master, signers: Set(signers), signerUserSigningKey: userSigning)
    }
}

/// A master key's signatures as the server returns them.
struct MasterSignatures: Sendable, Equatable {
    /// The master key, unpadded Base64.
    let master: String?
    /// The key IDs (`ed25519:<key>`) of the signer's keys that signed it.
    let signers: Set<String>
    /// The signer's published user-signing key, unpadded Base64.
    let signerUserSigningKey: String?

    /// Whether the signer's current user-signing key signed it.
    var signedByCurrentUserSigningKey: Bool {
        signerUserSigningKey.map { signers.contains("ed25519:\($0)") } ?? false
    }
}
