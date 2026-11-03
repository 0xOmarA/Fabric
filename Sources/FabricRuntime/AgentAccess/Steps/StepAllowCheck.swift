package import FabricCore
package import FabricWork

/// The one check every submitter of an allowed step runs first (agent access 4.6, 4.7): the agent when it reads an
/// `allowed` answer, and the app's `StepConsentSubmitter` before it builds a consent. It runs, for that step, the
/// checks the call ran: the step is still `allowed` (not withdrawn by a revocation, a narrowing or the cancel route);
/// the client still holds a current, anchored grant on the account; the grant's scope and consented classes still admit
/// the payload's class; and the payload's room still resolves as visible under the current grant. Any failure is a
/// withdrawal, and nothing is submitted, so one stale click on an old sheet never acts for a client the user has since
/// limited.
///
/// ```swift
/// switch await StepAllowCheck.verdict(for: stored, grants: grants) {
/// case .submit: try await submit(stored.body.command.command)
/// case .withdraw(let reason): try await steps.withdraw(stored.id, because: reason)
/// }
/// ```
package enum StepAllowCheck {
    /// The verdict for `step`, whose row reads `state`, against the grants as `grants` reads them now.
    package static func verdict(for step: AllowCheckedStep, state: StepState, grants: any StepGrantReading) async -> StepAllowVerdict {
        guard state == .allowed else {
            return .withdraw(.notAllowed(state))
        }
        let view: StepGrantView
        switch await grants.grant(of: step.client, on: step.account) {
        case .granted(let granted): view = granted
        case .notGranted: return .withdraw(.accessRevoked)
        case .anchorUnverified: return .withdraw(.grantsUnverified)
        case .accessOff: return .withdraw(.accessOff)
        }
        guard view.consentedClasses.contains(step.actionClass), ScopeAdmission.admission(of: step.actionClass, at: view.scope) != .refused else {
            return .withdraw(.narrowed)
        }
        if let room = step.room, await !grants.roomVisible(room, to: step.client, on: step.account) {
            return .withdraw(.roomHidden)
        }
        return .submit
    }
}

/// What the allow check reads of a step (agent access 4.6): whose it is, the class its payload resolved to and the room
/// it acts in.
package struct AllowCheckedStep: Sendable, Hashable {
    /// The client that made the step.
    package let client: ClientKey
    /// The account it acts on.
    package let account: AccountKey
    /// The payload's resolved class.
    package let actionClass: ActionClass
    /// The conversation it acts in, when it acts in one.
    package let room: RoomId?

    /// The checked parts of a step.
    package init(client: ClientKey, account: AccountKey, actionClass: ActionClass, room: RoomId?) {
        self.client = client
        self.account = account
        self.actionClass = actionClass
        self.room = room
    }

    /// The checked parts of a step whose body is `body`, made by `client` on `account`.
    package init(client: ClientKey, account: AccountKey, body: StepBody) {
        self.init(client: client, account: account, actionClass: body.action.actionClass, room: body.action.room)
    }
}

/// What the allow check decided (agent access 4.6).
package enum StepAllowVerdict: Sendable, Hashable {
    /// Submit the step's command.
    case submit
    /// Withdraw the step; submit nothing.
    case withdraw(StepWithdrawal)
}

/// Why a step was withdrawn (agent access 4.6, 7.3), which the sheet and the activity log name.
package enum StepWithdrawal: Sendable, Hashable {
    /// The step was not `allowed` when the check ran (withdrawn, refused, done or expired already).
    case notAllowed(StepState)
    /// The client was revoked, or the account left its grant.
    case accessRevoked
    /// The grant set did not authenticate against its anchor.
    case grantsUnverified
    /// Agent access is turned off.
    case accessOff
    /// The grant was narrowed below the step's need (Read Only, a consented class removed).
    case narrowed
    /// The target conversation is hidden from the grant now.
    case roomHidden
    /// The client cancelled the operation through the cancel route.
    case cancelled
}

/// A grant as the allow check reads it (agent access 4.3, 4.6): its scope, the classes the user consented to and its
/// generation, read only once the grant set authenticated against its anchor.
package struct StepGrantView: Sendable, Hashable {
    /// The scope.
    package let scope: AccessScope
    /// The consented classes.
    package let consentedClasses: Set<ActionClass>
    /// The current generation.
    package let generation: Int64

    /// A view.
    package init(scope: AccessScope, consentedClasses: Set<ActionClass>, generation: Int64) {
        self.scope = scope
        self.consentedClasses = consentedClasses
        self.generation = generation
    }
}

/// What the grant reader found for a client on an account (agent access 4.3).
package enum StepGrantLookup: Sendable, Hashable {
    /// A current grant that authenticated against its anchor.
    case granted(StepGrantView)
    /// No grant: the client was revoked, or the account left the grant.
    case notGranted
    /// The account's grant set matches neither anchor entry, or the anchor is missing while grant rows exist.
    case anchorUnverified
    /// Agent access is turned off.
    case accessOff
}

/// Where the allow check reads grants and room visibility (agent access 4.6): the registry's `agent_access` rows checked
/// against the Keychain anchor, and the account store's room facts through the grant's resolver. W12.7d backs it for
/// both roles; the tests back it in memory.
package protocol StepGrantReading: Sendable {
    /// The client's current grant on the account.
    func grant(of client: ClientKey, on account: AccountKey) async -> StepGrantLookup
    /// Whether `room` resolves as visible to the client's current grant on the account (4.10).
    func roomVisible(_ room: RoomId, to client: ClientKey, on account: AccountKey) async -> Bool
}
