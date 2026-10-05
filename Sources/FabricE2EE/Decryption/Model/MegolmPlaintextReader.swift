internal import FabricCore
internal import FabricJSON
internal import FabricProtocol

/// Reads the plaintext of a decrypted Megolm message as a room event payload (EI 1.20), and reads stored
/// payloads back for readers.
///
/// The one file of `Decryption/` that reads decrypted bytes (reveal allowlist, lint L5). Every path (sync,
/// `/messages`, `/context`, `/relations`, bundled aggregations, thread summaries) validates the same way: the
/// plaintext must be an object with a string `type` and an object `content`, and its `room_id` must equal the
/// container room DC passed (element-web#22094). `m.relates_to` inside the content is removed, so the cleartext
/// copy stays authoritative (S7).
///
/// ```swift
/// switch MegolmPlaintextReader.payload(of: decryption.plaintext, container: room) {
/// case .success(let payload): ...
/// case .failure(let invalidity): ...   // recorded as invalid(invalidity)
/// }
/// ```
enum MegolmPlaintextReader {
    /// The payload of `plaintext`, decrypted from an event received in `container`.
    static func payload(of plaintext: SecretBytes, container: RoomId) -> Result<DecryptedPayload, DecryptionInvalidity> {
        plaintext.withSecretBytes { bytes in
            guard let root = try? JSONDocument.parse(bytes).root, case .object = root.kind,
                let type = root["type"], case .string = type.kind, let content = root["content"], case .object = content.kind,
                let typeText = try? type.string(), let members = try? content.members()
            else {
                return .failure(.notAnEvent)
            }
            guard let roomView = root["room_id"], let roomText = try? roomView.string(),
                roomText.utf8.elementsEqual(container.rawValue.utf8)
            else {
                return .failure(.roomMismatch)
            }
            var kept: [JSONObject.Member] = []
            for member in members where member.key != "m.relates_to" {
                guard let value = try? member.value.value() else {
                    return .failure(.notAnEvent)
                }
                kept.append(JSONObject.Member(key: member.key, value: value))
            }
            let stored: JSONValue = ["type": .string(typeText), "content": .object(JSONObject(members: kept))]
            return .success(DecryptedPayload(bytes: SecretBytes(stored.encoded())))
        }
    }

    /// The type and content of a stored payload.
    static func contents(of payload: DecryptedPayload) throws(DecryptedPayloadDefect) -> DecryptedContents {
        let read: DecryptedContents? = payload.bytes.withSecretBytes { bytes in
            guard let root = try? JSONDocument.parse(bytes).root, let typeText = try? root.decode(String.self, at: "type"),
                let type = try? EventType(typeText), let content = root["content"], case .object = content.kind
            else {
                return nil
            }
            return DecryptedContents(type: type, content: content.raw)
        }
        guard let read else {
            throw .notThePayloadForm
        }
        return read
    }
}
