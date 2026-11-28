package import FabricCore
package import FabricJSON
package import FabricStore

/// Why an intent waits for the user or for repair (backbone 4.3), persisted in `intent.park_reason`.
package enum ParkReason: Sendable, Hashable, JSONCodable {
    /// User-interactive authentication.
    case interactiveAuthRequired
    /// The trust policy blocks it (C69).
    case blockedByPolicy
    /// The session ended; resumes after sign-in on the same device.
    case signedOut
    /// The account is locked or suspended: only the refused intent parks, and `RestrictedWorkRelease` reopens it
    /// when the restriction lifts (a request succeeding after a lock, a probe succeeding after a suspension) or
    /// the user retries.
    case accountRestricted
    /// A dependency failed.
    case dependencyFailed(IntentID)
    /// The store cannot be written (corruption); resumes after repair.
    case storageUnavailable
    /// A shared-document edit must change an entry the server's current value does not let Fabric
    /// decode (C22 forbids writing then; DC 13.2).
    case documentNeedsAttention(SharedDocumentKey)
    /// The intent waited for a connection longer than its kind's bound (`IntentKind.connectivityBound`): it is held until
    /// the person sends it now or deletes it (DESIGN 3.12.3), so nothing goes out hours after it was sent unasked.
    case noConnection

    /// Whether the reason waits for the user, which only `.mayPark` kinds may return (lint L13).
    package var waitsForUser: Bool {
        switch self {
        case .interactiveAuthRequired, .blockedByPolicy, .documentNeedsAttention, .noConnection: true
        case .signedOut, .accountRestricted, .dependencyFailed, .storageUnavailable: false
        }
    }

    /// The JSON array form stored in `park_reason`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .interactiveAuthRequired: ["interactiveAuthRequired"]
        case .blockedByPolicy: ["blockedByPolicy"]
        case .signedOut: ["signedOut"]
        case .accountRestricted: ["accountRestricted"]
        case .dependencyFailed(let intent): ["dependencyFailed", .string(intent.description)]
        case .storageUnavailable: ["storageUnavailable"]
        case .documentNeedsAttention(let document): ["documentNeedsAttention", document.jsonValue()]
        case .noConnection: ["noConnection"]
        }
    }

    /// Decodes the JSON array form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw StoredReasonText.violation("work.parkReason.empty")
        }
        let rest = Array(parts.dropFirst())
        switch (try head.string(), rest.count) {
        case ("interactiveAuthRequired", 0): self = .interactiveAuthRequired
        case ("blockedByPolicy", 0): self = .blockedByPolicy
        case ("signedOut", 0): self = .signedOut
        case ("accountRestricted", 0): self = .accountRestricted
        case ("dependencyFailed", 1): self = .dependencyFailed(try StoredReasonText.intentID(rest[0]))
        case ("storageUnavailable", 0): self = .storageUnavailable
        case ("documentNeedsAttention", 1): self = .documentNeedsAttention(try SharedDocumentKey(json: rest[0]))
        case ("noConnection", 0): self = .noConnection
        default: throw StoredReasonText.violation("work.parkReason.unknown")
        }
    }
}

/// Why an intent failed for good (backbone 4.3), persisted in `intent.terminal_reason`.
///
/// `localFault` is the terminal reason of the `failAsLocalFault` decision of backbone 4.6 (a Fabric bug,
/// logged at `fault`), which the frozen sketch has no case for. `concurrentEditing` and `preconditionFailed`
/// are DC 13.2's two typed ends of a shared-document edit, added under backbone 10.5 (W4.2): the frozen
/// sketch had no case for either, and folding them into `rejected` or `gaveUp` would show the user a server
/// rejection or a give-up where another device's edit is the cause. `notPermittedByServer` is added under backbone
/// 10.5 (CR-W5-12): an account operation the account's server does not allow (owner decision 15) ends without
/// sending anything, which neither the server's rejection nor a Fabric bug describes.
package enum TerminalReason: Sendable, Hashable, JSONCodable {
    /// The server rejected it with this code.
    case rejected(ErrorCode)
    /// A kind whose retry profile gives up (`bestEffort`, `roomSend`) ran out of attempts on transient failures.
    case gaveUp
    /// The user cancelled it.
    case cancelled
    /// A Fabric bug stopped it (`FailureClass.localFault`).
    case localFault
    /// A shared-document edit was overwritten by another writer after each of its five merge rounds
    /// (DC 13.2 `verify`), so the user decides whether to try again.
    case concurrentEditing
    /// A shared-document patch's precondition does not hold against the latest server copy (DC 13.2, 13.3):
    /// the edit ended without a write, and the calling kind decides what that means. A send confined to unencrypted
    /// rooms whose room is encrypted (`sync.sendRoomEvent`'s confinement, agent access 4.10) ends so too, unsent.
    case preconditionFailed
    /// The account's server does not allow the request (its capabilities, its advertised versions, or OAuth 2.0
    /// account management), so it ended before anything was sent; the account-management policy names the fact.
    case notPermittedByServer
    /// The server accepted the request, but reading its effect back does not show it (a deleted device the server
    /// still lists): the request is not sent again, since the server already took it, and the user is told.
    case notConfirmed

    /// The stored form with what the server said in refusing after the code (C-426), and after that the account limit it
    /// refused for (C-303, `{"can_upgrade": …, "info_uri": …}`, the words then null when it said none); both only go with
    /// `rejected`. A build from before reads a three- or four-element refusal as unreadable, so the row is foreign there.
    package func jsonValue(saying words: UserText?, limit: RefusalLimit? = nil) -> JSONValue {
        guard case .rejected(let code) = self, words != nil || limit != nil else {
            return jsonValue()
        }
        let said: JSONValue = words?.storedJSON() ?? .null
        guard let limit else {
            return ["rejected", code.jsonValue(), said]
        }
        var members = [JSONObject.Member(key: "can_upgrade", value: .bool(limit.raisable))]
        if let info = limit.info {
            members.append(JSONObject.Member(key: "info_uri", value: .string(info)))
        }
        return ["rejected", code.jsonValue(), said, .object(JSONObject(members: members))]
    }

    /// What the server said in refusing, as `jsonValue(saying:limit:)` stored it after the code; nil for any other text.
    package static func serverWords(stored text: String?) -> UserText? {
        guard let parts = refusalParts(stored: text), parts.count >= 3 else {
            return nil
        }
        return try? UserText(json: parts[2])
    }

    /// The account limit the server refused for, as `jsonValue(saying:limit:)` stored it last; nil for any other text.
    package static func refusalLimit(stored text: String?) -> RefusalLimit? {
        guard let parts = refusalParts(stored: text), parts.count == 4, let raisable = try? parts[3].decode(Bool.self, at: "can_upgrade")
        else {
            return nil
        }
        let info = try? parts[3].decode(String.self, at: "info_uri")
        return RefusalLimit(raisable: raisable, info: info)
    }

    /// The elements of a stored refusal, nil for anything else.
    private static func refusalParts(stored text: String?) -> [JSONView]? {
        guard let text, let document = try? JSONDocument.parse(Array(text.utf8)), let parts = try? document.root.elements(),
            (try? parts.first?.string()) == "rejected"
        else {
            return nil
        }
        return parts
    }

    /// The JSON array form stored in `terminal_reason`; a refusal's words after its code are read by
    /// `serverWords(stored:)`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .rejected(let code): ["rejected", code.jsonValue()]
        case .gaveUp: ["gaveUp"]
        case .cancelled: ["cancelled"]
        case .localFault: ["localFault"]
        case .concurrentEditing: ["concurrentEditing"]
        case .preconditionFailed: ["preconditionFailed"]
        case .notPermittedByServer: ["notPermittedByServer"]
        case .notConfirmed: ["notConfirmed"]
        }
    }

    /// Decodes the JSON array form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard let head = parts.first else {
            throw StoredReasonText.violation("work.terminalReason.empty")
        }
        let rest = Array(parts.dropFirst())
        switch (try head.string(), rest.count) {
        case ("rejected", 1), ("rejected", 2), ("rejected", 3): self = .rejected(try ErrorCode(json: rest[0]))
        case ("gaveUp", 0): self = .gaveUp
        case ("cancelled", 0): self = .cancelled
        case ("localFault", 0): self = .localFault
        case ("concurrentEditing", 0): self = .concurrentEditing
        case ("preconditionFailed", 0): self = .preconditionFailed
        case ("notPermittedByServer", 0): self = .notPermittedByServer
        case ("notConfirmed", 0): self = .notConfirmed
        default: throw StoredReasonText.violation("work.terminalReason.unknown")
        }
    }
}

/// Why a remote step's request failed, as the kind reports it (backbone 4.3 `runRemote`).
///
/// The failure was classified once where it happened (FabricNet, B5); the engine passes the class to
/// `RetryPolicy.decide` and never chooses a delay itself.
package enum RemoteFailure: Error, Sendable, Equatable {
    /// A classified failure. `.permanent` without a code is interpreted as `M_UNKNOWN`, and `.needsUser`
    /// without a reason parks `accountRestricted` (an interactive-auth challenge always arrives as
    /// `.needsUser(.interactiveAuthRequired)`, CR-W0-17); kinds that know more throw the cases below.
    case classified(FailureClass)
    /// A classified failure of a request that never left this Mac: the transport's own report (URLSession's task
    /// metrics, `RequestStart.notStarted`) shows no byte of it was written, as for a refused connection, no route or a
    /// name that did not resolve. Retried as `.classified` is; besides, an intent whose bytes are frozen keeps the
    /// proof that nothing of it left, so it stays cancellable (`IntentTransmission`).
    case notSent(FailureClass)
    /// A definitive rejection with the server's error code; the kind's `interpret` decides its meaning.
    case rejected(ErrorCode)
    /// The user must act before the step can proceed, with the reason the intent parks with.
    case needsUser(ParkReason)
}

/// The lifecycle state of an intent row (`intent.state`, backbone 4.2).
package enum IntentState: Int64, Sendable, Hashable, CaseIterable, PersistedCode {
    /// Runnable once its lane, dependencies and retry delay allow.
    case pending = 1
    /// Waiting for its effect to appear in the store.
    case awaitingObservation = 2
    /// Waiting for the user or for repair.
    case parked = 3
    /// Done; kept only by kinds that keep succeeded rows for display.
    case succeeded = 4
    /// Failed for good; kept until the user acts.
    case failed = 5
    /// Cancelled.
    case cancelled = 6
}

/// Helpers for the JSON arrays stored in reason columns.
enum StoredReasonText {
    /// A constraint violation with a stable rule name.
    static func violation(_ rule: String) -> JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: rule)))
    }

    /// An intent ID from its 32 hex digits.
    static func intentID(_ json: JSONView) throws(JSONDecodingError) -> IntentID {
        let digits = Array(try json.string().utf8)
        guard digits.count == 32 else {
            throw violation("work.intentID.length")
        }
        let bytes = stride(from: 0, to: 32, by: 2).compactMap { offset in
            UInt8(String(decoding: digits[offset..<offset + 2], as: UTF8.self), radix: 16)
        }
        do {
            return try IntentID(bytes: bytes)
        } catch {
            throw violation("work.intentID.hex")
        }
    }

    /// The compact text of a JSON value.
    static func text(_ value: JSONValue) -> String {
        String(decoding: value.encoded(), as: UTF8.self)
    }

    /// Parses stored text into a value of `T`.
    static func decode<T: JSONDecodable>(_ type: T.Type, _ text: String) throws(JSONDecodingError) -> T {
        let document: JSONDocument
        do {
            document = try JSONDocument.parse(Array(text.utf8))
        } catch {
            throw violation("work.storedText.grammar")
        }
        return try T(json: document.root)
    }
}
