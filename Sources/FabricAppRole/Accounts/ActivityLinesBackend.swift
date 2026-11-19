package import FabricAccount
package import FabricCore
package import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricWork
internal import os

/// Which activity lines show, for one account (DESIGN 3.8.8): Settings' choices and each conversation's overrides,
/// kept in the account's own `app.fabric.activity_lines` account data so the person's other Macs agree.
///
/// Reads are the store's, the pending edits included (DC 13.2's overlay), so a choice shows at once on this Mac, also
/// offline, and a choice made on another Mac arrives through sync. A change is one shared-document edit (latest copy
/// plus the change, DC 13.2), recorded through the account's command submitter and followed until the server took or
/// refused it (`follow(_:)`); a refused edit's overlay stops counting, so the next read shows what the server holds. A
/// guest's token cannot write account data, so a guest is refused before anything is recorded, as is a document a
/// newer build wrote.
///
/// ```swift
/// if case .queued(let change) = await surface.activityLines.set(.joinsAndLeaves, to: .hide, capabilities: capabilities) {
///     let end = await surface.activityLines.follow(change)
/// }
/// ```
nonisolated package struct ActivityLinesBackend: Sendable {
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// The account's command submitter.
    private let commands: any CommandSubmitter
    /// Follows a recorded edit to its end.
    private let follower: IntentFollower
    /// The account's inbox, used when a completed edit's import marker has already been pruned.
    private let inbox: InboxWriter?
    /// Removes a refused edit from its document's lane once the window said so.
    private let dismissal: FailedIntentDismissal
    /// The edits followed here, whose refusal the caller says at its control rather than the window's footer.
    private let followed: FollowedEdits

    /// The backend of the account whose store `readers` read, whose `commands` record, followed by `follower`, a refused
    /// edit removed through `owner`; each recorded edit is in `followed` until `follow(_:)` or `leave(_:)` lets it go.
    package init(
        readers: ReaderPool, commands: any CommandSubmitter, follower: IntentFollower, owner: OwnerAccess, inbox: InboxWriter?, followed: FollowedEdits
    ) {
        self.readers = readers
        self.commands = commands
        self.follower = follower
        self.followed = followed
        self.inbox = inbox
        dismissal = FailedIntentDismissal(owner: owner)
    }

    /// Settings' choices.
    package func settings() async throws(StoreFailure) -> ActivityLineSettings {
        try await readers.read { snapshot throws(StoreFailure) in try ActivityLineChoices.settings(in: snapshot) }.value
    }

    /// Settings' choices, with the commit that last stored the server's copy of them (nil while none is stored).
    package func settingsWithStoredCommit() async throws(StoreFailure) -> (settings: ActivityLineSettings, stored: Int64?) {
        try await readers.read { snapshot throws(StoreFailure) in
            (try ActivityLineChoices.settings(in: snapshot), try ActivityLineChoices.settingsStored(in: snapshot))
        }.value
    }

    /// The store's commit now: a change recorded after it is answered by a copy a later commit stores.
    package func commitNow() async throws(StoreFailure) -> Int64 {
        try await readers.read { _ throws(StoreFailure) in }.version.commitSeq.value
    }

    /// `room`'s overrides, with Settings' choices they fall back to.
    package func conversation(_ room: RoomId) async throws(StoreFailure) -> ConversationChoices {
        try await readers.read { snapshot throws(StoreFailure) in
            ConversationChoices(
                settings: try ActivityLineChoices.settings(in: snapshot), conversation: try ActivityLineChoices.conversation(room, in: snapshot))
        }.value
    }

    /// Records Settings' choice for `kind`, as an account of `capabilities`.
    package func set(_ kind: ActivityLineKind, to setting: ActivityLineSetting, capabilities: AccountCapabilities) async -> ActivityLinesWrite {
        guard capabilities.availability(of: .chooseActivityLines) == .offered else {
            return .refused(.needsFullAccount)
        }
        do {
            guard try await settings().origin == .readable else {
                return .refused(.newerVersion)
            }
        } catch {
            Log.ui.error("the activity line settings could not be read: \(cases: error)")
            return .failed
        }
        return await record(.activityLines(.set(kind, setting)))
    }

    /// Records `room`'s overrides `changes` (a kind mapped to `nil` follows Settings again), as an account of
    /// `capabilities`; nothing to change records nothing.
    package func set(_ changes: [ActivityLineKind: ActivityLineOverride?], in room: RoomId, capabilities: AccountCapabilities) async
        -> ActivityLinesWrite
    {
        guard capabilities.availability(of: .chooseActivityLines) == .offered else {
            return .refused(.needsFullAccount)
        }
        guard !changes.isEmpty else {
            return .unchanged
        }
        do {
            guard try await conversation(room).conversation.origin == .readable else {
                return .refused(.newerVersion)
            }
        } catch {
            Log.ui.error("a conversation's activity lines could not be read: \(cases: error)")
            return .failed
        }
        return await record(.roomActivityLines(room, .set(changes)))
    }

    /// How the recorded change ended: accepted once the server took it, failed with its refusal, withdrawn if it was
    /// cancelled; it waits while the edit waits (offline), and returns when the calling task is cancelled. A refused edit
    /// is removed from its document's lane once read (C54, `FailedIntentDismissal`): the window says so at the choice and
    /// the next choice is a new edit, which would otherwise wait behind the failed one for ever.
    package func follow(_ change: QueuedActivityLines) async -> CommandEnd {
        let end = await follower.end(
            of: change.intent, shownBy: AccountDocumentEditLanded(edit: change.edit, command: change.command, storedAfter: change.bound),
            submittedIn: inbox.map { (change.command, InboxCommandKind(EditSharedDocumentCommand.kind.rawValue), $0) })
        if case .failed = end {
            // Said at the control: never in the footer too, even while the removal waits for the account's owner.
            await dismissal.dismiss(change.intent)
        } else {
            followed.release(change.intent, mayHaveRefused: end == .stoppedWaiting)
        }
        return end
    }

    /// Leaves a recorded change unfollowed: a refusal of it is said in the window's health footer
    /// (`RefusedSettingEdits`).
    package func leave(_ change: QueuedActivityLines) {
        followed.release(change.intent, mayHaveRefused: true)
    }

    /// Records `edit` on its document's lane.
    private func record(_ edit: SharedDocumentEdit) async -> ActivityLinesWrite {
        do {
            let keyed = try KeyedDocumentEdit(edit)
            let bound = try await readers.read { _ throws(StoreFailure) in }.version.commitSeq
            let command = try Command(EditSharedDocumentCommand(keyed), lane: keyed.lane, origin: .ui)
            followed.follow(IntentID(command.id))
            do {
                let receipt = try await commands.submit(command)
                return .queued(QueuedActivityLines(edit: keyed, command: receipt.id, bound: bound))
            } catch {
                followed.release(IntentID(command.id))
                throw error
            }
        } catch {
            Log.ui.error("an activity line choice could not be recorded: \(cases: error)")
            return .failed
        }
    }
}

/// A conversation's overrides with the Settings they fall back to.
nonisolated package struct ConversationChoices: Sendable, Hashable {
    /// Settings' choices.
    package let settings: ActivityLineSettings
    /// The conversation's overrides.
    package let conversation: ConversationActivityLines

    /// Both, as read together.
    package init(settings: ActivityLineSettings, conversation: ConversationActivityLines) {
        self.settings = settings
        self.conversation = conversation
    }
}

/// What recording an activity line choice did.
nonisolated package enum ActivityLinesWrite: Sendable, Equatable {
    /// Recorded: it applies on this Mac at once and is sent when the server can be reached; `follow(_:)` says how it
    /// ended.
    case queued(QueuedActivityLines)
    /// Nothing to change.
    case unchanged
    /// Refused before anything was recorded.
    case refused(ActivityLinesRefusal)
    /// The store could not be read or written; nothing was recorded.
    case failed
}

/// Why an activity line choice was refused before it was recorded.
nonisolated package enum ActivityLinesRefusal: Sendable, Equatable {
    /// A guest's token cannot write account data (ES 1.4.7).
    case needsFullAccount
    /// A newer build wrote the document; this build never writes it (DESIGN 3.8.8.6).
    case newerVersion
}

/// A recorded activity line edit.
nonisolated package struct QueuedActivityLines: Sendable, Equatable {
    /// The edit.
    let edit: KeyedDocumentEdit
    /// The command receipt's identity in the inbox.
    let command: CommandID
    /// Its intent in the account store.
    package var intent: IntentID { IntentID(command) }
    /// The store's commit when it was recorded: only a copy a later commit stored can be its echo.
    let bound: CommitSeq
}

/// An account-data edit as the store shows it once the server took it: the kind deletes its succeeded row with its echo
/// row, or sync stores the server's copy showing the edit (`AccountDataEchoes`), as `StateDocumentEditLanded` reads a
/// state document's.
nonisolated struct AccountDocumentEditLanded: CommandEffect {
    /// The edit.
    let edit: KeyedDocumentEdit
    /// Its command, whose withdrawal marker or intent echo distinguishes a withdrawal from settlement.
    let command: CommandID
    /// The store's commit when the edit was recorded.
    let storedAfter: CommitSeq

    /// Whether sync stored the server's copy, after the edit was recorded, showing its effect.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try AccountDataEchoes.showsEffect(of: edit, storedAfter: storedAfter, in: snapshot)
    }

    /// Withdrawn while the echo row is still stored; settled once imported and gone with it; not ended before import.
    func endWithoutRow(_ reading: ImportReading, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RowlessEnd {
        if try WithdrawnCommands.isWithdrawn(command, in: snapshot) {
            return .withdrawn
        }
        if try SharedDocumentPending.holdsEcho(of: IntentID(command), in: snapshot) {
            return .withdrawn
        }
        switch reading {
        case .imported: return .settled
        case .notYetImported: return .notEnded
        }
    }
}
