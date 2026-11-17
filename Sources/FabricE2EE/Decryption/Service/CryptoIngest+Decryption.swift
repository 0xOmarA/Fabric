package import FabricCore
package import FabricStore
internal import FabricProtocol
internal import os

/// Step 5: decryption of a room's encrypted events (EI 1.16, 1.20; backbone 2.2; DC 6.4 step 5g).
extension CryptoIngest {
    /// Decrypts the room's encrypted events inside its savepoint, after its state and timeline: a prepared
    /// result is used when its session's row version is unchanged, a session the snapshot did not hold is looked
    /// up again (a key from step 2, an import or a backup fetch may have arrived since, attack R1-B15), and
    /// events already decrypted are left alone. `room` is the container room, the only room a payload may name.
    /// Bundled, thread, `/context` and `/relations` events are passed as separate refs and take the same path.
    ///
    /// The sync batch writes the room's counts at `notice` when any event stays undecryptable: one line per room per
    /// batch, however many events the batch holds (backbone 7.1, EI 1.32, attack R1-P17).
    package func decryptRoomEvents(
        _ events: [EncryptedEventRef], room: RoomId, prepared: PreparedDecryptions, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomDecryptionSummary {
        let summary = try decryption.decryptRoomEvents(events, room: room, prepared: prepared, in: &txn)
        if summary.leftUndecryptable {
            Log.crypto.notice("room decryption: \(summary, privacy: .public)")
        }
        return summary
    }
}

/// Decryption of the encrypted events one write stores, whichever response brought them (EI 1.20 "every path").
extension DecryptionService {
    /// Decrypts `events` of the container `room` and records an outcome for each: a decrypted payload, or an
    /// undecryptable row that late keys find again by session. The sync batch's step 5 calls it through
    /// `CryptoIngest.decryptRoomEvents`, and DC's writes outside the stream (a `/messages` page, a `/context`
    /// island, an event fetched by ID, a `/relations` or thread page, and the events bundled in any of them) call
    /// it directly with `.none` prepared, in the transaction that stores the events: an encrypted event stored
    /// without either row would never be decrypted, since late keys look waiting events up through
    /// `undecryptable` alone.
    ///
    /// It logs nothing: each caller writes the summary at its own level, the sync batch at `notice` and a write
    /// outside the stream at `info`, so a backlog paged in by many `/messages` pages (a notification gap fill)
    /// persists no line per page (backbone 7.1, EI 1.32, CR-W13-137).
    package func decryptRoomEvents(
        _ events: [EncryptedEventRef], room: RoomId, prepared: PreparedDecryptions, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomDecryptionSummary {
        var summary = RoomDecryptionSummary()
        guard !events.isEmpty else {
            return summary
        }
        let interval = Signposts.begin(.cryptoMegolmBatch)
        defer { interval.end() }
        for event in events {
            switch try decrypt(event, in: room, prepared: prepared.result(for: event.nid), txn: &txn) {
            case .decrypted: summary.decrypted += 1
            case .alreadyDecrypted: summary.alreadyDecrypted += 1
            case .undecryptable(let reason):
                summary.undecryptable[reason, default: 0] += 1
                summary.undecryptableRelations[UnreadableRelation(event.content.relatesTo), default: 0] += 1
            }
        }
        return summary
    }
}

/// What decrypting one room's events did, for the per-batch and per-page logs (EI 1.32, attack R1-P17) and tests.
package struct RoomDecryptionSummary: Sendable, Equatable, PublicLogValue {
    /// Events decrypted now.
    package var decrypted = 0
    /// Events that already had a decryption row.
    package var alreadyDecrypted = 0
    /// Events recorded as undecryptable, by reason.
    package var undecryptable: [UndecryptableReason: Int] = [:]
    /// The same events by the relation their clear `m.relates_to` names: how many unreadable rows were never messages of
    /// their own (a reaction, an edit, a reference) and how many are thread replies (the owner's report of 2026-11-17).
    package var undecryptableRelations: [UnreadableRelation: Int] = [:]

    /// An empty summary.
    package init() {}

    /// Whether any event was recorded as undecryptable, the only case worth a line above `debug`.
    package var leftUndecryptable: Bool {
        !undecryptable.isEmpty
    }

    /// The counts as one log line gives them; counts and reason cases only, so the line is public (backbone 7.2). A
    /// reason is rendered by `LogCases`, which hides the text a remote sender chose (a withheld code this build does not
    /// know).
    package var description: String {
        let reasons = undecryptable.map { "\(LogCases.publicText(of: $0.key)): \($0.value)" }.sorted().joined(separator: ", ")
        let relations = undecryptableRelations.map { "\($0.key.rawValue): \($0.value)" }.sorted().joined(separator: ", ")
        return "\(decrypted) decrypted, \(alreadyDecrypted) already decrypted, undecryptable [\(reasons)], by relation [\(relations)]"
    }
}

/// The relation an encrypted event names in the clear (`m.relates_to`), as the decryption logs count unreadable events:
/// none (a message of its own), a thread reply, a reaction, an edit, a reference, or another relation.
package enum UnreadableRelation: String, Sendable, Hashable, CaseIterable {
    /// No relation, or only a reply: a message of its own.
    case none
    /// `m.thread`: a reply in a thread.
    case thread
    /// `m.annotation`: a reaction.
    case reaction
    /// `m.replace`: an edit.
    case edit
    /// `m.reference`.
    case reference
    /// A relation type Fabric does not model.
    case other

    /// The relation `relatesTo` names.
    package init(_ relatesTo: RelatesToContent?) {
        switch relatesTo?.relationType {
        case nil: self = .none
        case .thread?: self = .thread
        case .annotation?: self = .reaction
        case .replace?: self = .edit
        case .reference?: self = .reference
        case .unknown?: self = .other
        }
    }
}
