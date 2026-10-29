package import FabricAPI

/// What the classifier must know about a request besides its outcome (ES 1.3.4).
///
/// The same transport outcome means different things for different requests: a lost response is harmless
/// for a read and an unknown outcome for a write; a bare 401 rejects a token only when one was sent; an
/// `invalid_grant` ends a session only on a refresh grant.
package struct ClassificationContext: Sendable, Hashable {
    /// What repeating the request does on the server.
    package let effect: EffectClass
    /// Which credentials the request carried.
    package let authorization: AuthorizationUsed
    /// Which error-body grammar the endpoint speaks.
    package let family: EndpointFamily

    /// The context of one request.
    package init(effect: EffectClass, authorization: AuthorizationUsed, family: EndpointFamily) {
        self.effect = effect
        self.authorization = authorization
        self.family = family
    }
}

/// Which access token, if any, a request was sent with.
package enum AuthorizationUsed: Sendable, Hashable {
    /// The token of this credential generation was attached.
    case token(CredentialGeneration)
    /// No token was attached (anonymous scope, `auth: none`, or an optional token that was not available).
    case none
}

/// The error grammar of an endpoint.
package enum EndpointFamily: Sendable, Hashable {
    /// A Client-Server operation: errors are `{"errcode": ...}` bodies.
    case matrix
    /// The OAuth token endpoint: errors are `{"error": ...}` bodies; the grant decides what `invalid_grant`
    /// means.
    case oauthToken(TokenGrantKind)
    /// Another OAuth endpoint (registration, revocation, device authorisation).
    case oauthOther
    /// An Identity Service API endpoint (ES 1.2.8): Matrix error bodies, and every 401 means the identity server's
    /// own token is missing or invalid (`M_UNAUTHORIZED`), never the homeserver's.
    case identity

    /// The family of an endpoint.
    package static func of<E: Endpoint>(_ endpoint: E) -> EndpointFamily {
        if case .path(let path) = endpoint.location, path.base.isIdentityService {
            return .identity
        }
        switch E.operation {
        case .oauthToken:
            guard let token = endpoint as? OAuthToken else {
                return .oauthOther
            }
            switch token.request.grant {
            case .refreshToken: return .oauthToken(.refresh)
            case .authorizationCode, .deviceCode: return .oauthToken(.other)
            }
        case .oauthRegister, .oauthRevoke, .oauthDeviceAuthorization:
            return .oauthOther
        default:
            return .matrix
        }
    }
}

/// Whether a token request uses a refresh token.
package enum TokenGrantKind: Sendable, Hashable {
    /// `grant_type=refresh_token`: `invalid_grant` means the refresh token is gone.
    case refresh
    /// A code or device grant: `invalid_grant` is an ordinary rejection.
    case other
}

/// The classifier's verdict: a success response to decode, or one classified failure.
package enum Classified: Sendable {
    /// A 2xx answer.
    case success(TransportResponse)
    /// Any other outcome.
    case failure(NetworkFailure)
}
