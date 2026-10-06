internal import FabricCore
package import FabricJSON
package import FabricWork

/// The persisted state of the one `e2ee.confirmIdentity` intent (EI 1.7, 1.34): where the marker edit stands.
///
/// JSON forms:
/// `{"stage": "unfetched", "rounds": n}`,
/// `{"stage": "fetched", "latest": null | {...}, "rounds": n}`,
/// `{"stage": "frozen", "write": {...}, "store": hex, "w": n, "rounds": n}` and
/// `{"stage": "retiring", "reason": name}`.
/// The frozen stage keeps the patch it was merged from, so `verify` checks the effect of exactly that patch.
package struct ConfirmIdentityPayload: IntentPayload {
    /// The edit's stage.
    package let stage: MarkerEditStage
    /// The merge rounds already spent on copies another writer overwrote between our read and our write.
    package let rounds: MarkerEditRounds

    /// A payload from its parts.
    package init(stage: MarkerEditStage, rounds: MarkerEditRounds) {
        self.stage = stage
        self.rounds = rounds
    }

    /// A new intent: nothing fetched yet.
    package static let initial = ConfirmIdentityPayload(stage: .unfetched, rounds: .none)

    /// The idempotency key of the one live confirmation: a second boot-session change while one is live finds
    /// it, and the live one merges against the store as it is when it runs.
    package static let key = IdempotencyKey(kind: ConfirmIdentityKind.id, naturalText: "marker")

    /// The same rounds at another stage.
    func at(_ stage: MarkerEditStage) -> ConfirmIdentityPayload {
        ConfirmIdentityPayload(stage: stage, rounds: rounds)
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        rounds = try MarkerEditRounds(spent: json.decodeIfPresent(Int64.self, at: "rounds") ?? 0)
        switch try json.decode(String.self, at: "stage") {
        case "unfetched":
            stage = .unfetched
        case "fetched":
            stage = .fetched(try MarkerCopy(json: try json.member("latest")))
        case "frozen":
            let store = try json.decode(String.self, at: "store")
            let advance = MarkerAdvance(
                store: try MarkerStoreIdentity(payloadText: store), watermark: try CustodyWatermark(payload: try json.member("w")))
            stage = .frozen(try MarkerWrite(json: try json.member("write")), advance)
        case "retiring":
            stage = .retiring(try MarkerRetirement(json: try json.member("reason")))
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.confirmIdentity.stage")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        var object = JSONObject()
        switch stage {
        case .unfetched:
            object["stage"] = "unfetched"
        case .fetched(let latest):
            object["stage"] = "fetched"
            object["latest"] = latest.jsonValue()
        case .frozen(let write, let advance):
            object["stage"] = "frozen"
            object["write"] = write.jsonValue()
            object["store"] = .string(advance.store.text)
            object["w"] = advance.watermark.json
        case .retiring(let reason):
            object["stage"] = "retiring"
            object["reason"] = reason.jsonValue()
        }
        switch stage {
        case .unfetched, .fetched, .frozen: object["rounds"] = .number(JSONNumber(rounds.spent))
        case .retiring: break
        }
        return .object(object)
    }
}

/// Where the marker edit stands.
package enum MarkerEditStage: Sendable, Hashable {
    /// Nothing fetched yet (a new intent, or a rebase after a write whose outcome is unknown).
    case unfetched
    /// The latest copy `merge` decides on.
    case fetched(MarkerCopy)
    /// The content frozen for the one `PUT`, with the patch it applies.
    case frozen(MarkerWrite, MarkerAdvance)
    /// The precondition failed: the store is retired for this reason before the intent ends.
    case retiring(MarkerRetirement)
}

/// The merge rounds spent on overwritten copies; DC 13.2 allows five before the edit gives up.
package struct MarkerEditRounds: Sendable, Hashable {
    /// Rounds spent, 0 to `limit`.
    package let spent: Int64

    /// No round spent.
    package static let none = MarkerEditRounds(validated: 0)

    /// DC 13.2's bound.
    static let limit: Int64 = 5

    /// Validates a stored count.
    init(spent: Int64) throws(JSONDecodingError) {
        guard (0...Self.limit).contains(spent) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.confirmIdentity.rounds")))
        }
        self.spent = spent
    }

    /// Wraps a count known to be in range.
    private init(validated spent: Int64) {
        self.spent = spent
    }

    /// The count after one more overwritten copy, or `exhausted` at the bound.
    func afterOverwrite() -> MarkerRoundsAfterOverwrite {
        spent < Self.limit ? .another(MarkerEditRounds(validated: spent + 1)) : .exhausted
    }
}

/// The rounds after an overwritten copy.
enum MarkerRoundsAfterOverwrite {
    /// Merge again with this count.
    case another(MarkerEditRounds)
    /// Every round was overwritten: the edit gives up.
    case exhausted
}

/// The steps of `e2ee.confirmIdentity` (DC 13.2 plus the retirement).
package enum ConfirmIdentityStep: String, IntentStep {
    /// `GET` the marker (remote).
    case fetchLatest
    /// Apply `advanceMarker` to the latest copy against the store's binding and freeze the write (local).
    case merge
    /// `PUT` the frozen content once (remote).
    case put
    /// `GET` the marker again and confirm the gate when it shows the patch (remote read-back).
    case verify
    /// Record the store's retirement in the registry (remote, outside the store).
    case retire
}

/// What a remote step of `e2ee.confirmIdentity` returned.
package enum ConfirmIdentityResponse: Sendable, Equatable {
    /// The marker as the server holds it now.
    case latest(MarkerCopy)
    /// The server accepted the `PUT`.
    case written
    /// The registry shows the store retired.
    case retirementRecorded
}

/// A store identity read back from a payload.
extension MarkerStoreIdentity {
    /// Validates 32 lowercase hexadecimal digits, the only spelling `init(_:)` writes.
    init(payloadText text: String) throws(JSONDecodingError) {
        let hex = Set("0123456789abcdef".utf8)
        guard text.utf8.count == 32, text.utf8.allSatisfy(hex.contains) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.confirmIdentity.store")))
        }
        self.init(validatedText: text)
    }
}
