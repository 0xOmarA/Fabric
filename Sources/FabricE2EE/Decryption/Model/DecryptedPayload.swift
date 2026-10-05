package import FabricCore
package import FabricJSON
internal import FabricCrypto

/// The plaintext of one decrypted room event as stored (EI 1.5 `decrypted_event.payload`, 1.20, 1.32): the
/// object `{"type": t, "content": c}` exactly as decrypted, with `m.relates_to` removed from the content,
/// because the cleartext copy is authoritative (S7).
///
/// Unloggable (backbone 7.3): it wraps `SecretBytes`, has an empty mirror and no printable conformance. It is
/// sealed into its row by `CryptoStateCodec`, and its JSON is opened only by `MegolmPlaintextReader`, the one
/// file of this folder on the reveal allowlist.
///
/// ```swift
/// let contents = try payload.contents()   // type and content for rendering, previews and search
/// ```
package struct DecryptedPayload: Sendable, CustomReflectable {
    /// The encoded payload object.
    let bytes: SecretBytes

    /// A payload of encoded bytes.
    init(bytes: SecretBytes) {
        self.bytes = bytes
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// The payload's type and content.
    package func contents() throws(DecryptedPayloadDefect) -> DecryptedContents {
        try MegolmPlaintextReader.contents(of: self)
    }
}

/// The stored payload is opaque to the codec: its layout is the payload's encoded bytes.
extension DecryptedPayload: CryptoStateValue {
    /// The encoded bytes.
    var cryptoState: SecretBytes { bytes }

    /// Wraps stored bytes; they are checked when read through `contents()`.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        self.init(bytes: cryptoState)
    }
}

/// The readable parts of a decrypted payload, handed to DC's timeline, summaries and search and to PN's
/// notification bodies (EI 5.1): user content, like the cleartext events of unencrypted rooms.
package struct DecryptedContents: Sendable, Equatable {
    /// The inner event type.
    package let type: EventType
    /// The exact bytes of the content object, without `m.relates_to`.
    package let content: RawJSON

    /// Contents from their parts.
    package init(type: EventType, content: RawJSON) {
        self.type = type
        self.content = content
    }
}

/// Why stored payload bytes do not read back; the row is corrupt, never absent.
package enum DecryptedPayloadDefect: Error, Sendable, Equatable {
    /// The bytes are not the stored object form.
    case notThePayloadForm
}
