internal import FabricCore
package import FabricMCP
package import FabricRuntime
internal import os

/// Every way a call can fail, as the client sees it (agent access 10.2). Text is Fabric's own, filled only with the
/// user's own identifiers, numbers and gate facts: never user text, another person's or server's identifier, an alias,
/// homeserver error text or `String(describing:)` of an error. The cases of mechanisms not built yet (confirmations,
/// files, request codes) join with their mechanisms; adding a case does not compile until `code`, `retryable`, the
/// text table and the read mapping name it.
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
    /// `client_not_approved`.
    case clientNotApproved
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
    /// `server_unreachable`: retryable.
    case serverUnreachable
    /// `result_too_large`.
    case resultTooLarge
    /// `fabric_restarted`: retryable; written by the bridge.
    case fabricRestarted
    /// `internal_fault`: a reference the fault log carries.
    case internalFault(FaultReference)
    /// A code a tool registered.
    case domain(DomainFailure)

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
        case .resultTooLarge: "result_too_large"
        case .fabricRestarted: "fabric_restarted"
        case .internalFault: "internal_fault"
        case .domain(let failure): failure.registration.code.rawValue
        }
    }

    /// Whether the same call may succeed later.
    package var retryable: Bool {
        switch self {
        case .accountUnavailable, .factsUnknown, .rateLimited, .busy, .tooManyWaits, .waitingForOwner, .serverUnreachable,
            .fabricRestarted, .clientNotApproved:
            true
        case .invalidArgument, .accountRequired, .accountNotFound, .conversationNotFound, .notInConversation, .eventNotFound,
            .personNotFound, .operationNotFound, .notSupported, .needsFullAccount, .notPermittedInConversation, .scopeInsufficient,
            .clientDenied, .clientUnidentifiable, .cursorInvalid, .cursorExpired, .resultTooLarge, .internalFault:
            false
        case .domain(let failure):
            failure.registration.retryable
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
    /// The account is signed out.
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
        Log.agentAccess.fault("internal fault \(reference.text, privacy: .public): \(what.description, privacy: .public)")
        return reference
    }

    /// A reference from `random`.
    package init(random: UInt32) {
        let digits = Array("0123456789abcdef")
        text = String((0..<8).reversed().map { digits[Int((random >> (UInt32($0) * 4)) & 0xF)] })
    }
}

/// A tool's own failures (10.2). A tool declares one enum in its own file; each case names its registration, and
/// the catalog collects them, so a later tool's domain needs no framework edit.
package protocol ToolDomainFailure: CaseIterable, Sendable {
    /// The case's code, retryable flag and template.
    var registration: DomainFailureRegistration { get }
}

/// No domain failures.
package enum NoDomainFailures: ToolDomainFailure {
    /// No registration: the type has no cases.
    package var registration: DomainFailureRegistration {
        switch self {}
    }
}

/// One registered failure: a snake_case code no `ToolError` case uses, whether a retry may succeed, and Fabric's
/// sentence as a `StaticString` template.
package struct DomainFailureRegistration: Sendable, Hashable {
    /// The code.
    package let code: DomainFailureCode
    /// Whether a retry may succeed.
    package let retryable: Bool
    /// The sentence after the code.
    package let template: StaticString

    /// A registration.
    package init(code: DomainFailureCode, retryable: Bool, template: StaticString) {
        self.code = code
        self.retryable = retryable
        self.template = template
    }

    /// Two registrations are equal when their code, flag and text are.
    package static func == (lhs: DomainFailureRegistration, rhs: DomainFailureRegistration) -> Bool {
        lhs.code == rhs.code && lhs.retryable == rhs.retryable && lhs.template.description == rhs.template.description
    }

    /// Hashes the code, flag and text.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(code)
        hasher.combine(retryable)
        hasher.combine(template.description)
    }
}

/// A domain failure's code, written as a literal in the tool's file and checked by the catalog.
package struct DomainFailureCode: Sendable, Hashable, ExpressibleByStringLiteral {
    /// The code.
    package let rawValue: String

    /// A code from a literal.
    package init(stringLiteral value: StaticString) {
        rawValue = value.description
    }
}

/// One thrown domain failure, erased from the tool's own enum.
package struct DomainFailure: Sendable, Hashable {
    /// The registration of the case thrown.
    package let registration: DomainFailureRegistration

    /// The failure of `failure`'s case.
    package init(_ failure: some ToolDomainFailure) {
        registration = failure.registration
    }
}
