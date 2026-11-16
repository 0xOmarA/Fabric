package import FabricAPI
package import FabricCore
internal import os

/// The one way Fabric ends a session at the server, with the API that issued its tokens (spec: a client uses only
/// the API that obtained its current access token). Two callers: the journal's `serverLogout` step (EI 1.11), sent
/// outside the intent engine because the account store no longer exists (backbone 4.1, EI section 6 issue 2), and
/// sign-in's discard of a session it obtained but does not keep (a re-authentication as another user, a failed
/// continuity check or store write, an OAuth grant of another device; EI 1.9, 1.11).
///
/// A legacy session is ended with `POST /logout` under its own token (`RequestScope.provisional`, so a rejection
/// comes back to the caller and never reaches the credential store of an account that is gone or was never
/// stored). An OAuth session is ended by revoking its tokens at the persisted revocation endpoint (RFC 7009,
/// MSC4254), the access token first and then the refresh token when one was issued, each with the session's
/// client ID, and no `POST /logout`; the first answer that is not a success ends the attempt. A server that
/// declared no revocation endpoint (the spec requires the field, so only a non-conforming server) gets
/// `POST /logout`. A 2xx ends the session. To `POST /logout`, only `401 M_UNKNOWN_TOKEN` without `soft_logout` means
/// the token is unknown, so the device is already gone, which also counts as ended (a repeated logout of a dead token
/// answers it). With `soft_logout: true` the spec says the token is merely invalid (expired, or the server
/// soft-logged-out the device) and the device still exists: the answer is `expired`, and the caller renews the access
/// token with the session's refresh token (`renew`) and sends the logout again. Any other 401 says neither, and is
/// refused like every other definitive 4xx. A revocation endpoint answers 200 for a token it no longer knows (RFC 7009
/// 2.2), so its 401 is `invalid_client`: the token was not revoked, and is refused as well.
///
/// ```swift
/// switch await ServerLogoutRequest(sender: coordinator).end(record, trace: .random()) {
/// case .ended: complete()
/// case .expired: renewThenEndAgain()
/// case .refused(let status): keepTrying(status)
/// case .failed(let failure): retry(after: failure)
/// }
/// ```
package struct ServerLogoutRequest: Sendable {
    /// The request coordinator.
    private let sender: any RequestSender

    /// Requests through `sender`.
    package init(sender: any RequestSender) {
        self.sender = sender
    }

    /// Ends the session of `record` (the journal's `serverLogout` request, at user-initiated priority, waiting for a
    /// network path like every journal step), first removing the device's rollback marker with the session's token
    /// while it still works (`RollbackMarkerRemoval`, best effort), then logs out the identity tokens it lists, best effort: their answers
    /// never change the step's (EI 1.37: "never blocking the wipe"), and a repeat after a retried step meets a dead
    /// token.
    package func end(_ record: PendingLogoutRecord, trace: TraceID) async -> ServerLogoutAnswer {
        let options = SendOptions(priority: .userInitiated, trace: trace)
        await RollbackMarkerRemoval(sender: sender).remove(token: record.session.access, at: record.homeserver, options: options)
        let answer = await end(record.session, at: record.homeserver, options: options)
        for target in record.identity {
            await logout(target, trace: trace)
        }
        return answer
    }

    /// Ends `session` of `homeserver` with the API that issued it, every request sent with `options` (sign-in's
    /// discards fail at once while offline, the journal waits).
    package func end(_ session: EndableSession, at homeserver: HomeserverURL, options: SendOptions) async -> ServerLogoutAnswer {
        switch session {
        case .legacy(let access, _):
            return await logout(access, at: homeserver, options: options)
        case .oauth(let ending):
            guard let endpoint = ending.session.revocationEndpoint else {
                return await logout(ending.access, at: homeserver, options: options)
            }
            let tokens: [OAuthRevocableToken] =
                switch ending.refresh {
                case .issued(let refresh): [.access(ending.access), .refresh(refresh)]
                case .notIssued: [.access(ending.access)]
                }
            for token in tokens {
                let answer = await revoke(token, at: endpoint, clientId: ending.session.clientId, homeserver: homeserver, options: options)
                switch answer {
                case .ended: continue
                case .expired, .refused, .failed: return answer
                }
            }
            return .ended
        }
    }

    /// Renews the access token of a legacy `session` whose logout found it expired: `POST /refresh` with its refresh
    /// token, anonymously, at `homeserver`. The renewed session carries the new access token and the new refresh token
    /// (the old one when the answer named none, as the spec allows). A session without a refresh token, or an OAuth
    /// one (renewed only at its token endpoint, which the journal does not hold), cannot be renewed.
    package func renew(_ session: EndableSession, at homeserver: HomeserverURL, options: SendOptions) async -> SessionRenewal {
        guard case .legacy(_, .issued(let refresh)) = session else {
            return .impossible
        }
        do throws(NetworkFailure) {
            let received = try await sender.send(Refresh(request: RefreshRequest(refreshToken: refresh)), scope: .anonymous(homeserver), options: options)
            let answer = received.value
            return .renewed(.legacy(answer.accessToken, refresh: .issued(answer.refreshToken ?? refresh)))
        } catch {
            switch error {
            case .rejected(_, let status):
                return .refused(status: status)
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
                .protocolViolation, .cancelled, .localFault:
                return .failed(error)
            }
        }
    }

    /// `POST /_matrix/identity/v2/account/logout` with the identity token of `target`; a failure is logged only.
    private func logout(_ target: IdentityLogoutTarget, trace: TraceID) async {
        let scope = IdentityServerScope(requester: .logoutJournal, server: target.server, credential: .token(target.token))
        do throws(NetworkFailure) {
            _ = try await sender.send(IdentityLogout(), scope: .identityServer(scope), options: SendOptions(priority: .userInitiated, trace: trace))
        } catch {
            Log.identity.notice("logout: identity token not logged out: \(cases: error)")
        }
    }

    /// `POST /logout` with `token`.
    private func logout(_ token: AccessToken, at homeserver: HomeserverURL, options: SendOptions) async -> ServerLogoutAnswer {
        do throws(NetworkFailure) {
            _ = try await sender.send(
                Logout(), scope: .provisional(ProvisionalCredential(homeserver: homeserver, token: token)), options: options)
            return .ended
        } catch {
            return Self.answer(after: error)
        }
    }

    /// RFC 7009 revocation of `token`, anonymous: the client ID and the token itself authenticate the request.
    private func revoke(
        _ token: OAuthRevocableToken, at endpoint: EndpointURL, clientId: String, homeserver: HomeserverURL, options: SendOptions
    ) async -> ServerLogoutAnswer {
        do throws(NetworkFailure) {
            _ = try await sender.send(
                OAuthRevoke(endpoint: endpoint, request: OAuthRevocationRequest(clientId: clientId, token: token)),
                scope: .anonymous(homeserver), options: options)
            return .ended
        } catch {
            return Self.revocationAnswer(after: error)
        }
    }

    /// What a failed `POST /logout` means for the step: an unknown token (`M_UNKNOWN_TOKEN` without `soft_logout`) is
    /// an ended session, a token that is merely invalid (`soft_logout: true`) is `expired`, another definitive 4xx is
    /// a refusal, everything else is retried.
    private static func answer(after failure: NetworkFailure) -> ServerLogoutAnswer {
        switch failure {
        case .rejected(.unknownToken(.hard), status: 401), .authentication(.tokenRejected(_, .hard)):
            .ended
        case .rejected(.unknownToken(.soft), status: 401), .authentication(.tokenRejected(_, .soft)):
            .expired
        case .rejected(_, let status):
            .refused(status: status)
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
            .protocolViolation, .cancelled, .localFault:
            .failed(failure)
        }
    }

    /// What a failed revocation means for the step: every definitive 4xx, 401 (`invalid_client`) included, is a
    /// refusal, since a revocation endpoint answers 200 for a token that is already dead; everything else is
    /// retried.
    private static func revocationAnswer(after failure: NetworkFailure) -> ServerLogoutAnswer {
        switch failure {
        case .rejected(_, let status):
            .refused(status: status)
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired,
            .protocolViolation, .cancelled, .localFault:
            .failed(failure)
        }
    }
}

/// What one server logout attempt achieved.
package enum ServerLogoutAnswer: Sendable, Equatable {
    /// The server ended the session, or answered that its token is unknown (the device is gone).
    case ended
    /// The server answered that the access token is no longer valid but the device still exists (`soft_logout`): the
    /// token expired, or the server soft-logged-out the session. Only a renewed token can end it.
    case expired
    /// The server refused definitively with this status; nothing a retry can change.
    case refused(status: Int)
    /// The attempt failed; the journal applies the central retry policy.
    case failed(NetworkFailure)
}

/// What renewing an expired session's access token achieved.
package enum SessionRenewal: Sendable, Equatable {
    /// The server issued new tokens: the session with them.
    case renewed(EndableSession)
    /// The session holds nothing to renew with: no refresh token, or an OAuth session.
    case impossible
    /// The server refused the refresh token definitively with this status.
    case refused(status: Int)
    /// The attempt failed; the journal applies the central retry policy.
    case failed(NetworkFailure)
}
