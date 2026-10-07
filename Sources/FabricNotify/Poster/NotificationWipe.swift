package import FabricCore
internal import os

/// Removes every delivered notification of one account, for the logout journal's `wipingLocal` step (PN 1.8.5,
/// 5.2; EI 1.11, EI P3).
///
/// It needs no writer and changes no ledger row: the rows are deleted with the account directory right after. The
/// journal calls it only while `acquireForWipe` holds the account's lease, which proves that no reconciler of the
/// account runs, and every owner skipped its last pass at `stoppingOwners`, so nothing can be added after the
/// removal. Repeating it after a kill removes nothing more. A delivered list that cannot be read is logged and
/// leaves the notifications to the prefix sweep at the next start, which removes every identifier of an account
/// without a registry row. FabricRuntime adapts it to FabricAccount's `NotificationWiping`, so the journal never
/// depends on FabricNotify.
///
/// ```swift
/// let wipe = NotificationWipe(presenter: presenter)
/// await wipe.removeDelivered(account: key)
/// ```
package struct NotificationWipe: Sendable {
    /// The presenter.
    private let presenter: any NotificationPresenter

    /// A wipe through `presenter`.
    package init(presenter: any NotificationPresenter) {
        self.presenter = presenter
    }

    /// Removes every delivered notification whose identifier carries `account`'s prefix; health notices
    /// (`fab1.h.`) and other accounts' notifications stay. Returns how many it removed.
    ///
    /// After the removal it reaches `notify.afterNotificationWipeBeforeDelete`, the kill between the removal and the
    /// journal's deletion of the directory (PN-S41): the next run of the journal repeats the wipe. A `fail` rule has
    /// nothing to undo here, since the removal is done and is the wipe's last step; the journal's
    /// `logout.afterNotificationsRemoved` is the in-process stop at the same moment.
    @discardableResult
    package func removeDelivered(account: AccountKey) async -> Int {
        let prefix = NotificationIdentifier.accountPrefix(account)
        let delivered: [DeliveredNotification]
        do {
            delivered = try await presenter.delivered()
        } catch {
            Log.notifications.error("logout wipe could not list delivered notifications; the next start's sweep removes them")
            return 0
        }
        let identifiers = delivered.map(\.identifier).filter { $0.rawValue.hasPrefix(prefix) }
        if !identifiers.isEmpty {
            await presenter.remove(identifiers)
        }
        _ = NotifyCrashPoints.afterNotificationWipeBeforeDelete.reach()
        Log.notifications.notice("logout wipe removed \(identifiers.count, privacy: .public) notifications")
        return identifiers.count
    }
}
