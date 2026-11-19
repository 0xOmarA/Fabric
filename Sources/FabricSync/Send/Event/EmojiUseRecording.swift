internal import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricWork

/// Counts the emoji of an event the server has taken (`RecentEmojiUse`, `recent_emoji.md`, DC 13.3), in the transaction
/// that records it sent: so the picker's recents follow what the user sends from any surface, and a message cancelled,
/// refused or never sent counts nothing.
///
/// A use that stays on this Mac (the text of a message into a room not known unencrypted) is counted in `OwnEmojiUses`
/// alone and never queued for the synced `m.recent_emoji`, which every client of the account and the server read. Any
/// other use (a reaction, the text of a message into an unencrypted room) is queued for the synced list as internal work,
/// so a failed document write never raises a notification alert of its own, and logged in `OwnEmojiUses` for its time.
/// A guest writes no account data and counts nothing (DC 9.10).
///
/// ```swift
/// let emoji = EmojiUseRecording(record: profile.recentEmoji, documents: SharedDocumentImport(kinds: kinds))
/// try emoji.record(outgoing, eventType: payload.eventType, encryption: fact, in: &txn)
/// ```
package struct EmojiUseRecording: Sendable {
    /// Whether uses are counted.
    let counting: RecentEmojiRecord
    /// Queues the synced list's edits, when the composition registers their kinds.
    let documents: SharedDocumentImport?

    /// Counts uses as `record` says, queueing synced ones through `documents`.
    package init(record: RecentEmojiRecord, documents: SharedDocumentImport) {
        counting = record
        self.documents = documents
    }

    /// Counts nothing: a composition that keeps no recents.
    private init() {
        counting = .notRecorded
        documents = nil
    }

    /// Counts nothing.
    package static let none = EmojiUseRecording()

    /// Counts the emoji of `outgoing`, an event of `eventType` the server has just taken, in a room whose encryption is
    /// `encryption`.
    func record(_ outgoing: OutgoingRecord, eventType: EventType, encryption: RoomEncryptionFact, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .recorded = counting else {
            return
        }
        // The event has left: a content this build cannot open counts nothing rather than fail the send's record.
        guard let content = try? OutgoingRows.content(of: outgoing, in: txn) else {
            return
        }
        let used = RecentEmojiUse.emoji(kind: outgoing.kind, eventType: eventType, content: content)
        guard !used.isEmpty else {
            return
        }
        let stays = RecentEmojiUse.staysOnThisMac(kind: outgoing.kind, encryption: encryption)
        try OwnEmojiUses.record(used.map(\.rawValue), stayed: stays, at: try PendingCommit.read(in: txn).value, in: &txn)
        guard !stays, let documents, documents.queuesEdits else {
            return
        }
        for emoji in used {
            guard let edit = try? KeyedDocumentEdit(.recentEmoji(.used(emoji))) else {
                continue
            }
            _ = try documents.enqueue(edit, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
        }
    }
}
