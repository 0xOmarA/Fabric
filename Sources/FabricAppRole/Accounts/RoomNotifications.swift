package import FabricCore
package import FabricNotify
internal import FabricPresentation
package import FabricRuntime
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
/// edit on its lane, followed until the server took or refused it.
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

    /// The backend of `user`'s account over its readers, feed, command submitter, owner and inbox.
    package init(
        user: UserId, readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter, owner: OwnerAccess, inbox: InboxWriter?,
        followed: FollowedEdits
    ) {
        self.user = user
        self.readers = readers
        edits = PushRuleEditSubmitter(user: user, readers: readers, feed: feed, commands: commands, owner: owner, inbox: inbox, followed: followed)
    }

    /// `room`'s notification state as the store holds it now.
    package func state(of room: RoomId) async throws(StoreFailure) -> RoomNotificationState {
        let user = user
        return try await readers.read { snapshot throws(StoreFailure) in try NotificationRulesReading.room(room, of: user, in: snapshot) }.value
    }

    /// Records the edits that give `room` the setting `setting` (the room rule, the mute override, or neither for the
    /// account's default) and says how the server answered them. The state follows once the server's rules come back
    /// through sync.
    package func apply(_ setting: RoomNotificationSetting, to room: RoomId) async -> NotificationSettingsOutcome {
        await edits.apply(.room(room, setting))
    }
}

/// Records a push-rule setting as the shared-document edits `NotificationSettingsEditor` computes from the stored
/// rules, each a `sync.editSharedDocument` command on its document's lane (read latest, patch, PUT, read back in the
/// owner; backbone 4.5, Law 16), and follows each until the server took or refused it (`IntentFollower`), so a refusal
/// is said where the change was made instead of the control quietly going back to what the server keeps. The
/// notification pane's backend and the per-room backend both write through it.
///
/// A refused edit is a failed head of its document's serial lane, which would hold every later change of the same rule
/// behind it, unseen; once its failure is read it is removed (`FailedIntentDismissal`, C54), as Room Settings does, so
/// the next change of the rule goes out.
nonisolated struct PushRuleEditSubmitter: Sendable {
    /// The account's user.
    private let user: UserId
    /// The account's UI reader pool, for the stored rules.
    private let readers: ReaderPool
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// The inbox the follower reads when the intent and its import record have already gone.
    private let inbox: InboxWriter?
    /// Follows each recorded edit to the server's answer.
    private let follower: IntentFollower
    /// Removes a refused edit from its lane once its failure was read.
    private let dismissal: FailedIntentDismissal
    /// Keeps the footer from claiming an edit whose refusal this caller will say.
    private let followed: FollowedEdits

    /// A submitter of `user`'s push-rule edits over `readers`, `feed`, `commands` and `owner`.
    init(
        user: UserId, readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter, owner: OwnerAccess, inbox: InboxWriter?,
        followed: FollowedEdits
    ) {
        self.user = user
        self.readers = readers
        self.commands = commands
        self.inbox = inbox
        self.followed = followed
        follower = IntentFollower(readers: readers, feed: feed)
        dismissal = FailedIntentDismissal(owner: owner)
    }

    /// Records the push-rule edits of `choice` against the stored rules and follows them: applied once the server took
    /// every one, otherwise the first failure in the order they were recorded. A choice the rules already hold records
    /// nothing. A caller that stops waiting (the pane's limit, a closed window) gets `applied`: the edits stay recorded
    /// and complete by themselves, and nobody reads the answer.
    func apply(_ choice: NotificationSettingChoice) async -> NotificationSettingsOutcome {
        let user = user
        let edits: [SharedDocumentEdit]
        do {
            edits = try await readers.read { snapshot throws(StoreFailure) in try NotificationRulesReading.edits(for: choice, of: user, in: snapshot) }.value
        } catch {
            Log.ui.error("the push rules could not be read: \(cases: error)")
            return .failed(.storage)
        }
        var submitted: [CommandID] = []
        for edit in edits {
            do {
                let keyed = try KeyedDocumentEdit(edit)
                let command = try RoomCommands.command(EditSharedDocumentCommand(keyed), lane: keyed.lane)
                followed.follow(IntentID(command.id))
                submitted.append(command.id)
                _ = try await commands.submit(command)
            } catch {
                release(submitted[...])
                Log.ui.error("a push-rule edit could not be recorded: \(cases: error)")
                return .failed(.storage)
            }
        }
        return await follow(submitted)
    }

    /// Follows each edit in submission order, looking in the inbox when a fast success has already left the store.
    /// Every refused edit is removed from its lane. The first failure is the answer.
    private func follow(_ submitted: [CommandID]) async -> NotificationSettingsOutcome {
        var outcome = NotificationSettingsOutcome.applied
        let kind = InboxCommandKind(EditSharedDocumentCommand.kind.rawValue)
        for (index, command) in submitted.enumerated() {
            let intent = IntentID(command)
            let end = await follower.end(
                of: intent, shownBy: DocumentEditSettled(intent: intent), submittedIn: inbox.map { (command, kind, $0) })
            let failure: NotificationSettingsFailure
            switch end {
            case .accepted:
                followed.release(intent)
                continue
            case .stoppedWaiting:
                release(submitted[index...])
                return outcome
            case .withdrawn:
                followed.release(intent)
                failure = .connection(.cancelled)
            case .failed(let refusal):
                await dismissal.dismiss(intent)
                failure = Self.failure(of: refusal)
            }
            Log.ui.notice("a push-rule edit did not take effect: \(cases: failure)")
            if outcome == .applied {
                outcome = .failed(failure)
            }
        }
        return outcome
    }

    /// Hands back changes whose result this caller will no longer say.
    private func release(_ commands: ArraySlice<CommandID>) {
        for command in commands { followed.release(IntentID(command), mayHaveRefused: true) }
    }

    /// What the pane says of a followed edit's failure.
    private static func failure(of refusal: RoomAdminFailure) -> NotificationSettingsFailure {
        switch refusal {
        case .connection(let notice): .connection(notice)
        case .storage: .storage
        case .heldNoConnection: .connection(.noAnswer)
        }
    }
}

/// A `sync.editSharedDocument` edit as its settlement leaves the store (DC 13.2): the kind deletes the succeeded row
/// with its echo row in one transaction, a failure keeps its failed row, and a cancel or a dismissal deletes the intent
/// alone. So an edit gone with its echo row was settled by the server's answer, and one gone while its echo row stays
/// was withdrawn. Push rules have no echo the follower can date, so the intent and its echo row decide.
nonisolated struct DocumentEditSettled: CommandEffect {
    /// The edit's intent, whose echo row tells a settlement from a withdrawal.
    let intent: IntentID

    /// Never: the intent and its echo row decide.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        false
    }

    /// Withdrawn while the edit's echo row is still stored; settled once imported and gone with it; not ended while not
    /// known to be imported.
    func endWithoutRow(_ reading: ImportReading, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RowlessEnd {
        if try SharedDocumentPending.holdsEcho(of: intent, in: snapshot) {
            return .withdrawn
        }
        switch reading {
        case .imported: return .settled
        case .notYetImported: return .notEnded
        }
    }
}
