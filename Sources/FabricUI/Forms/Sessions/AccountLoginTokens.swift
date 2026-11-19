package import FabricAccount
package import FabricAPI
package import FabricCore
internal import FabricPresentation
internal import FabricRuntime
package import FabricStore
internal import os

/// The production `LoginTokenIssuing` of one account (`login_token.yaml`, EI 1.9): the gating facts are the API that
/// issued the account's stored tokens and their access (`CredentialsIssuer`, EI 1.10: the endpoint's UIA belongs to the
/// legacy API, so an account signed in through OAuth 2.0 never asks; EI S12: a guest's list has no such endpoint, so a
/// guest never asks either) and the `m.get_login_token` capability of the account's stored server
/// facts (ES 1.2.5, written by the owner's `ServerFactsLoop`), followed through the account's change feed; a token is
/// requested through `SignInFlows.generateLoginToken`, whose interactive authentication the caller's responder answers.
///
/// The availability is read again right before every request, so a stale "offered" never sends one. The token goes
/// straight back to the caller: nothing here logs or stores it.
///
/// ```swift
/// let tokens = AccountLoginTokens(account: key, homeserver: server, user: me, readers: readers, feed: feed, flows: flows)
/// let model = LoginTokenModel(issuer: tokens, stages: stages)
/// ```
nonisolated package struct AccountLoginTokens: LoginTokenIssuing {
    /// The account.
    private let account: AccountKey
    /// Its homeserver.
    private let homeserver: HomeserverURL
    /// Its user, named in the authentication's password stage.
    private let user: UserId
    /// The account's readers, which read the stored facts.
    private let readers: ReaderPool
    /// The account's feed, which says when the facts changed.
    private let feed: ChangeFeed
    /// The sign-in executor that sends the request.
    private let flows: SignInFlows
    /// The Settings window's opener for browser steps.
    private let pageOpener: (any BrowserPageOpener)?

    /// The tokens of `account`, whose user `user` is on `homeserver`, gated by the facts `readers` read and `feed`
    /// announces, requested through `flows`.
    package init(
        account: AccountKey, homeserver: HomeserverURL, user: UserId, readers: ReaderPool, feed: ChangeFeed, flows: SignInFlows,
        pageOpener: (any BrowserPageOpener)? = nil
    ) {
        self.account = account
        self.homeserver = homeserver
        self.user = user
        self.readers = readers
        self.feed = feed
        self.flows = flows
        self.pageOpener = pageOpener
    }

    /// The availability the stored credentials and facts imply, read in one snapshot; a store without credentials yet,
    /// or one that cannot be read, counts as not known yet.
    package func availability() async -> LoginTokenAvailability {
        do throws(StoreFailure) {
            let gate = try await readers.read { snapshot throws(StoreFailure) in
                LoginTokenGate(issuer: try CredentialsIssuer.read(in: snapshot), facts: try ServerFactsRecord.read(in: snapshot))
            }.value
            switch gate.issuer {
            case .issuedBy(let api, let access): return LoginTokenAvailability(api: api, access: access, capabilities: gate.facts.capabilities)
            case .notWritten: return .unavailable(.notYetKnown)
            }
        } catch {
            Log.ui.error("stored credentials or server facts unreadable for login tokens: \(cases: error)")
            return .unavailable(.notYetKnown)
        }
    }

    /// Reports the availability now and after every change to the stored facts; it subscribes before the first read, so
    /// a change recorded in between is never missed.
    package func followAvailability(_ report: @escaping @MainActor @Sendable (LoginTokenAvailability) -> Void) async {
        let subscription = feed.subscribe([.serverFacts])
        await report(availability())
        for await _ in subscription.wakeups {
            _ = subscription.drain()
            await report(availability())
        }
    }

    /// Requests a token when the stored facts allow it, answering the authentication through `responder`.
    package func issue(responder: any UIAResponder) async -> LoginTokenIssue {
        switch await availability() {
        case .unavailable(let reason): return .unavailable(reason)
        case .available: break
        }
        do throws(UIAFailure) {
            let response = try await flows.generateLoginToken(
                for: account, on: homeserver, user: .user(user.rawValue), responder: responder, pageOpener: pageOpener)
            Log.ui.info("login token issued, valid for \(response.expiresInMs, privacy: .public) ms")
            return .issued(LoginTokenText(response.loginToken), lifetime: .milliseconds(response.expiresInMs))
        } catch {
            return Self.issue(of: error)
        }
    }

    /// The outcome a failed authentication or request stands for.
    static func issue(of failure: UIAFailure) -> LoginTokenIssue {
        switch failure {
        case .abandoned(.cancelledByUser): .cancelled
        case .abandoned(.failed(.rateLimited(let retryAfter))): .rateLimited(retryAfter: retryAfter ?? LoginTokenIssue.unstatedRetryWait)
        case .abandoned(.failed(.rejected(let kind, _))): .failed(.refused(kind))
        case .abandoned(.failed(let network)): .failed(.connection(ConnectionNotice(network)))
        case .abandoned(let reason): .failed(.authenticationAbandoned(reason))
        }
    }
}

/// The two stored facts that gate generating, read in one snapshot so they agree.
nonisolated private struct LoginTokenGate: Sendable {
    /// The API that issued the account's tokens, and their access.
    let issuer: CredentialsIssuer
    /// The server facts the owner recorded.
    let facts: StoredServerFacts
}
