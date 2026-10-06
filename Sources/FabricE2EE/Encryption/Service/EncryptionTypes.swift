package import FabricCore
package import FabricJSON
package import FabricStore

/// Why an outgoing event is being encrypted (EI 1.17, 1.18): verification shares its session with every device
/// of both users and never depends on the sharing policy.
package enum SendPurpose: Sendable, Hashable {
    /// Ordinary room events, including call signalling.
    case roomEvent
    /// In-room verification messages with one peer user.
    case verification(peer: UserId)
}

/// The session a send's shares were prepared for; stored in the send's payload (EI 1.17). The retiring mark is
/// the single way a session stops being usable, so the reference needs nothing besides the session ID.
///
/// JSON form `{"session": "<session id>"}`.
package struct OutboundSessionRef: Sendable, Hashable, JSONCodable {
    /// The Megolm session ID (public).
    package let sessionId: MegolmSessionId

    /// A reference to `sessionId`.
    package init(sessionId: MegolmSessionId) {
        self.sessionId = sessionId
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        sessionId = try json.decode(MegolmSessionId.self, at: "session")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["session": sessionId.jsonValue()]
    }
}

/// The plaintext of one outgoing room event: its type and its content object, exactly as DC committed it.
/// Unloggable: it holds what the user wrote.
package struct OutgoingContent: Sendable, CustomReflectable {
    /// The event type inside the encrypted payload.
    package let eventType: EventType
    /// The content object.
    package let content: JSONObject

    /// The content of an event of `eventType`.
    package init(eventType: EventType, content: JSONObject) {
        self.eventType = eventType
        self.content = content
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The ciphertext of one outgoing room event, the custody watermark of the transaction that produced it and
/// where in the session it sits (EI 1.7, 1.17, E2).
///
/// The caller commits it in the same transaction with its transaction ID; the room-event `PUT` waits until the
/// Keychain mirror holds `watermark` (`CustodyMirror.ensure(atLeast:)`).
package struct EncryptedContent: Sendable, Equatable {
    /// The wire event type, `m.room.encrypted`.
    package let eventType: EventType
    /// The `m.room.encrypted` content: algorithm, sender key, device ID, session ID, ciphertext and the cleartext
    /// `m.relates_to` copy when the event relates (S7).
    package let content: JSONValue
    /// The session that encrypted it.
    package let session: OutboundSessionRef
    /// The message index it used.
    package let index: UInt32
    /// The custody watermark of the encrypting transaction.
    package let watermark: CustodyWatermark

    /// A result from its parts.
    package init(
        eventType: EventType, content: JSONValue, session: OutboundSessionRef, index: UInt32, watermark: CustodyWatermark
    ) {
        self.eventType = eventType
        self.content = content
        self.session = session
        self.index = index
        self.watermark = watermark
    }
}

/// Why the encrypt step did not produce ciphertext.
package enum EncryptFailure: Error, Sendable, Equatable {
    /// The room's outbound session changed or is retiring since `prepareShares` (marked by an earlier transaction or
    /// by this one when it observed a trigger), or the homeserver's time is unknown so its period cannot be checked;
    /// prepare again.
    case sessionReplaced
    /// Storage failed (backbone 5.2), or the store lacks what encryption needs (no Olm account), a local fault.
    case store(StoreFailure)
}
