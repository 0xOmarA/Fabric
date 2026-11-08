package import FabricAccount
package import FabricWork

/// The window's way to the account's identity features (EI 1.37; owner decision 8): the identity question, the check of
/// a typed server, the consent to clear-text lookups, lookups, invitations by email address or phone number for a room
/// or a new room (W14.10's forms), and the validation of an address before its bind (W14.9's Email and phone).
///
/// The identity session lives in the account's owner, which holds its sealed token and runs its terms flow, so each
/// call reaches the owner first (`OwnerAccess`) and answers `notOwned` while another process owns the account; the
/// invitations it records go through the window's command submitter like every other command of the window.
///
/// ```swift
/// let invitations = try await surface.identity.invitations()
/// let results = try await invitations.invite([address], to: room, interaction: .user(sheet), trace: .random())
/// ```
package struct AccountIdentity: Sendable {
    /// The account's owner.
    private let owner: OwnerAccess
    /// Where invitations are recorded.
    private let commands: any CommandSubmitter

    /// The identity features of `owner`'s account, recording through `commands`.
    package init(owner: OwnerAccess, commands: any CommandSubmitter) {
        self.owner = owner
        self.commands = commands
    }

    /// The owner's identity session: the question, the check, the consent and every identity request.
    package func session() async throws(AccountIdentityUnavailable) -> IdentitySession {
        guard let runtime = await owner.runtime() else {
            throw .notOwned
        }
        return runtime.identity
    }

    /// Hashed lookups through the owner's session.
    package func lookup() async throws(AccountIdentityUnavailable) -> IdentityLookup {
        IdentityLookup(session: try await session())
    }

    /// Invitations by address through the owner's session, recorded through the window's submitter.
    package func invitations() async throws(AccountIdentityUnavailable) -> AddressInvitations {
        AddressInvitations(lookup: try await lookup(), commands: commands)
    }

    /// Validation of an address at the owner's identity server, the step before its bind.
    package func validation() async throws(AccountIdentityUnavailable) -> IdentityValidation {
        IdentityValidation(identity: try await session())
    }
}

/// Why the account's identity features cannot be reached now.
package enum AccountIdentityUnavailable: Error, Sendable, Equatable {
    /// Another process owns the account now, or nobody does yet.
    case notOwned
}
