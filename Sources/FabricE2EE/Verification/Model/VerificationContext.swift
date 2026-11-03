package import FabricCore
package import FabricCrypto
package import FabricJSON
package import FabricProtocol

/// Everything the pure transition function reads besides the phase and the input (EI 1.24): the flow's
/// identity, the keys stored for both sides, what this device holds, and the flow's own ephemeral secrets.
///
/// The service builds it from the store inside the transaction that applies the input, so a transition never
/// reads anything that could change under it; tests build it directly.
package struct VerificationContext: Sendable {
    /// The flow.
    package let flow: FlowIdentity
    /// This device.
    package let own: OwnParty
    /// What the store holds about the peer user.
    package let peer: PeerSnapshot
    /// What this device can sign with and whether it can act as a verifier.
    package let standing: OwnStanding
    /// The flow's ephemeral key and QR secret.
    package let secrets: FlowSecrets
    /// The verification methods this device supports.
    package let supportedMethods: [VerificationMethod]

    /// A context from its parts.
    package init(
        flow: FlowIdentity, own: OwnParty, peer: PeerSnapshot, standing: OwnStanding, secrets: FlowSecrets,
        supportedMethods: [VerificationMethod]
    ) {
        self.flow = flow
        self.own = own
        self.peer = peer
        self.standing = standing
        self.secrets = secrets
        self.supportedMethods = supportedMethods
    }

    /// The route every event of the flow carries.
    var route: VerificationRoute {
        switch flow.transport {
        case .toDevice:
            return .toDevice(transactionId: flow.id.rawValue)
        case .inRoom:
            guard let event = try? EventId(flow.id.rawValue) else {
                return .toDevice(transactionId: flow.id.rawValue)
            }
            return .inRoom(requestEventId: event)
        }
    }

    /// Whether the peer is another device of this account.
    var isOwnDeviceFlow: Bool {
        flow.peerUser == own.user
    }
}

/// The identity of one flow and what is fixed about it so far.
package struct FlowIdentity: Sendable, Equatable {
    /// The flow ID.
    package let id: FlowID
    /// How its events travel.
    package let transport: FlowTransport
    /// Whether this device started it.
    package let role: FlowRole
    /// The peer user.
    package let peerUser: UserId
    /// The peer device, once one answered (or the device a legacy start went to).
    package let peerDevice: DeviceId?
    /// The keys fixed when a method started.
    package let pinned: PinnedKeys?

    /// An identity from its parts.
    package init(
        id: FlowID, transport: FlowTransport, role: FlowRole, peerUser: UserId, peerDevice: DeviceId?, pinned: PinnedKeys?
    ) {
        self.id = id
        self.transport = transport
        self.role = role
        self.peerUser = peerUser
        self.peerDevice = peerDevice
        self.pinned = pinned
    }
}

/// How a flow's events travel.
package enum FlowTransport: Sendable, Hashable {
    /// To-device messages: own devices, and legacy peers such as nio (N1).
    case toDevice
    /// Events in a DM room with another user.
    case inRoom(RoomId)
}

/// Whether this device started a flow (`verification_flow.role`).
package enum FlowRole: Int64, Sendable, Hashable, CaseIterable {
    /// It sent the request (or the legacy start).
    case initiator = 1
    /// It received them.
    case responder = 2
}

/// The keys fixed at the start of a method (spec "fix the keys being verified", C70): the peer device's
/// Ed25519 key and, when the peer publishes one, its master key, as stored from `/keys/query`, never as claimed
/// in messages.
package struct PinnedKeys: Sendable, Equatable, JSONCodable {
    /// The peer device.
    package let device: DeviceId
    /// Its Ed25519 key.
    package let deviceKey: Ed25519PublicKey
    /// The peer user's valid master key, when published.
    package let masterKey: Ed25519PublicKey?

    /// Keys from their parts.
    package init(device: DeviceId, deviceKey: Ed25519PublicKey, masterKey: Ed25519PublicKey?) {
        self.device = device
        self.deviceKey = deviceKey
        self.masterKey = masterKey
    }

    /// Decodes `{"device": id, "ed25519": b64, "master": b64?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        device = try json.decode(DeviceId.self, at: "device")
        do {
            deviceKey = try Ed25519PublicKey(base64: try json.decode(String.self, at: "ed25519"))
            masterKey = try json.decodeIfPresent(String.self, at: "master").map { text throws(KeyValidationError) in
                try Ed25519PublicKey(base64: text)
            }
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.pinnedKeys.key")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject(members: [
            JSONObject.Member(key: "device", value: device.jsonValue()),
            JSONObject.Member(key: "ed25519", value: .string(deviceKey.base64)),
        ])
        if let masterKey {
            object["master"] = .string(masterKey.base64)
        }
        return .object(object)
    }

    /// The key IDs the peer's MAC may name, with the stored key each must match.
    var macKeys: [String: Ed25519PublicKey] {
        var keys = ["ed25519:\(device.rawValue)": deviceKey]
        if let masterKey {
            keys["ed25519:\(masterKey.base64)"] = masterKey
        }
        return keys
    }
}

/// This device as a flow party.
package struct OwnParty: Sendable, Equatable {
    /// The account's user.
    package let user: UserId
    /// This device.
    package let device: DeviceId
    /// This device's Ed25519 key.
    package let deviceKey: Ed25519PublicKey

    /// A party from its parts.
    package init(user: UserId, device: DeviceId, deviceKey: Ed25519PublicKey) {
        self.user = user
        self.device = device
        self.deviceKey = deviceKey
    }
}

/// What the store holds about the peer user when the input is applied.
package struct PeerSnapshot: Sendable, Equatable {
    /// The peer's listed devices with unchanged keys, by ID.
    package let devices: [DeviceId: PeerDevice]
    /// The peer user's valid master key, when published.
    package let masterKey: Ed25519PublicKey?
    /// Every cross-signing public key the peer publishes (valid or not), as unpadded Base64, for the device-ID
    /// collision check.
    package let crossSigningKeys: Set<String>
    /// Whether `devices` is the server's last answer for the peer or a query that may list more is due.
    package let listing: PeerListing

    /// A snapshot from its parts, its list the server's last answer.
    package init(devices: [DeviceId: PeerDevice], masterKey: Ed25519PublicKey?, crossSigningKeys: Set<String>) {
        self.init(devices: devices, masterKey: masterKey, crossSigningKeys: crossSigningKeys, listing: .answered)
    }

    /// A snapshot from its parts.
    package init(devices: [DeviceId: PeerDevice], masterKey: Ed25519PublicKey?, crossSigningKeys: Set<String>, listing: PeerListing) {
        self.devices = devices
        self.masterKey = masterKey
        self.crossSigningKeys = crossSigningKeys
        self.listing = listing
    }

    /// Whether one of the peer's device IDs equals one of its cross-signing keys.
    var hasKeyCollision: Bool {
        devices.keys.contains { crossSigningKeys.contains($0.rawValue) }
    }
}

/// How current the stored device list of the peer user is (EI 1.14).
package enum PeerListing: Sendable, Equatable {
    /// The list is followed and a `/keys/query` for it is due (`neverQueried` or `dirty`): its answer may list devices
    /// the store does not hold yet.
    case queryDue
    /// The list is the server's last answer (`fresh`), or no query of it is due (`failing`, not followed).
    case answered
}

/// One peer device as the flow needs it.
package struct PeerDevice: Sendable, Equatable {
    /// Its Ed25519 key.
    package let deviceKey: Ed25519PublicKey
    /// Whether its owner's current self-signing key signed it.
    package let signing: PeerSigning

    /// A device from its parts.
    package init(deviceKey: Ed25519PublicKey, signing: PeerSigning) {
        self.deviceKey = deviceKey
        self.signing = signing
    }
}

/// Whether a peer device is cross-signed by its owner's current self-signing key.
package enum PeerSigning: Sendable, Equatable {
    /// Signed: for an own device, it can act as a verifier.
    case crossSigned
    /// Not signed.
    case notCrossSigned
}

/// What this device holds and can do.
package struct OwnStanding: Sendable, Equatable {
    /// The account's valid published master key and whether this device trusts it.
    package let ownMaster: OwnMasterStanding
    /// Whether this device holds the self-signing private key matching the published key.
    package let selfSigning: KeyHolding
    /// Whether this device holds the user-signing private key matching the published key.
    package let userSigning: KeyHolding
    /// Whether a key backup version is known (its key is then requested in self-verification).
    package let backup: BackupKnowledge

    /// A standing from its parts.
    package init(ownMaster: OwnMasterStanding, selfSigning: KeyHolding, userSigning: KeyHolding, backup: BackupKnowledge) {
        self.ownMaster = ownMaster
        self.selfSigning = selfSigning
        self.userSigning = userSigning
        self.backup = backup
    }

    /// The own master key this device vouches for in its MAC and QR codes: only a trusted one.
    var trustedOwnMaster: Ed25519PublicKey? {
        if case .trusted(let key) = ownMaster {
            return key
        }
        return nil
    }

    /// The own published master key, trusted or not.
    var publishedOwnMaster: Ed25519PublicKey? {
        switch ownMaster {
        case .trusted(let key), .untrusted(let key): key
        case .noIdentity: nil
        }
    }
}

/// Whether a private key is held.
package enum KeyHolding: Sendable, Equatable {
    /// Held, and it derives the published public key.
    case held
    /// Not held (or it no longer matches the published key).
    case notHeld
}

/// What this device knows of the server's key backup version, which decides whether self-verification asks for the backup
/// key and whether it waits for it (EI 1.24 step 2, 1.27).
package enum BackupKnowledge: Sendable, Equatable {
    /// The server has a backup version this device read: the backup key is asked for and waited for.
    case versionKnown
    /// This device has not read the server's version yet (a new device verified before its acquisition read answered): the
    /// backup key is asked for, since the verified device will not offer it again, but not waited for, since there may be
    /// no backup at all.
    case notYetRead
    /// The server has no backup version: the backup key is not asked for.
    case noVersion
}

/// The flow's own secrets, generated when the flow is created and sealed with its phase.
package struct FlowSecrets: Sendable, CustomReflectable {
    /// The ephemeral Curve25519 key of the SAS exchange.
    package let ephemeral: Curve25519PrivateKey
    /// The shared secret of a QR code this device shows.
    package let qrSecret: QRSharedSecret

    /// Secrets from their parts.
    package init(ephemeral: Curve25519PrivateKey, qrSecret: QRSharedSecret) {
        self.ephemeral = ephemeral
        self.qrSecret = qrSecret
    }

    /// Fresh secrets from the system CSPRNG.
    package static func generate() throws(KeyValidationError) -> FlowSecrets {
        FlowSecrets(ephemeral: try Curve25519PrivateKey.generate(), qrSecret: QRSharedSecret.generate())
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}
