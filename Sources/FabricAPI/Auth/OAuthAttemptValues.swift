/// An authorisation code from the redirect (RFC 6749): single use, secret until exchanged. Unloggable.
package struct AuthorizationCode: Sendable, Equatable, CustomReflectable {
    /// The code text.
    private let text: String

    /// Wraps a code received in a callback.
    package init(_ text: String) {
        self.text = text
    }

    /// The code for the token request body.
    package func revealForTokenRequest() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The `state` of one authorisation attempt: 32 URL-safe characters, compared with the callback's.
package struct OAuthState: Sendable, Hashable {
    /// The state text.
    package let text: String

    /// Wraps a state.
    package init(_ text: String) {
        self.text = text
    }
}

/// A PKCE code verifier (RFC 7636): 64 URL-safe characters, secret until the code exchange. Unloggable.
package struct PKCEVerifier: Sendable, Equatable, CustomReflectable {
    /// The verifier text.
    private let text: String

    /// Wraps a verifier of 43 to 128 unreserved characters, or fails.
    package init?(_ text: String) {
        guard (43...128).contains(text.utf8.count), text.utf8.allSatisfy(Self.isUnreserved) else {
            return nil
        }
        self.text = text
    }

    /// The S256 challenge: the unpadded URL-safe base64 of the SHA-256 of the verifier.
    package var challenge: String {
        Base64URLText.encode(Sha256.hash(Array(text.utf8)))
    }

    /// The verifier for the token request body.
    package func revealForTokenRequest() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// A character RFC 7636 allows: `A-Z a-z 0-9 - . _ ~`.
    private static func isUnreserved(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || [UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~")].contains(byte)
    }
}
