package import FabricCore
package import FabricJSON

/// Ordering scope of an intent (backbone 4.3).
package enum Lane: Sendable, Hashable {
    /// No ordering constraint.
    case independent
    /// Strictly serial with others of the same key.
    case serial(LaneKey)

    /// The kind of lane, without its key, as kinds declare it for the L13 registration check.
    package var kind: LaneKind {
        switch self {
        case .independent: .independent
        case .serial(let key): key.kind
        }
    }

    /// The text stored in `intent.lane` and `command.lane`; `nil` for `.independent`, whose column is NULL
    /// (absence certain: the lane has no key).
    package var storedText: String? {
        switch self {
        case .independent: nil
        case .serial(let key): key.encoded
        }
    }
}

/// Keys of serial lanes (backbone 4.3). Each key has a `LaneClass`; a parked head blocks only its own lane,
/// and `automatic` lanes admit only kinds with `userParking == .never` (lint L13), so nothing that every
/// outbound operation waits for can sit behind a dismissed password prompt (attack R1-IC-02).
package enum LaneKey: Sendable, Hashable, JSONCodable {
    /// Room events of one room, in send order (userInteractive: a policy-blocked send parks in order, C69).
    case room(RoomId)
    /// Call signalling of one call, ordered among itself and never behind a parked room message (ES 1.6.4).
    case call(RoomId, CallID)
    /// In-room verification events of one room, in send order and never behind a parked room message: verification
    /// never depends on the sharing policy, and verifying a user is one way to release a message parked on that
    /// user's identity change (EI 1.18, 1.24; userInteractive, as the room-event send kind runs on it).
    case verification(RoomId)
    /// Edits of one shared server document (m.direct, push rules, a state key) (userInteractive).
    case sharedDocument(SharedDocumentKey)
    /// User-driven account security operations: identity operations, device deletion, password change,
    /// deactivation (userInteractive).
    case accountSecurity
    /// The user's own profile: display name, picture, time zone and the other profile fields, in the order they were
    /// made (userInteractive). A lane of its own, so a profile edit never waits behind an identity operation, a password
    /// change or a device's removal: an identity upload that waits for the person (a sign-in by SSO whose upload asks
    /// for authentication) or that the server keeps refusing held every Settings edit with no word (K11, 2026-11-18).
    case profile
    /// Renames of this account's devices, in the order they were made (userInteractive). A lane of its own: a rename asks
    /// for no authentication and touches no identity, so it never waits behind an identity operation, a password change
    /// or a device's removal.
    case deviceRenames
    /// A server administrator's locks and suspensions of other users, in the order they were made (userInteractive). A
    /// lane of its own, for the same reason.
    case administration
    /// The identity gate: the rollback-marker confirmation only (automatic, EI 1.7).
    case identityGate
    /// Cross-signing signature uploads after verification (automatic, EI 1.24).
    case signatureUploads

    /// The lane's kind without its key.
    package var kind: LaneKind {
        switch self {
        case .room: .room
        case .call: .call
        case .verification: .verification
        case .sharedDocument: .sharedDocument
        case .accountSecurity: .accountSecurity
        case .profile: .profile
        case .deviceRenames: .deviceRenames
        case .administration: .administration
        case .identityGate: .identityGate
        case .signatureUploads: .signatureUploads
        }
    }

    /// The lane's class (backbone 4.3), the same as its kind's `ordering`.
    package var laneClass: LaneClass {
        switch self {
        case .room, .call, .verification, .sharedDocument, .accountSecurity, .profile, .deviceRenames, .administration: .userInteractive
        case .identityGate, .signatureUploads: .automatic
        }
    }

    /// The persisted text: the JSON array `[kind, parts...]`, deterministic, so equal keys store equal text
    /// and SQL compares lanes by `=`; identifiers keep their exact bytes.
    package var encoded: String {
        String(decoding: jsonValue().encoded(), as: UTF8.self)
    }

    /// Decodes stored text written by `encoded`.
    package init(encoded text: String) throws(LaneDecodingError) {
        do {
            self = try LaneKey(json: try JSONDocument.parse(Array(text.utf8)).root)
        } catch {
            throw .malformed(text)
        }
    }

    /// The JSON array form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .room(let room): [.string(LaneKind.room.name), room.jsonValue()]
        case .call(let room, let call): [.string(LaneKind.call.name), room.jsonValue(), call.jsonValue()]
        case .verification(let room): [.string(LaneKind.verification.name), room.jsonValue()]
        case .sharedDocument(let document): [.string(LaneKind.sharedDocument.name), document.jsonValue()]
        case .accountSecurity: [.string(LaneKind.accountSecurity.name)]
        case .profile: [.string(LaneKind.profile.name)]
        case .deviceRenames: [.string(LaneKind.deviceRenames.name)]
        case .administration: [.string(LaneKind.administration.name)]
        case .identityGate: [.string(LaneKind.identityGate.name)]
        case .signatureUploads: [.string(LaneKind.signatureUploads.name)]
        }
    }

    /// Decodes the JSON array form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.lane.empty")))
        }
        let name = try head.string()
        let rest = Array(parts.dropFirst())
        switch (LaneKind(name: name), rest.count) {
        case (.room, 1): self = .room(try RoomId(json: rest[0]))
        case (.call, 2): self = .call(try RoomId(json: rest[0]), try CallID(json: rest[1]))
        case (.verification, 1): self = .verification(try RoomId(json: rest[0]))
        case (.sharedDocument, 1): self = .sharedDocument(try SharedDocumentKey(json: rest[0]))
        case (.accountSecurity, 0): self = .accountSecurity
        case (.profile, 0): self = .profile
        case (.deviceRenames, 0): self = .deviceRenames
        case (.administration, 0): self = .administration
        case (.identityGate, 0): self = .identityGate
        case (.signatureUploads, 0): self = .signatureUploads
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "work.lane.unknown")))
        }
    }
}

/// Whether a lane may hold kinds that park on the user (backbone 4.3).
package enum LaneClass: Sendable, Hashable {
    /// Only `userParking == .never` kinds.
    case automatic
    /// Any kind; its parked head is visible as "needs your attention" with the lane's waiting count.
    case userInteractive
}

/// A lane without its key: what an intent kind declares in `permittedLanes`, so registration can refuse a
/// kind that may park on the user in an automatic lane before any intent exists (lint L13).
package enum LaneKind: Sendable, Hashable, CaseIterable {
    /// `Lane.independent`.
    case independent
    /// `LaneKey.room`.
    case room
    /// `LaneKey.call`.
    case call
    /// `LaneKey.verification`.
    case verification
    /// `LaneKey.sharedDocument`.
    case sharedDocument
    /// `LaneKey.accountSecurity`.
    case accountSecurity
    /// `LaneKey.profile`.
    case profile
    /// `LaneKey.deviceRenames`.
    case deviceRenames
    /// `LaneKey.administration`.
    case administration
    /// `LaneKey.identityGate`.
    case identityGate
    /// `LaneKey.signatureUploads`.
    case signatureUploads

    /// How intents of this lane kind are ordered.
    ///
    /// The call lane is `userInteractive`: DC's room-event send kind runs on it (DC 12.1) and may park
    /// `blockedByPolicy`, so an automatic call lane would refuse the one kind it exists for; it is still never
    /// behind a parked room message because it is a lane of its own.
    package var ordering: LaneOrdering {
        switch self {
        case .independent: .independent
        case .room, .call, .verification, .sharedDocument, .accountSecurity, .profile, .deviceRenames, .administration: .serial(.userInteractive)
        case .identityGate, .signatureUploads: .serial(.automatic)
        }
    }

    /// The name used as the first element of a stored lane key.
    package var name: String {
        switch self {
        case .independent: "independent"
        case .room: "room"
        case .call: "call"
        case .verification: "verification"
        case .sharedDocument: "sharedDocument"
        case .accountSecurity: "accountSecurity"
        case .profile: "profile"
        case .deviceRenames: "deviceRenames"
        case .administration: "administration"
        case .identityGate: "identityGate"
        case .signatureUploads: "signatureUploads"
        }
    }

    /// The lane kind named `name`; `nil` for a name this build does not know.
    init?(name: String) {
        guard let kind = LaneKind.allCases.first(where: { $0.name == name }) else {
            return nil
        }
        self = kind
    }

    /// The lane kind of stored lane text, read from the first element of its JSON array; `nil` when the text
    /// is not a lane this build knows (a newer build's lane).
    init?(storedText text: String) {
        guard let document = try? JSONDocument.parse(Array(text.utf8)),
            let head = try? document.root.elements().first,
            let name = try? head.string()
        else {
            return nil
        }
        self.init(name: name)
    }
}

/// How a lane kind orders its intents.
package enum LaneOrdering: Sendable, Hashable {
    /// No ordering; a parked intent blocks nothing, so any kind may run here.
    case independent
    /// Serial lanes of this class.
    case serial(LaneClass)
}

/// Why stored lane text could not be read.
package enum LaneDecodingError: Error, Sendable, Equatable {
    /// The text is not a lane key this build knows.
    case malformed(String)
}
