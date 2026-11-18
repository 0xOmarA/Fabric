internal import FabricCore
internal import FabricCrypto
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// The verification commands of EI 1.34 (`startVerification`, `acceptVerification`, `confirmSas`, `rejectSas`,
/// `cancelVerification`, `scanQR`, `confirmQRScanned`, `retrySecretTransfer`): the UI records one in the inbox
/// from any process and the owner's import applies it to the flow in the import transaction, so the flow and
/// its effects commit together. The machine never does any of these on its own.
///
/// ```swift
/// let command = try Command(VerificationCommand.act(flow, .confirmSas), lane: .independent, origin: .ui)
/// _ = try await submitter.submit(command)
/// ```
package enum VerificationCommand: CommandPayload {
    /// `e2ee.verification`.
    package static let kind = CommandKindID("e2ee.verification")
    /// Version 2 adds a start in a named direct chat (`VerificationTarget.userInChat`); version 1 payloads read
    /// unchanged, and a build that knows only version 1 holds a version 2 command instead of reading it without its
    /// chat and creating one (backbone 4.2).
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 2)

    /// `startVerification`.
    case start(VerificationTarget)
    /// An action on an existing flow.
    case act(FlowID, VerificationAction)

    /// Decodes `{"start": target}` or `{"flow": id, "action": name, "qr": b64?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        if let target = json["start"] {
            self = .start(try Self.target(target))
            return
        }
        let flow = try json.decode(FlowID.self, at: "flow")
        let action: VerificationAction =
            switch try json.decode(String.self, at: "action") {
            case "accept": .accept
            case "startSas": .startSas
            case "confirmSas": .confirmSas
            case "rejectSas": .rejectSas
            case "cancel": .cancel
            case "scanQR": .scanQR(try Self.bytes(try json.decode(String.self, at: "qr")))
            case "confirmQRScanned": .confirmQRScanned
            case "retrySecretTransfer": .retrySecretTransfer
            default: throw Self.violation("action")
            }
        self = .act(flow, action)
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .start(let target):
            return ["start": Self.encode(target)]
        case .act(let flow, let action):
            switch action {
            case .scanQR(let bytes): return ["flow": flow.jsonValue(), "action": "scanQR", "qr": .string(Base64.encode(bytes))]
            case .accept: return ["flow": flow.jsonValue(), "action": "accept"]
            case .startSas: return ["flow": flow.jsonValue(), "action": "startSas"]
            case .confirmSas: return ["flow": flow.jsonValue(), "action": "confirmSas"]
            case .rejectSas: return ["flow": flow.jsonValue(), "action": "rejectSas"]
            case .cancel: return ["flow": flow.jsonValue(), "action": "cancel"]
            case .confirmQRScanned: return ["flow": flow.jsonValue(), "action": "confirmQRScanned"]
            case .retrySecretTransfer: return ["flow": flow.jsonValue(), "action": "retrySecretTransfer"]
            }
        }
    }

    /// The JSON form of a target.
    private static func encode(_ target: VerificationTarget) -> JSONValue {
        switch target {
        case .ownDevices: ["target": "ownDevices"]
        case .ownDevice(let device): ["target": "ownDevice", "device": device.jsonValue()]
        case .user(let user): ["target": "user", "user": user.jsonValue()]
        case .userInChat(let user, let room): ["target": "userInChat", "user": user.jsonValue(), "room": room.jsonValue()]
        case .legacyDevice(let user, let device): ["target": "legacyDevice", "user": user.jsonValue(), "device": device.jsonValue()]
        }
    }

    /// Decodes a target.
    private static func target(_ json: JSONView) throws(JSONDecodingError) -> VerificationTarget {
        switch try json.decode(String.self, at: "target") {
        case "ownDevices": return .ownDevices
        case "ownDevice": return .ownDevice(try json.decode(DeviceId.self, at: "device"))
        case "user": return .user(try json.decode(UserId.self, at: "user"))
        case "userInChat": return .userInChat(try json.decode(UserId.self, at: "user"), try json.decode(RoomId.self, at: "room"))
        case "legacyDevice": return .legacyDevice(try json.decode(UserId.self, at: "user"), try json.decode(DeviceId.self, at: "device"))
        default: throw violation("target")
        }
    }

    /// Decodes Base64 bytes.
    private static func bytes(_ text: String) throws(JSONDecodingError) -> [UInt8] {
        guard let decoded = try? Base64.decode(text) else {
            throw violation("qr")
        }
        return decoded
    }

    /// A decoding failure naming the member.
    private static func violation(_ member: String) -> JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.verification.command.\(member)")))
    }
}

/// Applies a `VerificationCommand` in the import transaction.
///
/// A start that cannot begin is recorded as a terminal flow under the command's identity, so the UI that asked
/// shows a typed failure instead of waiting (E7).
package struct VerificationCommandHandler: CommandHandler {
    /// The flows.
    private let service: VerificationService

    /// A handler applying commands to `service`.
    package init(service: VerificationService) {
        self.service = service
    }

    /// Starts the flow or applies the action.
    package func handle(_ command: ImportedCommand<VerificationCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch command.payload {
        case .start(let target):
            guard let id = try? FlowID("fab" + command.context.id.description) else {
                return
            }
            if case .refused(let refusal) = try service.start(target, id: id, in: &txn) {
                try service.recordRefusal(refusal, of: target, id: id, in: &txn)
            }
        case .act(let flow, let action):
            if case .ignored(let reason) = try service.perform(action, on: flow, in: &txn) {
                Log.verification.notice("verification command not applied: \(cases: reason)")
            }
        }
    }
}

/// Refused starts as terminal flows.
extension VerificationService {
    /// Records a refused start of `target` as a flow under `id` that is already `done(.failed)`; without the
    /// homeserver's time there is no deadline to store, so the refusal is only logged.
    package func recordRefusal(_ refusal: StartRefusal, of target: VerificationTarget, id: FlowID, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .known(let now) = clock.now() else {
            Log.verification.notice("verification start refused before the homeserver's time is known")
            return
        }
        let failure: VerificationFailure =
            switch refusal {
            case .noVerifierAvailable: .noVerifierAvailable
            case .peerDeviceUnknown: .peerDeviceUnknown
            case .homeserverTimeUnknown: .homeserverTimeUnknown
            case .inRoomUnavailable: .inRoomUnavailable
            case .accountMissing: .accountMissing
            }
        let peer: UserId =
            switch target {
            case .ownDevices, .ownDevice: device.user
            case .user(let user), .userInChat(let user, _), .legacyDevice(let user, _): user
            }
        let flow = StoredFlow(
            identity: FlowIdentity(id: id, transport: .toDevice, role: .initiator, peerUser: peer, peerDevice: nil, pinned: nil),
            state: VerificationFlowState(phase: .done(.failed(failure)), seen: []), startedAt: now, expiresAt: now, secrets: try Self.freshSecrets())
        try create(flow, effects: [], in: &txn)
    }
}
