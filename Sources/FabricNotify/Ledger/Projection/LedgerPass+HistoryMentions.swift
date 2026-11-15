internal import FabricCore
internal import FabricPush
internal import FabricStore
internal import FabricSync

/// Mentions in history (DESIGN.md 3.5.6 "Older mentions"): a message becomes readable on this Mac without ever being a
/// candidate, because it lies below its room's horizon (the initial sign-in's skeleton, a page scrolled back to, a gap
/// filled below the horizon), sits in an island (a jump to an older message), or was decrypted late (a key from the
/// backup, an imported keys file or another device) with no candidate to re-evaluate. A server cannot see inside an
/// encrypted message, so its notifications list never reports such a mention; this step is the only way one reaches the
/// Mentions list.
///
/// The decision is the live one: `LedgerEvaluation`, the account's push rules and the room's push context, as intake
/// evaluates a message arriving now, its highlight the provisional decision's (no later context re-evaluates history); the
/// user's own messages and ignored senders' are silent under it, as they are live.
/// A highlight gets a record of `notify_history` and nothing else: no candidate, no presentation, no sound, no count,
/// no receipt, so the mention never notifies. A record the history holds already (this device's decision, or the
/// server's list) is left as it is, so one message is listed once.
///
/// Cost: it runs in the transaction that stores or decrypts the message, on the writer, never on the main thread; per
/// message one placement or candidate lookup by key and one evaluation (the stored envelope parsed, the plaintext read
/// by key for an encrypted one, the push rules matched), and for a highlight one insert. The room's push context is
/// read once per transaction. It asks the server for nothing.
extension LedgerPass {
    /// Records the highlights among `roomId`'s messages that became readable in this transaction without a candidate:
    /// those first placed now that intake does not take (`intaken` says which placements it takes), and those
    /// decrypted now that have no candidate. Only a room the user is joined to records: it is where the message opens.
    mutating func recordHistoryMentions(
        room: RoomNid, roomId: RoomId, membership: OwnMembership, marks: LedgerMarks, intaken: (EventPlacement) -> Bool,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard membership == .joined else {
            return
        }
        var readable = Set<Int64>()
        for id in marks.timelineEvents[roomId] ?? [] {
            guard case .interned(let reference) = try txn.lookup(id), reference.container == room,
                let placement = try TimelineReads.placement(of: reference.nid, in: txn), placement.insertedCommit == commit, !intaken(placement)
            else {
                continue
            }
            readable.insert(reference.nid.value)
        }
        for id in marks.decryptedEvents[roomId] ?? [] {
            guard case .interned(let reference) = try txn.lookup(id), reference.container == room,
                try txn.query(CandidateQuery.bySubject, Parameters(room.value, reference.nid.value)).isEmpty
            else {
                continue
            }
            readable.insert(reference.nid.value)
        }
        for value in readable.sorted() {
            guard let nid = try? EventNid(value), let stored = try EventReads.event(nid, in: txn),
                case .interned(let sender) = try txn.identifier(of: stored.sender)
            else {
                continue
            }
            guard
                let evaluation = try LedgerEvaluation.evaluate(
                    stored, roomId: roomId, sender: sender, account: account, roomFacts: try facts(of: room, in: txn),
                    plaintext: configuration.plaintext, ownUser: configuration.account, in: txn),
                evaluation.mentionsInHistory
            else {
                continue
            }
            try HistoryStore.recordFromHistory(nid, room: room, roomId: roomId, thread: try EventReads.threadRoot(of: nid, in: txn), in: &txn)
        }
    }
}

extension LedgerEvaluation {
    /// Whether a message read from history is a mention: a readable message (clear or decrypted, not a call or an
    /// alert's request) whose decision, provisional when undetermined, carries the `highlight` tweak.
    var mentionsInHistory: Bool {
        role == .message && form != .undecryptable && provisionalPresentation?.highlight == .highlight
    }
}
