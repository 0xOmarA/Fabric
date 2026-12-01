internal import FabricAccount
internal import FabricCore
internal import FabricNotify
package import FabricRuntime
internal import FabricStore
package import FabricUI
internal import os

/// The notification pane's changes (ES 1.8.11, PN 1.12) as FabricUI's `NotificationSettingsControlling`:
///
/// | Change | Where it goes |
/// |---|---|
/// | A push-rule setting | `NotificationSettingsEditor`'s minimal edits of the stored rules, each a `sync.editSharedDocument` command on its document's lane (read latest, patch, PUT, read back in the owner), through `PushRuleEditSubmitter`, followed until the server took or refused it |
/// | "Notifications on this Mac", privacy, receipts | the ledger's preferences (`LedgerPreferences`), written by the account's owner |
/// | Background delivery | the registry's preference (`DevicePreferences`), which posts `agentStatusChanged`, so the registrar reconciles |
///
/// The pane shows what the app reads back, not what was clicked: `applied` means the server took a push-rule change (a
/// refusal is a failure with the server's code) and the store took a local one; the pane's snapshot follows the store.
///
/// ```swift
/// let model = NotificationSettingsModel(snapshot: snapshot, controller: NotificationSettingsBackend(...), time: time)
/// ```
nonisolated package struct NotificationSettingsBackend: NotificationSettingsControlling {
    /// Records push-rule settings, as the per-room backend does (`PushRuleEditSubmitter`).
    private let rules: PushRuleEditSubmitter
    /// The account's owner.
    private let owner: OwnerAccess
    /// The background-delivery preference.
    private let preferences: DevicePreferences
    /// The account's user, whose "New activity" a stricter privacy level puts in place of what was shown.
    private let user: UserId

    /// The changes of the account represented by `surface`, including the inbox its push-rule follower reads.
    package init(surface: AccountSurface, preferences: DevicePreferences) {
        rules = PushRuleEditSubmitter(
            user: surface.account.userId, readers: surface.readers, feed: surface.feed, commands: surface.commands,
            owner: surface.owner, inbox: surface.inbox, followed: surface.followedEdits)
        owner = surface.owner
        self.preferences = preferences
        user = surface.account.userId
    }

    /// Applies `change`.
    package func apply(_ change: NotificationSettingsChange) async -> NotificationSettingsOutcome {
        switch change {
        case .rule(let choice):
            return await rules.apply(choice)
        case .deviceDelivery(let delivery):
            return await writeLedger { txn throws(StoreFailure) in try LedgerPreferences.setDeviceDelivery(delivery, in: &txn) }
        case .privacy(let privacy):
            let user = user
            return await writeLedger { txn throws(StoreFailure) in try LedgerPreferences.setPrivacy(privacy, account: user, in: &txn) }
        case .receipts(let receipts):
            return await writeLedger { txn throws(StoreFailure) in try LedgerPreferences.setReceiptVisibility(receipts, in: &txn) }
        case .activity(let key, let enabled):
            return await writeLedger { txn throws(StoreFailure) in try ActivityPreferences.set(key, to: enabled, in: &txn) }
        case .backgroundDelivery(let preference):
            do {
                try await preferences.setBackgroundDelivery(preference)
                return .applied
            } catch {
                Log.ui.error("the background-delivery preference could not be written: \(cases: error)")
                return .failed(.storage)
            }
        }
    }

    /// Writes a ledger preference in the owner.
    private func writeLedger(_ body: @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async -> NotificationSettingsOutcome {
        do throws(OwnerWriteFailure) {
            try await owner.write(body)
            return .applied
        } catch {
            Log.ui.error("a notification preference could not be written: \(cases: error)")
            return .failed(.storage)
        }
    }
}
