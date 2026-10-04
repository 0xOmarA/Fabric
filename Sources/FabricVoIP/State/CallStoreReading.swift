package import FabricCore
package import FabricJSON
package import FabricStore

/// What the call-state formulas read through: the writer's transaction (`apply`, `rebuild`, the reader inside
/// PN's ledger transaction) or a reader's snapshot (the audit's digests, the call UI).
///
/// One set of formulas serves every path (backbone 2.3: `rebuild` and `digest` must compute the same rows), so
/// they are generic over this protocol rather than written twice.
///
/// ```swift
/// func record<Store: CallStoreReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> ...
/// ```
package protocol CallStoreReading: ~Copyable {
    /// Runs a query.
    func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
    /// Whether the room ID is interned.
    func lookup(_ room: RoomId) throws(StoreFailure) -> InternLookup<RoomNid>
    /// Whether the user ID is interned.
    func lookup(_ user: UserId) throws(StoreFailure) -> InternLookup<UserNid>
    /// Whether the event ID is interned, with its container room.
    func lookup(_ event: EventId) throws(StoreFailure) -> InternLookup<EventReference>
    /// The room ID behind an integer.
    func identifier(of room: RoomNid) throws(StoreFailure) -> InternLookup<RoomId>
    /// The user ID behind an integer.
    func identifier(of user: UserNid) throws(StoreFailure) -> InternLookup<UserId>
    /// The event ID behind an integer.
    func identifier(of event: EventNid) throws(StoreFailure) -> InternLookup<EventId>
    /// The decrypted content of an encrypted event from `source`, through the overload matching this reader.
    func callPlaintext(of event: EventNid, from source: any CallPlaintextSource) throws(StoreFailure) -> CallPlaintext
}

/// The writer's transaction reads its own writes.
extension WriteTransaction: CallStoreReading {
    /// The transaction overload of `source`.
    package func callPlaintext(of event: EventNid, from source: any CallPlaintextSource) throws(StoreFailure)
        -> CallPlaintext
    {
        try source.plaintext(of: event, in: self)
    }
}

/// A reader's snapshot.
extension ReadTransaction: CallStoreReading {
    /// The snapshot overload of `source`.
    package func callPlaintext(of event: EventNid, from source: any CallPlaintextSource) throws(StoreFailure)
        -> CallPlaintext
    {
        try source.plaintext(of: event, in: self)
    }
}

/// The decrypted payloads of encrypted call events (backbone 2.3: `decryption` is an input of `CallState`).
///
/// An encrypted room's call events are `m.room.encrypted` until a key arrives; EI's decrypted-payload reader
/// (W5.1) provides them through an adapter, and EI marks `decryption` at `.event(room, event)` whenever an
/// answer changes, so a late key turns a waiting invite into a record in the key's transaction (C87, C106).
/// Until that adapter exists the runtime passes `NoDecryptedCallPayloads`. A source answers from the store
/// alone, so `apply`, `rebuild` and the digests see one value.
package protocol CallPlaintextSource: Sendable {
    /// The decrypted payload of `event` as the transaction sees it.
    func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> CallPlaintext
    /// The decrypted payload of `event` in a snapshot.
    func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CallPlaintext
}

/// What a plaintext source knows about one encrypted event.
package enum CallPlaintext: Sendable, Equatable {
    /// The payload decrypted.
    case decrypted(DecryptedCallContent)
    /// Not decrypted (no key yet, or undecryptable).
    case notDecrypted
}

/// The decrypted payload of one event as the call projection reads it.
package struct DecryptedCallContent: Sendable, Equatable {
    /// The payload's `type`.
    package let type: String
    /// The exact bytes of the payload's `content` object.
    package let content: RawJSON

    /// A decrypted payload.
    package init(type: String, content: RawJSON) {
        self.type = type
        self.content = content
    }
}

/// The plaintext source before EI's decryption service exists: nothing is decrypted, so encrypted call
/// events form no records until W5.1's reader replaces it.
package struct NoDecryptedCallPayloads: CallPlaintextSource {
    /// The source.
    package init() {}

    /// Always `notDecrypted`.
    package func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> CallPlaintext {
        .notDecrypted
    }

    /// Always `notDecrypted`.
    package func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> CallPlaintext
    {
        .notDecrypted
    }
}
