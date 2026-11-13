import FabricAPI
import FabricCore
internal import os

/// Credentials at the edge (ES 1.3.7, 1.4.4): which token a request carries, and what a rejected token
/// leads to. The coordinator never refreshes and never deletes; it asks EI's `CredentialSource` and acts on
/// the answer.
extension RequestCoordinator {
    /// Where a request in `scope` goes: the homeserver, or an identity server, whose requests go to their absolute
    /// address and whose answers never count for any homeserver's connectivity (ES 1.2.8). While the registry cannot be
    /// read, an account's request waits out a backoff on the coordinator's clock and looks again, as a request waits for
    /// an unavailable token: only an account the registry says is not there fails as not signed in.
    func origin(of scope: RequestScope) async throws(NetworkFailure) -> RequestOrigin {
        switch scope {
        case .anonymous(let homeserver):
            return .homeserver(homeserver)
        case .provisional(let credential):
            return .homeserver(credential.homeserver)
        case .identityServer:
            return .identityServer
        case .account(let account):
            var attempt = RetryAttempt.first
            while true {
                switch await configuration.accounts.homeserver(of: account) {
                case .found(let homeserver):
                    return .homeserver(homeserver)
                case .notRegistered:
                    throw .authentication(.notSignedIn)
                case .unreadable:
                    Log.network.error("the registry could not be read for a request's homeserver; the request waits and looks again")
                    do {
                        try await clock.sleep(for: RetryPolicy.backoff(profile: .mustSucceed, attempt: attempt, jitter: configuration.jitter.next()))
                    } catch {
                        throw .cancelled
                    }
                    attempt = attempt.next
                }
            }
        }
    }

    /// The credential `request` carries now. A required token that is unavailable (Keychain locked, sealing
    /// key unreadable) makes the request wait for the next credential change, never fail into a sign-in
    /// prompt (C56, C99); an account that cannot sign requests fails with `.authentication(.notSignedIn)`.
    /// A provisional token is attached as given and reported as no generation, so its rejection classifies as
    /// `rejected` for the caller and never starts a credential recovery (backbone 10.5 change record of W4.3).
    /// A guest token follows `GuestAdmission` (ES 1.3.7), read from the same credential read: a listed operation carries
    /// it, an operation that needs no token goes without `Authorization`, and any other fails here, before any exchange,
    /// with `rejected(M_GUEST_ACCESS_FORBIDDEN)` and a `fault` record.
    func authorization(for request: PreparedRequest) async throws(NetworkFailure) -> GrantedAuthorization {
        let account: AccountKey
        switch request.scope {
        case .anonymous:
            return GrantedAuthorization(header: .none, used: .none)
        case .provisional(let credential):
            switch request.auth {
            case .none: return GrantedAuthorization(header: .none, used: .none)
            case .optionalToken, .accessToken: return GrantedAuthorization(header: .bearer(credential.token), used: .none)
            case .identityToken: throw .localFault(.misroutedRequest)
            }
        case .identityServer(let identity):
            return try Self.identityAuthorization(for: request, credential: identity.credential)
        case .account(let key):
            account = key
        }
        switch request.auth {
        case .none:
            return GrantedAuthorization(header: .none, used: .none)
        case .identityToken:
            throw .localFault(.misroutedRequest)
        case .optionalToken:
            switch await configuration.credentials.current(for: account) {
            case .token(let token, let generation, .member):
                return GrantedAuthorization(header: .bearer(token), used: .token(generation))
            case .token(let token, let generation, .guest):
                switch request.guestAdmission {
                case .listed: return GrantedAuthorization(header: .bearer(token), used: .token(generation))
                case .anonymous: return GrantedAuthorization(header: .none, used: .none)
                case .refused: throw refusedForGuest(request)
                }
            case .unavailable, .notSignedIn:
                return GrantedAuthorization(header: .none, used: .none)
            }
        case .accessToken:
            return try await requiredToken(of: account, for: request)
        }
    }

    /// The identity server's own token for a request that needs it, nothing for one that does not (ES 1.2.8): the
    /// homeserver's credentials are never read in an identity scope, and a homeserver requirement there is misrouted.
    private static func identityAuthorization(for request: PreparedRequest, credential: IdentityCredential) throws(NetworkFailure)
        -> GrantedAuthorization
    {
        switch (request.auth, credential) {
        case (.none, _):
            return GrantedAuthorization(header: .none, used: .none)
        case (.identityToken, .token(let token)):
            return GrantedAuthorization(header: .identityBearer(token), used: .none)
        case (.identityToken, .anonymous):
            throw .localFault(.missingIdentityToken)
        case (.optionalToken, _), (.accessToken, _):
            throw .localFault(.misroutedRequest)
        }
    }

    /// The answer a server that enforces the module gives, so every caller already handles it; logged at `fault` and
    /// counted in `guestRefusals` by operation, because a guest profile that reaches it is a defect (PN 1.3.7).
    private func refusedForGuest(_ request: PreparedRequest) -> NetworkFailure {
        Log.network.fault("guest token: \(request.operation.rawValue, privacy: .public) is not on guest_access.md's list; refused before sending")
        guestRefusals.started { request.operation.rawValue }
        return .rejected(.guestAccessForbidden, status: 403)
    }

    /// The account's token, waiting through unavailability.
    ///
    /// The change stream is subscribed once, before the first read, and every read is followed by a wait for
    /// the stream's next element: a change between a read and its wait is never lost, and each element costs
    /// at most one read. A source that replays the generation it last saw, or repeats an unchanged one, can
    /// therefore never make the wait spin while the Keychain stays locked (ES 1.3.9); the request goes out
    /// on the first element after which the token reads, including the same-generation signal of an unlock.
    private func requiredToken(of account: AccountKey, for request: PreparedRequest) async throws(NetworkFailure)
        -> GrantedAuthorization
    {
        var changes = configuration.credentials.generationChanges(account).makeAsyncIterator()
        while true {
            switch await configuration.credentials.current(for: account) {
            case .token(let token, let generation, .member):
                return GrantedAuthorization(header: .bearer(token), used: .token(generation))
            case .token(let token, let generation, .guest):
                switch request.guestAdmission {
                case .listed: return GrantedAuthorization(header: .bearer(token), used: .token(generation))
                case .anonymous: return GrantedAuthorization(header: .none, used: .none)
                case .refused: throw refusedForGuest(request)
                }
            case .notSignedIn:
                throw .authentication(.notSignedIn)
            case .unavailable:
                guard await changes.next() != nil else {
                    throw .cancelled
                }
            }
        }
    }

    /// What follows a rejected token of `generation` (ES 1.3.7): resend once with a newer generation, wait for
    /// the owner's refresh and resend, return the refresh's transient failure, or end with the session.
    func recover(
        from rejection: TokenRejection, after state: CredentialAttempt
    ) async throws(NetworkFailure) -> CredentialAttempt {
        let changes = configuration.credentials.generationChanges(rejection.account)
        let rejected = NetworkFailure.authentication(
            .tokenRejected(generation: rejection.generation, softLogout: rejection.softLogout))
        switch await configuration.credentials.tokenRejected(rejection) {
        case .retry:
            switch state {
            case .first: return .resentWithNewerToken
            case .resentWithNewerToken: throw rejected
            }
        case .waitForOwner:
            try await nextChange(of: changes, above: rejection.generation)
            return state
        case .retryLater(let failure):
            throw failure
        case .softLoggedOut, .deviceRevoked:
            throw .authentication(.notSignedIn)
        }
    }

    /// Waits until `account`'s credential generation is above `generation`.
    func waitForGeneration(above generation: CredentialGeneration, of account: AccountKey) async throws(NetworkFailure) {
        try await nextChange(of: configuration.credentials.generationChanges(account), above: generation)
    }

    /// Waits until `changes` delivers a generation above `generation`; replayed or unchanged generations are
    /// skipped. `.cancelled` when the caller is cancelled or the source ends the stream. Each wait for the next element
    /// is a tracked wait (backbone 3.7).
    private func nextChange(
        of changes: TrackedStream<CredentialGeneration>, above generation: CredentialGeneration
    ) async throws(NetworkFailure) {
        for await changed in changes where changed > generation {
            return
        }
        throw .cancelled
    }
}

/// Where a request goes (`RequestCoordinator.origin(of:)`).
enum RequestOrigin: Sendable {
    /// The scope's homeserver: path targets are appended to its base URL and its answers feed its connectivity.
    case homeserver(HomeserverURL)
    /// An identity server, whose requests carry their absolute address (ES 1.2.8).
    case identityServer
}

/// The credential a request carries and what the classifier must know about it.
struct GrantedAuthorization: Sendable {
    /// The header the transport sets.
    let header: RequestAuthorization
    /// The generation sent, for token rejections.
    let used: AuthorizationUsed
}

/// How many times a request was resent after a token rejection.
enum CredentialAttempt: Sendable, Equatable {
    /// Not yet.
    case first
    /// Once, with the newer generation the credential layer named; a second rejection is returned.
    case resentWithNewerToken
}
