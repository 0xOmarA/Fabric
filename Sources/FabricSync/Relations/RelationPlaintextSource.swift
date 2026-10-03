package import FabricJSON
package import FabricStore

/// The decrypted content of encrypted events, as the relations index needs it (DC 8.2, 8.3, 8.10, 21.2).
///
/// An encrypted `m.replace` applies only once its payload has decrypted and holds `m.new_content`; the
/// effective content version hashes the decryption version of the original and of the edit; poll folds read
/// decrypted responses. The relation itself is always read from the cleartext `m.relates_to` (spec warning,
/// EI S7), never from the payload.
///
/// EI's `DecryptedPayloadReader` (W5.1) provides this through an adapter; until it exists the account
/// runtime passes `NoDecryptedPayloads`, under which every encrypted event reads `notDecrypted`. The two
/// overloads mirror EI's: projections read inside the writer's transaction, repositories in a snapshot.
/// A source must answer from the store alone, so `apply` and `rebuild` see the same value, and EI marks
/// `decryption` at `.event(room, event)` whenever an answer changes (backbone 2.3).
package protocol RelationPlaintextSource: Sendable {
    /// The decrypted content of `event` as the transaction sees it.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext
    /// The decrypted content of `event` in a snapshot.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext
}

/// What a plaintext source knows about one encrypted event.
package enum RelationPlaintext: Sendable, Equatable {
    /// The payload decrypted; `content` is its `content` object and `type` its event type.
    case decrypted(DecryptedRelationContent)
    /// Not decrypted (no key yet, or undecryptable): an encrypted edit stays `pendingDecryption`.
    case notDecrypted
}

/// The decrypted payload of one event as the relations index reads it.
package struct DecryptedRelationContent: Sendable, Equatable {
    /// The payload's `type`.
    package let type: String
    /// The exact bytes of the payload's `content` object.
    package let content: RawJSON
    /// An opaque version that changes whenever the stored decryption result changes (a better session, a
    /// re-decryption), so `content_version` detects it (DC 8.3).
    package let version: [UInt8]

    /// A decrypted payload.
    package init(type: String, content: RawJSON, version: [UInt8]) {
        self.type = type
        self.content = content
        self.version = version
    }
}

/// The plaintext source of an account before EI's decryption service exists: nothing is decrypted.
///
/// Honest rather than empty: with no decryption service there are no decrypted payloads in the store, so
/// every encrypted edit is `pendingDecryption` until W5.1's reader replaces this source.
package struct NoDecryptedPayloads: RelationPlaintextSource {
    /// The source.
    package init() {}

    /// Always `notDecrypted`.
    package func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> RelationPlaintext
    {
        .notDecrypted
    }

    /// Always `notDecrypted`.
    package func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> RelationPlaintext
    {
        .notDecrypted
    }
}
