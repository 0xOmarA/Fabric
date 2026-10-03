/// Proof that the user confirmed one destructive action (backbone 5.4, C30, C59).
///
/// Every API that deletes a store, a key, a token, a backup or a whole cache takes one, and only the explicit
/// confirmation flows construct it: the initialiser is callable only from files on
/// `scripts/consent-allowlist.txt` (lint L5). Dismissing a dialog never constructs one, so no recovery path
/// can reach deletion. The subject names what was confirmed, so a consent to forget one room cannot be passed
/// to an API that deletes an account. Always write the type name when constructing one: L5 scans for
/// `DestructiveConsent(`, so `.init(confirming:)` with an inferred type escapes it until the rule also
/// matches that form.
package struct DestructiveConsent: Sendable, Equatable {
    /// What the user confirmed.
    package let subject: DestructiveSubject

    /// Records the user's confirmation of `subject`.
    package init(confirming subject: DestructiveSubject) {
        self.subject = subject
    }
}

/// The things whose deletion needs consent.
package enum DestructiveSubject: Sendable, Equatable {
    /// One account's local data: store, keys, tokens, Keychain items (logout, removing a retired session).
    case account(AccountKey)
    /// One room's local history (forget room, DC 16).
    case room(AccountKey, RoomId)
    /// One account's server-side key backup (reset backup, EI).
    case keyBackup(AccountKey)
    /// The whole media cache (Clear Media Cache, ES).
    case mediaCache
    /// The damaged UI state file kept aside (Remove damaged UI data, ES 1.8.14).
    case damagedInterfaceState
}
