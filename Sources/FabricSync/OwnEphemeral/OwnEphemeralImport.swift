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
/// ```swift
/// var handlers = CommandHandlerRegistry()
/// try OwnEphemeralImport(kinds: kinds).register(into: &handlers)
/// ```
package struct OwnEphemeralImport: Sendable {
    /// Creates the publishing intents.
    let creator: IntentCreator

    /// The import creating intents of `kinds` (which must register `PublishTypingKind` and `PublishPresenceKind`).
    package init(kinds: IntentKindRegistry) {
        creator = IntentCreator(kinds: kinds)
    }

    /// Registers the two handlers.
    package func register(into registry: inout CommandHandlerRegistry) throws(CommandRegistrationError) {
        try registry.register(SetTypingHandler(ephemeral: self))
        try registry.register(SetPresenceHandler(ephemeral: self))
    }

    /// Imports a typing state of `room`.
    func typing(_ typing: OwnTyping, room: RoomId, command: ImportedCommandContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            Log.sync.notice("typing command ignored: the room is not in the store")
            return
        }
        try TypingOutbox.desire(typing, room: nid, in: &txn)
        let payload = PublishTypingPayload(room: room, request: .notFrozen)
        _ = try creator.insert(NewIntent<PublishTypingKind>(command: command, payload: payload, key: payload.key), in: &txn)
    }

    /// Imports a presence choice.
    func presence(_ presence: OwnPresence, command: ImportedCommandContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        try PresenceOutbox.desire(presence, in: &txn)
        _ = try creator.insert(
            NewIntent<PublishPresenceKind>(command: command, payload: PublishPresencePayload(request: .notFrozen), key: PublishPresencePayload.key),
            in: &txn)
    }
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
        try ephemeral.presence(command.payload.presence, command: command.context, in: &txn)
    }
}
