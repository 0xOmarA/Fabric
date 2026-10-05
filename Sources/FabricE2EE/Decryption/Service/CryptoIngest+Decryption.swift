package import FabricCore
package import FabricStore
internal import os

/// Step 5: decryption of a room's encrypted events (EI 1.16, 1.20; backbone 2.2; DC 6.4 step 5g).
extension CryptoIngest {
    /// Decrypts the room's encrypted events inside its savepoint, after its state and timeline: a prepared
    /// result is used when its session's row version is unchanged, a session the snapshot did not hold is looked
    /// up again (a key from step 2, an import or a backup fetch may have arrived since, attack R1-B15), and
    /// events already decrypted are left alone. `room` is the container room, the only room a payload may name.
    /// Bundled, thread, `/context` and `/relations` events are passed as separate refs and take the same path.
    package func decryptRoomEvents(
        _ events: [EncryptedEventRef], room: RoomId, prepared: PreparedDecryptions, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomDecryptionSummary {
        var summary = RoomDecryptionSummary()
        for event in events {
            switch try decryption.decrypt(event, in: room, prepared: prepared.result(for: event.nid), txn: &txn) {
            case .decrypted: summary.decrypted += 1
            case .alreadyDecrypted: summary.alreadyDecrypted += 1
            case .undecryptable(let reason): summary.undecryptable[reason, default: 0] += 1
            }
        }
        if !summary.undecryptable.isEmpty {
            Log.crypto.notice(
                "room decryption: \(summary.decrypted, privacy: .public) decrypted, \(summary.alreadyDecrypted, privacy: .public) already decrypted, undecryptable \(String(describing: summary.undecryptable), privacy: .public)"
            )
        }
        return summary
    }
}

/// What decrypting one room's events did, for the per-batch log (EI 1.32, attack R1-P17) and tests.
package struct RoomDecryptionSummary: Sendable, Equatable {
    /// Events decrypted now.
    package var decrypted = 0
    /// Events that already had a decryption row.
    package var alreadyDecrypted = 0
    /// Events recorded as undecryptable, by reason.
    package var undecryptable: [UndecryptableReason: Int] = [:]

    /// An empty summary.
    package init() {}
}
