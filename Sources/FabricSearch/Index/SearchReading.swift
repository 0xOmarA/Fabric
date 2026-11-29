package import FabricCore
package import FabricJSON
package import FabricStore

/// What the search formulas read through: the writer's transaction (inline indexing, `rebuild`, job commits) or
/// a reader's snapshot (queries, job planning, the audit's `digest`, verification).
///
/// One classification and one text extraction serve every path, so `apply`, `rebuild`, the back-fill job and the
/// digest cannot disagree about what an event's indexed text is.
package protocol SearchReading: ~Copyable {
    /// Runs a query.
    func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
    /// Opens a value sealed for this row of this column.
    func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8]
    /// The event ID behind an integer.
    func identifier(of event: EventNid) throws(StoreFailure) -> InternLookup<EventId>
    /// The room ID behind an integer.
    func identifier(of room: RoomNid) throws(StoreFailure) -> InternLookup<RoomId>
    /// Whether the event ID is interned, with its container room.
    func lookup(_ event: EventId) throws(StoreFailure) -> InternLookup<EventReference>
    /// Whether the room ID is interned.
    func lookup(_ room: RoomId) throws(StoreFailure) -> InternLookup<RoomNid>
    /// The key derived from the store's sealing key for `purpose`.
    func derivedKey(_ purpose: DerivedKeyPurpose) throws(StoreFailure) -> DerivedKey
    /// The plaintext of an encrypted event from `source`, through the overload that matches this reader.
    func searchPlaintext(of event: EventNid, from source: any SearchPlaintextSource) throws(StoreFailure) -> SearchPlaintext
}

/// The writer's transaction.
extension WriteTransaction: SearchReading {
    /// The transaction overload of `source`.
    package func searchPlaintext(of event: EventNid, from source: any SearchPlaintextSource) throws(StoreFailure) -> SearchPlaintext {
        try source.plaintext(of: event, in: self)
    }
}

/// A reader's snapshot.
extension ReadTransaction: SearchReading {
    /// The snapshot overload of `source`.
    package func searchPlaintext(of event: EventNid, from source: any SearchPlaintextSource) throws(StoreFailure) -> SearchPlaintext {
        try source.plaintext(of: event, in: self)
    }
}

/// The decrypted payloads of encrypted events, as the search index reads them (DC 14.2, 14.4, 21.2).
///
/// `DecryptedPayloadSearchSource` adapts EI's `DecryptedPayloadReader`; tests substitute payloads they
/// control. A source must answer from the store alone, so inline indexing and the back-fill job see the same
/// value, and EI marks `decryption` at `.event(room, event)` whenever an answer changes (backbone 2.3), which
/// is what makes a late key index the event in the decrypting transaction (C96).
package protocol SearchPlaintextSource: Sendable {
    /// The decryption state of `event` as the transaction sees it.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchPlaintext
    /// The decryption state of `event` in a snapshot.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchPlaintext
}

/// What a plaintext source knows about one encrypted event.
package enum SearchPlaintext: Sendable, Equatable {
    /// The payload decrypted: its inner type and the exact bytes of its `content` object.
    case decrypted(type: String, content: RawJSON)
    /// No plaintext yet (no key, withheld, not processed): the event waits for keys (`awaitingPlaintext`).
    case waiting
    /// No plaintext ever: the event is damaged or reuses another message's key (EI's `invalid` and `duplicateIndex`), which
    /// no key that arrives can fix. It counts with the never-readable messages, never as waiting (N28F-14: the transcript
    /// said "Damaged" where search said "can't be read yet").
    case neverReadable
}
