package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// Which devices receive room keys (EI 1.18; an account setting with a per-room override): the one sharing
/// policy of the subsystem (E8).
///
/// The account's default is the spec's (owner decision 15; `end_to_end_encryption.md`, "Clients SHOULD NOT send
/// encrypted to-device messages, such as room keys ... to non-cross-signed devices by default"): only devices their
/// owner cross-signed receive keys, and every other device gets an `m.unverified` withheld notice, which also blocks
/// device injection by a server (C64). The user may loosen it to `crossSignedOrIdentityless`, which also shares with
/// every device of a user who publishes no cross-signing identity (clients without cross-signing, such as nio), or
/// tighten it to `verifiedUsersOnly`, account-wide or for one room (`SharingPolicyCommand`, `StoredSharingPolicy`), or open
/// it to `allDevices`, every device of every member whether or not its owner verified it, which sends no `m.unverified`
/// notice (a change of identity still blocks a send, C69). Widening the choice catches the refused devices up from the
/// first message they were refused (`ShareCatchUp`).
///
/// The stored code of each case (`sharing_policy_*.policy`) and its command name never change.
///
/// ```swift
/// switch policy.evaluate(DeviceStanding(identity: .publishes(pin: .pinned), crossSigning: .notCrossSigned)) {
/// case .share: ...
/// case .withhold(let code): ...   // m.unverified
/// }
/// ```
package enum SharingPolicy: Int64, PersistedCode, CaseIterable, Sendable, Hashable {
    /// Cross-signed devices of users with an identity, and all devices of users with no identity.
    case crossSignedOrIdentityless = 1
    /// Only devices cross-signed by their owner (the spec's recommended default, the account default).
    case crossSignedOnly = 2
    /// Only devices of users this account verified, cross-signed by them.
    case verifiedUsersOnly = 3
    /// Every device of every member, verified or not (the most open choice, never the default): a device its owner did not
    /// verify reads what is sent, and anyone who gets into a person's account can add such a device.
    case allDevices = 4

    /// The policy of an account that never chose one, and of a room without an override in such an account (owner
    /// decision 15): the one place the default is named.
    package static let accountDefault = SharingPolicy.crossSignedOnly

    /// The policy's name in a command payload.
    package var name: String {
        switch self {
        case .crossSignedOrIdentityless: "crossSignedOrIdentityless"
        case .crossSignedOnly: "crossSignedOnly"
        case .verifiedUsersOnly: "verifiedUsersOnly"
        case .allDevices: "allDevices"
        }
    }

    /// The policy named `name`; a name this build does not know is refused.
    package init(name: String) throws(JSONDecodingError) {
        guard let policy = Self.allCases.first(where: { $0.name == name }) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.sharingPolicy.policy")))
        }
        self = policy
    }

    /// Whether a device of the given standing receives the key.
    package func evaluate(_ standing: DeviceStanding) -> DeviceVerdict {
        evaluate(identity: standing.identity) { standing.crossSigning }
    }

    /// Whether a device whose owner has `identity` receives the key; `signing` is asked only when the verdict
    /// depends on it, so a user without an identity under the default policy costs no signature check.
    package func evaluate<Failure: Error>(identity: UserIdentityStanding, signing: () throws(Failure) -> DeviceSigning)
        throws(Failure) -> DeviceVerdict
    {
        switch (self, identity) {
        case (.allDevices, _):
            return .share
        case (.crossSignedOrIdentityless, .noIdentity):
            return .share
        case (.crossSignedOrIdentityless, .publishes), (.crossSignedOnly, _), (.verifiedUsersOnly, .publishes(.verified)):
            return try signing() == .crossSigned ? .share : .withhold(.unverified)
        case (.verifiedUsersOnly, .publishes), (.verifiedUsersOnly, .noIdentity):
            return .withhold(.unverified)
        }
    }
}

/// What the policy needs to know about one device: its owner's identity and whether the owner cross-signed it.
package struct DeviceStanding: Sendable, Hashable {
    /// The owner's cross-signing identity.
    package let identity: UserIdentityStanding
    /// Whether the device carries a valid signature by the owner's self-signing key.
    package let crossSigning: DeviceSigning

    /// A standing from its parts.
    package init(identity: UserIdentityStanding, crossSigning: DeviceSigning) {
        self.identity = identity
        self.crossSigning = crossSigning
    }
}

/// A user's cross-signing identity as the policy reads it (EI 1.14, 1.23): an invalid identity counts as none,
/// with the warning the trust graph shows.
package enum UserIdentityStanding: Sendable, Hashable {
    /// No valid master key is published.
    case noIdentity
    /// A valid master key is published; the pin records what this account knows about it.
    case publishes(IdentityPinStanding)
}

/// This account's pin of a user's master key (`identity_pin`, EI 1.23).
///
/// The trust graph (EI 1.23) writes the pins; the encryption service only reads them, to block sends to a
/// changed identity (C69) and to apply `verifiedUsersOnly`.
package enum IdentityPinStanding: Sendable, Hashable {
    /// No pin recorded yet.
    case unpinned
    /// Pinned on first sight.
    case pinned
    /// Verified by this account.
    case verified
    /// The pinned (unverified) identity changed and the change is not acknowledged.
    case changedUnacknowledged
    /// A verified identity changed.
    case verifiedThenChanged
}

/// Whether a device is cross-signed by its owner.
package enum DeviceSigning: Sendable, Hashable {
    /// Signed by the owner's current, valid self-signing key.
    case crossSigned
    /// No valid signature by a valid self-signing key.
    case notCrossSigned
}

/// What the policy decides for one device.
package enum DeviceVerdict: Sendable, Hashable {
    /// The device receives the key.
    case share
    /// The key is withheld with this code.
    case withhold(WithheldCode)
}

/// The account's sharing policy for a room: the account setting with its per-room override (EI 1.18), read in the
/// transaction that plans a share. Production reads the store (`StoredSharingPolicy`); a composition without a
/// setting store answers one fixed policy (`FixedSharingPolicy`).
package protocol SharingPolicySource: Sendable {
    /// The policy that applies to `room`.
    func policy(for room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SharingPolicy
}

/// One policy everywhere: the source of a composition that keeps no setting (unit, interop and integration units that
/// build the encryption service over their own parts), which names its policy explicitly (owner decision 15: a test
/// with a peer that does not cross-sign chooses `crossSignedOrIdentityless` or cross-signs the peer).
package struct FixedSharingPolicy: SharingPolicySource {
    /// The policy answered.
    private let fixed: SharingPolicy

    /// A source answering `policy` for every room.
    package init(_ policy: SharingPolicy) {
        fixed = policy
    }

    /// The fixed policy.
    package func policy(for room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SharingPolicy {
        fixed
    }
}

/// The stored result of the policy for one send (C69).
///
/// JSON form `{"outcome": "allDevices"}` or `{"outcome": "withheld", "devices": [...]}`.
package enum PolicyOutcome: Sendable, Equatable, JSONCodable {
    /// Every recipient device receives the key.
    case allDevices
    /// Keys are withheld from these devices with these codes (policy exclusions and `m.no_olm`).
    case withheldFrom([WithheldDevice])

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "outcome") {
        case "allDevices":
            self = .allDevices
        case "withheld":
            self = .withheldFrom(
                try json.member("devices").elements().map { view throws(JSONDecodingError) in try WithheldDevice(json: view) })
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.policyOutcome")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .allDevices: ["outcome": "allDevices"]
        case .withheldFrom(let devices): ["outcome": "withheld", "devices": .array(devices.map { $0.jsonValue() })]
        }
    }
}

/// One device, or every device of a user whose list never arrived, that a send's key is withheld from.
///
/// JSON form `{"user": id, "device": id or "*", "code": "m.unverified"}`.
package struct WithheldDevice: Sendable, Hashable, JSONCodable {
    /// The owner.
    package let user: UserId
    /// The device, or every device of a deferred recipient.
    package let target: DeviceTarget
    /// The withheld code sent.
    package let code: WithheldCode

    /// A withheld device from its parts.
    package init(user: UserId, target: DeviceTarget, code: WithheldCode) {
        self.user = user
        self.target = target
        self.code = code
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        user = try json.decode(UserId.self, at: "user")
        target = try DeviceTarget(wire: try json.decode(String.self, at: "device"))
        code = try json.decode(WithheldCode.self, at: "code")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["user": user.jsonValue(), "device": .string(target.wire), "code": code.jsonValue()]
    }
}

/// Why a send waits for the user (the send parks `blockedByPolicy` and holds its room lane, C69).
///
/// JSON form `{"block": "verifiedIdentityChanged" | "identityChangeUnacknowledged", "users": [...]}`.
package enum PolicyBlock: Sendable, Equatable, JSONCodable {
    /// A user the account verified now has a different master key.
    case verifiedIdentityChanged([UserId])
    /// A pinned (unverified) identity changed and the change is not acknowledged (spec lines 44 to 53).
    case identityChangeUnacknowledged([UserId])

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let users = try json.member("users").elements().map { view throws(JSONDecodingError) in try view.decode(UserId.self) }
        switch try json.decode(String.self, at: "block") {
        case "verifiedIdentityChanged": self = .verifiedIdentityChanged(users)
        case "identityChangeUnacknowledged": self = .identityChangeUnacknowledged(users)
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.policyBlock")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .verifiedIdentityChanged(let users):
            ["block": "verifiedIdentityChanged", "users": .array(users.map { $0.jsonValue() })]
        case .identityChangeUnacknowledged(let users):
            ["block": "identityChangeUnacknowledged", "users": .array(users.map { $0.jsonValue() })]
        }
    }
}
