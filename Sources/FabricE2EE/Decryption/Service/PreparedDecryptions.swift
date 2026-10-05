package import FabricCore
package import FabricCrypto
package import FabricStore

/// The pre-decryptions of one room's encrypted events, computed by `DecryptionService.preDecrypt` in DC's
/// prepare stage against a reader snapshot, and reused by `decryptRoomEvents` only where still valid (backbone
/// 2.1, EI 1.20).
///
/// Each result records what the snapshot showed of the event's session (`SessionObservation`). Inside the batch
/// transaction a result is used only when the session's row version is unchanged; a changed row (a better copy
/// arrived) is decrypted again, and a session the snapshot did not find is always looked up again, because an
/// import or backup fetch can commit it between the snapshot and the transaction (attack R1-B15). Events the
/// snapshot showed as already decrypted carry no result.
///
/// ```swift
/// let prepared = try await decryption.preDecrypt(refs, room: room, readers: readers)
/// try writer.write(origin, context: context) { txn in try ingest.decryptRoomEvents(refs, room: room, prepared: prepared, in: &txn) }
/// ```
package struct PreparedDecryptions: Sendable {
    /// The results by event.
    let results: [EventNid: PreDecryption]
    /// The snapshot's version (diagnostics).
    package let preparedAt: Knowledge<StoreVersion>

    /// Nothing prepared: every event is decrypted inside the transaction.
    package static let none = PreparedDecryptions(results: [:], preparedAt: .unknown(.notYetLoaded))

    /// Results from their parts.
    init(results: [EventNid: PreDecryption], preparedAt: Knowledge<StoreVersion>) {
        self.results = results
        self.preparedAt = preparedAt
    }

    /// The result for `event`, if one was prepared.
    package func result(for event: EventNid) -> PreDecryption? {
        results[event]
    }

    /// How many results were prepared.
    package var count: Int { results.count }

    /// How many prepared results decrypted against the snapshot; FabricBench's `megolmDecrypt500Events` checks
    /// every timed run against it, so a run that decrypted nothing cannot pass as fast.
    package var decrypted: Int {
        results.values.count { result in
            guard case .decrypted = result.outcome else {
                return false
            }
            return true
        }
    }
}

/// One event's pre-decryption: what the snapshot showed of its session and what decrypting with it gave.
package struct PreDecryption: Sendable {
    /// The session as the snapshot showed it.
    package let observation: SessionObservation
    /// The outcome with that copy.
    let outcome: PreDecryptedOutcome

    /// A result from its parts.
    init(observation: SessionObservation, outcome: PreDecryptedOutcome) {
        self.observation = observation
        self.outcome = outcome
    }
}

/// What a reader snapshot showed of an event's session (backbone 2.1).
package enum SessionObservation: Sendable, Equatable {
    /// Held, at this row version.
    case found(RowVersion)
    /// Not held: the transaction looks it up again.
    case absent
}

/// What decrypting with the snapshot's copy gave.
enum PreDecryptedOutcome: Sendable {
    /// The message decrypted.
    case decrypted(MegolmDecryption)
    /// The message failed with the held copy.
    case failed(MegolmError)
    /// Nothing was attempted: the session was not held, or the message does not parse.
    case notAttempted
}
