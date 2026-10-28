package import FabricCore

/// Removes an account's delivered notifications under the wipe lease (EI 1.11, 5.1; PN 1.8.5).
///
/// Declared here so the logout journal, which FabricAccount builds below FabricNotify, can call it; FabricRuntime
/// (W9.1) supplies the conformance as an adapter over FabricNotify's `NotificationWipe.removeDelivered(account:)`.
/// The removal writes no ledger row (the store is deleted next) and removes every delivered notification whose
/// identifier carries the account's prefix. Because it runs only while the wipe holds the account's lease, no
/// owner exists that could present a notification of the account afterwards (attack R3-NOTIFICATIONS-10).
///
/// ```swift
/// if case .interrupted = await notifications.removeDelivered(account: account) { return }
/// ```
package protocol NotificationWiping: Sendable {
    /// Removes every delivered notification of `account`; removing none is success, so a repeat after a kill
    /// does nothing more. Answers `interrupted` when a debug crash rule stopped the wipe after the removal, so the
    /// journal stops where a kill would have.
    func removeDelivered(account: AccountKey) async -> NotificationWipeEnd
}

/// How the removal of an account's delivered notifications ended, for the logout journal.
package enum NotificationWipeEnd: Sendable, Hashable {
    /// The removal finished; the journal goes on.
    case completed
    /// A debug crash rule stopped the wipe after the removal; the journal stops as `afterNotificationsRemoved`.
    case interrupted
}
