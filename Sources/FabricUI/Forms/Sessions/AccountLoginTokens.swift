package import FabricAccount
package import FabricAPI
package import FabricCore
internal import FabricRuntime
package import FabricStore
internal import os

/// The production `LoginTokenIssuing` of one account (`login_token.yaml`, EI 1.9): the gating fact is the
/// `m.get_login_token` capability of the account's stored server facts (ES 1.2.5, written by the owner's
/// `ServerFactsLoop`), followed through the account's change feed; a token is requested through
/// `SignInFlows.generateLoginToken`, whose interactive authentication the caller's responder answers.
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

    /// The tokens of `account`, whose user `user` is on `homeserver`, gated by the facts `readers` read and `feed`
    /// announces, requested through `flows`.
    package init(account: AccountKey, homeserver: HomeserverURL, user: UserId, readers: ReaderPool, feed: ChangeFeed, flows: SignInFlows) {
        self.account = account
        self.homeserver = homeserver
        self.user = user
        self.readers = readers
        self.feed = feed
        self.flows = flows
    }

    /// The availability the stored facts imply; facts that cannot be read count as not known yet.
    package func availability() async -> LoginTokenAvailability {
        do throws(StoreFailure) {
            let stored = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            return LoginTokenAvailability(capabilities: stored.capabilities)
        } catch {
            Log.ui.error("stored server facts unreadable for login tokens: \(String(describing: error), privacy: .public)")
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
            let response = try await flows.generateLoginToken(for: account, on: homeserver, user: .user(user.rawValue), responder: responder)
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
        case .abandoned(.failed(.rejected(let kind, _))): .failed(.refused(kind))
        case .abandoned(.failed(let network)): .failed(.connection(ConnectionNotice(network)))
        case .abandoned(let reason): .failed(.authenticationAbandoned(reason))
        }
    }
}
