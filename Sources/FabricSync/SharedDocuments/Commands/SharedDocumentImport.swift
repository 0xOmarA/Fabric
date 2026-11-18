package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// Creates shared-document edits (DC 13.2): the command handlers of `EditSharedDocumentCommand` and
/// `ReplaceUndecodableEntryCommand`, and `enqueue` for owner-side work that edits a document itself (DC 9.8's
/// settings migration).
///
/// An edit becomes one intent of its document's class on the document's lane, and its local echo row is
/// written in the same transaction, so the UI shows the pending value from the import commit on (C50).
///
/// ```swift
/// var handlers = CommandHandlerRegistry()
/// try SharedDocumentImport(kinds: kinds).register(into: &handlers)
/// ```
package struct SharedDocumentImport: Sendable {
    /// Creates the intents.
    private let creator: IntentCreator
    /// Amends and reopens parked edits.
    private let control: IntentControl

    /// The import over `kinds`, which must register `SharedDocumentEditKind<UserDocuments>` and
    /// `SharedDocumentEditKind<IdentityDocuments>`.
    package init(kinds: IntentKindRegistry) {
        creator = IntentCreator(kinds: kinds)
        control = IntentControl(kinds: kinds)
    }

    /// Whether the edit kinds are registered, so `enqueue` can queue: a composition without account data has none.
    package var queuesEdits: Bool {
        creator.registers(SharedDocumentEditKind<UserDocuments>.self) && creator.registers(SharedDocumentEditKind<IdentityDocuments>.self)
    }

    /// Registers the two handlers.
    package func register(into registry: inout CommandHandlerRegistry) throws(CommandRegistrationError) {
        try registry.register(EditSharedDocumentHandler(documents: self))
        try registry.register(ReplaceUndecodableEntryHandler(documents: self))
    }

    /// Queues `edit` as a new intent with its echo; the same intent ID queued twice is created once.
    package func enqueue(_ edit: KeyedDocumentEdit, intent: NewEditIntent, in txn: inout WriteTransaction) throws(StoreFailure)
        -> IntentInsertion
    {
        let payload = SharedDocumentEditPayload(edit: edit, intent: intent.id)
        let insertion: IntentInsertion =
            switch edit.edit.documentClass {
            case .user: try creator.insert(intent.new(SharedDocumentEditKind<UserDocuments>.self, payload: payload), in: &txn)
            case .identity: try creator.insert(intent.new(SharedDocumentEditKind<IdentityDocuments>.self, payload: payload), in: &txn)
            }
        if case .inserted(let id) = insertion {
            try SharedDocumentPending.insert(edit, intent: id, in: &txn)
        }
        return insertion
    }

    /// Lets a parked edit overwrite the entry it could not decode, then runs it again from `fetchLatest`.
    func replaceUndecodableEntry(of intent: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        let amended =
            switch try control.amend(intent, as: SharedDocumentEditKind<UserDocuments>.self, in: &txn, { $0.replacingUndecodableEntry() }) {
            case .notThisBuild:
                try control.amend(intent, as: SharedDocumentEditKind<IdentityDocuments>.self, in: &txn, { $0.replacingUndecodableEntry() })
            case let outcome:
                outcome
            }
        guard case .applied = amended else {
            Log.sync.notice("replace-entry command ignored: the edit is not waiting with an editable payload")
            return
        }
        _ = try control.reopen(intent, in: &txn)
    }
}

/// The identity, source and trace of an edit's intent.
package struct NewEditIntent: Sendable {
    /// The intent ID, also the key of its echo row.
    package let id: IntentID
    /// Where it comes from.
    package let source: IntentSource
    /// Its trace.
    package let trace: TraceID

    /// The intent of an imported command: the command's ID, origin and trace.
    package init(command: ImportedCommandContext) {
        self.init(id: IntentID(command.id), source: .command(command.origin), trace: command.trace)
    }

    /// An intent from its parts.
    package init(id: IntentID, source: IntentSource, trace: TraceID) {
        self.id = id
        self.source = source
        self.trace = trace
    }

    /// The new intent of `kind`, keyed by its own ID: every edit is its own work, ordered by its lane.
    func new<Documents: SharedDocumentClass>(
        _ kind: SharedDocumentEditKind<Documents>.Type, payload: SharedDocumentEditPayload
    ) -> NewIntent<SharedDocumentEditKind<Documents>> {
        NewIntent(
            id: id, payload: payload, key: IdempotencyKey(kind: kind.id, natural: id.bytes), source: source, dependencies: [], trace: trace)
    }
}

/// Imports `EditSharedDocumentCommand`.
struct EditSharedDocumentHandler: CommandHandler {
    /// The payload.
    typealias Payload = EditSharedDocumentCommand
    /// The shared import.
    let documents: SharedDocumentImport

    /// Queues the edit.
    func handle(_ command: ImportedCommand<EditSharedDocumentCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try documents.enqueue(command.payload.edit, intent: NewEditIntent(command: command.context), in: &txn)
    }
}

/// Imports `ReplaceUndecodableEntryCommand`.
struct ReplaceUndecodableEntryHandler: CommandHandler {
    /// The payload.
    typealias Payload = ReplaceUndecodableEntryCommand
    /// The shared import.
    let documents: SharedDocumentImport

    /// Amends and reopens the parked edit.
    func handle(_ command: ImportedCommand<ReplaceUndecodableEntryCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try documents.replaceUndecodableEntry(of: command.payload.intent, in: &txn)
    }
}
