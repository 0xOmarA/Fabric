package import FabricCore
package import FabricCrypto
package import FabricJSON
package import FabricWork

/// The persisted state of one `e2ee.repairChannel` intent (EI 1.15): the peer and how far the repair got.
///
/// JSON form `{"peer": b64, "user": id, "stage": "resolve"}`, `{..., "stage": "claim", "device": recipient}`,
/// `{..., "stage": "claimed", "device": recipient, "key": b64}` or
/// `{..., "stage": "frozen", "device": recipient, "frozen": {...}}`.
package struct RepairChannelPayload: IntentPayload {
    /// The peer device's identity key, as the undecryptable message named it.
    package let peer: Curve25519PublicKey
    /// The user who sent that message.
    package let user: UserId
    /// How far the repair got.
    package let stage: RepairStage

    /// A payload from its parts.
    package init(peer: Curve25519PublicKey, user: UserId, stage: RepairStage) {
        self.peer = peer
        self.user = user
        self.stage = stage
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let peer = try? Curve25519PublicKey(base64: try json.decode(String.self, at: "peer")) else {
            throw PayloadIDs.violation("e2ee.repairChannel.peer")
        }
        self.peer = peer
        user = try json.decode(UserId.self, at: "user")
        switch try json.decode(String.self, at: "stage") {
        case "resolve":
            stage = .resolve
        case "claim":
            stage = .claim(try json.decode(ToDeviceRecipient.self, at: "device"))
        case "claimed":
            guard let key = try? Curve25519PublicKey(base64: try json.decode(String.self, at: "key")) else {
                throw PayloadIDs.violation("e2ee.repairChannel.key")
            }
            stage = .claimed(try json.decode(ToDeviceRecipient.self, at: "device"), key)
        case "frozen":
            stage = .frozen(try json.decode(ToDeviceRecipient.self, at: "device"), try json.decode(FrozenToDevice.self, at: "frozen"))
        default:
            throw PayloadIDs.violation("e2ee.repairChannel.stage")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [
            JSONObject.Member(key: "peer", value: .string(peer.base64)), JSONObject.Member(key: "user", value: user.jsonValue()),
        ])
        switch stage {
        case .resolve:
            object["stage"] = "resolve"
        case .claim(let device):
            object["stage"] = "claim"
            object["device"] = device.jsonValue()
        case .claimed(let device, let key):
            object["stage"] = "claimed"
            object["device"] = device.jsonValue()
            object["key"] = .string(key.base64)
        case .frozen(let device, let frozen):
            object["stage"] = "frozen"
            object["device"] = device.jsonValue()
            object["frozen"] = frozen.jsonValue()
        }
        return .object(object)
    }

    /// The same repair at `stage`.
    func at(_ stage: RepairStage) -> RepairChannelPayload {
        RepairChannelPayload(peer: peer, user: user, stage: stage)
    }
}

/// How far a channel repair got.
package enum RepairStage: Sendable, Hashable {
    /// The peer's device is not resolved from its identity key yet.
    case resolve
    /// The device is known; a key is to be claimed.
    case claim(ToDeviceRecipient)
    /// A key was claimed; the session and the dummy are to be created.
    case claimed(ToDeviceRecipient, Curve25519PublicKey)
    /// The dummy is frozen and is to be sent.
    case frozen(ToDeviceRecipient, FrozenToDevice)
}

/// The steps of `e2ee.repairChannel`.
package enum RepairChannelStep: String, IntentStep {
    /// Finds the peer's device by its identity key (local).
    case resolve
    /// `POST /keys/claim` for the device (remote).
    case claim
    /// Creates the session, encrypts `m.dummy`, resets the device's shares and freezes the request (local,
    /// freezing).
    case establish
    /// `PUT /sendToDevice/m.room.encrypted/{txnId}` (remote).
    case send
}
