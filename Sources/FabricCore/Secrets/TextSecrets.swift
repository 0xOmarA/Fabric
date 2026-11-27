package import FabricJSON

/// An access token (backbone 7.3). Unloggable: no printable conformance, an empty mirror; the text is
/// reachable only through `revealForAuthorizationHeader()`, callable from the HTTP header builder on the
/// reveal allowlist (lint L5).
package struct AccessToken: Sendable, Equatable, CustomReflectable {
    /// The token text.
    private let text: String

    /// Wraps a token received from the server or read from the Keychain.
    package init(_ text: String) {
        self.text = text
    }

    /// The token for the `Authorization` header.
    package func revealForAuthorizationHeader() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// An identity server's access token (backbone 7.3; identity-service-api.md "Authentication"): minted by the identity
/// server's `/account/register` for an OpenID token of the user, it authenticates requests to that identity server and
/// rides in the `id_access_token` member of the homeserver requests that ask the homeserver to talk to it (bind,
/// third-party invites). It never authenticates a Client-Server request. Unloggable like `AccessToken`; the text is
/// reachable only through `revealForAuthorizationHeader()` (the identity request's header and FabricAPI's JSON form,
/// files on the reveal allowlist) and is stored only sealed (EI 1.37).
package struct IdentityAccessToken: Sendable, Equatable, CustomReflectable {
    /// The token text.
    private let text: String

    /// Wraps a token the identity server issued or the store unsealed.
    package init(_ text: String) {
        self.text = text
    }

    /// The token for the `Authorization` header of an identity request, or the `id_access_token` member.
    package func revealForAuthorizationHeader() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// An OAuth or legacy refresh token (backbone 7.3); revealed only for the token request body.
package struct RefreshToken: Sendable, Equatable, CustomReflectable {
    /// The token text.
    private let text: String

    /// Wraps a token received from the server or read from the Keychain.
    package init(_ text: String) {
        self.text = text
    }

    /// The token for the refresh request body.
    package func revealForTokenRequest() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// An OAuth client secret from dynamic registration (backbone 7.3); revealed only for token requests.
package struct OAuthClientSecret: Sendable, Equatable, CustomReflectable {
    /// The secret text.
    private let text: String

    /// Wraps a secret received from the server or read from the Keychain.
    package init(_ text: String) {
        self.text = text
    }

    /// The secret for a token request.
    package func revealForTokenRequest() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A passphrase the user typed (account password, secret-storage passphrase; backbone 7.3); revealed only
/// for the login and UIA body encoders and key derivation.
package struct Passphrase: Sendable, Equatable, CustomReflectable {
    /// The passphrase text.
    private let text: String

    /// Wraps what the user typed.
    package init(_ text: String) {
        self.text = text
    }

    /// The passphrase for an authentication body or key derivation.
    package func revealForAuthentication() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A recovery key as the user typed or was shown it (backbone 7.3); revealed only for decoding into key
/// bytes and for display in the recovery-key sheet.
package struct RecoveryKeyText: Sendable, Equatable, CustomReflectable {
    /// The key text.
    private let text: String

    /// Wraps a recovery key text.
    package init(_ text: String) {
        self.text = text
    }

    /// The text for decoding or display.
    package func revealForRecovery() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Every free-text field decoded from event content, profiles, topics and names, and decrypted payload
/// text (backbone 7.3, C63).
///
/// Unloggable: user text never reaches a logger at all, so logs carry the event's hash-masked identifier
/// instead. Rendering, rich text, the push evaluator's text conditions, room naming, the notification body
/// builder and the search tokenizer read it through `revealForDisplay()` from allowlisted files (lint L5).
package struct UserText: Sendable, Hashable, CustomReflectable, JSONDecodable {
    /// The text.
    private let text: String

    /// Wraps text.
    package init(_ text: String) {
        self.text = text
    }

    /// Decodes a JSON string as user text.
    package init(json: JSONView) throws(JSONDecodingError) {
        text = try json.string()
    }

    /// The text for rendering and the other allowlisted readers.
    package func revealForDisplay() -> String { text }

    /// The text as the JSON string a store keeps, for modules below FabricAPI's `JSONEncodable` conformance (a
    /// refusal's words kept with its code in FabricWork, C-426).
    package func storedJSON() -> JSONValue {
        .string(text)
    }

    /// Byte equality: user text is compared as received.
    package static func == (lhs: UserText, rhs: UserText) -> Bool {
        lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }

    /// Hashes the text.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(text)
    }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// An encrypted attachment's AES key as the text of its JSON Web Key `k` (spec `encrypted_file.yaml`; backbone 7.3): the
/// key that opens a shared file, held from the event content that carries it to the decryptor. Unloggable: no
/// printable conformance and an empty mirror, so a logger refuses it and `\(cases:)` of a file description prints only
/// this type's name. The text is reachable through `revealForAttachmentKey()` (FabricCrypto's attachment decryptor and
/// the content encoders on the reveal allowlist, lint L5) and leaves as the `k` member of the event content it came in.
package struct AttachmentKeyText: Sendable, Hashable, CustomReflectable, JSONCodable {
    /// The key's text, URL-safe or standard Base64 as the sender wrote it.
    private let text: String

    /// Wraps a key's text.
    package init(_ text: String) {
        self.text = text
    }

    /// Decodes the `k` member's string.
    package init(json: JSONView) throws(JSONDecodingError) {
        text = try json.string()
    }

    /// The `k` member as the content carries it.
    package func jsonValue() -> JSONValue {
        .string(text)
    }

    /// The text, for the attachment decryptor.
    package func revealForAttachmentKey() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}
