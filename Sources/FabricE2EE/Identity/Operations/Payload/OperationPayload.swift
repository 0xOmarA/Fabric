package import FabricAPI
internal import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The persisted state of one `e2ee.identityOperation` intent (EI 1.28): which operation, where its journal
/// stands, what the current phase has gathered, the facts earlier steps froze, and its interactive
/// authentication.
///
/// Everything here is public or already encrypted (key descriptions, ciphertexts of secrets under a
/// secret-storage key, signed public key objects); the secrets themselves are in the operation's sealed
/// material. A restart or handover resumes from the committed payload alone (Law 3): the frozen facts (the seen
/// default key, the stale sets, the new key's description, the signed uploads) make every retry send the same
/// bytes or rebuild them against the same decisions.
///
/// ```swift
/// let payload = IdentityOperationPayload(operation: id, kind: .resetIdentity)
/// ```
package struct IdentityOperationPayload: IntentPayload {
    /// The operation's own ID (the intent's ID and the journal row's key; a kind is never told the ID of the
    /// intent it runs).
    package let operation: IntentID
    /// The operation.
    package let kind: IdentityOperationKind
    /// The current phase.
    var position: OperationPosition
    /// What the current phase has gathered.
    var stage: PhaseStage
    /// What earlier phases froze.
    var facts: OperationFacts
    /// Where interactive authentication of the identity upload stands.
    var authentication: IdentityAuthentication
    /// The journal step that just committed: the next request reaches its crash point before it is sent
    /// (`e2ee.afterIdentityStep(k)`, `e2ee.afterCompensationStep(k)`), so a crash after any step is exercised.
    var pendingCrash: PendingCrash

    /// A new operation at its first phase.
    package init(operation: IntentID, kind: IdentityOperationKind) {
        self.operation = operation
        self.kind = kind
        position = .main(0)
        stage = .entering
        facts = OperationFacts()
        authentication = .notStarted
        pendingCrash = .none
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        operation = try OperationJSON.intentID(json.member("operation"))
        kind = try json.decode(IdentityOperationKind.self, at: "kind")
        position = try json.decode(OperationPosition.self, at: "position")
        stage = try json.decode(PhaseStage.self, at: "stage")
        facts = try json.decode(OperationFacts.self, at: "facts")
        authentication = try json.decode(IdentityAuthentication.self, at: "authentication")
        pendingCrash = try json.decode(PendingCrash.self, at: "pendingCrash")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        [
            "operation": .string(operation.description), "kind": kind.jsonValue(), "position": position.jsonValue(),
            "stage": stage.jsonValue(), "facts": facts.jsonValue(), "authentication": authentication.jsonValue(),
            "pendingCrash": pendingCrash.jsonValue(),
        ]
    }

    /// The UIA challenge the operation waits on, for the sheet to render (`IntentRecords.payload`).
    package var pendingChallenge: UIAChallenge? {
        guard case .awaitingUser(let challenge) = authentication else {
            return nil
        }
        return challenge
    }

    /// The payload moved to `position` with a fresh stage.
    func entering(_ position: OperationPosition) -> IdentityOperationPayload {
        var moved = self
        moved.position = position
        moved.stage = .entering
        return moved
    }

    /// The payload at another stage of the same phase.
    func at(_ stage: PhaseStage) -> IdentityOperationPayload {
        var moved = self
        moved.stage = stage
        return moved
    }

    /// The payload with its facts changed.
    func updatingFacts(_ change: (inout OperationFacts) -> Void) -> IdentityOperationPayload {
        var moved = self
        change(&moved.facts)
        return moved
    }
}

/// Which phase an operation is in: one of its program's steps, or one of the compensation steps that undo its
/// secret-storage entries after a concurrent reset (`compensating(k)`, EI 1.28).
enum OperationPosition: Sendable, Equatable, JSONCodable {
    /// The program step at this index.
    case main(Int)
    /// The compensation step at this index.
    case compensation(Int)

    /// Decodes `["main", i]` or `["compensation", i]`.
    init(json: JSONView) throws(JSONDecodingError) {
        let parts = try json.elements()
        guard parts.count == 2, let index = Int(exactly: try parts[1].int64()), index >= 0 else {
            throw OperationJSON.violation("position")
        }
        switch try parts[0].string() {
        case "main": self = .main(index)
        case "compensation": self = .compensation(index)
        default: throw OperationJSON.violation("position")
        }
    }

    /// Encodes the tagged form.
    func jsonValue() -> JSONValue {
        switch self {
        case .main(let index): ["main", .number(JSONNumber(Int64(index)))]
        case .compensation(let index): ["compensation", .number(JSONNumber(Int64(index)))]
        }
    }
}

/// A crash point due before the next request: the journal step (or compensation step) that just committed.
enum PendingCrash: Sendable, Equatable, JSONCodable {
    /// None due.
    case none
    /// Journal step k committed (`e2ee.afterIdentityStep(k)`).
    case afterStep(Int64)
    /// Compensation step k committed (`e2ee.afterCompensationStep(k)`).
    case afterCompensation(Int64)

    /// Decodes `null`, `["step", k]` or `["compensation", k]`.
    init(json: JSONView) throws(JSONDecodingError) {
        guard !json.isNull else {
            self = .none
            return
        }
        let parts = try json.elements()
        guard parts.count == 2 else {
            throw OperationJSON.violation("pendingCrash")
        }
        switch try parts[0].string() {
        case "step": self = .afterStep(try parts[1].int64())
        case "compensation": self = .afterCompensation(try parts[1].int64())
        default: throw OperationJSON.violation("pendingCrash")
        }
    }

    /// Encodes the tagged form.
    func jsonValue() -> JSONValue {
        switch self {
        case .none: .null
        case .afterStep(let number): ["step", .number(JSONNumber(number))]
        case .afterCompensation(let number): ["compensation", .number(JSONNumber(number))]
        }
    }

    /// The crash point, when one is due.
    var point: CrashPoint? {
        switch self {
        case .none: nil
        case .afterStep(let number): CrashPoint("e2ee.afterIdentityStep", index: Int(number))
        case .afterCompensation(let number): CrashPoint("e2ee.afterCompensationStep", index: Int(number))
        }
    }
}

/// The interactive authentication of the identity upload (EI 1.9, 1.28 step 2), persisted so a kill during
/// UIA resumes at the same session and a wrong password re-prompts without abandoning the operation.
package enum IdentityAuthentication: Sendable, Equatable, JSONCodable {
    /// No challenge yet.
    case notStarted
    /// The server's challenge waits for the user's answer.
    case awaitingUser(UIAChallenge)
    /// The next attempt carries this stage answer.
    case submitting(UIAAuthData)

    /// What follows `challenge`, the server's answer to the upload this authentication sent (EI 1.9): an automatic
    /// stage (`m.login.dummy`, `m.login.terms` without policies, `UIAPlanner.automaticAnswer`) is answered at once with
    /// the challenge's session, as a parked account operation answers it (`InteractiveAuthProgress.receiving`), so the
    /// sheet never sees a stage there is nothing to ask about. Everything else waits for the user, and so does an
    /// automatic stage the server lists again without having completed it, which the sheet's prompt then ends typed
    /// (`UIAImpasse.noProgress`) instead of sending it in a loop. Planning uses `SupportedAuthStages.parkedOperation`,
    /// the stages the sheet can finish.
    func receiving(_ challenge: UIAChallenge) -> IdentityAuthentication {
        if case .submitting(let previous) = self, let stage = Self.automaticStage(of: previous.stage), !challenge.completed.contains(stage) {
            return .awaitingUser(challenge)
        }
        guard let automatic = UIAPlanner.automaticAnswer(for: challenge, supported: .parkedOperation) else {
            return .awaitingUser(challenge)
        }
        return .submitting(UIAAuthData(session: challenge.session, stage: automatic))
    }

    /// The stage of an automatic answer, or `nil` for a stage the user answered.
    private static func automaticStage(of submission: UIAStageSubmission) -> AuthStageType? {
        switch submission {
        case .dummy: .dummy
        case .terms: .terms
        case .password, .registrationToken, .recaptcha, .emailIdentity, .msisdn, .oauth, .sso, .sessionOnly, .other: nil
        }
    }

    /// Decodes `{"state": ...}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "state") {
        case "notStarted": self = .notStarted
        case "awaitingUser": self = .awaitingUser(try json.decode(UIAChallenge.self, at: "challenge"))
        case "submitting": self = .submitting(try json.decode(UIAAuthData.self, at: "auth"))
        default: throw OperationJSON.violation("authentication")
        }
    }

    /// Encodes `{"state": ...}`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .notStarted: ["state": "notStarted"]
        case .awaitingUser(let challenge): ["state": "awaitingUser", "challenge": challenge.jsonValue()]
        case .submitting(let auth): ["state": "submitting", "auth": auth.jsonValue()]
        }
    }
}

/// JSON helpers of the payload types.
enum OperationJSON {
    /// A constraint violation named `e2ee.identityOperation.<rule>`.
    static func violation(_ rule: String) -> JSONDecodingError {
        JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.identityOperation.\(rule)")))
    }

    /// An intent ID from its 32 lower-case hex digits.
    static func intentID(_ json: JSONView) throws(JSONDecodingError) -> IntentID {
        let digits = Array(try json.string().utf8)
        guard digits.count == 32 else {
            throw violation("intentID")
        }
        let bytes = stride(from: 0, to: 32, by: 2).compactMap { offset in
            UInt8(String(decoding: digits[offset..<offset + 2], as: UTF8.self), radix: 16)
        }
        do {
            return try IntentID(bytes: bytes)
        } catch {
            throw violation("intentID")
        }
    }

    /// An optional member: absent or `null` is `nil`.
    static func optional<T: JSONDecodable>(_ type: T.Type, _ json: JSONView, _ key: JSONKey) throws(JSONDecodingError) -> T? {
        guard let view = json[key], !view.isNull else {
            return nil
        }
        return try T(json: view)
    }
}
