package import FabricAPI

/// A validation code as the user typed it: at most 255 Unicode code points and never empty, passed on exactly as
/// typed (identity service API: "Clients must pass the token through without modification"), so no trimming or
/// case change ever happens on the way to the server. Reflection hides it, like a password.
package struct ValidationCode: Sendable, Equatable, CustomReflectable {
    /// The longest code the identity service API allows, in code points.
    package static let maximumLength = 255

    /// The code text.
    private let text: String

    /// Wraps what the user typed, refusing an empty code or one longer than `maximumLength` code points before any
    /// request is made.
    package init(_ typed: String) throws(ValidationCodeError) {
        guard !typed.isEmpty else {
            throw .empty
        }
        guard typed.unicodeScalars.count <= Self.maximumLength else {
            throw .tooLong
        }
        text = typed
    }

    /// The code for the submission body.
    package func revealForSubmission() -> String { text }

    /// An empty mirror: reflection shows only the type name.
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// The submission body of this code for `validation`: the one place a typed code goes into a request
    /// (`scripts/reveal-allowlist.txt`).
    func submission(for validation: ThreePidValidation) -> ValidationTokenRequest {
        ValidationTokenRequest(sid: validation.sid, clientSecret: validation.clientSecret, token: revealForSubmission())
    }
}

/// Why a typed code was refused before it was sent.
package enum ValidationCodeError: Error, Sendable, Equatable {
    /// Nothing was typed.
    case empty
    /// More than 255 code points.
    case tooLong
}

/// How a code submission ended (`ValidationTokens.submit(token:for:hosts:trace:)`).
package enum TokenSubmission: Sendable, Equatable {
    /// The server accepted the code: the session is validated and can go into the request that needs it.
    case validated
    /// The token request named no `submit_url`: the server validates without Fabric, so the user follows the link
    /// it sent and then continues; nothing was sent.
    case validatesByLink
    /// The code is not the one sent (`success: false`, `M_TOKEN_INCORRECT` or `M_INVALID_PARAM`); the user can type
    /// it again.
    case wrongCode
    /// The validation session ended (`M_SESSION_EXPIRED`, `M_NO_VALID_SESSION`); a new code must be requested.
    case sessionExpired
    /// The server refuses more attempts for now (429 or `M_LIMIT_EXCEEDED`).
    case tooManyAttempts
    /// The `submit_url` is not on the homeserver, its declared identity server or its authorisation server (or is
    /// plain `http` anywhere but a local homeserver's own address); nothing was sent.
    case untrustedSubmitURL(EndpointURL)

    /// The outcome a refused submission stands for, or `nil` for a failure that is not the server's answer about
    /// the code (connectivity, an unexpected rejection), which the caller receives as it is.
    init?(refusal: NetworkFailure) {
        switch refusal {
        case .rateLimited:
            self = .tooManyAttempts
        case .rejected(let kind, _):
            switch kind.specCode {
            case "M_TOKEN_INCORRECT", "M_INVALID_PARAM": self = .wrongCode
            case "M_SESSION_EXPIRED", "M_NO_VALID_SESSION": self = .sessionExpired
            default: return nil
            }
        case .connectivity, .outcomeUnknown, .serverUnavailable, .authentication, .interactiveAuthRequired, .protocolViolation,
            .cancelled, .localFault:
            return nil
        }
    }
}
