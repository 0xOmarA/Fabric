package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricWork

/// One account-management request run as a durable intent (EI 1.34, ES 3.x, backbone 4.7): device deletion and
/// renaming, password change, deactivation, administrative contacts, profile edits and admin moderation.
///
/// Each operation is a value: the payload of its intent, committed before the request leaves, so a kill or a
/// handover resends exactly the same request. `AccountOperationKind` turns any operation into an intent kind:
/// a `send` step that issues the request (with the `auth` object of a user-interactive authentication when the
/// server asked for one), a local `awaitAuthentication` step that parks for the user, and, for operations whose
/// effect is confirmed by a read (device deletions), a `confirm` step.
///
/// ```swift
/// struct RenameDevice: AccountOperation { ... }
/// try kinds.register(AccountOperationKind<RenameDeviceOperation>(context: context))
/// ```
package protocol AccountOperation: Sendable, Equatable, JSONCodable {
    /// The intent kind (and command kind) of the operation.
    static var kindID: IntentKindID { get }
    /// Whether the server may ask for user-interactive authentication, which parks the intent for the user.
    static var authentication: OperationAuthentication { get }
    /// How the effect is confirmed after the server accepted the request.
    static var confirmation: OperationConfirmation { get }
    /// What the account's server must allow before the request leaves (owner decision 15, EI 1.34 "Account management
    /// policy"): `AccountOperationKind`'s `send` step asks `ServerAccountPermissions` with this before every attempt and
    /// ends the intent `notPermittedByServer`, sending nothing, when the server withholds it.
    func permission(under policy: AccountManagementPolicy) -> OperationPermission
    /// Sends the request once, carrying `auth` when the exchange produced one.
    func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure)
    /// Makes the operation's attempt: `send`, for every operation but those that need the identity session first,
    /// whose refusal before any request ends the attempt with its own code (EI 1.37).
    func attempt(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(OperationAttemptFailure)
    /// Reads whether the effect exists (operations confirmed by a read only).
    func readBack(in context: OperationContext, trace: TraceID) async -> OperationReadBack
    /// What `M_NOT_FOUND` means for the request: for a deletion, that the thing is already gone; every other
    /// rejection is a failure the user sees.
    static var notFoundMeaning: RejectionMeaning { get }
    /// The serial lane its intents run in: `.accountSecurity`, unless the operation has a lane of its own (the profile's
    /// edits run in `.profile`, never behind an identity operation).
    static var lane: LaneKey { get }
}

extension AccountOperation {
    /// The attempt is the request.
    package func attempt(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(OperationAttemptFailure) {
        do {
            try await send(auth: auth, in: context, trace: trace)
        } catch {
            throw .network(error)
        }
    }

    /// Confirmed by the response alone.
    package static var confirmation: OperationConfirmation { .response }

    /// The account-security lane.
    package static var lane: LaneKey { .accountSecurity }

    /// Never asked for operations confirmed by their response.
    package func readBack(in context: OperationContext, trace: TraceID) async -> OperationReadBack {
        .present
    }

    /// `M_NOT_FOUND` is a failure the user sees.
    package static var notFoundMeaning: RejectionMeaning { .failure }
}

/// Whether an operation's request can meet a user-interactive authentication challenge.
package enum OperationAuthentication: Sendable, Equatable {
    /// The server may answer 401 with UIA flows: the intent parks until the user answers (`.mayPark`).
    case interactive
    /// The access token alone authenticates the request (`.never` parks).
    case accessToken
}

/// How an operation's effect is confirmed.
package enum OperationConfirmation: Sendable, Equatable {
    /// The 2xx response proves it.
    case response
    /// A read after the response must show it (EI 1.34: deletions read back with `GET /devices`).
    case readBack
}

/// What an operation's read-back found.
package enum OperationReadBack: Sendable, Equatable {
    /// The effect exists.
    case present
    /// The effect does not exist (yet).
    case absent
    /// The read failed with this class; it is retried under the same policy.
    case indeterminate(FailureClass)
}

/// The `auth` object an attempt carries.
package enum InteractiveAuthSubmission: Sendable, Equatable {
    /// No `auth`: the first attempt, which asks the server for its flows.
    case none
    /// This stage answer.
    case auth(UIAAuthData)

    /// The member for a request model.
    package var data: UIAAuthData? {
        switch self {
        case .none: nil
        case .auth(let data): data
        }
    }
}

/// What every operation of one account sends with: the coordinator, the account's scope, its user and
/// homeserver (which pre-fill the password stage and name the fallback pages), the account's stored server facts, which
/// decide whether the server allows the request at all, the account's identity session where the owner composed one, and
/// the holder of the receipts its answers leave for the run that waits.
package struct OperationContext: Sendable {
    /// The request coordinator.
    package let sender: any RequestSender
    /// The account the requests are sent for.
    package let account: AccountKey
    /// The account's user.
    package let user: UserId
    /// The account's homeserver.
    package let homeserver: HomeserverURL
    /// The account's stored server facts.
    private let facts: any StoredServerFactsSource
    /// The account's identity session, which 3PID binding takes its identity server and token from.
    package let identity: IdentityReach
    /// Where a request's answer leaves what the run shows beyond its success (`OperationReceipts`).
    package let receipts: OperationReceipts

    /// A context of the given parts; `identity` is `.notComposed` where no owner composes an identity session (account
    /// creation's guest name edit), and `receipts` a holder of the context's own where no run takes them.
    package init(
        sender: any RequestSender, account: AccountKey, user: UserId, homeserver: HomeserverURL, facts: any StoredServerFactsSource,
        identity: IdentityReach = .notComposed, receipts: OperationReceipts = OperationReceipts()
    ) {
        self.sender = sender
        self.account = account
        self.user = user
        self.homeserver = homeserver
        self.facts = facts
        self.identity = identity
        self.receipts = receipts
    }

    /// What the account's server allows, over its stored facts and through the account's coordinator.
    package var permissions: ServerAccountPermissions {
        ServerAccountPermissions(stored: facts, sender: sender, scope: .account(account))
    }

    /// The account's request scope.
    package var scope: RequestScope { .account(account) }

    /// The UIA context: the homeserver and the fully qualified user ID for the password stage.
    package var interactiveAuth: UIAContext {
        UIAContext(homeserver: homeserver, user: .user(user.rawValue))
    }

    /// Default options of an operation's requests.
    package func options(_ trace: TraceID) -> SendOptions {
        SendOptions(priority: .userInitiated, trace: trace)
    }
}

/// Why an operation's attempt ended without the server's success.
package enum OperationAttemptFailure: Error, Sendable, Equatable {
    /// The request failed (a UIA challenge included).
    case network(NetworkFailure)
    /// Nothing was sent: a precondition of the operation failed with this code (an identity server that cannot be used).
    case refused(ErrorCode)
    /// The account's store could not be read now.
    case storage
}

/// The remote failures of account operations, from the coordinator's typed failure (backbone 5.1, 4.6).
extension RemoteFailure {
    /// The failure of an operation's request that failed with `failure` (a UIA challenge never gets here: the
    /// kind records it); a locked or suspended account parks the operation `accountRestricted`, so it ends for the
    /// settings sheet instead of waiting for a prompt that never comes (CR-W0-17).
    init(operation failure: NetworkFailure) {
        switch failure {
        case .rejected(let kind, _):
            self = kind.recordedCode.map(RemoteFailure.rejected) ?? .classified(.permanent)
        case .interactiveAuthRequired:
            self = .needsUser(.interactiveAuthRequired)
        case .authentication(.accountRestricted):
            self = .needsUser(.accountRestricted)
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .protocolViolation, .cancelled,
            .localFault:
            self = .classified(failure.failureClass ?? .outcomeUnknown)
        }
    }
}

/// Error kinds as the codes intents record.
extension MatrixErrorKind {
    /// The kind's code, when it has one.
    var recordedCode: ErrorCode? {
        switch self {
        case .unrecognizedCode(let code): code
        default: specCode.flatMap { try? ErrorCode($0) }
        }
    }
}
