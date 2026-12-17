package import FabricAPI
package import FabricCore
package import FabricMCP
package import FabricRuntime
internal import os

/// Every way a call can fail, as the client sees it (agent access 10.2). Text is Fabric's own, filled only with the
/// user's own identifiers, numbers and gate facts: never user text, another person's or server's identifier, an alias,
/// homeserver error text or `String(describing:)` of an error. The cases of mechanisms not built yet (request codes)
/// join with their mechanisms; adding a case does not compile until `code`, `retryable`, the text table and the read
/// mapping name it.
package enum ToolError: Error, Sendable, Hashable {
    /// `invalid_argument`: the JSON Pointer path and the rule.
    case invalidArgument(SchemaFault)
    /// `account_required`: the call names no account and the client has several; the choices.
    case accountRequired([AccountRef])
    /// `account_not_found`: no such account, or one not granted to the client.
    case accountNotFound
    /// `account_unavailable`: the account's data cannot be read now.
    case accountUnavailable(AccountUnavailability)
    /// `conversation_not_found`: no such conversation, or one the grant hides.
    case conversationNotFound
    /// `not_in_conversation`: the account's membership is not the one needed.
    case notInConversation(OwnMembership)
    /// `event_not_found`.
    case eventNotFound
    /// `person_not_found`.
    case personNotFound
    /// `person_blocked`: the user ignores this person (`m.ignored_user_list`), so no tool acts on them (4.10).
    case personBlocked
    /// `other_server_not_allowed`: the grant is Read Only, and the call would make the user's homeserver contact
    /// another server with a value the program chose (an alias, a directory or a person on that server), which could
    /// carry what the program read there (audit A9). A lookup that stays on the user's own server, or names a room or
    /// person the account already has, is never refused this way.
    case otherServerNotAllowed
    /// `encrypted_conversations_excluded`: the grant hides encrypted conversations and the target would be one (4.10):
    /// `message_person`'s reused chat is hidden, or the chat it would create would be encrypted; nothing was created.
    case encryptedConversationsExcluded
    /// `no_pending_invite`: the account has no invitation to the conversation (`respond_to_invite`, 15.11).
    case noPendingInvite
    /// `operation_not_found`: no such operation, or another client's.
    case operationNotFound
    /// `not_supported`: the server or account lacks the fact.
    case notSupported(GateFact)
    /// `needs_full_account`.
    case needsFullAccount(GateFact)
    /// `facts_unknown`: the fact was never read; retryable.
    case factsUnknown(GateFact)
    /// `not_permitted_in_conversation`: power, join rule or room version.
    case notPermittedInConversation(GateFact)
    /// `scope_insufficient`: the grant does not hold this scope, or not the class the call acts in.
    case scopeInsufficient(AccessScope)
    /// `client_not_approved`, with the code of the request the call recorded (4.4 step 2).
    case clientNotApproved(RequestCode)
    /// `client_denied`.
    case clientDenied
    /// `client_unidentifiable`.
    case clientUnidentifiable
    /// `rate_limited`: `retry_after_seconds`.
    case rateLimited(retryAfter: Duration)
    /// `busy`: retryable.
    case busy(retryAfter: Duration)
    /// `too_many_waits`.
    case tooManyWaits
    /// `cursor_invalid`.
    case cursorInvalid
    /// `cursor_expired`.
    case cursorExpired
    /// `waiting_for_owner`: retryable.
    case waitingForOwner
    /// `server_unreachable`: the account's own server could not be reached; retryable.
    case serverUnreachable(ServerName)
    /// `server_refused`: the server answered with this error code, carried typed and never with its text.
    case serverRefused(MatrixErrorKind)
    /// `request_id_conflict`: the `client_request_id` was already used with other arguments (6.3).
    case requestIdConflict
    /// `not_cancellable`: the operation's kind has no cancel rule and it is already past the inbox (7.3).
    case notCancellable
    /// `too_large`: an attachment a media read would return is over `AccessLimits.mediaRead`, with its size in bytes (9).
    case attachmentTooLarge(bytes: Int64)
    /// `result_too_large`.
    case resultTooLarge
    /// `fabric_restarted`: retryable; written by the bridge.
    case fabricRestarted
    /// `internal_fault`: a reference the fault log carries.
    case internalFault(FaultReference)
    case notAMessageLink
    case tooLateToCancel

    /// The stable snake_case code.
    package var code: String {
        switch self {
        case .invalidArgument: "invalid_argument"
        case .accountRequired: "account_required"
        case .accountNotFound: "account_not_found"
        case .accountUnavailable: "account_unavailable"
        case .conversationNotFound: "conversation_not_found"
        case .notInConversation: "not_in_conversation"
        case .eventNotFound: "event_not_found"
        case .personNotFound: "person_not_found"
        case .personBlocked: "person_blocked"
        case .otherServerNotAllowed: "other_server_not_allowed"
        case .encryptedConversationsExcluded: "encrypted_conversations_excluded"
        case .noPendingInvite: "no_pending_invite"
        case .operationNotFound: "operation_not_found"
        case .notSupported: "not_supported"
        case .needsFullAccount: "needs_full_account"
        case .factsUnknown: "facts_unknown"
        case .notPermittedInConversation: "not_permitted_in_conversation"
        case .scopeInsufficient: "scope_insufficient"
        case .clientNotApproved: "client_not_approved"
        case .clientDenied: "client_denied"
        case .clientUnidentifiable: "client_unidentifiable"
        case .rateLimited: "rate_limited"
        case .busy: "busy"
        case .tooManyWaits: "too_many_waits"
        case .cursorInvalid: "cursor_invalid"
        case .cursorExpired: "cursor_expired"
        case .waitingForOwner: "waiting_for_owner"
        case .serverUnreachable: "server_unreachable"
        case .serverRefused: "server_refused"
        case .requestIdConflict: "request_id_conflict"
        case .notCancellable: "not_cancellable"
        case .attachmentTooLarge: "too_large"
        case .resultTooLarge: "result_too_large"
        case .fabricRestarted: "fabric_restarted"
        case .internalFault: "internal_fault"
        case .notAMessageLink: "not_a_message_link"
        case .tooLateToCancel: "too_late_to_cancel"
        }
    }

    /// Whether the same call may succeed later.
    package var retryable: Bool {
        switch self {
        case .accountUnavailable, .factsUnknown, .rateLimited, .busy, .tooManyWaits, .waitingForOwner, .serverUnreachable,
            .fabricRestarted, .clientNotApproved:
            true
        case .invalidArgument, .accountRequired, .accountNotFound, .conversationNotFound, .notInConversation, .eventNotFound,
            .personNotFound, .personBlocked, .otherServerNotAllowed, .encryptedConversationsExcluded, .noPendingInvite, .operationNotFound, .notSupported, .needsFullAccount, .notPermittedInConversation,
            .scopeInsufficient, .clientDenied, .clientUnidentifiable, .cursorInvalid, .cursorExpired, .resultTooLarge, .internalFault,
            .serverRefused, .requestIdConflict, .notCancellable, .attachmentTooLarge, .notAMessageLink, .tooLateToCancel:
            false
        }
    }

    /// `retry_after_seconds`, rounded up, for the cases that carry a delay.
    package var retryAfterSeconds: Int64? {
        switch self {
        case .rateLimited(let delay), .busy(let delay): Self.wholeSecondsRoundedUp(delay)
        default: nil
        }
    }

    /// The gate fact a case names.
    package var fact: GateFact? {
        switch self {
        case .notSupported(let fact), .needsFullAccount(let fact), .factsUnknown(let fact), .notPermittedInConversation(let fact):
            fact
        default:
            nil
        }
    }

    /// A delay in whole seconds, rounded up, at least one.
    private static func wholeSecondsRoundedUp(_ delay: Duration) -> Int64 {
        let parts = delay.components
        let seconds = parts.attoseconds > 0 ? parts.seconds.addingReportingOverflow(1).partialValue : parts.seconds
        return max(seconds, 1)
    }
}

/// Why an account's data cannot be read now (10.3).
package enum AccountUnavailability: String, Sendable, Hashable, CaseIterable {
    /// The sealing key is not available (the Keychain is locked).
    case locked
    case signedOut
    /// The account is being signed out.
    case loggingOut
    /// A store failure.
    case storage
    /// The disk is full.
    case storageFull
}

/// A random reference an `internal_fault` answer and the fault log line share, so a report can be matched to the log
/// without either carrying the fault's details.
package struct FaultReference: Sendable, Hashable {
    /// Eight lower-case hex digits.
    package let text: String

    /// A fresh reference, logged as a `fault` with `what`, Fabric's own sentence: the one way the framework answers a
    /// broken invariant.
    package static func logged(_ what: StaticString) -> FaultReference {
        let reference = FaultReference(random: UInt32.random(in: .min ... .max))
        Log.agentAccess.fault("internal fault \(reference.text, privacy: .public): \(what, privacy: .public)")
        return reference
    }

    package init(random: UInt32) {
        let digits = Array("0123456789abcdef")
        text = String((0..<8).reversed().map { digits[Int((random >> (UInt32($0) * 4)) & 0xF)] })
    }
}
