import FabricCore
import FabricE2EE
import FabricJSON

/// Contents the encryption tests send.
extension OutgoingContent {
    /// An `m.room.message` text.
    static func text(_ body: String) throws -> OutgoingContent {
        try make("m.room.message", ["msgtype": "m.text", "body": .string(body)])
    }

    /// An `m.room.message` image of an encrypted room: its upload is an `EncryptedFile` (`file`), as DC's media
    /// steps send it (ES 1.5.7); the key material is a placeholder, nothing downloads it.
    static func image(_ body: String) throws -> OutgoingContent {
        try make(
            "m.room.message",
            [
                "msgtype": "m.image", "body": .string(body), "info": ["mimetype": "image/png", "size": 4],
                "file": [
                    "url": "mxc://fabric.test/image", "v": "v2", "iv": "AAAAAAAAAAAAAAAAAAAAAA",
                    "hashes": ["sha256": "47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU"],
                    "key": [
                        "kty": "oct", "alg": "A256CTR", "ext": true, "key_ops": ["encrypt", "decrypt"],
                        "k": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
                    ],
                ],
            ])
    }

    /// An `m.reaction` to `target`.
    static func reaction(_ key: String, to target: EventId) throws -> OutgoingContent {
        try make("m.reaction", ["m.relates_to": ["rel_type": "m.annotation", "event_id": target.jsonValue(), "key": .string(key)]])
    }

    /// An `m.call.invite` with a minimal offer.
    static func callInvite(_ call: String) throws -> OutgoingContent {
        try make(
            "m.call.invite",
            ["call_id": .string(call), "lifetime": 60_000, "version": "1", "party_id": "fabric", "offer": ["type": "offer", "sdp": "v=0"]])
    }

    /// A content of `type` from a JSON object literal.
    static func make(_ type: String, _ content: JSONValue) throws -> OutgoingContent {
        guard case .object(let object) = content else {
            throw OutgoingContentError.notAnObject
        }
        return OutgoingContent(eventType: try EventType(type), content: object)
    }
}

/// Why a test content could not be built.
enum OutgoingContentError: Error {
    /// The literal was not an object.
    case notAnObject
}
