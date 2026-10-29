package import FabricAPI
package import FabricCore
internal import os

/// The one request of the journal's `serverLogout` step (EI 1.11), sent outside the intent engine because the
/// account store no longer exists (backbone 4.1, EI section 6 issue 2).
///
/// A legacy session is ended with `POST /logout` under its own token (`RequestScope.provisional`, so a rejection
/// comes back to the journal and never reaches the credential store of an account that is gone). An OAuth
/// session is ended by revoking its tokens at the persisted revocation endpoint (RFC 7009, MSC4254), the access
/// token first and then the refresh token; a server that declared no revocation endpoint gets `POST /logout`.
/// A 2xx ends the session; a 401 means the token is already dead, which also completes the step (a repeated
/// logout of a dead token returns 401).
///
/// ```swift
/// switch await ServerLogoutRequest(sender: coordinator).end(record, trace: .random()) {
/// case .ended: complete()
/// case .refused(let status): completeWithoutServerLogout(status)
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

    /// Ends the session of `record`, then logs out the identity tokens it lists, best effort: their answers never
    /// change the step's (EI 1.37: "never blocking the wipe"), and a repeat after a retried step meets a dead token.
    package func end(_ record: PendingLogoutRecord, trace: TraceID) async -> ServerLogoutAnswer {
        let answer = await endSession(record, trace: trace)
        for target in record.identity {
            await logout(target, trace: trace)
        }
        return answer
    }

    /// Ends the homeserver session of `record`.
    private func endSession(_ record: PendingLogoutRecord, trace: TraceID) async -> ServerLogoutAnswer {
        switch record.session {
        case .legacy(let access):
            return await logout(access, at: record.homeserver, trace: trace)
        case .oauth(let ending):
            guard let endpoint = ending.session.revocationEndpoint else {
                return await logout(ending.access, at: record.homeserver, trace: trace)
            }
            let tokens: [OAuthRevocableToken] =
                switch ending.refresh {
                case .issued(let refresh): [.access(ending.access), .refresh(refresh)]
                case .notIssued: [.access(ending.access)]
                }
            for token in tokens {
                let answer = await revoke(token, at: endpoint, clientId: ending.session.clientId, homeserver: record.homeserver, trace: trace)
                switch answer {
                case .ended: continue
                case .refused, .failed: return answer
                }
            }
            return .ended
        }
    }

    /// `POST /_matrix/identity/v2/account/logout` with the identity token of `target`; a failure is logged only.
    private func logout(_ target: IdentityLogoutTarget, trace: TraceID) async {
        let scope = IdentityServerScope(requester: .logoutJournal, server: target.server, credential: .token(target.token))
        do throws(NetworkFailure) {
            _ = try await sender.send(IdentityLogout(), scope: .identityServer(scope), options: SendOptions(priority: .userInitiated, trace: trace))
        } catch {
            Log.identity.notice("logout: identity token not logged out: \(String(describing: error), privacy: .public)")
        }
    }

    /// `POST /logout` with `token`.
    private func logout(_ token: AccessToken, at homeserver: HomeserverURL, trace: TraceID) async -> ServerLogoutAnswer {
        do throws(NetworkFailure) {
            _ = try await sender.send(
                Logout(), scope: .provisional(ProvisionalCredential(homeserver: homeserver, token: token)),
                options: SendOptions(priority: .userInitiated, trace: trace))
            return .ended
        } catch {
            return Self.answer(after: error)
        }
    }

    /// RFC 7009 revocation of `token`.
    private func revoke(
        _ token: OAuthRevocableToken, at endpoint: EndpointURL, clientId: String, homeserver: HomeserverURL, trace: TraceID
    ) async -> ServerLogoutAnswer {
        do throws(NetworkFailure) {
            _ = try await sender.send(
                OAuthRevoke(endpoint: endpoint, request: OAuthRevocationRequest(clientId: clientId, token: token)),
                scope: .anonymous(homeserver), options: SendOptions(priority: .userInitiated, trace: trace))
            return .ended
        } catch {
            return Self.answer(after: error)
        }
    }

    /// What a failed request means for the step: a dead token is an ended session, another definitive 4xx is a
    /// refusal, everything else is retried.
    private static func answer(after failure: NetworkFailure) -> ServerLogoutAnswer {
        switch failure {
        case .rejected(_, status: 401), .authentication(.tokenRejected), .authentication(.notSignedIn):
            .ended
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
    /// The server ended the session, or its token was already dead.
    case ended
    /// The server refused definitively with this status; nothing a retry can change.
    case refused(status: Int)
    /// The attempt failed; the journal applies the central retry policy.
    case failed(NetworkFailure)
}
