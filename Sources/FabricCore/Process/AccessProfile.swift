/// Which work an owner composes (PN 1.3.7), chosen from the account's access when the owner is built: the row is re-read
/// under the lock (`AccountContext.access`), so a guest owner never contains work that would send an operation outside
/// `guest_access.md`'s list. FabricNet refuses such an operation for a guest token anyway (ES 1.3.7); in a guest owner
/// that refusal is a defect, logged at `fault`.
///
/// Every kind and command handler stays registered in both profiles, so a creator never meets an unregistered kind and
/// no command row holds a lane (backbone 4.2); the profile picks variants at construction (EI 1.36, DC 9.10), never by a
/// check inside a running step.
///
/// ```swift
/// switch context.access {
/// case .member: drivers.append(CrossSigningDriver(...))
/// case .guest: break
/// }
/// ```
package enum AccessProfile: Sendable, Equatable {
    /// Everything backbone 10.3 registers.
    case member
    /// Only work whose every request is on `guest_access.md`'s list (EI 1.36, DC 9.10).
    case guest
}
