internal import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricPresentation

/// Re-authentication of a soft-logged-out account as the same user and device (EI 1.11, ES 1.4.5), over the
/// executor's `reauthenticate`. `FlowsReauthentication` is the production conformance.
nonisolated package protocol ReauthenticationBackend: Sendable {
    /// Re-authenticates with `method`, then runs the continuity check.
    func reauthenticate(with method: ReauthMethod) async throws(ReauthFailure) -> ReauthOutcome
}

/// The production backend: the executor bound to one soft-logged-out account, its device keys, the owner's
/// refresher and the registry.
nonisolated package struct FlowsReauthentication: ReauthenticationBackend {
    /// The sign-in executor.
    private let flows: SignInFlows
    /// The account to re-authenticate.
    private let account: RegisteredAccount
    /// The store's own device identity keys, for the continuity check.
    private let keys: DeviceIdentityKeys
    /// The owner's token refresher, the one writer of the new pair.
    private let refresher: TokenRefresher
    /// The registry, which moves `softLoggedOut` to `active`.
    private let registry: AccountRegistry

    /// A backend for `account`.
    package init(flows: SignInFlows, account: RegisteredAccount, keys: DeviceIdentityKeys, refresher: TokenRefresher, registry: AccountRegistry) {
        self.flows = flows
        self.account = account
        self.keys = keys
        self.refresher = refresher
        self.registry = registry
    }

    /// Runs the executor's re-authentication.
    package func reauthenticate(with method: ReauthMethod) async throws(ReauthFailure) -> ReauthOutcome {
        try await flows.reauthenticate(account, with: method, keys: keys, refresher: refresher, registry: registry)
    }
}

/// Where the re-authentication sheet stands.
nonisolated package enum ReauthState: Sendable, Equatable {
    /// The methods are shown, with why the last attempt did not resume the session.
    case choosing(ReauthNotice?)
    /// An attempt runs.
    case working
    /// The session resumed with its store, keys and sync position untouched.
    case resumed
    /// The server dropped or replaced the device: the account retired and the old store is kept for history.
    case deviceReplaced
    /// The account is no longer soft logged out (another process changed it); the sheet has nothing to do.
    case notNeeded
}

/// Why an attempt did not resume the session.
nonisolated package enum ReauthNotice: Sendable, Equatable {
    /// The sign-in itself failed.
    case signIn(SignInNotice)
    /// The user signed in as someone else; that sign-in was logged out and nothing changed.
    case differentUser(UserId)
    /// The continuity check could not be made; the new token was logged out and the user may try again.
    case continuityUnchecked(ConnectionNotice)
    /// The new token could not be stored.
    case storeFailed
    /// The registry could not record the outcome.
    case registryFailed
    /// Another writer changed the account's stage first.
    case stageChanged
}

/// The model of the re-authentication sheet (ES 1.4.5): every method the sign-in sheet would offer on the server
/// (`SignInOptions`, so only the OAuth path where `m.login.sso` prefers OAuth), each constrained to the account's own
/// user and device by the executor. Nothing is deleted by any outcome, and an attempt always ends in
/// one of the five states.
///
/// ```swift
/// let model = ReauthenticationModel(backend: backend, options: options)
/// model.reauthenticate(password: "secret")
/// ```
package final class ReauthenticationModel: StateModel<ReauthState> {
    /// The executor.
    private let backend: any ReauthenticationBackend
    /// The methods the server offers.
    package let options: SignInOptions
    /// The task root.
    private let tasks = ModelTasks()
    /// The attempt that may still change the state.
    private var attempt = 0
    /// How many results were thrown away because their attempt was stale (tests and diagnostics).
    package private(set) var discardedResults = 0

    /// A sheet offering `options` through `backend`.
    package init(backend: any ReauthenticationBackend, options: SignInOptions) {
        self.backend = backend
        self.options = options
        super.init(.choosing(nil))
        settles(on: tasks)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        tasks.count
    }

    /// Re-authenticates with the account password. Does nothing where the options offer no password method, so a
    /// server that prefers OAuth never gets a legacy `POST /login` (spec v1.18 "OAuth 2.0 aware clients", ES 1.4.5).
    package func reauthenticate(password: String) {
        guard options.password else {
            return
        }
        start(.password(Passphrase(password)))
    }

    /// Re-authenticates through single sign-on. Does nothing for a choice the options do not offer.
    package func reauthenticate(singleSignOn choice: SingleSignOnChoice) {
        guard options.singleSignOn.contains(choice) else {
            return
        }
        start(.sso(choice.provider))
    }

    /// Re-authenticates at the OAuth authorisation server.
    package func reauthenticateWithOAuth() {
        guard let offer = options.oauth else {
            return
        }
        start(.oauth(offer.metadata))
    }

    /// Stops the attempt and shows the methods again.
    package func cancel() {
        attempt += 1
        tasks.cancelAll()
        if case .working = state {
            move(to: .choosing(nil))
        }
    }

    /// Starts an attempt with `method`.
    private func start(_ method: ReauthMethod) {
        guard case .choosing = state else {
            return
        }
        attempt += 1
        let mine = attempt
        move(to: .working)
        let backend = backend
        tasks.spawn { [weak self] in
            let next: ReauthState
            do throws(ReauthFailure) {
                switch try await backend.reauthenticate(with: method) {
                case .resumed: next = .resumed
                case .deviceReplaced: next = .deviceReplaced
                }
            } catch {
                next = Self.state(after: error)
            }
            self?.finished(next, attempt: mine)
        }
    }

    /// The state a failed attempt leaves.
    private static func state(after failure: ReauthFailure) -> ReauthState {
        switch failure {
        case .notSoftLoggedOut: .notNeeded
        case .signIn(let failure): .choosing(SignInNotice(failure).map(ReauthNotice.signIn))
        case .oauth(let failure): .choosing(SignInNotice(failure).map(ReauthNotice.signIn))
        case .differentUser(let user): .choosing(.differentUser(user))
        case .continuityUnchecked(let failure): .choosing(.continuityUnchecked(ConnectionNotice(failure)))
        case .store: .choosing(.storeFailed)
        case .registry: .choosing(.registryFailed)
        case .stageChanged: .choosing(.stageChanged)
        }
    }

    /// Applies the end of an attempt when it is still current.
    private func finished(_ next: ReauthState, attempt mine: Int) {
        guard mine == attempt else {
            discardedResults += 1
            return
        }
        move(to: next)
    }
}
