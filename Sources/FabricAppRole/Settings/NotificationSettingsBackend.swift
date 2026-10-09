package import FabricCore
internal import FabricNotify
package import FabricRuntime
package import FabricStore
internal import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// The notification pane's changes (ES 1.8.11, PN 1.12) as FabricUI's `NotificationSettingsControlling`:
///
/// | Change | Where it goes |
/// |---|---|
/// | A push-rule setting | `NotificationSettingsEditor`'s minimal edits of the stored rules, each a `sync.editSharedDocument` command on its document's lane (read latest, patch, PUT, read back in the owner) |
/// | "Notifications on this Mac", privacy, receipts | the ledger's preferences (`LedgerPreferences`), written by the account's owner |
/// | Background delivery | the registry's preference (`DevicePreferences`), which posts `agentStatusChanged`, so the registrar reconciles |
///
/// The pane shows what the app reads back, not what was clicked, so `applied` here means the change was recorded; the
/// pane's snapshot follows the store.
///
/// ```swift
/// let model = NotificationSettingsModel(snapshot: snapshot, controller: NotificationSettingsBackend(...))
/// ```
nonisolated package struct NotificationSettingsBackend: NotificationSettingsControlling {
    /// The account's user.
    private let user: UserId
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// The account's owner.
    private let owner: OwnerAccess
    /// The background-delivery preference.
    private let preferences: DevicePreferences

    /// The changes of `user`'s account over its `readers`, `commands` and `owner`, and the device's `preferences`.
    package init(user: UserId, readers: ReaderPool, commands: any CommandSubmitter, owner: OwnerAccess, preferences: DevicePreferences) {
        self.user = user
        self.readers = readers
        self.commands = commands
        self.owner = owner
        self.preferences = preferences
    }

    /// Applies `change`.
    package func apply(_ change: NotificationSettingsChange) async -> NotificationSettingsOutcome {
        switch change {
        case .rule(let choice):
            return await applyRule(choice)
        case .deviceDelivery(let delivery):
            return await writeLedger { txn throws(StoreFailure) in try LedgerPreferences.setDeviceDelivery(delivery, in: &txn) }
        case .privacy(let privacy):
            return await writeLedger { txn throws(StoreFailure) in try LedgerPreferences.setPrivacy(privacy, in: &txn) }
        case .receipts(let receipts):
            return await writeLedger { txn throws(StoreFailure) in try LedgerPreferences.setReceiptVisibility(receipts, in: &txn) }
        case .backgroundDelivery(let preference):
            do {
                try await preferences.setBackgroundDelivery(preference)
                return .applied
            } catch {
                Log.ui.error("the background-delivery preference could not be written: \(String(describing: error), privacy: .public)")
                return .failed(.storage)
            }
        }
    }

    /// Records the push-rule edits of `choice` against the stored rules.
    private func applyRule(_ choice: NotificationSettingChoice) async -> NotificationSettingsOutcome {
        let user = user
        let edits: [SharedDocumentEdit]
        do {
            edits = try await readers.read { snapshot throws(StoreFailure) in try NotificationRulesReading.edits(for: choice, of: user, in: snapshot) }.value
        } catch {
            Log.ui.error("the push rules could not be read: \(String(describing: error), privacy: .public)")
            return .failed(.storage)
        }
        for edit in edits {
            do {
                let keyed = try KeyedDocumentEdit(edit)
                _ = try await commands.submit(try RoomCommands.command(EditSharedDocumentCommand(keyed), lane: keyed.lane))
            } catch {
                Log.ui.error("a push-rule edit could not be recorded: \(String(describing: error), privacy: .public)")
                return .failed(.storage)
            }
        }
        return .applied
    }

    /// Writes a ledger preference in the owner.
    private func writeLedger(_ body: @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> Void) async -> NotificationSettingsOutcome {
        do throws(OwnerWriteFailure) {
            try await owner.write(body)
            return .applied
        } catch {
            Log.ui.error("a notification preference could not be written: \(String(describing: error), privacy: .public)")
            return .failed(.storage)
        }
    }
}
