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
    /// (`fab1.h.`) and other accounts' notifications stay. Returns how many it removed, and whether the wipe was
    /// stopped at its crash point.
    ///
    /// After the removal it reaches `notify.afterNotificationWipeBeforeDelete`, the kill between the removal and the
    /// journal's deletion of the directory (PN-S41): the next run of the journal repeats the wipe. A `fail` or `halt`
    /// rule there answers `interrupted`, so the journal stops before the directory leaves its place, as the kill would
    /// have; the removal itself is done and has nothing to undo.
    @discardableResult
    package func removeDelivered(account: AccountKey) async -> NotificationWipeOutcome {
        let prefix = NotificationIdentifier.accountPrefix(account)
        let delivered: [DeliveredNotification]
        do {
            delivered = try await presenter.delivered()
        } catch {
            Log.notifications.error("logout wipe could not list delivered notifications; the next start's sweep removes them")
            return .removed(0)
        }
        let identifiers = delivered.map(\.identifier).filter { $0.rawValue.hasPrefix(prefix) }
        if !identifiers.isEmpty {
            await presenter.remove(identifiers)
        }
        if NotifyCrashPoints.afterNotificationWipeBeforeDelete.reach() == .fail {
            Log.notifications.notice("logout wipe removed \(identifiers.count, privacy: .public) notifications and stopped at its crash point")
            return .interrupted(removed: identifiers.count)
        }
        Log.notifications.notice("logout wipe removed \(identifiers.count, privacy: .public) notifications")
        return .removed(identifiers.count)
    }
}

/// How a logout wipe of delivered notifications ended.
package enum NotificationWipeOutcome: Sendable, Hashable {
    /// The wipe finished after removing this many notifications.
    case removed(Int)
    /// The wipe removed this many notifications and was then stopped at `notify.afterNotificationWipeBeforeDelete`;
    /// the journal must not go on.
    case interrupted(removed: Int)
}
