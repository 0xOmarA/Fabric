internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Reads stored events as call signals: the one path from DC's `event` rows (and EI's decrypted payloads) to
/// `CallSignal` that the projection's `apply`, `rebuild` and digests share.
///
/// A plain `m.call.*` event is decoded from its stored bytes; an `m.room.encrypted` event from its decrypted
/// payload when the plaintext source has one whose type is a call type. A redacted event's stored bytes are
/// the redacted form, whose content no longer decodes, so it reads as no signal.
struct StoredCallEvents: Sendable {
    /// Where decrypted payloads come from.
    let plaintext: any CallPlaintextSource

    /// The signal of `event`, or `nil` when the event is unknown, not a call event, undecryptable so far,
    /// redacted or malformed.
    func signal<Store: CallStoreReading & ~Copyable>(of event: EventNid, in store: borrowing Store) throws(StoreFailure)
        -> StoredCallEvent?
    {
        guard let row = try store.query(StoredEventQuery.row, event).first,
            case .interned(let sender) = try store.identifier(of: row.sender),
            let document = try? JSONDocument.parse(row.raw)
        else {
            return nil
        }
        let content: TypedContent
        switch (CallSignal.isCallType(row.type), row.type == Self.encryptedType) {
        case (true, _):
            guard let view = document.root[JSONKey("content")] else {
                return nil
            }
            content = TypedContent(type: row.type, view: view)
        case (false, true):
            guard case .decrypted(let payload) = try store.callPlaintext(of: event, from: plaintext),
                CallSignal.isCallType(payload.type), let decrypted = try? payload.content.document()
            else {
                return nil
            }
            content = TypedContent(type: payload.type, view: decrypted.root)
        case (false, false):
            return nil
        }
        guard case .signal(let signal) = CallSignal.decode(type: content.type, content: content.view, sender: sender) else {
            return nil
        }
        let age = document.root[JSONKey("unsigned")].flatMap { unsigned in
            (try? unsigned.decodeIfPresent(Int64.self, at: "age"))?.map(WireNumber.integer)
        }
        return StoredCallEvent(event: event, row: row, signal: signal, reportedAge: age)
    }

    /// The type of encrypted room events.
    private static let encryptedType = "m.room.encrypted"
}

/// One stored event that is a call signal.
struct StoredCallEvent: Sendable {
    /// The event.
    let event: EventNid
    /// Its stored row.
    let row: StoredEventRow
    /// The decoded signal.
    let signal: CallSignal
    /// The server's `unsigned.age` as stored, absent when omitted or unreadable.
    let reportedAge: Int64?

    /// The `call_event` row this event contributes, absent for signals that settle nothing.
    var indexRow: CallEventRow? {
        CallEventFact(signal.kind).map { fact in
            CallEventRow(
                event: event, room: row.room, call: signal.call, fact: fact, sender: row.sender,
                party: signal.sender.party, originTimestamp: row.originTimestamp)
        }
    }
}

/// A content object with the event type it belongs to.
private struct TypedContent {
    /// The event type (the payload's type for a decrypted event).
    let type: String
    /// The content object.
    let view: JSONView
}
