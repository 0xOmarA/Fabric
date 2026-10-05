package import FabricCore
package import FabricProtocol
package import FabricStore

/// One stored encrypted room event as DC hands it to the decryption service (EI 1.16 `decryptRoomEvents`,
/// 1.20): its integer and ID, its sender, its sending time and its encrypted content.
///
/// The container room is passed beside it, never read from the event: bundled, thread, `/context` and
/// `/relations` events carry the room they were received in, which is the only room the decrypted payload may
/// name (element-web#22094). A redacted event never becomes a ref (DC 8.7).
///
/// ```swift
/// let ref = EncryptedEventRef(nid: nid, id: eventId, sender: bob, originServerTimestamp: sent, content: content)
/// let summary = try ingest.decryptRoomEvents([ref], room: room, prepared: prepared, in: &txn)
/// ```
package struct EncryptedEventRef: Sendable, Equatable {
    /// The event's integer (`event_ref.event_nid`); the key of every decryption row.
    package let nid: EventNid
    /// The event ID; its digest is the replay guard's evidence.
    package let id: EventId
    /// The sender, which the session's owner must equal.
    package let sender: UserId
    /// `origin_server_ts`: the sending server's clock, evidence for the undecryptable reason only (EI E9).
    package let originServerTimestamp: ServerInstant
    /// The `m.room.encrypted` content.
    package let content: EncryptedEventContent

    /// A ref from its parts.
    package init(
        nid: EventNid, id: EventId, sender: UserId, originServerTimestamp: ServerInstant, content: EncryptedEventContent
    ) {
        self.nid = nid
        self.id = id
        self.sender = sender
        self.originServerTimestamp = originServerTimestamp
        self.content = content
    }

    /// The Megolm session the event names, when it is a Megolm event that names one.
    var session: SessionNaming {
        switch content.payload {
        case .megolm(let megolm):
            guard let session = megolm.sessionId else {
                return .missing
            }
            return .named(session, megolm)
        case .olm:
            return .unsupported(.olmV1)
        case .unsupported(let algorithm):
            return .unsupported(.unknown(algorithm))
        }
    }
}

/// Which Megolm session an encrypted event names.
enum SessionNaming {
    /// A Megolm event naming this session, with its ciphertext.
    case named(MegolmSessionId, MegolmCiphertext)
    /// A Megolm event without `session_id`.
    case missing
    /// Not Megolm: an algorithm rooms cannot use.
    case unsupported(EncryptionAlgorithm)
}
