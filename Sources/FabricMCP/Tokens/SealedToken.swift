package import CryptoKit
package import FabricCore
package import Foundation

/// A value sealed for a client to carry and echo (agent access 4.8): cursors, handles, confirmation tokens and MRTR
/// `requestState`. AES-GCM under a key the caller derives (FabricMCP holds no key), with associated data that binds the
/// token to whatever the caller names (client, account, kind, store identity), so a token of another client or a
/// flipped bit never opens. The text is a short prefix and base64url without padding.
package struct SealedToken: Sendable, Hashable {
    /// The token as the client sees it.
    package let text: String

    /// Wraps text a client sent; opening it is what checks it.
    package init(text: String) {
        self.text = text
    }

    /// Seals `payload` under `key`, binding `binding`; the prefix names the token's kind (`c1.`, `e1.`, `s1.`).
    package static func seal(
        _ payload: Data, key: SymmetricKey, binding: Data, prefix: TokenPrefix
    ) throws(TokenFault) -> SealedToken {
        do {
            let box = try AES.GCM.seal(payload, using: key, authenticating: binding)
            guard let combined = box.combined else {
                throw TokenFault.unsealable
            }
            return SealedToken(text: prefix.rawValue + Base64URL.encode(combined))
        } catch {
            throw .unsealable
        }
    }

    /// Seals `payload` under the 32 key bytes `key`, for a caller that holds its key as `SecretBytes` (agent access's
    /// per-account token keys, which FabricAgentAccess derives without CryptoKit).
    package static func seal(_ payload: Data, keyBytes key: SecretBytes, binding: Data, prefix: TokenPrefix) throws(TokenFault) -> SealedToken {
        try seal(payload, key: key.withSecretBytes { SymmetricKey(data: $0) }, binding: binding, prefix: prefix)
    }

    /// Opens the token under the 32 key bytes `key`, as `open(key:binding:prefix:)` does.
    package func open(keyBytes key: SecretBytes, binding: Data, prefix: TokenPrefix) throws(TokenFault) -> Data {
        try open(key: key.withSecretBytes { SymmetricKey(data: $0) }, binding: binding, prefix: prefix)
    }

    /// Opens the token under `key` and `binding`; a wrong prefix, key, binding or any changed bit is `invalid`.
    package func open(key: SymmetricKey, binding: Data, prefix: TokenPrefix) throws(TokenFault) -> Data {
        guard text.hasPrefix(prefix.rawValue) else {
            throw .invalid
        }
        let combined = try Base64URL.decode(String(text.dropFirst(prefix.rawValue.count)))
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key, authenticating: binding)
        } catch {
            throw .invalid
        }
    }
}

/// The kind prefix of a sealed token (agent access 4.8).
package enum TokenPrefix: String, Sendable, Hashable, CaseIterable {
    /// A page cursor.
    case pageCursor = "c1."
    /// An event cursor.
    case eventCursor = "e1."
    /// An MRTR request state or confirmation token.
    case state = "s1."
    /// A media handle.
    case media = "m1."
}

/// Why a token failed.
package enum TokenFault: Error, Sendable, Equatable {
    /// The token does not open: tampered, of another binding or key, or not a token at all.
    case invalid
    /// Sealing failed (never expected; logged as a fault by the caller).
    case unsealable
}

/// Base64url without padding (RFC 4648 section 5).
package enum Base64URL {
    /// Encodes bytes.
    package static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Decodes text; anything outside the alphabet is `invalid`.
    package static func decode(_ text: String) throws(TokenFault) -> Data {
        guard text.utf8.allSatisfy({ byte in
            (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x2D
                || byte == 0x5F
        }) else {
            throw .invalid
        }
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while standard.utf8.count % 4 != 0 {
            standard.append("=")
        }
        guard let bytes = Data(base64Encoded: standard) else {
            throw .invalid
        }
        return bytes
    }
}
