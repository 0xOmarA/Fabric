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
    /// `confirmation_required`: the client cannot be asked in-band; Fabric's prompt and a single-use token the model
    /// passes back as `confirmation` (4.7).
    case confirmationRequired(ConfirmationRequest)
    /// `confirmation_declined`: the confirmation was declined; nothing was done.
    case confirmationDeclined
    /// `too_large`: the file is over the limit, in bytes (7.7).
    case tooLarge(bytes: Int64)
    /// `too_large`: an attachment a media read would return is over `AccessLimits.mediaRead`, with its size in bytes (9).
    case attachmentTooLarge(bytes: Int64)
    /// `file_not_allowed`: the path is in a refused location; the rule is named, never the path (7.7).
    case fileNotAllowed(FileLocationRule)
    /// `file_unreadable`: the bridge could not read the file, with its closed reason (7.7).
    case fileUnreadable(FileReadRefusal)
    /// `file_not_prepared`: the file could not be prepared for sending (7.7).
    case fileNotPrepared(PreparationRefusal)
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
        case .confirmationRequired: "confirmation_required"
        case .confirmationDeclined: "confirmation_declined"
        case .tooLarge, .attachmentTooLarge: "too_large"
        case .fileNotAllowed: "file_not_allowed"
        case .fileUnreadable: "file_unreadable"
        case .fileNotPrepared: "file_not_prepared"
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
            .fabricRestarted, .clientNotApproved, .confirmationRequired, .fileUnreadable(.changed), .fileUnreadable(.clientGone):
            true
        case .invalidArgument, .accountRequired, .accountNotFound, .conversationNotFound, .notInConversation, .eventNotFound,
            .personNotFound, .personBlocked, .otherServerNotAllowed, .encryptedConversationsExcluded, .noPendingInvite, .operationNotFound, .notSupported, .needsFullAccount, .notPermittedInConversation,
            .scopeInsufficient, .clientDenied, .clientUnidentifiable, .cursorInvalid, .cursorExpired, .resultTooLarge, .internalFault,
            .serverRefused, .requestIdConflict, .notCancellable, .confirmationDeclined, .tooLarge, .attachmentTooLarge, .fileNotAllowed, .fileNotPrepared,
            .fileUnreadable(.notFound), .fileUnreadable(.notPermitted), .fileUnreadable(.notRegular):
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

/// A confirmation the model must pass back (agent access 4.7): the body asks with Fabric's prompt; the framework
/// answers with the prompt and a sealed single-use token once it found the request cannot be asked in-band.
package enum ConfirmationRequest: Sendable, Hashable {
    /// The body asked; only the dispatcher sees this form, and turns it into a route's answer.
    case asked(ConfirmationPrompt)
    /// The token fallback's answer: the prompt and the token for `confirmation`.
    case issued(ConfirmationPrompt, token: SealedToken)

    /// The prompt.
    package var prompt: ConfirmationPrompt {
        switch self {
        case .asked(let prompt), .issued(let prompt, _): prompt
        }
    }
}

/// A question a command body asks the user through the client (agent access 4.7): a key the answer comes back under and
/// Fabric's own sentence. Both are literals from the tool's file, so a prompt never carries another person's text.
package struct ConfirmationPrompt: Sendable, Hashable {
    /// The key: `[a-z][a-z0-9_]*`, unique within one call.
    package let key: String
    /// Fabric's sentence.
    package let text: String

    /// A prompt from literals in the tool's file.
    package init(key: StaticString, text: StaticString) {
        self.key = key.description
        self.text = text.description
    }
}

/// Which refused location a path is in (agent access 7.7, `FileReadPolicy`).
package enum FileLocationRule: String, Sendable, Hashable, CaseIterable {
    /// A component starts with `.`.
    case hidden
    /// Under `~/Library`, a `Library` directly below `Users/<name>`, or a `Backups.backupdb` component.
    case library
    /// Under Fabric's data root.
    case fabricData
    /// Outside the home folder and `/Volumes/`, or on the boot volume outside the home folder.
    case outsideHome
}

/// Why the bridge could not read a file (agent access 3.2, 7.7).
package enum FileReadRefusal: String, Sendable, Hashable, CaseIterable {
    /// Nothing at the path.
    case notFound
    /// The client's own rights do not allow it.
    case notPermitted
    /// Not a regular file.
    case notRegular
    /// The file changed after the user allowed it.
    case changed
    /// The client went away during the transfer.
    case clientGone
}

/// Why a read file could not be prepared (agent access 7.7).
package enum PreparationRefusal: String, Sendable, Hashable, CaseIterable {
    /// The image's location could be removed only by re-encoding above the agent's limit.
    case locationNotRemovable
    /// The image could not be read.
    case unreadableImage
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
        Log.agentAccess.fault("internal fault \(reference.text, privacy: .public): \(what, privacy: .public)")
        return reference
    }

    /// A reference from `random`.
    package init(random: UInt32) {
        let digits = Array("0123456789abcdef")
        text = String((0..<8).reversed().map { digits[Int((random >> (UInt32($0) * 4)) & 0xF)] })
    }
}

/// A tool's own failures (10.2). A tool declares one enum in its own file; each case names its registration, and
/// the catalog collects them, so a later tool's domain needs no framework edit. Two tools share a code only by
/// declaring the same type (5.8), so one code always has one registration and one meaning.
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

/// A tool's domain failures as the catalog checks them: the declaring type's identity and its cases' registrations.
/// The identity, not the registrations' values, decides whether two tools share a code, so two types that happen to
/// register the same code, flag and sentence still conflict (5.8, AA-T8).
package struct DomainFailureDeclaration: Sendable, Hashable {
    /// The declaring `ToolDomainFailure` type.
    package let type: ObjectIdentifier
    /// Its cases' registrations, in declaration order.
    package let registrations: [DomainFailureRegistration]

    /// The declaration of `Failure`.
    package init<Failure: ToolDomainFailure>(_ failure: Failure.Type) {
        type = ObjectIdentifier(failure)
        registrations = Failure.allCases.map(\.registration)
    }
}

/// One registered failure: a snake_case code no `ToolError` case uses, whether a retry may succeed, and Fabric's
/// sentence as a `FailureTemplate` whose slots take the user's own identifiers, numbers and gate facts only.
package struct DomainFailureRegistration: Sendable, Hashable {
    /// The code.
    package let code: DomainFailureCode
    /// Whether a retry may succeed.
    package let retryable: Bool
    /// The sentence after the code.
    package let template: FailureTemplate

    /// A registration.
    package init(code: DomainFailureCode, retryable: Bool, template: FailureTemplate) {
        self.code = code
        self.retryable = retryable
        self.template = template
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

/// A domain failure's sentence (10.2): literal text written in the tool's file and typed slots for the only values an
/// error may carry, the user's own account, a number and a gate fact. A literal with interpolations of
/// `FailureSlot` builds one, so no other text (a person's name, a server's message) can reach a template.
package struct FailureTemplate: Sendable, Hashable, ExpressibleByStringInterpolation {
    /// One piece of the sentence.
    package enum Part: Sendable, Hashable {
        /// Literal text from the tool's file.
        case text(String)
        /// A value filled when the failure is thrown.
        case slot(FailureSlot)
    }

    /// The pieces in order.
    package let parts: [Part]

    /// A sentence with no slot.
    package init(stringLiteral value: StaticString) {
        parts = [.text(value.description)]
    }

    /// A sentence with slots.
    package init(stringInterpolation: Interpolation) {
        parts = stringInterpolation.parts
    }

    /// The slots the sentence uses.
    package var slots: Set<FailureSlot> {
        Set(
            parts.compactMap { part in
                guard case .slot(let slot) = part else {
                    return nil
                }
                return slot
            })
    }

    /// The sentence with every slot filled from `values`, or `nil` when `values` lacks one the sentence uses.
    package func rendered(_ values: FailureValues) -> String? {
        var text = ""
        for part in parts {
            switch part {
            case .text(let literal):
                text += literal
            case .slot(let slot):
                guard let value = values.text(for: slot) else {
                    return nil
                }
                text += value
            }
        }
        return text
    }

    /// Builds a template from static literals and slots only.
    package struct Interpolation: StringInterpolationProtocol {
        /// Literal pieces are static strings, written in the tool's file.
        package typealias StringLiteralType = StaticString

        /// The pieces so far.
        fileprivate var parts: [Part] = []

        /// An empty template of the expected size.
        package init(literalCapacity: Int, interpolationCount: Int) {
            parts.reserveCapacity(interpolationCount * 2 + 1)
        }

        /// A literal piece.
        package mutating func appendLiteral(_ literal: StaticString) {
            let text = literal.description
            if !text.isEmpty {
                parts.append(.text(text))
            }
        }

        /// A slot.
        package mutating func appendInterpolation(_ slot: FailureSlot) {
            parts.append(.slot(slot))
        }
    }
}

/// What a domain failure's sentence may name (10.2).
package enum FailureSlot: Sendable, Hashable, CaseIterable {
    /// The user's own account the call acted under.
    case account
    /// A number.
    case number
    /// A gate fact in the shared vocabulary.
    case fact
}

/// The values a thrown domain failure fills its template's slots with. The account is an `OwnIdentifier`, so another
/// person's user ID, a room or event ID, another server's name, an alias or a labelled identifier does not compile into
/// a sentence (4.9, AA-T20).
package struct FailureValues: Sendable, Hashable {
    /// The user's own account.
    package let account: OwnIdentifier?
    /// A number.
    package let number: Int64?
    /// A gate fact.
    package let fact: GateFact?

    /// Values for the slots a sentence uses.
    package init(account: OwnIdentifier? = nil, number: Int64? = nil, fact: GateFact? = nil) {
        self.account = account
        self.number = number
        self.fact = fact
    }

    /// No values, for a sentence with no slot.
    package static let none = FailureValues()

    /// The text of `slot`, when a value fills it.
    func text(for slot: FailureSlot) -> String? {
        switch slot {
        case .account: account?.text
        case .number: number.map { String($0) }
        case .fact: fact?.text
        }
    }
}

/// One thrown domain failure, erased from the tool's own enum, with the sentence its values filled. Only
/// `ToolError.domain(_:filling:)` builds one, so a failure whose template has an unfilled slot never reaches a client.
package struct DomainFailure: Sendable, Hashable {
    /// The registration of the case thrown.
    package let registration: DomainFailureRegistration
    /// The filled sentence.
    package let sentence: String

    /// The failure of `registration` with `values`, or `nil` when they leave a slot of its template unfilled.
    init?(_ registration: DomainFailureRegistration, filling values: FailureValues) {
        guard let sentence = registration.template.rendered(values) else {
            return nil
        }
        self.registration = registration
        self.sentence = sentence
    }
}

extension ToolError {
    /// The error a body throws for one of its tool's domain failures, its template filled from `values`; a value
    /// missing for a slot the template uses is a broken invariant and answers `internal_fault` instead.
    package static func domain(_ failure: some ToolDomainFailure, filling values: FailureValues) -> ToolError {
        failure.registration.thrown(filling: values)
    }
}

extension DomainFailureRegistration {
    /// The error thrown for this registration with `values`, as `ToolError.domain(_:filling:)` throws a declared case:
    /// `.domain` with the sentence filled, or `internal_fault` when a slot the template uses is left unfilled. AA-T9
    /// renders every registration a catalog collected through it.
    package func thrown(filling values: FailureValues) -> ToolError {
        guard let filled = DomainFailure(self, filling: values) else {
            return .internalFault(FaultReference.logged("a domain failure left a slot of its template unfilled"))
        }
        return .domain(filled)
    }
}
