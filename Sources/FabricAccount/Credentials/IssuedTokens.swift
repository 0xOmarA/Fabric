package import FabricAPI
package import FabricCore

/// A token pair as one server answer issued it: a login, a registration, an OAuth code or device exchange, a
/// re-authentication or a refresh (EI 1.9, 1.10).
///
/// The answer's `Date` header travels with the tokens, because the refresh schedule is computed on the
/// homeserver's clock (backbone 3.7): `issuedAt` is that header, or, when the answer carried none, the account's
/// estimate of the homeserver clock, which is the Mac's clock standing in while no answer ever carried a readable one
/// (`ServerClockEstimate`), so the token counts as issued when its answer arrived.
///
/// ```swift
/// let tokens = IssuedTokens(login: response.value, issuedAt: response.serverDate)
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

    /// A pair of the given parts.
    package init(access: AccessToken, refresh: RefreshTokenGrant, lifetime: TokenLifetime, issuedAt: Knowledge<ServerInstant>) {
        self.access = access
        self.refresh = refresh
        self.lifetime = lifetime
        self.issuedAt = issuedAt
    }

    /// The pair of a legacy `POST /login` answer.
    package init(login response: LoginResponse, issuedAt: Knowledge<ServerInstant>) {
        self.init(
            access: response.accessToken, refresh: RefreshTokenGrant(response.refreshToken),
            lifetime: TokenLifetime(milliseconds: response.expiresInMs), issuedAt: issuedAt)
    }

    /// The pair of a legacy `POST /refresh` answer.
    package init(refresh response: RefreshResponse, issuedAt: Knowledge<ServerInstant>) {
        self.init(
            access: response.accessToken, refresh: RefreshTokenGrant(response.refreshToken),
            lifetime: TokenLifetime(milliseconds: response.expiresInMs), issuedAt: issuedAt)
    }

    /// The pair of an OAuth token endpoint answer.
    package init(oauth response: OAuthTokenResponse, issuedAt: Knowledge<ServerInstant>) {
        self.init(
            access: response.accessToken, refresh: RefreshTokenGrant(response.refreshToken),
            lifetime: TokenLifetime(seconds: response.expiresIn), issuedAt: issuedAt)
    }

    /// The same pair issued at `clock`, the account's clock read once the answer's `Date` was taken into it, or at the
    /// answer's own `Date` while that clock tells no time (EI 1.10 step 3). The account's clock never goes back
    /// (`ServerClockEstimate`), so after a server's clock was set back it runs ahead of the `Date` the answer carried; a
    /// pair scheduled on that `Date` would read as due, or expired, the moment it was stored, and be refreshed again at
    /// once, again and again. Scheduled on the clock that judges it, a refreshed pair is due half its lifetime after its
    /// answer arrived, whatever the server's clock did.
    package func issued(onAccountClock clock: Knowledge<ServerInstant>) -> IssuedTokens {
        switch clock {
        case .known:
            IssuedTokens(access: access, refresh: refresh, lifetime: lifetime, issuedAt: clock)
        case .confirmedAbsent, .unknown, .unavailable:
            self
        }
    }

    /// The same pair with `issuedAt` replaced by `estimate` when the answer carried no `Date` header, so the
    /// schedule falls back to the newest homeserver time this process has seen (EI 1.10 step 3).
    package func issued(orEstimated estimate: Knowledge<ServerInstant>) -> IssuedTokens {
        switch issuedAt {
        case .known:
            self
        case .confirmedAbsent, .unknown, .unavailable:
            IssuedTokens(access: access, refresh: refresh, lifetime: lifetime, issuedAt: estimate)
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
