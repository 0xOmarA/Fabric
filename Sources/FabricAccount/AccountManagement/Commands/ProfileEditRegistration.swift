internal import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The profile edit's agent-access registration (agent access 4.2, 6.3; `set_display_name`, 15.13): every value is
/// `profile`, it succeeds when its intent succeeds, and its success names what the profile now holds, `{display_name}`
/// for the display name (`null` once removed) and `{field, value}` for another field.
///
/// The kind is generic over its operation, so the conformance is the profile edit's alone; another account operation a
/// later tool uses registers its own payload type.
extension AccountOperationCommand: RegisteredCommandPayload where Operation == ProfileEditOperation {
    /// What the profile holds once the edit succeeded.
    package typealias Success = ProfileEditSuccess

    /// Changing one's own profile is `profile` (agent access 4.2).
    package var actionClass: PayloadActionClass {
        .is(.profile)
    }

    /// The change, and for a value the command's own content, which the sheet draws.
    package var preview: CommandPreview {
        switch operation {
        case .set(let field, _):
            let change = field == ProfileEditSuccess.displayNameField ? "Change your display name" : "Change your profile"
            return CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric(change)), PreviewRow(label: "New value", value: .messageContent)], stepLine: .none)
        case .remove(let field):
            let change = field == ProfileEditSuccess.displayNameField ? "Remove your display name" : "Remove a profile field"
            return CommandPreview(rows: [PreviewRow(label: "Change", value: .fabric(change))], stepLine: .none)
        }
    }

    /// Any context.
    package static var submission: SubmissionRule { .anyContext }
    /// The agent submits it.
    package static var consent: ConsentRule { .agentSubmits }
    /// The server's refusal.
    package static var failureReasons: [KindFailureReason] {
        [KindFailureReason(code: "not_permitted", retry: .final, sentence: "The server did not let you change your profile.")]
    }
    /// The account-security lane's waits, each ending by itself.
    package static var waits: [RegisteredWait] {
        [
            RegisteredWait(reason: .forNetwork, bound: "the retry policy gives up"),
            RegisteredWait(reason: .forOwner, bound: "the next owner imports it"),
            RegisteredWait(reason: .rateLimitedByServer, bound: "the server's retry_after_ms"),
        ]
    }
    /// Cancelled only while queued.
    package static var cancelRule: CancelRule { .beforeImportOnly }

    /// Succeeded once the intent succeeded, with the edit it applied; otherwise the intent's state decides.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<ProfileEditSuccess> {
        guard intent.state == .succeeded,
            case .found(let payload) = try IntentRecords.payload(of: intent.id, as: AccountOperationKind<ProfileEditOperation>.self, in: snapshot)
        else {
            return .followIntent
        }
        return .succeeded(ProfileEditSuccess(payload.operation))
    }

    /// A success the engine deleted applied the kept edit; the import always makes an intent, so none names nothing.
    package static func reading(
        afterIntentOf command: CommandID, payload: AccountOperationCommand<ProfileEditOperation>, after: AfterIntent, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> FinishedReading<ProfileEditSuccess> {
        switch after {
        case .succeeded: .succeeded(ProfileEditSuccess(payload.operation))
        case .noIntent: .unknown
        }
    }

    /// The server's 403 is `not_permitted`.
    package static func failure(
        of reason: TerminalReason, payload: AccountOperationCommand<ProfileEditOperation>, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> FailureMeaning {
        guard case .rejected(let code) = reason, code.rawValue == "M_FORBIDDEN" else {
            return .shared
        }
        return .registered(failureReasons[0])
    }

    /// The edit's own preview: the intent keeps the operation.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: AccountOperationKind<ProfileEditOperation>.self, in: snapshot) else {
            return .unavailable
        }
        return .preview(AccountOperationCommand(payload.operation).preview)
    }
}

/// What the profile holds once an edit succeeded (agent access 6.3).
package enum ProfileEditSuccess: KindSuccess {
    /// The display name is now this text.
    case displayName(String)
    /// The display name was removed.
    case displayNameRemoved
    /// Another field now holds this value.
    case field(String, JSONValue)
    /// Another field was removed.
    case fieldRemoved(String)

    /// The display name's key in the profile.
    package static let displayNameField = "displayname"

    /// The success of applying `operation`; a display name set to a value that is not text is a field like any other.
    package init(_ operation: ProfileEditOperation) {
        switch operation {
        case .set(let field, .string(let name)) where field == Self.displayNameField: self = .displayName(name)
        case .set(let field, let value): self = .field(field, value)
        case .remove(let field) where field == Self.displayNameField: self = .displayNameRemoved
        case .remove(let field): self = .fieldRemoved(field)
        }
    }

    /// Decodes `{"display_name": text | null}` or `{"field", "value": value | null}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        if json["display_name"] != nil {
            let name = try json.member("display_name").value()
            switch name {
            case .null: self = .displayNameRemoved
            case .string(let text): self = .displayName(text)
            default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "edge.profileEdit.success.display_name")))
            }
            return
        }
        let field = try json.decode(String.self, at: "field")
        let value = try json.member("value").value()
        self = value == .null ? .fieldRemoved(field) : .field(field, value)
    }

    /// Encodes `{"display_name": text | null}` or `{"field", "value": value | null}`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .displayName(let name): ["display_name": .string(name)]
        case .displayNameRemoved: ["display_name": .null]
        case .field(let field, let value): ["field": .string(field), "value": value]
        case .fieldRemoved(let field): ["field": .string(field), "value": .null]
        }
    }
}
