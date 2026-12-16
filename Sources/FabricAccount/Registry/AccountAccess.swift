package import FabricAPI
package import FabricCore

/// What an account may do on its server (registry `account.access`; EI 1.8, 1.36).
///
/// The access is orthogonal to the stage: a guest is `active`, `softLoggedOut`, `retired` or `loggingOut` like any
/// account. It is written with the row at creation and changes only from `guest` to `member`, by the app, through
/// `AccountRegistry.transitionAccess` (upgrade step 5). A code a newer build wrote is `unknown`, which
/// `ProcessRuntime.ownable` and the agent's standing treat as not loadable by this build (backbone 3.8).
package enum AccountAccess: Sendable, Equatable {
    /// A full account (code 1, the column's default).
    case member
    /// A guest (`guest_access.md`, code 2): only the module's list of operations.
    case guest
    /// A code a newer build wrote: not loadable by this build (backbone 3.8).
    case unknown(Int64)

    /// The access a stored code names; a code this build does not know is `unknown`, never corruption.
    package init(code: Int64) {
        switch code {
        case 1: self = .member
        case 2: self = .guest
        default: self = .unknown(code)
        }
    }

    /// The stored code.
    package var code: Int64 {
        switch self {
        case .member: 1
        case .guest: 2
        case .unknown(let code): code
        }
    }

    /// The token access a row of this access holds: a code this build does not know is treated as a guest's, the
    /// smaller list (EI 1.36: an unknown `credentials.access` code reads as guest, so the same rule holds for the row).
    package var tokenAccess: TokenAccess {
        switch self {
        case .member: .member
        case .guest, .unknown: .guest
        }
    }
}

/// Project the registry's versioned access onto the two profiles understood by a running owner.
extension AccessProfile {
    /// The profile of a row of `access`: an access this build does not know never reaches an owner (it is not loadable),
    /// and would get the smaller profile if it did.
    package init(_ access: AccountAccess) {
        switch access {
        case .member: self = .member
        case .guest, .unknown: self = .guest
        }
    }
}

/// Which guest a registry row replaces (`account.replaces`, EI 1.8): the row of a guest's upgrade onto another device,
/// or of a member sign-in of a stored guest's user, names that guest and becomes `active` only in the compare-and-set
/// that retires it.
package enum RowReplacement: Sendable, Equatable {
    /// The row replaces no account (`NULL`).
    case original
    /// The row replaces this guest.
    case replacing(AccountKey)
}

/// How the account signed in on this Mac (registry `account.sign_in`; DESIGN 3.24.2): Change Password asks for the
/// current password only of an account that signed in, or registered, with one. A single sign-on, a login token, OAuth
/// or a guest's registration leaves the account with no password Fabric knows of. Written with the row at creation, by
/// the guest upgrade, which registers the guest with a password (EI 1.36), and by every re-authentication on the row
/// (EI 1.11), which may sign in another way than the row's first sign-in did. A row from before the method was recorded
/// learns it from its server's sign-in methods once Settings reads them (`init(learntFrom:)`).
package enum SignInMethod: Sendable, Equatable {
    /// A row written before Fabric recorded the method (code 1, the column's default), or a code a newer build wrote.
    case notRecorded
    /// A password sign-in or a registration with a password (code 2).
    case password
    /// Single sign-on, a login token, OAuth or a guest's registration: no password (code 3).
    case withoutPassword

    /// The method a stored code names; a code this build does not know reads as not recorded, never corruption.
    package init(code: Int64) {
        switch code {
        case 2: self = .password
        case 3: self = .withoutPassword
        default: self = .notRecorded
        }
    }

    /// What a server's sign-in methods (`GET /login`) tell of an account whose row records no method: a server that
    /// offers no `m.login.password` leaves its accounts without a password Fabric can use, whichever way they signed in,
    /// so the account signed in without one; a server that offers a password tells nothing (the account may have signed
    /// in with it or with single sign-on beside it), and the method stays not recorded.
    package init(learntFrom flows: LoginFlows) {
        self = flows.flow(of: .password) == nil ? .withoutPassword : .notRecorded
    }

    /// The stored code.
    package var code: Int64 {
        switch self {
        case .notRecorded: 1
        case .password: 2
        case .withoutPassword: 3
        }
    }
}
