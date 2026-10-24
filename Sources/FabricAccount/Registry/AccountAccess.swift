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

/// Which guest a registry row replaces (`account.replaces`, EI 1.8): the row of a guest's upgrade onto another device,
/// or of a member sign-in of a stored guest's user, names that guest and becomes `active` only in the compare-and-set
/// that retires it.
package enum RowReplacement: Sendable, Equatable {
    /// The row replaces no account (`NULL`).
    case original
    /// The row replaces this guest.
    case replacing(AccountKey)
}
