internal import FabricCore
package import FabricJSON
package import FabricStore

/// Read a stored result in the caller's transaction. No key requests or decryption work.
package protocol EventPlaintextSource: Sendable {
    func plaintext<Store: ReadableTransaction & ~Copyable>(
        of event: EventNid, in store: borrowing Store
    ) throws(StoreFailure) -> EventPlaintext
}

/// Search distinguishes messages awaiting a key from permanently damaged ones.
/// Other projections need only the readable content and must report corrupt storage.
package enum EventPlaintext: Sendable, Equatable {
    case decrypted(StoredPlaintext)
    case waiting
    case neverReadable
    case malformedPayload

    package var payload: StoredPlaintext? {
        get throws(StoreFailure) {
            switch self {
            case .decrypted(let payload): payload
            case .waiting, .neverReadable: nil
            case .malformedPayload:
                throw .corruptRow(RowLocation(module: .e2ee, column: "decrypted_event.payload", defect: .undecodableJSON))
            }
        }
    }
}

package struct StoredPlaintext: Sendable, Equatable {
    package let type: String
    package let content: RawJSON
    package let version: Int64

    package init(type: String, content: RawJSON, version: Int64) {
        self.type = type
        self.content = content
        self.version = version
    }
}

extension DecryptedPayloadReader: EventPlaintextSource {
    package func plaintext<Store: ReadableTransaction & ~Copyable>(
        of event: EventNid, in store: borrowing Store
    ) throws(StoreFailure) -> EventPlaintext {
        try read(event, in: store).plaintext
    }
}

extension DecryptedRead {
    package var plaintext: EventPlaintext {
        switch self {
        case .decrypted(let event):
            guard let value = try? event.payload.contents() else { return .malformedPayload }
            return .decrypted(StoredPlaintext(type: value.type.rawValue, content: value.content, version: event.version.value))
        case .undecryptable(.duplicateIndex), .undecryptable(.invalid): return .neverReadable
        case .undecryptable, .noRecord: return .waiting
        }
    }
}

/// Stores without decryption tables, used in fixtures and benchmarks.
package struct NoDecryptedPayloads: EventPlaintextSource {
    package init() {}

    package func plaintext<Store: ReadableTransaction & ~Copyable>(
        of event: EventNid, in store: borrowing Store
    ) throws(StoreFailure) -> EventPlaintext {
        .waiting
    }
}
