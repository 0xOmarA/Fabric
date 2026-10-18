/// The lifecycle of one account as every Fabric process sees it (registry `stage`, EI 1.8).
///
/// ```
///                login (app)                 custody ok
///  (none) ──▶ creating(creatingKey) ──▶ creating(creatingStore) ──▶ active ◀──────────┐
///  active ──▶ softLoggedOut ──────────────────────────────────────────────────────────┘ re-auth, same device
///  active | softLoggedOut ──▶ retired(reason)
///  active | softLoggedOut | retired ──▶ loggingOut(stoppingOwners ▶ savingServerLogout ▶ wipingLocal ▶ serverLogout)
/// ```
///
/// `unknown` is the additive case of backbone 3.8: a stage a newer build wrote. This build treats it as "not
/// loadable by this build" (`DeliveryProblem.agentOutdated`), never as corruption, and writes no transition
/// from it.
package enum AccountStage: Sendable, Equatable {
    /// Login is creating the store (app only); the payload says how far it got.
    case creating(CreationStep)
    /// Signed in and usable when the custody check says so.
    case active
    /// The server asked for re-authentication on the same device (`soft_logout` true); everything is kept.
    case softLoggedOut(SoftLogoutCause)
    /// The store is never used for crypto again; kept for history until the user removes it.
    case retired(RetirementReason)
    /// The user chose to sign out; the journal step runs in whichever process holds it.
    case loggingOut(LogoutStep)
    /// A stage code (or stage payload) a newer build wrote.
    case unknown(UnrecognizedStage)
}

/// Steps of store creation after the token arrived (EI 1.8).
package enum CreationStep: Sendable, Equatable {
    /// The sealing key item is being created.
    case creatingKey
    /// The store is being created and bound.
    case creatingStore
}

/// Why an account is soft logged out (EI 1.10, 1.11).
package enum SoftLogoutCause: Sendable, Equatable {
    /// The server answered `M_UNKNOWN_TOKEN` with `soft_logout: true`.
    case serverRequested
    /// The refresh token expired softly (tuwunel `refresh_token_hard_logout` off, T3).
    case refreshTokenExpired
    /// A definitive rejection of a guest's token while its store holds a `guest_upgrade` row (EI 1.10 step 5, 1.36): the
    /// server may have replaced the token with the upgraded account's, which only the app's upgrade journal can tell, so
    /// the account is never retired then. Its re-authentication is "Finish creating your account" (ES 1.4.7).
    case upgradeInterrupted
}

/// Steps of the logout journal (EI 1.11), in order.
package enum LogoutStep: Sendable, Equatable, CaseIterable {
    /// Consent recorded; owners are asked to yield.
    case stoppingOwners
    /// Credentials copied to the pending-logout Keychain item.
    case savingServerLogout
    /// Local data is being removed.
    case wipingLocal
    /// Local data is gone; server logout is pending in `pending_server_logout`.
    case serverLogout

    /// The step after this one; `serverLogout` ends with the row's removal instead.
    var next: LogoutStepSuccessor {
        switch self {
        case .stoppingOwners: .step(.savingServerLogout)
        case .savingServerLogout: .step(.wipingLocal)
        case .wipingLocal: .step(.serverLogout)
        case .serverLogout: .rowRemoval
        }
    }
}

/// What follows a logout step.
enum LogoutStepSuccessor: Equatable {
    /// Another step.
    case step(LogoutStep)
    /// The registry row is deleted.
    case rowRemoval
}

/// A stage this build cannot read: its stored code and payload, kept verbatim.
package struct UnrecognizedStage: Sendable, Hashable {
    /// `account.stage`.
    package let code: Int64
    /// `account.stage_detail`; `nil` exactly when the column is `NULL`.
    package let detail: [UInt8]?

    /// A stage from its stored columns.
    package init(code: Int64, detail: [UInt8]?) {
        self.code = code
        self.detail = detail
    }
}

/// The persisted form of a stage: `stage` code and `stage_detail` bytes (EI 1.5).
///
/// Codes are append-only. The payload is a short byte string: the creation step, soft-logout cause, retirement
/// reason (with its evidence) or logout step code. A code or payload this build does not know decodes as
/// `.unknown`, so a later build's additions never read as corruption (backbone 3.8).
///
/// A guest's logout steps are stored under their own payload codes, 5 to 8 for `stoppingOwners` to `serverLogout`
/// (EI 1.11, 1.36): a build before guests decodes them as `.unknown` at every read and so never runs a guest's journal
/// as a member's (`/logout`, no leaves). This build decodes both code sets to the same `LogoutStep`; the row's access
/// says which journal runs.
struct StoredStage: Equatable {
    /// `account.stage`.
    let code: Int64
    /// `account.stage_detail`.
    let detail: [UInt8]?

    /// The stored form of `stage` for a row of `access`: a guest's logout steps take the guest codes (an access this build
    /// does not know never reaches a write, since such a row is not loadable).
    init(_ stage: AccountStage, access: AccountAccess) {
        switch (stage, access) {
        case (.loggingOut(let step), .guest), (.loggingOut(let step), .unknown):
            self.init(code: 5, detail: [Self.guestCode(of: step)])
        case (.creating, _), (.active, _), (.softLoggedOut, _), (.retired, _), (.loggingOut, .member), (.unknown, _):
            self.init(member: stage)
        }
    }

    /// The stored form of `stage` under the member codes.
    private init(member stage: AccountStage) {
        switch stage {
        case .creating(.creatingKey):
            self.init(code: 1, detail: [1])
        case .creating(.creatingStore):
            self.init(code: 1, detail: [2])
        case .active:
            self.init(code: 2, detail: nil)
        case .softLoggedOut(.serverRequested):
            self.init(code: 3, detail: [1])
        case .softLoggedOut(.refreshTokenExpired):
            self.init(code: 3, detail: [2])
        case .softLoggedOut(.upgradeInterrupted):
            self.init(code: 3, detail: [3])
        case .retired(let reason):
            self.init(code: 4, detail: Self.encode(reason))
        case .loggingOut(let step):
            self.init(code: 5, detail: [Self.code(of: step)])
        case .unknown(let unrecognized):
            self.init(code: unrecognized.code, detail: unrecognized.detail)
        }
    }

    /// A stored form from its columns.
    init(code: Int64, detail: [UInt8]?) {
        self.code = code
        self.detail = detail
    }

    /// The stage these columns hold; anything unknown is `.unknown`.
    var stage: AccountStage {
        switch (code, detail) {
        case (1, [1]?): .creating(.creatingKey)
        case (1, [2]?): .creating(.creatingStore)
        case (2, nil): .active
        case (3, [1]?): .softLoggedOut(.serverRequested)
        case (3, [2]?): .softLoggedOut(.refreshTokenExpired)
        case (3, [3]?): .softLoggedOut(.upgradeInterrupted)
        case (4, let bytes?): Self.reason(bytes).map(AccountStage.retired) ?? unknown
        case (5, let bytes?): Self.logoutStep(bytes).map(AccountStage.loggingOut) ?? unknown
        default: unknown
        }
    }

    /// These columns as an unrecognised stage.
    private var unknown: AccountStage {
        .unknown(UnrecognizedStage(code: code, detail: detail))
    }

    /// The code of a logout step.
    private static func code(of step: LogoutStep) -> UInt8 {
        switch step {
        case .stoppingOwners: 1
        case .savingServerLogout: 2
        case .wipingLocal: 3
        case .serverLogout: 4
        }
    }

    /// The guest code of a logout step (EI 1.11): the member code plus 4.
    static func guestCode(of step: LogoutStep) -> UInt8 {
        switch step {
        case .stoppingOwners: 5
        case .savingServerLogout: 6
        case .wipingLocal: 7
        case .serverLogout: 8
        }
    }

    /// The member code of a logout step, the only code set a build before guests decodes.
    static func memberCode(of step: LogoutStep) -> UInt8 {
        code(of: step)
    }

    /// The logout step a one-byte payload names under either code set, or `nil` for a payload this build does not know.
    private static func logoutStep(_ bytes: [UInt8]) -> LogoutStep? {
        guard bytes.count == 1 else {
            return nil
        }
        return LogoutStep.allCases.first { [code(of: $0)] == bytes || [guestCode(of: $0)] == bytes }
    }

    /// The payload of a retirement reason: the reason code, then its evidence code where it has one.
    private static func encode(_ reason: RetirementReason) -> [UInt8] {
        switch reason {
        case .copiedFromAnotherMac: [1]
        case .rolledBack(.keychainAhead): [2, 1]
        case .rolledBack(.serverAhead): [2, 2]
        case .deviceRevoked(let evidence): [3, revocationCode(evidence)]
        case .sealingKeyLost: [4]
        case .storeMissing: [5]
        case .storeIdentityConflict: [6]
        case .replacedAtUpgrade: [7]
        }
    }

    /// The reason a payload names, or `nil` for a payload this build does not know.
    private static func reason(_ bytes: [UInt8]) -> RetirementReason? {
        switch bytes {
        case [1]: .copiedFromAnotherMac
        case [2, 1]: .rolledBack(.keychainAhead)
        case [2, 2]: .rolledBack(.serverAhead)
        case [4]: .sealingKeyLost
        case [5]: .storeMissing
        case [6]: .storeIdentityConflict
        case [7]: .replacedAtUpgrade
        default: RevocationEvidence.allCases.first { [3, revocationCode($0)] == bytes }.map(RetirementReason.deviceRevoked)
        }
    }

    /// The code of a revocation evidence.
    private static func revocationCode(_ evidence: RevocationEvidence) -> UInt8 {
        switch evidence {
        case .hardLogout: 1
        case .invalidGrant: 2
        case .refreshTokenReuse: 3
        case .deviceMissing: 4
        case .keysMissingAfterReauth: 5
        }
    }
}
