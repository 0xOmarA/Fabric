package import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricJSON
internal import FabricStore
package import FabricSync
internal import FabricWork
internal import os

/// The account's identity server session in its owner (EI 1.37; identity-service-api.md "Authentication", "Terms of
/// service"; client-server-api "Identity server account data"; owner decision 8).
///
/// - Selection: every call reads `IdentityServerSelection` from the store first and sends nothing while it is not
///   known, unanswered, disabled or misconfigured.
/// - Token: on first need it asks the homeserver for an OpenID token (`POST /user/{userId}/openid/request_token`) and
///   exchanges exactly that body at `POST /_matrix/identity/v2/account/register`; the token is stored sealed in
///   `identity_session` and sent only as `Authorization: Bearer` to that server. A stored token is checked once per
///   session with `GET /account`; a rejected one is replaced by one new registration.
/// - Terms: a 403 `M_TERMS_NOT_SIGNED` reads `GET /terms`, subtracts `m.accepted_terms`, asks the user for what is
///   missing when the call allows it, posts the accepted URLs, appends them to `m.accepted_terms` through a shared
///   document edit, and sends the request once more.
/// - Changes: a token held for a server the account no longer uses (another chosen, or none) is logged out
///   (`POST /account/logout`, best effort) and forgotten before the next identity request.
///
/// Registration is issued on demand outside the intent engine, as the OpenID token it spends is: repeating it only
/// mints another token, which replaces the stored one, so a lost answer costs nothing a retry does not repair.
///
/// ```swift
/// let credentials = try await session.credentials(interaction: .none, trace: trace)
/// ```
package actor IdentitySession: IdentityAccess {
    /// The account.
    private let account: AccountKey
    /// The account's user, whose OpenID token registers.
    private let user: UserId
    /// The account's request sender.
    private let sender: any RequestSender
    /// Where the session's state is read and written.
    private let storage: IdentitySessionStorage
    /// The user's preferred languages, most preferred first, for the terms' translations.
    private let languages: [String]
    /// The servers whose stored token answered `GET /account` in this session (or that this session registered at).
    private var confirmed: Set<IdentityServerURL> = []
    /// The terms each server offered when `termsState` last read them in this session.
    private var offeredTerms: [IdentityServerURL: IdentityGetTermsResponse] = [:]

    /// A session of `account` (user `user`) over `sender` and `storage`, showing terms in `languages`.
    package init(account: AccountKey, user: UserId, sender: any RequestSender, storage: IdentitySessionStorage, languages: [String]) {
        self.account = account
        self.user = user
        self.sender = sender
        self.storage = storage
        self.languages = languages
    }

    // MARK: IdentityAccess

    /// The selected server and its token, registering when none is held.
    package func credentials(interaction: IdentityInteraction, trace: TraceID) async throws(IdentityAccessFailure) -> IdentityServerCredentials {
        let server = try await selectedServer(trace: trace)
        return IdentityServerCredentials(server: server, token: try await usableToken(at: server, registering: Registration(interaction), trace: trace))
    }

    /// Sends `endpoint` with the session's token: a rejected token is replaced once, missing terms are handled as
    /// `interaction` allows (at most twice, since a server may add a policy between two rounds), and the request is
    /// sent once more after each; a passive call does neither and ends with the failure instead.
    package func send<E: IdentityServiceEndpoint>(_ endpoint: E, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityAccessFailure) -> E.Response
    {
        let server = try await selectedServer(trace: trace)
        return try await send(endpoint, to: server, interaction: interaction, trace: trace)
    }

    // MARK: Selection and the identity question

    /// The selection the store holds now; never a request.
    package func selection() async throws(IdentityAccessFailure) -> IdentityServerSelection {
        try await storage.selection()
    }

    /// The identity question's state (owner decision 8): what the user chose, or, while they have not, the server the
    /// homeserver's `.well-known` recommends, read without the account's token.
    package func question(trace: TraceID) async throws(IdentityAccessFailure) -> IdentityServerQuestion {
        switch try await storage.selection() {
        case .notYetKnown: return .notYetKnown
        case .unanswered: return .ask(recommended: await recommendation(trace: trace))
        case .server(let server): return .answered(.server(server))
        case .disabled: return .answered(.disabled)
        case .misconfigured: return .answered(.misconfigured)
        }
    }

    /// Records the user's answer in `m.identity_server` (the spec's "MUST update the value of `m.identity_server`"), so
    /// the user's other clients follow it; a token held for another server is logged out at the next identity request.
    package func answer(_ answer: IdentityServerAnswer, trace: TraceID) async throws(IdentityAccessFailure) {
        let patch: IdentityServerPatch =
            switch answer {
            case .use(let server): .use(server)
            case .dontUse: .disable
            }
        try await storage.edit(.identityServer(patch), trace: trace)
    }

    /// Checks a server the user typed (the question's Choose Another… and Settings' Other…), in the order the design
    /// fixes: an `https` URL, the status check `GET /_matrix/identity/v2`, a registration with an OpenID token (whose
    /// token is kept), then `/hash_details` with that token, which must offer an algorithm Fabric supports. A server
    /// that answers `/hash_details` with `M_TERMS_NOT_SIGNED` has its missing terms put to the user as `interaction`
    /// allows (identity-service-api.md "Terms of service"), and `/hash_details` is asked once more after they accepted.
    /// Each step's failure is its own case; nothing is written to `m.identity_server`.
    package func check(_ text: String, interaction: IdentityInteraction = .none, trace: TraceID) async -> IdentityServerCheck {
        let server: IdentityServerURL
        do {
            server = try IdentityServerURL(validating: text)
        } catch {
            return .refused(.address(error))
        }
        let anonymous = scope(at: server, credential: .anonymous)
        do {
            _ = try await sender.send(IdentityPingV2(), scope: anonymous, options: Self.options(trace))
        } catch {
            return .refused(.statusCheck(error))
        }
        let token: IdentityAccessToken
        do {
            token = try await register(at: server, trace: trace)
        } catch {
            return .refused(.registration(error))
        }
        let details: IdentityGetHashDetailsResponse
        do throws(CheckStepFailure) {
            details = try await hashDetails(at: server, token: token, interaction: interaction, trace: trace)
        } catch {
            switch error {
            case .terms(let failure): return .refused(.terms(failure))
            case .request(let failure): return .refused(.hashDetails(failure))
            }
        }
        switch IdentityLookupAlgorithm.choice(offered: details.algorithms) {
        case .hashed: return .usable(server, lookups: .hashed)
        case .unhashedOnly: return .usable(server, lookups: .unhashedOnly)
        case .unsupported: return .refused(.noSupportedAlgorithm(details.algorithms))
        }
    }

    /// `/hash_details` at `server` with `token`, after the terms step when the server asks for it first.
    private func hashDetails(at server: IdentityServerURL, token: IdentityAccessToken, interaction: IdentityInteraction, trace: TraceID)
        async throws(CheckStepFailure) -> IdentityGetHashDetailsResponse
    {
        let scope = scope(at: server, credential: .token(token))
        do {
            return try await sender.send(IdentityGetHashDetails(), scope: scope, options: Self.options(trace)).value
        } catch .rejected(.termsNotSigned, status: 403) {
            do {
                try await acceptTerms(at: server, token: token, interaction: interaction, trace: trace)
            } catch {
                throw .terms(error)
            }
        } catch {
            throw .request(error)
        }
        do {
            return try await sender.send(IdentityGetHashDetails(), scope: scope, options: Self.options(trace)).value
        } catch {
            throw .request(error)
        }
    }

    // MARK: Terms

    /// Whether the account's identity server's terms are all accepted (identity-service-api.md "Terms of service"):
    /// its `GET /terms`, which needs no token, compared with `m.accepted_terms`. The server's terms are read once per
    /// session (a server that adds a policy later answers `M_TERMS_NOT_SIGNED`, which the terms step handles). Never
    /// registers, never asks the user and sends nothing at all while no server is chosen.
    package func termsState(trace: TraceID) async -> IdentityTermsState {
        guard case .server(let server)? = try? await storage.selection() else {
            return .noServer
        }
        let offered: IdentityGetTermsResponse
        if let known = offeredTerms[server] {
            offered = known
        } else {
            do {
                offered = try await sender.send(IdentityGetTerms(), scope: scope(at: server, credential: .anonymous), options: Self.options(trace)).value
            } catch {
                return .unknown
            }
            offeredTerms[server] = offered
        }
        guard let accepted = try? await storage.acceptedTerms() else {
            return .unknown
        }
        let missing = IdentityTerms(offered, languages: languages).missing(accepted: accepted)
        return missing.isEmpty ? .accepted : .missing(IdentityTermsRequest(server: server, policies: missing))
    }

    /// Puts the account's identity server's missing terms to the user as `interaction` allows, then posts what they
    /// accepted to the server and appends it to `m.accepted_terms`.
    package func acceptTerms(interaction: IdentityInteraction, trace: TraceID) async throws(IdentityAccessFailure) {
        let server = try await selectedServer(trace: trace)
        let token = try await usableToken(at: server, registering: Registration(interaction), trace: trace)
        try await acceptTerms(at: server, token: token, interaction: interaction, trace: trace)
    }

    // MARK: Lookups

    /// Whether the user agreed to clear-text lookups at `server`.
    package func unhashedConsent(at server: IdentityServerURL) async throws(IdentityAccessFailure) -> UnhashedLookupConsent {
        try await storage.unhashedConsent(at: server)
    }

    /// Records that the user agreed to clear-text lookups at `server` (the shared "Send Addresses Without Hashing?"
    /// sheet's Continue).
    package func recordUnhashedConsent(at server: IdentityServerURL) async throws(IdentityAccessFailure) {
        try await storage.recordUnhashedConsent(at: server)
    }

    // MARK: Internals

    /// The selected server, after the tokens of every other server were logged out and forgotten; the selection's
    /// refusal otherwise (after logging out every token when the user chose none).
    private func selectedServer(trace: TraceID) async throws(IdentityAccessFailure) -> IdentityServerURL {
        switch try await storage.selection() {
        case .notYetKnown:
            throw .notYetKnown
        case .unanswered:
            throw .unanswered
        case .disabled:
            await retireTokens(keeping: nil, trace: trace)
            throw .disabled
        case .misconfigured:
            throw .misconfigured
        case .server(let server):
            await retireTokens(keeping: server, trace: trace)
            return server
        }
    }

    /// Sends `endpoint` to `server`.
    private func send<E: IdentityServiceEndpoint>(_ endpoint: E, to server: IdentityServerURL, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityAccessFailure) -> E.Response
    {
        let registration = Registration(interaction)
        var token = try await usableToken(at: server, registering: registration, trace: trace)
        var replaced = false
        var termsRounds = 0
        while true {
            do {
                return try await sender.send(endpoint, scope: scope(at: server, credential: .token(token)), options: Self.options(trace)).value
            } catch .authentication(.identityTokenRejected) where !replaced {
                guard case .allowed = registration else {
                    throw .notRegistered
                }
                replaced = true
                token = try await registered(at: server, trace: trace)
            } catch .rejected(.termsNotSigned, status: 403) where termsRounds < Self.termsRounds {
                termsRounds += 1
                try await acceptTerms(at: server, token: token, interaction: interaction, trace: trace)
            } catch {
                throw .network(error)
            }
        }
    }

    /// A token `server` accepts: the stored one once `GET /account` confirmed it in this session, else a new
    /// registration when `registering` allows one, else `.notRegistered`.
    private func usableToken(at server: IdentityServerURL, registering: Registration, trace: TraceID) async throws(IdentityAccessFailure)
        -> IdentityAccessToken
    {
        switch (try await storage.token(at: server), registering) {
        case (.none, .heldOnly):
            throw .notRegistered
        case (.none, .allowed):
            return try await registered(at: server, trace: trace)
        case (.token(let token), _) where confirmed.contains(server):
            return token
        case (.token(let token), _):
            do {
                _ = try await sender.send(IdentityGetAccount(), scope: scope(at: server, credential: .token(token)), options: Self.options(trace))
                confirmed.insert(server)
                return token
            } catch .authentication(.identityTokenRejected) {
                guard case .allowed = registering else {
                    throw .notRegistered
                }
                return try await registered(at: server, trace: trace)
            } catch .rejected(.termsNotSigned, status: 403) {
                confirmed.insert(server)
                return token
            } catch {
                throw .network(error)
            }
        }
    }

    /// A new registration at `server`, stored.
    private func registered(at server: IdentityServerURL, trace: TraceID) async throws(IdentityAccessFailure) -> IdentityAccessToken {
        do {
            return try await register(at: server, trace: trace)
        } catch {
            throw .network(error)
        }
    }

    /// Exchanges a fresh OpenID token of the user for an identity token at `server` and stores it.
    private func register(at server: IdentityServerURL, trace: TraceID) async throws(NetworkFailure) -> IdentityAccessToken {
        let openId = try await sender.send(RequestOpenIdToken(userId: user, content: JSONObject()), scope: .account(account), options: Self.options(trace))
            .value
        let token = try await sender.send(
            IdentityRegisterAccount(request: openId), scope: scope(at: server, credential: .anonymous), options: Self.options(trace)
        ).value.token
        do {
            try await storage.store(token, at: server)
        } catch {
            Log.identity.error("identity token not stored: \(String(describing: error), privacy: .public)")
            throw .localFault(.unclassifiedTransportOutcome)
        }
        confirmed.insert(server)
        return token
    }

    /// The terms step: the policies `server` offers minus `m.accepted_terms`, put to the user when `interaction`
    /// allows; the accepted URLs posted with `token` and appended to `m.accepted_terms`. When nothing is missing (the
    /// user accepted elsewhere and this server does not know yet) the accepted URLs are posted without asking.
    private func acceptTerms(at server: IdentityServerURL, token: IdentityAccessToken, interaction: IdentityInteraction, trace: TraceID)
        async throws(IdentityAccessFailure)
    {
        let offered: IdentityGetTermsResponse
        do {
            offered = try await sender.send(IdentityGetTerms(), scope: scope(at: server, credential: .anonymous), options: Self.options(trace)).value
        } catch {
            throw .network(error)
        }
        let terms = IdentityTerms(offered, languages: languages)
        let missing = terms.missing(accepted: try await storage.acceptedTerms())
        let accepting = missing.isEmpty ? terms.policies : missing
        if case .passive = interaction {
            throw .termsRequired(IdentityTermsRequest(server: server, policies: accepting))
        }
        if !missing.isEmpty {
            let request = IdentityTermsRequest(server: server, policies: missing)
            switch interaction {
            case .none, .passive:
                throw .termsRequired(request)
            case .user(let presenter):
                switch await presenter.decide(request) {
                case .accept: break
                case .decline: throw .termsDeclined
                }
            }
        }
        do {
            _ = try await sender.send(
                IdentityAgreeToTerms(request: IdentityAgreeToTermsRequest(userAccepts: accepting.map(\.url))),
                scope: scope(at: server, credential: .token(token)), options: Self.options(trace))
        } catch {
            throw .network(error)
        }
        if !missing.isEmpty {
            try await storage.edit(.acceptedTerms(.accept(missing.map(\.url))), trace: trace)
        }
    }

    /// Logs out and forgets every token held for a server other than `kept`; a logout that fails is logged and the
    /// token forgotten all the same, since the account no longer uses that server.
    private func retireTokens(keeping kept: IdentityServerURL?, trace: TraceID) async {
        let held: [HeldIdentityToken]
        do {
            held = try await storage.tokens(otherThan: kept)
        } catch {
            Log.identity.error("held identity tokens unreadable: \(String(describing: error), privacy: .public)")
            return
        }
        for stale in held {
            if let server = stale.server {
                do {
                    _ = try await sender.send(IdentityLogout(), scope: scope(at: server, credential: .token(stale.token)), options: Self.options(trace))
                } catch {
                    Log.identity.notice("identity logout failed: \(String(describing: error), privacy: .public)")
                }
                confirmed.remove(server)
            }
            do {
                try await storage.forget(serverText: stale.serverText)
            } catch {
                Log.identity.error("identity token not forgotten: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// The `.well-known` recommendation of the user's homeserver, read anonymously from the server name's hostname as
    /// discovery reads it: the question's default button and Settings' "Suggested by" item (DESIGN 3.24.4).
    package func recommendation(trace: TraceID) async -> IdentityServerRecommendation {
        let host: HomeserverURL
        do {
            host = try HomeserverURL(validating: "https://\(user.server.hostname)")
        } catch {
            return .none
        }
        let document: ClientWellKnown
        do {
            document = try await sender.read(GetWellknown(), scope: .anonymous(host), options: ReadOptions(base: Self.options(trace))).value
        } catch .rejected(_, status: 404) {
            return .none
        } catch {
            return .unavailable(error)
        }
        guard let text = document.identityServerBaseURL, let server = try? IdentityServerURL(validating: text) else {
            return .none
        }
        return .server(server)
    }

    /// The identity scope of this account at `server`.
    private func scope(at server: IdentityServerURL, credential: IdentityCredential) -> RequestScope {
        .identityServer(IdentityServerScope(requester: .account(account), server: server, credential: credential))
    }

    /// The send options of a request for a user's action.
    private static func options(_ trace: TraceID) -> SendOptions {
        SendOptions(priority: .userInitiated, whenOffline: .failImmediately, trace: trace)
    }

    /// How many terms rounds one request may take.
    private static let termsRounds = 2
}

/// Whether the account's identity server's terms are accepted.
package enum IdentityTermsState: Sendable, Equatable {
    /// No identity server is chosen: nothing was asked.
    case noServer
    /// Every policy it offers is in `m.accepted_terms` (or it offers none).
    case accepted
    /// These policies are not accepted yet.
    case missing(IdentityTermsRequest)
    /// Its terms could not be read now.
    case unknown
}

/// Whether a call may register with the identity server.
private enum Registration {
    /// It may: a missing or rejected token is replaced by a new registration.
    case allowed
    /// Only a token Fabric holds is used (a passive call).
    case heldOnly

    /// What `interaction` allows.
    init(_ interaction: IdentityInteraction) {
        switch interaction {
        case .user, .none: self = .allowed
        case .passive: self = .heldOnly
        }
    }
}

/// The identity question (owner decision 8): asked once per account, the first time an email or phone feature is used.
package enum IdentityServerQuestion: Sendable, Equatable {
    /// The account data is not known to be complete yet: nothing is asked or sent.
    case notYetKnown
    /// The user has not chosen: the sheet names `recommended` and offers Use, Choose Another… and Don't Use.
    case ask(recommended: IdentityServerRecommendation)
    /// The user (here or in another client) chose.
    case answered(IdentityServerAnswered)
}

/// What the user chose, as the store holds it.
package enum IdentityServerAnswered: Sendable, Equatable {
    /// This server.
    case server(IdentityServerURL)
    /// No identity server.
    case disabled
    /// A value that names no usable server; Settings offers to choose again.
    case misconfigured
}

/// The identity server the homeserver recommends in `.well-known`.
package enum IdentityServerRecommendation: Sendable, Equatable {
    /// This one, an `https` URL.
    case server(IdentityServerURL)
    /// None (no `.well-known`, no `m.identity_server` in it, or one that is not an `https` URL).
    case none
    /// `.well-known` could not be read now.
    case unavailable(NetworkFailure)
}

/// The user's answer to the identity question.
package enum IdentityServerAnswer: Sendable, Equatable {
    /// Use this server (the recommended one, or one `check` accepted).
    case use(IdentityServerURL)
    /// Use none.
    case dontUse
}

/// What checking a typed identity server found.
package enum IdentityServerCheck: Sendable, Equatable {
    /// The server passed every step; `lookups` says whether the unhashed warning must come before it is written
    /// (DESIGN 3.24.4: "the unhashed warning below when only `none` is offered").
    case usable(IdentityServerURL, lookups: IdentityServerLookups)
    /// A step failed.
    case refused(IdentityServerCheckFailure)
}

/// How a checked identity server looks addresses up.
package enum IdentityServerLookups: Sendable, Equatable {
    /// It offers `sha256`.
    case hashed
    /// It offers only `none`: addresses go in clear text, after the user's consent.
    case unhashedOnly
}

/// The step at which a typed identity server failed, in check order.
package enum IdentityServerCheckFailure: Sendable, Equatable {
    /// The text is not an `https` identity server URL.
    case address(IdentityServerURLError)
    /// `GET /_matrix/identity/v2` failed.
    case statusCheck(NetworkFailure)
    /// The OpenID token or `/account/register` failed.
    case registration(NetworkFailure)
    /// `/hash_details` failed.
    case hashDetails(NetworkFailure)
    /// `/hash_details` offers no algorithm Fabric supports (neither `sha256` nor `none`).
    case noSupportedAlgorithm([String])
    /// The server asks for terms the user did not accept (declined, or nobody was asked).
    case terms(IdentityAccessFailure)
}

/// Why the `/hash_details` step of a check failed.
private enum CheckStepFailure: Error {
    /// The terms step refused.
    case terms(IdentityAccessFailure)
    /// The request failed.
    case request(NetworkFailure)
}
