/// Which process writes the registry: the two roles have different rights (EI 1.8, PN 1.2.4, backbone 3.1).
package enum RegistryWriter: Sendable, Equatable {
    /// The app role: login, re-authentication, the user's logout confirmation, and everything the agent may do.
    case app
    /// The agent role: only `active → softLoggedOut`, `active → retired(reason)` from its own custody or refresh
    /// verdicts, and the logout journal's steps after `stoppingOwners`.
    case agent
}

/// One requested stage change, as reported in a refusal.
package struct StageChange: Sendable, Equatable {
    /// The stage the row held.
    package let from: AccountStage
    /// The stage asked for.
    package let to: AccountStage
    /// Who asked.
    package let writer: RegistryWriter

    /// A change from its parts.
    package init(from: AccountStage, to: AccountStage, writer: RegistryWriter) {
        self.from = from
        self.to = to
        self.writer = writer
    }
}

/// The transition table of EI 1.8: who may move an account from one stage to another.
///
/// | Transition | App | Agent |
/// |------------|-----|-------|
/// | `creating(creatingKey) → creating(creatingStore)`, `creating(creatingStore) → active` | yes | never |
/// | `softLoggedOut → active` (re-authentication), `softLoggedOut → retired` (continuity check failed) | yes | never |
/// | `active → softLoggedOut`, `active → retired(reason)` | yes | yes |
/// | `active` / `softLoggedOut` / `retired` `→ loggingOut(.stoppingOwners)` (the user's confirmation) | yes | never |
/// | `loggingOut(step) → loggingOut(next step)` | yes | yes |
///
/// Every other change, and any change from or to a stage this build does not know, is invalid for both. So is a change
/// to `retired(.replacedAtUpgrade)`: only `AccountRegistry.finishReplacement`'s joint compare-and-set writes it, together
/// with the replacing row's `active` (EI 1.8).
enum StageTransition {
    /// The rule's verdict for `change`.
    static func judge(_ change: StageChange) -> TransitionPermission {
        let rights: TransitionRights
        switch (change.from, change.to) {
        case (_, .retired(.replacedAtUpgrade)):
            return .invalid
        case (.creating(.creatingKey), .creating(.creatingStore)),
            (.creating(.creatingStore), .active),
            (.softLoggedOut, .active),
            (.softLoggedOut, .retired),
            (.active, .loggingOut(.stoppingOwners)),
            (.softLoggedOut, .loggingOut(.stoppingOwners)),
            (.retired, .loggingOut(.stoppingOwners)):
            rights = .appOnly
        case (.active, .softLoggedOut), (.active, .retired):
            rights = .bothRoles
        case (.loggingOut(let step), .loggingOut(let next)) where step.next == .step(next):
            rights = .bothRoles
        case (.creating, _), (.active, _), (.softLoggedOut, _), (.retired, _), (.loggingOut, _), (.unknown, _):
            return .invalid
        }
        switch (rights, change.writer) {
        case (.bothRoles, _), (.appOnly, .app): return .permitted
        case (.appOnly, .agent): return .forbiddenForWriter
        }
    }
}

/// The verdict of the transition table.
enum TransitionPermission: Equatable {
    /// The writer may make the change.
    case permitted
    /// The change exists but this writer may not make it.
    case forbiddenForWriter
    /// No writer may make the change.
    case invalid
}

/// Who may make a valid change.
private enum TransitionRights {
    /// Only the app.
    case appOnly
    /// The app and the agent.
    case bothRoles
}
