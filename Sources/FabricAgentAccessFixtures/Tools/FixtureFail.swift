internal import FabricAPI
internal import FabricAgentAccess
internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricRuntime
internal import FabricStore

/// `fixture_fail {case}` (agent access 7, 7.9, 10.1): raises the `ToolError` case it is asked for, or its own
/// registered domain failure, so the wire form of every code (the `isError` result, its leading code, the error object)
/// is checked once through the production dispatcher, relay and official schema before a real tool raises it. Every
/// value it raises names only fixed, made-up identifiers, never the caller's data.
enum FixtureFail: QueryTool {
    /// The case to raise.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The code to answer with.
        let failure: FixtureFailCase

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:failure:), .account(\.account), Field("case", \.failure, doc: "The error code to answer with."))
    }

    /// Never produced: every call fails.
    struct Output: ToolOutput {
        /// The shape.
        static let shape = ObjectShape(Output.init)
    }

    /// Its own domain failure.
    typealias Failure = FixtureFailure

    /// The wire name.
    static let name: ToolName = "fixture_fail"
    /// The title.
    static let title: StaticString = "Fixture Fail"
    /// What the model reads.
    static let description: ToolDescription = "Test fixture: always fails, with the error code it is asked for."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads nothing.
    static let effect = ToolEffect.readsLocalState

    /// Throws the case's error.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        throw input.failure.error(account: OwnIdentifier(account: try context.account().grant))
    }
}

/// The failures `fixture_fail` raises: every common `ToolError` code and the fixture's domain code, by wire name.
enum FixtureFailCase: String, SchemaEnum, Hashable {
    /// `invalid_argument`.
    case invalidArgument = "invalid_argument"
    /// `account_required`.
    case accountRequired = "account_required"
    /// `account_not_found`.
    case accountNotFound = "account_not_found"
    /// `account_unavailable`.
    case accountUnavailable = "account_unavailable"
    /// `conversation_not_found`.
    case conversationNotFound = "conversation_not_found"
    /// `not_in_conversation`.
    case notInConversation = "not_in_conversation"
    /// `event_not_found`.
    case eventNotFound = "event_not_found"
    /// `person_not_found`.
    case personNotFound = "person_not_found"
    /// `person_blocked`.
    case personBlocked = "person_blocked"
    /// `encrypted_conversations_excluded`.
    case encryptedConversationsExcluded = "encrypted_conversations_excluded"
    /// `no_pending_invite`.
    case noPendingInvite = "no_pending_invite"
    /// `operation_not_found`.
    case operationNotFound = "operation_not_found"
    /// `not_supported`.
    case notSupported = "not_supported"
    /// `needs_full_account`.
    case needsFullAccount = "needs_full_account"
    /// `facts_unknown`.
    case factsUnknown = "facts_unknown"
    /// `not_permitted_in_conversation`.
    case notPermittedInConversation = "not_permitted_in_conversation"
    /// `scope_insufficient`.
    case scopeInsufficient = "scope_insufficient"
    /// `client_not_approved`.
    case clientNotApproved = "client_not_approved"
    /// `client_denied`.
    case clientDenied = "client_denied"
    /// `client_unidentifiable`.
    case clientUnidentifiable = "client_unidentifiable"
    /// `rate_limited`.
    case rateLimited = "rate_limited"
    /// `busy`.
    case busy
    /// `too_many_waits`.
    case tooManyWaits = "too_many_waits"
    /// `cursor_invalid`.
    case cursorInvalid = "cursor_invalid"
    /// `cursor_expired`.
    case cursorExpired = "cursor_expired"
    /// `waiting_for_owner`.
    case waitingForOwner = "waiting_for_owner"
    /// `server_unreachable`.
    case serverUnreachable = "server_unreachable"
    /// `server_refused`.
    case serverRefused = "server_refused"
    /// `request_id_conflict`.
    case requestIdConflict = "request_id_conflict"
    /// `not_cancellable`.
    case notCancellable = "not_cancellable"
    /// `confirmation_required`.
    case confirmationRequired = "confirmation_required"
    /// `confirmation_declined`.
    case confirmationDeclined = "confirmation_declined"
    /// `too_large`.
    case tooLarge = "too_large"
    /// `file_not_allowed`.
    case fileNotAllowed = "file_not_allowed"
    /// `file_unreadable`.
    case fileUnreadable = "file_unreadable"
    /// `file_not_prepared`.
    case fileNotPrepared = "file_not_prepared"
    /// `result_too_large`.
    case resultTooLarge = "result_too_large"
    /// `fabric_restarted`.
    case fabricRestarted = "fabric_restarted"
    /// `internal_fault`.
    case internalFault = "internal_fault"
    /// `other_server_not_allowed`.
    case otherServerNotAllowed = "other_server_not_allowed"
    /// The fixture's own registered domain failure, `fixture_refused`.
    case fixtureRefused = "fixture_refused"

    /// The error of this case, its values fixed and made up, the domain failure's sentence naming `account`, the user's
    /// own account the call acts under (an account whose user ID fails the strict grammar fills no slot, 4.9).
    func error(account: OwnIdentifier?) -> ToolError {
        switch self {
        case .invalidArgument: .invalidArgument(.missing(JSONPointer.root))
        case .accountRequired: .accountRequired([])
        case .accountNotFound: .accountNotFound
        case .accountUnavailable: .accountUnavailable(.locked)
        case .conversationNotFound: .conversationNotFound
        case .notInConversation: .notInConversation(.joined)
        case .eventNotFound: .eventNotFound
        case .personNotFound: .personNotFound
        case .personBlocked: .personBlocked
        case .encryptedConversationsExcluded: .encryptedConversationsExcluded
        case .noPendingInvite: .noPendingInvite
        case .operationNotFound: .operationNotFound
        case .notSupported: .notSupported(GateFact(text: "spec:v1.16"))
        case .needsFullAccount: .needsFullAccount(.guestAccount)
        case .factsUnknown: .factsUnknown(GateFact(text: "spec:v1.16"))
        case .notPermittedInConversation: .notPermittedInConversation(GateFact(text: "power:kick:50/0"))
        case .scopeInsufficient: .scopeInsufficient(.readAndSend)
        case .clientNotApproved: RequestCode("K7Q-42F").map(ToolError.clientNotApproved) ?? Self.unbuilt
        case .clientDenied: .clientDenied
        case .clientUnidentifiable: .clientUnidentifiable
        case .rateLimited: .rateLimited(retryAfter: .seconds(2))
        case .busy: .busy(retryAfter: .seconds(1))
        case .tooManyWaits: .tooManyWaits
        case .cursorInvalid: .cursorInvalid
        case .cursorExpired: .cursorExpired
        case .waitingForOwner: .waitingForOwner
        case .serverUnreachable: (try? ServerName("example.org")).map(ToolError.serverUnreachable) ?? Self.unbuilt
        case .serverRefused: .serverRefused(.forbidden)
        case .requestIdConflict: .requestIdConflict
        case .notCancellable: .notCancellable
        case .confirmationRequired: .confirmationRequired(.asked(ConfirmationPrompt(key: "fixture", text: "Fail anyway?")))
        case .confirmationDeclined: .confirmationDeclined
        case .tooLarge: .tooLarge(bytes: 100)
        case .fileNotAllowed: .fileNotAllowed(.library)
        case .fileUnreadable: .fileUnreadable(.notFound)
        case .fileNotPrepared: .fileNotPrepared(.unreadableImage)
        case .resultTooLarge: .resultTooLarge
        case .fabricRestarted: .fabricRestarted
        case .internalFault: .internalFault(FaultReference.logged("fixture_fail was asked for an internal fault"))
        case .otherServerNotAllowed: .otherServerNotAllowed
        case .fixtureRefused: .domain(FixtureFailure.refused, filling: FailureValues(account: account, number: 3))
        }
    }

    /// A fixed value that did not build, which no fixed value here does: an internal fault rather than a trap.
    private static var unbuilt: ToolError {
        .internalFault(FaultReference.logged("fixture_fail could not build a fixed value"))
    }
}

/// `fixture_fail`'s registered domain failure (agent access 5.8, 10.2), so AA-T9's fixture leg renders a registered
/// code with its account and number slots filled through the production text.
enum FixtureFailure: ToolDomainFailure {
    /// The fixture refused.
    case refused

    /// `fixture_refused`, not retryable, naming the account and a count.
    var registration: DomainFailureRegistration {
        DomainFailureRegistration(code: "fixture_refused", retryable: false, template: "\(.account) refused the fixture \(.number) times.")
    }
}
