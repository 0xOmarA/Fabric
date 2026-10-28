package import FabricCore
package import FabricNotify
package import FabricStore
internal import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// One account's per-room notification backend (PN 1.12; DESIGN 3.4 and 3.13): the read of any room's notification
/// state and the write of its setting, so Hide Alerts, Show Alerts, Notify for Every Message and the muted marks work for
/// every conversation, one without a push rule included.
///
/// The read is `NotificationRulesReading.room` on the account's UI reader pool: the store only, never the network. A
/// surface subscribes to `NotificationRulesReading.roomInterest` on the account's feed and reads again when
/// `NotificationRulesReading.touches(_:room:)` says a commit concerns its room, so the state follows the echo of the
/// server's rules and a change made on another device. The write goes the way the notification pane's does
/// (`PushRuleEditSubmitter`): `NotificationSettingsEditor`'s minimal edits of the stored rules, each a shared-document
/// edit on its lane.
///
/// ```swift
/// let state = try await surface.notifications.state(of: room)        // state.alertsHidden
/// _ = await surface.notifications.apply(.mute, to: room)              // PUT /pushrules/global/override/{roomId}
/// ```
nonisolated package struct RoomNotificationBackend: Sendable {
    /// The account's user, whose rules these are.
    private let user: UserId
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// Records the push-rule edits.
    private let edits: PushRuleEditSubmitter

    /// The backend of `user`'s account over its `readers` and `commands`.
    package init(user: UserId, readers: ReaderPool, commands: any CommandSubmitter) {
        self.user = user
        self.readers = readers
        edits = PushRuleEditSubmitter(user: user, readers: readers, commands: commands)
    }

    /// `room`'s notification state as the store holds it now.
    package func state(of room: RoomId) async throws(StoreFailure) -> RoomNotificationState {
        let user = user
        return try await readers.read { snapshot throws(StoreFailure) in try NotificationRulesReading.room(room, of: user, in: snapshot) }.value
    }

    /// Records the edits that give `room` the setting `setting`: the room rule, the mute override, or neither for the
    /// account's default. The state follows once the server's rules come back through sync.
    package func apply(_ setting: RoomNotificationSetting, to room: RoomId) async -> NotificationSettingsOutcome {
        await edits.apply(.room(room, setting))
    }
}

/// Records a push-rule setting as the shared-document edits `NotificationSettingsEditor` computes from the stored
/// rules, each a `sync.editSharedDocument` command on its document's lane (read latest, patch, PUT, read back in the
/// owner; backbone 4.5, Law 16). The notification pane's backend and the per-room backend both write through it.
nonisolated struct PushRuleEditSubmitter: Sendable {
    /// The account's user.
    private let user: UserId
    /// The account's UI reader pool, for the stored rules.
    private let readers: ReaderPool
    /// The account's commands.
    private let commands: any CommandSubmitter

    /// A submitter of `user`'s push-rule edits over `readers` and `commands`.
    init(user: UserId, readers: ReaderPool, commands: any CommandSubmitter) {
        self.user = user
        self.readers = readers
        self.commands = commands
    }

    /// Records the push-rule edits of `choice` against the stored rules; a choice the rules already hold records
    /// nothing.
    func apply(_ choice: NotificationSettingChoice) async -> NotificationSettingsOutcome {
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
}
