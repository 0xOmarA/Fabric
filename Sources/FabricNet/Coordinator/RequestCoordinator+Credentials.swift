import FabricAPI
import FabricCore

/// Credentials at the edge (ES 1.3.7, 1.4.4): which token a request carries, and what a rejected token
/// leads to. The coordinator never refreshes and never deletes; it asks EI's `CredentialSource` and acts on
/// the answer.
extension RequestCoordinator {
    /// The homeserver a request goes to.
    func homeserver(of scope: RequestScope) async throws(NetworkFailure) -> HomeserverURL {
        switch scope {
        case .anonymous(let homeserver):
            return homeserver
        case .provisional(let credential):
            return credential.homeserver
        case .account(let account):
            switch await configuration.accounts.homeserver(of: account) {
            case .found(let homeserver): return homeserver
            case .notRegistered: throw .authentication(.notSignedIn)
            }
        }
    }

    /// The credential `request` carries now. A required token that is unavailable (Keychain locked, sealing
    /// key unreadable) makes the request wait for the next credential change, never fail into a sign-in
    /// prompt (C56, C99); an account that cannot sign requests fails with `.authentication(.notSignedIn)`.
    /// A provisional token is attached as given and reported as no generation, so its rejection classifies as
    /// `rejected` for the caller and never starts a credential recovery (backbone 10.5 change record of W4.3).
    func authorization(for request: PreparedRequest) async throws(NetworkFailure) -> GrantedAuthorization {
        let account: AccountKey
        switch request.scope {
        case .anonymous:
            return GrantedAuthorization(header: .none, used: .none)
        case .provisional(let credential):
            switch request.auth {
            case .none: return GrantedAuthorization(header: .none, used: .none)
            case .optionalToken, .accessToken: return GrantedAuthorization(header: .bearer(credential.token), used: .none)
            }
        case .account(let key):
            account = key
        }
        switch request.auth {
        case .none:
            return GrantedAuthorization(header: .none, used: .none)
        case .optionalToken:
            switch await configuration.credentials.current(for: account) {
            case .token(let token, let generation):
                return GrantedAuthorization(header: .bearer(token), used: .token(generation))
            case .unavailable, .notSignedIn:
                return GrantedAuthorization(header: .none, used: .none)
            }
        case .accessToken:
            return try await requiredToken(of: account)
        }
    }

    /// The account's token, waiting through unavailability.
    ///
    /// The change stream is subscribed once, before the first read, and every read is followed by a wait for
    /// the stream's next element: a change between a read and its wait is never lost, and each element costs
    /// at most one read. A source that replays the generation it last saw, or repeats an unchanged one, can
    /// therefore never make the wait spin while the Keychain stays locked (ES 1.3.9); the request goes out
    /// on the first element after which the token reads, including the same-generation signal of an unlock.
    private func requiredToken(of account: AccountKey) async throws(NetworkFailure) -> GrantedAuthorization {
        var changes = configuration.credentials.generationChanges(account).makeAsyncIterator()
        while true {
            switch await configuration.credentials.current(for: account) {
            case .token(let token, let generation):
                return GrantedAuthorization(header: .bearer(token), used: .token(generation))
            case .notSignedIn:
                throw .authentication(.notSignedIn)
            case .unavailable:
                guard await changes.next(isolation: self) != nil else {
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
    /// skipped. `.cancelled` when the caller is cancelled or the source ends the stream.
    private func nextChange(
        of changes: AsyncStream<CredentialGeneration>, above generation: CredentialGeneration
    ) async throws(NetworkFailure) {
        for await changed in changes where changed > generation {
            return
        }
        throw .cancelled
    }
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
