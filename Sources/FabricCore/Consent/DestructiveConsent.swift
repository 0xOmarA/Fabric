/// Proof that the user confirmed one destructive action (backbone 5.4, C30, C59).
///
/// Every API that deletes a store, a key, a token, a backup or a whole cache takes one, and only the explicit
/// confirmation flows construct it: the initialiser is callable only from files on
/// `scripts/consent-allowlist.txt` (lint L5). Dismissing a dialog never constructs one, so no recovery path
/// can reach deletion. The subject names what was confirmed, so a consent to forget one room cannot be passed
/// to an API that deletes an account. L5 catches `DestructiveConsent(`, `DestructiveConsent.init(` and
/// `.init(confirming:` only when the call opens on one line, so a construction split across lines (a line
/// break between the type name and the parenthesis, or between `.init(` and `confirming:`) escapes it: always
/// write the call on one line.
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
    /// One account's secret-storage copies under keys other than the default ("Remove the other copies", EI 1.26).
    case secretStorageCopies(AccountKey)
    /// The whole media cache (Clear Media Cache, ES).
    case mediaCache
    /// The damaged UI state file kept aside (Remove damaged UI data, ES 1.8.14).
    case damagedInterfaceState
}
