package import FabricAccount
package import FabricCore
internal import os

/// The completion of every sign-in of the app (EI 1.9, 1.36): `AccountCreation` for the grant, except that a member
/// grant of a stored guest's user is completed as `replacingGuest`.
///
/// A guest has no password, so only an upgrade (perhaps one whose answer was lost) lets the user sign in as the guest's
/// user; the server has then made that guest a full account. When a member grant's user ID and homeserver equal those
/// of a guest row that is `active` or `softLoggedOut`, the new row records the guest in `replaces` and becomes `active`
/// only in the compare-and-set that retires the guest `replacedAtUpgrade`, so a sign-in never makes two ownable rows of
/// one user out of a guest. The completion runs in the guest's queue (`GuestUpgradeQueue`), after any upgrade attempt or
/// recovery of that guest has ended, and reads the registry again there: a guest upgraded in place or removed meanwhile
/// leaves an ordinary member creation.
///
/// ```swift
/// let completion = GrantCompletion(creation: creation, registry: environment.registry, queue: environment.guestUpgrades)
/// let account = try await completion.complete(.member(session))
/// ```
package struct GrantCompletion: Sendable {
    /// The creation.
    private let creation: AccountCreation
    /// The registry the stored guests are read from.
    private let registry: AccountRegistry
    /// The queue of work about stored guests.
    private let queue: GuestUpgradeQueue

    /// A completion creating through `creation`, reading `registry`, queueing in `queue`.
    package init(creation: AccountCreation, registry: AccountRegistry, queue: GuestUpgradeQueue) {
        self.creation = creation
        self.registry = registry
        self.queue = queue
    }

    /// Creates the account of `grant`, as `replacingGuest` for a member grant of a stored ownable guest's user.
    package func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        guard case .member(let session) = grant, let guest = await StoredGuests.ownableGuest(of: session.userId, on: session, in: registry) else {
            return try await creation.create(for: grant)
        }
        let creation = creation
        let registry = registry
        return try await queue.run(for: guest) { () async throws(AccountCreationFailure) -> AccountKey in
            guard await StoredGuests.isOwnableGuest(guest, in: registry) else {
                return try await creation.create(for: grant)
            }
            Log.launch.notice("a member sign-in of a stored guest's user replaces the guest")
            return try await creation.create(for: .replacingGuest(session, guest))
        }
    }
}

/// Reads of the registry's stored guests.
enum StoredGuests {
    /// The guest row of `user` on `session`'s homeserver that is `active` or `softLoggedOut`, if any; a registry that
    /// cannot be read finds none, and the sign-in completes as a member's.
    static func ownableGuest(of user: UserId, on session: SignedInSession, in registry: AccountRegistry) async -> AccountKey? {
        let rows: [RegisteredAccount]
        do throws(RegistryFailure) {
            rows = try await registry.accounts()
        } catch {
            return nil
        }
        return rows.first { row in row.userId == user && row.homeserver == session.homeserver && isOwnableGuest(row) }?.key
    }

    /// Whether `guest`'s row is still a guest that is `active` or `softLoggedOut`.
    static func isOwnableGuest(_ guest: AccountKey, in registry: AccountRegistry) async -> Bool {
        do throws(RegistryFailure) {
            guard case .found(let row) = try await registry.account(guest) else {
                return false
            }
            return isOwnableGuest(row)
        } catch {
            return false
        }
    }

    /// Whether `row` is a guest that is `active` or `softLoggedOut`.
    static func isOwnableGuest(_ row: RegisteredAccount) -> Bool {
        switch (row.access, row.stage) {
        case (.guest, .active), (.guest, .softLoggedOut): true
        case (.guest, _), (.member, _), (.unknown, _): false
        }
    }
}
