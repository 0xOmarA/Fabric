internal import FabricCore
internal import FabricStore
package import FabricWork
internal import os

/// Imports the typing and presence commands (DC 5.6, 12.1): each overwrites its outbox row with the newest value,
/// one revision later, and ensures one live intent per key (`sync.typing` per room, `sync.presence` per account),
/// which always sends the newest value.
///
/// A typing command for a room the store has never seen changes nothing: the user can only type in a room the
/// window shows from the store.
///
/// A guest sends neither (DC 9.10: typing and the explicit presence status are not on `guest_access.md`'s list, and
/// `set_presence` on `/sync` stays): its import drops a typing command, writing nothing, and keeps a presence choice in
/// `presence_outbox` without an intent, so "Show when I'm online" (ES 1.4.7, offered to a guest) still reaches the server
/// as `set_presence` on the app's `/sync` (`EphemeralPublication.dropped`).
///
/// ```swift
/// var handlers = CommandHandlerRegistry()
/// try OwnEphemeralImport(kinds: kinds).register(into: &handlers)
/// ```
package struct OwnEphemeralImport: Sendable {
    /// Creates the publishing intents.
    let creator: IntentCreator
    /// Whether typing and presence are published.
    let publication: EphemeralPublication

    /// A full account's import creating intents of `kinds` (which must register `PublishTypingKind` and
    /// `PublishPresenceKind`).
    package init(kinds: IntentKindRegistry) {
        self.init(kinds: kinds, publication: .published)
    }

    /// The import publishing or dropping as `publication` says.
    package init(kinds: IntentKindRegistry, publication: EphemeralPublication) {
        creator = IntentCreator(kinds: kinds)
        self.publication = publication
    }

    /// Registers the two handlers.
    package func register(into registry: inout CommandHandlerRegistry) throws(CommandRegistrationError) {
        try registry.register(SetTypingHandler(ephemeral: self))
        try registry.register(SetPresenceHandler(ephemeral: self))
    }

    /// Imports a typing state of `room`.
    func typing(_ typing: OwnTyping, room: RoomId, command: ImportedCommandContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .published = publication else {
            Log.sync.notice("typing command dropped: a guest sends no typing")
            return
        }
        guard case .interned(let nid) = try txn.lookup(room) else {
            Log.sync.notice("typing command ignored: the room is not in the store")
            return
        }
        try TypingOutbox.desire(typing, room: nid, in: &txn)
        let payload = PublishTypingPayload(room: room, request: .notFrozen)
        // The room's live intent sends the newest state: its five seconds run from this announcement.
        if case .alreadyLive(let live) = try creator.insert(NewIntent<PublishTypingKind>(command: command, payload: payload, key: payload.key), in: &txn) {
            try creator.renewBound(of: live, in: &txn)
        }
    }

    /// Imports a presence choice: the app's `/sync` sends it as `set_presence` from the next request on, and a full
    /// account also publishes it as its explicit status with its status message. A guest's choice that sets or clears
    /// a status message is refused whole (PN 10: the explicit status is not offered to guests), writing nothing.
    func presence(_ presence: OwnPresence?, status: PresenceStatusChoice, command: ImportedCommandContext, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        if case .dropped = publication, status != .unchanged {
            Log.sync.notice("presence choice with a status message refused: a guest sends no explicit status")
            return
        }
        try PresenceOutbox.desire(presence, status: status, in: &txn)
        guard case .published = publication else {
            Log.sync.notice("presence choice kept for set_presence only: a guest sends no explicit status")
            return
        }
        _ = try creator.insert(
            NewIntent<PublishPresenceKind>(command: command, payload: PublishPresencePayload(request: .notFrozen), key: PublishPresencePayload.key),
            in: &txn)
    }
}

/// Whether an account's typing and explicit presence are published (DC 12.1, 9.10).
package enum EphemeralPublication: Sendable, Equatable {
    /// Each import ensures its intent: a full account.
    case published
    /// No intent publishes either: a guest, whose typing commands are dropped and whose presence choice only rides on
    /// `/sync` as `set_presence`.
    case dropped
}

/// Imports `SetTypingCommand`.
struct SetTypingHandler: CommandHandler {
    /// The payload.
    typealias Payload = SetTypingCommand
    /// The shared import.
    let ephemeral: OwnEphemeralImport

    /// Imports the state.
    func handle(_ command: ImportedCommand<SetTypingCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try ephemeral.typing(command.payload.typing, room: command.payload.room, command: command.context, in: &txn)
    }
}

/// Imports `SetPresenceCommand`.
struct SetPresenceHandler: CommandHandler {
    /// The payload.
    typealias Payload = SetPresenceCommand
    /// The shared import.
    let ephemeral: OwnEphemeralImport

    /// Imports the choice.
    func handle(_ command: ImportedCommand<SetPresenceCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try ephemeral.presence(command.payload.presence, status: command.payload.status, command: command.context, in: &txn)
    }
}
