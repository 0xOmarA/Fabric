package import FabricAccount
package import FabricCore
package import FabricNotify

/// The conformance FabricRuntime supplies for EI's `NotificationWiping` (EI 1.11, 5.1; PN 5.2 P3): FabricNotify's
/// `NotificationWipe.removeDelivered(account:)`, which removes every delivered notification with the account's
/// prefix and writes nothing to the store. The logout journal's `wipingLocal` step calls it under the wipe lease,
/// before it deletes the account directory, so the wave-5 journal never depends on FabricNotify.
///
/// ```swift
/// let parts = JournalParts(..., leases: coordinator, notifications: NotificationWipeAdapter(wipe: NotificationWipe(presenter: presenter, relistingOn: time)), ...)
/// ```
package struct NotificationWipeAdapter: NotificationWiping {
    /// FabricNotify's remover.
    private let wipe: NotificationWipe

    /// An adapter over `wipe`.
    package init(wipe: NotificationWipe) {
        self.wipe = wipe
    }

    /// Removes every delivered notification of `account`; removing none is success. A wipe stopped at its crash
    /// point is passed on as `interrupted`.
    package func removeDelivered(account: AccountKey) async -> NotificationWipeEnd {
        switch await wipe.removeDelivered(account: account) {
        case .removed: .completed
        case .interrupted: .interrupted
        }
    }
}
