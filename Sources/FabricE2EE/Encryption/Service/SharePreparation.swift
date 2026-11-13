package import FabricCore
package import FabricJSON
package import FabricStore

/// The outcome of preparing key shares for one send (EI 1.17).
///
/// ```swift
/// switch try service.prepareShares(room: room, purpose: .roomEvent, send: id, in: &txn) {
/// case .ready(let session, let dependencies, let outcome): ...   // record them, then encrypt
/// case .waiting(let wait, let recheck): ...                      // show the wait, prepare again later
/// case .blocked(let block): ...                                  // park blockedByPolicy (C69)
/// case .notEncrypted(let decision): ...                          // decide again
/// case .failed(let failure): ...                                 // not sent, with its reason
/// }
/// ```
package enum SharePreparation: Sendable, Equatable {
    /// The send may encrypt with `session` after these intents succeed (`mustSucceedFirst`); the policy outcome
    /// is stored on the send.
    case ready(session: OutboundSessionRef, dependencies: [IntentID], outcome: PolicyOutcome)
    /// Prerequisites are pending; the send stays in `awaitObservation` with the stored wait and prepares again
    /// when `recheck` says.
    case waiting(ShareWait, recheck: ShareRecheck)
    /// The trust policy blocks the send until the user acts (C69).
    case blocked(PolicyBlock)
    /// The room's encryption no longer decides `encrypt` (the decision was bypassed, or the algorithm is
    /// unsupported): the send returns to the decision, which never chooses plaintext from this.
    case notEncrypted(EncryptionDecision)
    /// A wait that cannot be gone around passed its bound (`ShareBounds`): the send fails, and nothing is shared or
    /// sent for it unless the user tries again.
    case failed(ShareFailure)
}

/// Why a send's key shares gave up.
package enum ShareFailure: Sendable, Equatable {
    /// No answer from the server told its time, or the Mac's standing in, within `ShareBounds.serverTime`.
    case serverNotAnswering
    /// The identity gate was not confirmed within `ShareBounds.identityGate`.
    case identityUnconfirmed

    /// The case name, logged `.public`.
    var name: String {
        switch self {
        case .serverNotAnswering: "server not answering"
        case .identityUnconfirmed: "identity unconfirmed"
        }
    }
}

/// What a send's key shares wait for, stored on the send and shown with it (EI 1.17).
///
/// | Wait | Ends when | Bound |
/// |------|-----------|-------|
/// | `gateUnconfirmed` | identity gate `confirmed` (1.7) | 180 s, then the send fails (`identityUnconfirmed`) |
/// | `ownMembershipPending` | DC's store shows our join (C35) | DC's observation deadline |
/// | `membersIncomplete` | DC's member list is complete | DC's member fetch |
/// | `homeserverTimeUnknown` | a response was answered (its `Date`, or the Mac's clock standing in) | 180 s, then the send fails (`serverNotAnswering`) |
/// | `deviceListsQuerying` | every recipient's list is fresh | 10 s, then known devices, `m.no_olm` for the rest |
/// | `olmSessionsClaiming` | sessions exist or the claims ended | 10 s, then `m.no_olm` and a later share |
///
/// JSON form `{"wait": "<case>"}`, with `"users"` or `"devices"` for the last two.
package enum ShareWait: Sendable, Hashable, JSONCodable {
    /// The identity gate of this boot session is not confirmed (EI 1.7).
    case gateUnconfirmed
    /// Our own join is not observed yet.
    case ownMembershipPending
    /// The member list is not complete.
    case membersIncomplete
    /// No response was answered yet, so neither the homeserver's time nor the Mac's standing in for it is known,
    /// which session creation and rotation need (E9).
    case homeserverTimeUnknown
    /// These users' device lists are being queried.
    case deviceListsQuerying([UserId])
    /// Olm sessions with these devices are being claimed.
    case olmSessionsClaiming([DeviceAddress])

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "wait") {
        case "gateUnconfirmed": self = .gateUnconfirmed
        case "ownMembershipPending": self = .ownMembershipPending
        case "membersIncomplete": self = .membersIncomplete
        case "homeserverTimeUnknown": self = .homeserverTimeUnknown
        case "deviceListsQuerying":
            self = .deviceListsQuerying(
                try json.member("users").elements().map { view throws(JSONDecodingError) in try view.decode(UserId.self) })
        case "olmSessionsClaiming":
            self = .olmSessionsClaiming(
                try json.member("devices").elements().map { view throws(JSONDecodingError) in try DeviceAddress(json: view) })
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.shareWait")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .gateUnconfirmed: ["wait": "gateUnconfirmed"]
        case .ownMembershipPending: ["wait": "ownMembershipPending"]
        case .membersIncomplete: ["wait": "membersIncomplete"]
        case .homeserverTimeUnknown: ["wait": "homeserverTimeUnknown"]
        case .deviceListsQuerying(let users):
            ["wait": "deviceListsQuerying", "users": .array(users.map { $0.jsonValue() })]
        case .olmSessionsClaiming(let devices):
            ["wait": "olmSessionsClaiming", "devices": .array(devices.map { $0.jsonValue() })]
        }
    }
}

/// When a waiting send prepares its shares again.
///
/// A wait that ends by a store change (a query or claim recorded, the gate confirmed, the member list
/// completed) is re-evaluated on change; a bounded wait also ends when its bound expires, which no commit
/// announces, so it names the time left.
package enum ShareRecheck: Sendable, Equatable {
    /// Prepare again after the next relevant store change.
    case onStoreChange
    /// Prepare again after a store change or once this much time has passed, whichever comes first.
    case onStoreChangeOrAfter(Duration)
}

/// One device of one user, as waits and policy outcomes name it.
///
/// JSON form `{"user": id, "device": id}`.
package struct DeviceAddress: Sendable, Hashable, JSONCodable {
    /// The owner.
    package let user: UserId
    /// The device.
    package let device: DeviceId

    /// An address from its parts.
    package init(user: UserId, device: DeviceId) {
        self.user = user
        self.device = device
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        user = try json.decode(UserId.self, at: "user")
        device = try json.decode(DeviceId.self, at: "device")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["user": user.jsonValue(), "device": device.jsonValue()]
    }
}
