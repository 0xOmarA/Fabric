package import FabricAPI
package import FabricCore

/// A token pair as one server answer issued it: a login, a registration, an OAuth code or device exchange, a
/// re-authentication or a refresh (EI 1.9, 1.10).
///
/// The answer's `Date` header travels with the tokens, because the refresh schedule is computed on the
/// homeserver's clock (backbone 3.7) and never on the Mac's: `issuedAt` is that header, or the process's
/// estimate of the homeserver clock when the answer carried none. The moment the answer arrived on this process's
/// continuous clock travels too (`arrival`): when the homeserver's clock is unknown, the process that received the
/// pair counts its lifetime from there (`TokenArrivals`).
///
/// ```swift
/// let tokens = IssuedTokens(login: response.value, issuedAt: response.serverDate, arrivedAt: response.receivedAt)
/// let schedule = TokenSchedule(lifetime: tokens.lifetime, issuedAt: tokens.issuedAt)
/// ```
package struct IssuedTokens: Sendable, Equatable {
    /// The access token.
    package let access: AccessToken
    /// The refresh token, when the server issued one.
    package let refresh: RefreshTokenGrant
    /// How long the access token lives, as the server stated it.
    package let lifetime: TokenLifetime
    /// When the server issued the pair, on its own clock.
    package let issuedAt: Knowledge<ServerInstant>
    /// When the answer reached this process, on its continuous clock.
    package let arrival: TokenArrival

    /// A pair of the given parts; `arrival` is `elsewhere` for a pair this process did not receive in an answer of its
    /// own (one a test host provisions, or a guest's token adopted as it is).
    package init(
        access: AccessToken, refresh: RefreshTokenGrant, lifetime: TokenLifetime, issuedAt: Knowledge<ServerInstant>,
        arrival: TokenArrival = .elsewhere
    ) {
        self.access = access
        self.refresh = refresh
        self.lifetime = lifetime
        self.issuedAt = issuedAt
        self.arrival = arrival
    }

    /// The pair of a legacy `POST /login` answer that arrived at `arrivedAt`.
    package init(login response: LoginResponse, issuedAt: Knowledge<ServerInstant>, arrivedAt: ContinuousClock.Instant) {
        self.init(
            access: response.accessToken, refresh: RefreshTokenGrant(response.refreshToken),
            lifetime: TokenLifetime(milliseconds: response.expiresInMs), issuedAt: issuedAt, arrival: .received(arrivedAt))
    }

    /// The pair of a legacy `POST /refresh` answer that arrived at `arrivedAt`.
    package init(refresh response: RefreshResponse, issuedAt: Knowledge<ServerInstant>, arrivedAt: ContinuousClock.Instant) {
        self.init(
            access: response.accessToken, refresh: RefreshTokenGrant(response.refreshToken),
            lifetime: TokenLifetime(milliseconds: response.expiresInMs), issuedAt: issuedAt, arrival: .received(arrivedAt))
    }

    /// The pair of an OAuth token endpoint answer that arrived at `arrivedAt`.
    package init(oauth response: OAuthTokenResponse, issuedAt: Knowledge<ServerInstant>, arrivedAt: ContinuousClock.Instant) {
        self.init(
            access: response.accessToken, refresh: RefreshTokenGrant(response.refreshToken),
            lifetime: TokenLifetime(seconds: response.expiresIn), issuedAt: issuedAt, arrival: .received(arrivedAt))
    }

    /// The same pair with `issuedAt` replaced by `estimate` when the answer carried no `Date` header, so the
    /// schedule falls back to the newest homeserver time this process has seen (EI 1.10 step 3).
    package func issued(orEstimated estimate: Knowledge<ServerInstant>) -> IssuedTokens {
        switch issuedAt {
        case .known:
            self
        case .confirmedAbsent, .unknown, .unavailable:
            IssuedTokens(access: access, refresh: refresh, lifetime: lifetime, issuedAt: estimate, arrival: arrival)
        }
    }
}

/// Whether an answer carried a refresh token. Legacy logins ask for one (EI 1.9), but a server may issue none,
/// and an OAuth refresh answer may leave the refresh token unchanged by omitting it.
package enum RefreshTokenGrant: Sendable, Equatable {
    /// The answer carried no refresh token.
    case notIssued
    /// The answer carried this refresh token.
    case issued(RefreshToken)

    /// The grant of an optional wire member.
    package init(_ token: RefreshToken?) {
        self = token.map(RefreshTokenGrant.issued) ?? .notIssued
    }
}

/// When the answer that issued a pair reached this process.
package enum TokenArrival: Sendable, Equatable {
    /// At this reading of the process's continuous clock (`TimeSource.continuousNow`).
    case received(ContinuousClock.Instant)
    /// Not in an answer this process received.
    case elsewhere
}

/// How long an access token lives, as the issuing answer stated it.
package enum TokenLifetime: Sendable, Equatable {
    /// The answer stated no lifetime: the token is refreshed only reactively, at its first rejection.
    case unstated
    /// The answer stated this positive lifetime.
    case limited(Duration)

    /// The lifetime of `expires_in_ms`; a missing, zero or negative value states none.
    package init(milliseconds: Int64?) {
        self = milliseconds.flatMap { $0 > 0 ? TokenLifetime.limited(.milliseconds($0)) : nil } ?? .unstated
    }

    /// The lifetime of OAuth's `expires_in` (seconds); a missing, zero or negative value states none.
    package init(seconds: Int64?) {
        self = seconds.flatMap { $0 > 0 ? TokenLifetime.limited(.seconds($0)) : nil } ?? .unstated
    }
}
