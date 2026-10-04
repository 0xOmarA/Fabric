internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// Reads the plaintext of a decrypted Olm message as its payload (EI 1.16 step 3).
///
/// The one place in FabricE2EE that reads decrypted Olm bytes (reveal allowlist, lint L5): the bytes are
/// parsed into the typed `OlmPayload` and go no further. A payload that is not JSON or lacks the addressing
/// members fails, and the caller discards the event.
///
/// ```swift
/// switch OlmPlaintextReader.payload(of: inbound.plaintext) {
/// case .success(let payload): ...
/// case .failure: summary.discarded += 1
/// }
/// ```
enum OlmPlaintextReader {
    /// The payload the plaintext encodes.
    static func payload(of plaintext: SecretBytes) -> Result<OlmPayload, OlmPlaintextFailure> {
        plaintext.withSecretBytes { bytes in
            guard let document = try? JSONDocument.parse(bytes) else {
                return .failure(.notJSON)
            }
            do {
                return .success(try OlmPayload(json: document.root))
            } catch {
                return .failure(.notAPayload)
            }
        }
    }
}

/// Why decrypted bytes are not a usable payload.
enum OlmPlaintextFailure: Error, Equatable {
    /// The bytes are not JSON.
    case notJSON
    /// The JSON lacks the members every Olm payload carries.
    case notAPayload
}
