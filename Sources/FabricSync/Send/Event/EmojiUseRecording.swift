internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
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
/// try emoji.record(payload, outgoing: outgoing, facts: facts, in: &txn)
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

    /// Captures the emoji of the request as its bytes freeze, for the response that counts them.
    func capture(_ outgoing: OutgoingRecord, for payload: SendRoomEventPayload, content: JSONObject) -> FrozenEmojiUses? {
        guard case .recorded = counting else {
            return nil
        }
        let uses = RecentEmojiUse.emoji(kind: outgoing.kind, eventType: payload.eventType, content: content)
        return uses.isEmpty ? nil : FrozenEmojiUses(values: uses, commit: outgoing.createdCommit, sequence: payload.inboxSequence ?? 0)
    }

    /// Counts the emoji of the request the server took. An older payload can still recover them from its outgoing row.
    func record(_ payload: SendRoomEventPayload, outgoing: OutgoingRecord?, facts: any RoomFactsSource, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .recorded = counting, case .frozen(let frozen) = payload.stage else {
            return
        }
        let used: FrozenEmojiUses
        if let captured = frozen.emoji {
            used = captured
        } else if let outgoing, let content = try? OutgoingRows.content(of: outgoing, in: txn),
            let captured = capture(outgoing, for: payload, content: content)
        {
            used = captured
        } else {
            return
        }
        let kind: OutgoingKind = payload.eventType.rawValue == "m.reaction" ? .reaction : .message
        let encryption = try facts.encryption(of: payload.room, in: txn)
        let stays = (kind != .reaction && frozen.custody != .none) || RecentEmojiUse.staysOnThisMac(kind: kind, encryption: encryption)
        try OwnEmojiUses.record(used.values.map(\.rawValue), stayed: stays, at: used.commit, sequence: used.sequence, in: &txn)
        guard !stays, let documents, documents.queuesEdits else {
            return
        }
        for emoji in used.values {
            guard let edit = try? KeyedDocumentEdit(.recentEmoji(.used(emoji))) else {
                continue
            }
            _ = try documents.enqueue(edit, intent: NewEditIntent(id: IntentID.random(), source: .internalWork, trace: TraceID.random()), in: &txn)
        }
    }
}
