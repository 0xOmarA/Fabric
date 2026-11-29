internal import FabricCore
package import FabricE2EE
package import FabricSearch
package import FabricStore

/// The production plaintext source: EI's `DecryptedPayloadReader` (EI 5.1, DC 21.2), which reads stored
/// decryption results only and never decrypts, so indexing performs no Megolm work (C74).
///
/// A decrypted event yields its inner type and content; a damaged one, or one that reuses another message's key, is
/// never readable; any other undecryptable event, and an encrypted event with no record yet, wait for keys. A stored payload that no longer parses is a corrupt row of EI's, which search
/// reports as waiting rather than failing the transaction that indexes it: the event stays counted under
/// `waitingForKeys`, never silently searchable or lost.
///
/// ```swift
/// let index = SearchIndex(plaintext: DecryptedPayloadSearchSource(), clock: clock)
/// ```
package struct DecryptedPayloadSearchSource: SearchPlaintextSource {
    /// EI's reader.
    private let reader = DecryptedPayloadReader()

    /// The source.
    package init() {}

    /// The decryption state of `event` in the writer's transaction.
    package func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SearchPlaintext {
        Self.plaintext(of: try reader.read(event, in: txn))
    }

    /// The decryption state of `event` in a snapshot.
    package func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchPlaintext {
        Self.plaintext(of: try reader.read(event, in: snapshot))
    }

    /// The search view of one read: a damaged message, or one that reuses another's key, is never readable, as the
    /// transcript's "Damaged" says (`UndecryptableText`); every other reason may still bring the key and waits.
    static func plaintext(of read: DecryptedRead) -> SearchPlaintext {
        switch read {
        case .decrypted(let decrypted):
            guard let contents = try? decrypted.payload.contents() else {
                return .waiting
            }
            return .decrypted(type: contents.type.rawValue, content: contents.content)
        case .undecryptable(.duplicateIndex), .undecryptable(.invalid):
            return .neverReadable
        case .undecryptable, .noRecord:
            return .waiting
        }
    }
}
