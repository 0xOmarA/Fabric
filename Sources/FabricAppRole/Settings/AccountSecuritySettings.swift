package import FabricAccount
package import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricRuntime
package import FabricStore
internal import FabricSync
internal import FabricWork
package import Foundation
internal import Synchronization
internal import os

/// Settings › Accounts' password and account-ending actions (EI 1.34, ES 1.4.5; R093, R018, CR-W14-25, CR-W14-27): the
/// backend W14.9's Account Information form and W14.13's departure sheets bind, without views.
///
/// What the server allows is the account's `AccountManagementPolicy` (owner decision 15, DESIGN 3.24.1 and 3.30.5):
///
/// - Change Password: native on a legacy server unless `m.change_password` is disabled; on an OAuth server the account
///   page (`org.matrix.profile`, or the page itself), which `changePassword` opens instead of sending anything. The new
///   password is checked against the specification's SHOULD (8 characters with lower- and upper-case letters, a digit
///   and a symbol) before any intent is written, and the server's `M_WEAK_PASSWORD` is told apart. The current password
///   the form collected answers the server's `m.login.password` stage once without a second prompt; every other stage,
///   and a password the server refused, goes to the panes' shared authentication sheet.
/// - Sign Out of All Devices: native (`POST /logout/all`) on a legacy server, never offered on OAuth.
/// - Deactivate Account: native (`POST /account/deactivate`) on a legacy server; on OAuth a link to the account page with
///   `org.matrix.account_deactivate` when the page lists it, which `deactivate` opens, and nothing otherwise. Erasing
///   the user's messages is offered only from v1.10 (`deactivationErasure`); `id_server` names the account's identity
///   server when one is chosen.
///
/// Both departures run through one `AccountDeparture` over the window's `OwnerOperations`, the registry's session watch
/// and the process's logout journal, with the consent the sheet's destructive button built. `departure` publishes where
/// the run's intent stands, and `cancelDeparture` is the sheet's Cancel and Cancel Request. A guest is offered none of
/// these (ES 1.4.7: `guest_access.md` lists none of their endpoints).
///
/// ```swift
/// let security = settings.accountSecurity
/// await security.refresh()
/// if case .native = security.actions.password { _ = await security.changePassword(current: old, new: typed, otherSessions: .keep) }
/// ```
package final class AccountSecuritySettings {
    /// Called after `actions` or `departure` changed (the form redraws).
    package var changed: () -> Void = {}
    /// What the backend works with.
    private let parts: AccountSecurityParts
    /// The account's one departure, so a Cancel reaches the run it started.
    private let departing: AccountDeparture
    /// The background work (the departure's progress reader), counted in the census the backend was given.
    private let tasks: ModelTasks
    /// What the account is offered, as last read.
    package private(set) var actions = AccountSecurityActions.unknown
    /// Whether a departure runs.
    private var departureRuns = false
    /// Ends the account's calls and waits for their hang-ups, bounded (`AccountCalls.departureHangUpBound`); the session
    /// sets it. A departure calls it where it really proceeds: Sign Out of All Devices once the person confirmed (its
    /// request takes no authentication), Deactivate once the person answered the server's authentication, before the
    /// request that acts; never before a step the person can still cancel.
    package var endCalls: @MainActor @Sendable () async -> Void = {}

    /// Where a departure stands: while one runs, its intent's progress as the departure last read it (set before the
    /// runner asks the sheet or waits, so it is current whenever the sheet asks); `changed` is called after each change.
    package var departure: DepartureState {
        departureRuns ? .running(departing.progress) : .idle
    }

    /// The backend over `parts`, its background work counted in `census` (the account's composition's when the composition
    /// builds it, so the work counts in its activity however the form was first asked for).
    package init(parts: AccountSecurityParts, census: ResourceCensus = .standalone()) {
        tasks = ModelTasks(census: census)
        self.parts = parts
        departing = AccountDeparture(account: parts.account, runner: parts.operations, journal: parts.journal, session: parts.session, time: parts.time)
    }

    /// The backend of one account: its owner's operations, which open a browser step's page through `opener`, the
    /// registry's session watch and the process's logout journal, the panes' authentication sheet `stages`, and `open`,
    /// which opens the account page in the default browser; its background work counts in `feed`'s census.
    package static func composed(
        owner: OwnerAccess, readers: ReaderPool, feed: ChangeFeed, sender: any RequestSender, account: AccountKey, access: AccountAccess, user: UserId,
        homeserver: HomeserverURL, registry: AccountRegistry, signals: any ProcessSignals, journal: any LogoutJournalEntry, identity: AccountIdentity,
        stages: StageResponders, opener: any BrowserPageOpener, time: TimeSource, open: @escaping (URL) -> Void
    ) -> AccountSecuritySettings {
        let facts = StoredPolicyFacts(readers: readers, access: access)
        return AccountSecuritySettings(
            parts: AccountSecurityParts(
                account: account, access: access,
                operations: OwnerOperations(
                    owner: owner, readers: readers, feed: feed, context: UIAContext(homeserver: homeserver, user: .user(user.rawValue)), opener: opener),
                permissions: ServerAccountPermissions(stored: facts, sender: sender, scope: .account(account)), journal: journal,
                session: RegistrySessionWatch(registry: registry, signals: signals), identity: identity, stages: stages, time: time, open: open),
            census: feed.census)
    }

    /// Reads what the server allows again.
    package func refresh() async {
        _ = await currentActions()
    }

    /// Changes the password to `new`, signing the other sessions out when `otherSessions` says so, answering the server's
    /// password stage with `current` once when the form collected it.
    package func changePassword(current: String?, new: String, otherSessions: OtherSessions) async -> PasswordChangeOutcome {
        switch await currentActions().password {
        case .needsFullAccount:
            return .needsFullAccount
        case .notOffered(let refusal):
            return .notPermittedByServer(refusal)
        case .unknown:
            return .serverFactsUnknown
        case .accountPage(let url):
            Log.ui.notice("password change opens the account page")
            parts.open(url)
            return .openedAccountPage(url)
        case .native:
            break
        }
        let password: StrongPassword
        do throws(PasswordShortfall) {
            password = try StrongPassword(new)
        } catch {
            return .tooWeak(error)
        }
        let responder = CurrentPasswordResponder(current: current.map(Passphrase.init), sheet: parts.stages(.changePassword))
        let end = await parts.operations.run(ChangePasswordOperation(newPassword: password, otherSessions: otherSessions), responder: responder)
        await parts.stages.ended(.changePassword)
        return PasswordChangeOutcome(end)
    }

    /// Signs out every session of the account (`POST /logout/all`) with the user's `consent`, entering the logout journal
    /// once it succeeded; never on an OAuth server.
    package func signOutEverywhere(consent: DestructiveConsent) async -> AccountDepartureResult {
        switch await currentActions().signOutEverywhere {
        case .native:
            // `POST /logout/all` asks for no authentication: once the person confirmed, the request is about to go.
            await endCalls()
            return await depart(LogoutAllOperation(), consent: consent, flow: .signOutEverywhere, responder: parts.stages(.signOutEverywhere))
        case .accountPage, .notOffered(.accountManagementPage): return .notOffered(.accountManagementPage)
        case .notOffered(let refusal): return .notOffered(refusal)
        case .needsFullAccount: return .needsFullAccount
        case .unknown: return .serverFactsUnknown
        }
    }

    /// Deactivates the account with the user's `consent`, erasing the user's messages when `erasure` asks for it,
    /// entering the logout journal once it succeeded; on an OAuth server that lists the action, opens the account page
    /// with `org.matrix.account_deactivate` instead and sends nothing.
    package func deactivate(erasure: ContentErasure, consent: DestructiveConsent) async -> AccountDepartureResult {
        let actions = await currentActions()
        switch actions.deactivation {
        case .native:
            break
        case .accountPage(let url):
            Log.ui.notice("deactivation opens the account page")
            parts.open(url)
            return .openedAccountPage(url)
        case .notOffered(let refusal):
            return .notOffered(refusal)
        case .needsFullAccount:
            return .needsFullAccount
        case .unknown:
            return .serverFactsUnknown
        }
        if case .eraseContent = erasure {
            switch actions.erasure {
            case .offered: break
            case .notOffered(let refusal): return .notOffered(refusal)
            case .unknown: return .serverFactsUnknown
            }
        }
        // The server asks for authentication first, which the person may still cancel: the calls end once they answered
        // it, before the request that deactivates.
        let responder = CallEndingResponder(sheet: parts.stages(.deactivateAccount), endCalls: endCalls)
        return await depart(
            DeactivateAccountOperation(erasure: erasure, identityServer: await identityServer()), consent: consent, flow: .deactivateAccount,
            responder: responder)
    }

    /// The sheet's Cancel and Cancel Request: removes the departure's intent in the owner first, then stops the run.
    package func cancelDeparture() async -> DepartureCancellation {
        await departing.cancel()
    }

    /// Runs `operation` as the account's departure, publishing its progress; the sheet hears `flow`'s end.
    private func depart<Operation: SessionEndingOperation>(
        _ operation: Operation, consent: DestructiveConsent, flow: StageFlow, responder: any UIAResponder
    ) async -> AccountDepartureResult {
        let progress = TrackedStream<OperationProgress>.makeStream()
        let updates = progress.stream
        let push = progress.continuation
        departureRuns = true
        changed()
        tasks.spawn { [weak self] in
            for await _ in updates {
                self?.changed()
            }
        }
        let outcome = await departing.depart(operation, consent: consent, responder: responder) { now in
            _ = push.yield(now)
        }
        push.finish()
        await parts.stages.ended(flow)
        departureRuns = false
        changed()
        return .departed(outcome)
    }

    /// The account's identity server, for the `id_server` of a deactivation: the chosen one, or the one each address was
    /// bound with when none is chosen or the choice cannot be read.
    private func identityServer() async -> UnbindTarget {
        let session: IdentitySession
        do throws(AccountIdentityUnavailable) {
            session = try await parts.identity.session()
        } catch {
            return .remembered
        }
        do throws(IdentityAccessFailure) {
            guard case .server(let server) = try await session.selection() else {
                return .remembered
            }
            return .named(server.serverName)
        } catch {
            return .remembered
        }
    }

    /// What the account is offered now, read from the policy, published when it changed.
    private func currentActions() async -> AccountSecurityActions {
        let now = AccountSecurityActions(policy: await parts.permissions.policy(trace: TraceID.random()), access: parts.access)
        if now != actions {
            actions = now
            changed()
        }
        return now
    }
}

/// What `AccountSecuritySettings` works with.
package struct AccountSecurityParts {
    /// The account.
    package let account: AccountKey
    /// Its access: a guest has none of these actions.
    package let access: AccountAccess
    /// Its operations in the owner.
    package let operations: OwnerOperations
    /// What its server allows.
    package let permissions: ServerAccountPermissions
    /// The process's logout journal.
    package let journal: any LogoutJournalEntry
    /// Whether this device's session still exists.
    package let session: any SessionWatch
    /// Its identity features (the identity server a deactivation unbinds from).
    package let identity: AccountIdentity
    /// The panes' authentication sheet.
    package let stages: StageResponders
    /// The process's clocks.
    package let time: TimeSource
    /// Opens the account page in the default browser.
    package let open: (URL) -> Void

    /// Parts of one account.
    package init(
        account: AccountKey, access: AccountAccess, operations: OwnerOperations, permissions: ServerAccountPermissions, journal: any LogoutJournalEntry,
        session: any SessionWatch, identity: AccountIdentity, stages: StageResponders, time: TimeSource, open: @escaping (URL) -> Void
    ) {
        self.account = account
        self.access = access
        self.operations = operations
        self.permissions = permissions
        self.journal = journal
        self.session = session
        self.identity = identity
        self.stages = stages
        self.time = time
        self.open = open
    }
}

/// What the account is offered of its password and account-ending actions.
nonisolated package struct AccountSecurityActions: Sendable, Equatable {
    /// Change Password….
    package let password: AccountActionOffer
    /// Sign Out of All Devices….
    package let signOutEverywhere: AccountActionOffer
    /// Deactivate Account….
    package let deactivation: AccountActionOffer
    /// "Also erase my messages" in a native deactivation's consent (the server's `erase` support, whatever the account).
    package let erasure: ErasureOffer

    /// Nothing read yet.
    package static let unknown = AccountSecurityActions(policy: .unknown, access: .member)

    /// What `policy` offers an account of `access` (an access a newer build wrote is treated as a guest's, the smaller
    /// list, as `AccountAccess.tokenAccess` does).
    package init(policy: AccountManagementPolicy, access: AccountAccess) {
        erasure = policy.deactivationErasure
        switch access {
        case .guest, .unknown:
            password = .needsFullAccount
            signOutEverywhere = .needsFullAccount
            deactivation = .needsFullAccount
        case .member:
            password = AccountActionOffer(policy.passwordChange)
            signOutEverywhere = AccountActionOffer(policy.signOutEverywhere)
            deactivation = AccountActionOffer(policy.deactivation)
        }
    }
}

/// How one account action is offered.
nonisolated package enum AccountActionOffer: Sendable, Equatable {
    /// Fabric's own sheet sends it.
    case native
    /// A link to the server's account page, opened in the default browser.
    case accountPage(URL)
    /// Not offered, for this reason.
    case notOffered(ServerRefusal)
    /// A guest is offered it only after creating a full account.
    case needsFullAccount
    /// The server's facts that decide it could not be read yet.
    case unknown

    /// The offer of a policy's route.
    init(_ route: AccountActionRoute) {
        switch route {
        case .native: self = .native
        case .accountManagement(let url): self = .accountPage(url)
        case .unavailable(let refusal): self = .notOffered(refusal)
        case .unknown: self = .unknown
        }
    }
}

/// Where the account's departure stands.
nonisolated package enum DepartureState: Sendable, Equatable {
    /// None runs.
    case idle
    /// One runs, its intent standing here (DESIGN 3.30.5: Cancel while not written or queued, the stage's prompt while
    /// waiting for the user, no Cancel in flight).
    case running(OperationProgress)
}

/// How a password change ended.
nonisolated package enum PasswordChangeOutcome: Sendable, Equatable {
    /// The password was changed.
    case changed
    /// The new password misses these parts of the specification's SHOULD; nothing was sent.
    case tooWeak(PasswordShortfall)
    /// The server refused the new password as too weak (`M_WEAK_PASSWORD`).
    case refusedAsWeakByServer
    /// The server changes passwords on its account page, opened at this link; nothing was sent.
    case openedAccountPage(URL)
    /// The server does not let Fabric change the password, for this reason; nothing was sent.
    case notPermittedByServer(ServerRefusal)
    /// The server's facts could not be read; nothing was sent.
    case serverFactsUnknown
    /// A guest changes no password.
    case needsFullAccount
    /// The user cancelled the authentication.
    case cancelled
    /// The operation ended another way, as its run says.
    case ended(OwnerOperationEnd)

    /// The outcome of a change's run.
    init(_ end: OwnerOperationEnd) {
        switch end {
        case .ended(.succeeded):
            self = .changed
        case .ended(.cancelled), .interrupted(.held):
            self = .cancelled
        case .ended(.failed(let reason, _)):
            switch PasswordChangeFailure(reason) {
            case .weakPassword: self = .refusedAsWeakByServer
            case .ended: self = .ended(end)
            }
        case .ended(.parked), .ended(.authenticationUnavailable), .interrupted(.mayHaveLeft), .notOwned, .storeUnreadable:
            self = .ended(end)
        }
    }
}

/// How a departure from Settings ended.
nonisolated package enum AccountDepartureResult: Sendable, Equatable {
    /// The departure ran and ended this way.
    case departed(DepartureOutcome)
    /// The server deactivates on its account page, opened at this link; nothing was sent.
    case openedAccountPage(URL)
    /// Not offered, for this reason; nothing was sent.
    case notOffered(ServerRefusal)
    /// The server's facts could not be read; nothing was sent.
    case serverFactsUnknown
    /// A guest neither signs out everywhere nor deactivates.
    case needsFullAccount
}

/// Answers the server's password stage with the current password the form collected, once, and asks the panes' sheet
/// everything else: a password stage the server refused (a wrong current password), every other stage, and every
/// later password stage.
nonisolated private final class CurrentPasswordResponder: UIAResponder {
    /// The current password, until it answered once.
    private let current: Mutex<Passphrase?>
    /// The panes' authentication sheet.
    private let sheet: any UIAResponder

    /// A responder answering with `current` once, then asking `sheet`.
    init(current: Passphrase?, sheet: any UIAResponder) {
        self.current = Mutex(current)
        self.sheet = sheet
    }

    /// The current password for the first password stage not yet refused; the sheet's answer otherwise.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        if case .collectPassword = request.step, case .none = request.previousAttempt, let password = current.withLock({ $0.take() }) {
            return .password(password)
        }
        return await sheet.respond(to: request)
    }
}

/// Asks the panes' sheet for each authentication step of a departure, and once the person gave an answer that sends the
/// request again (`sendsTheRequest`) ends the account's calls before the answer goes back, so the request that carries
/// it, the one that acts, leaves after the hang-ups. Continue in Browser of a single sign-on step only opens the page (the
/// owner's account has no password: he confirms in the browser, then Done sends the request), and Resend Code only asks
/// for another text message; neither ends a call, and the person can still close the sheet.
nonisolated private final class CallEndingResponder: UIAResponder {
    /// The panes' authentication sheet.
    private let sheet: any UIAResponder
    /// Ends the account's calls.
    private let endCalls: @MainActor @Sendable () async -> Void

    /// A responder asking `sheet` and calling `endCalls` after each answer.
    init(sheet: any UIAResponder, endCalls: @escaping @MainActor @Sendable () async -> Void) {
        self.sheet = sheet
        self.endCalls = endCalls
    }

    /// The sheet's answer, after the calls ended unless the person cancelled.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        let answer = await sheet.respond(to: request)
        if Self.sendsTheRequest(answer) {
            await endCalls()
        }
        return answer
    }

    /// Whether `answer` goes back in the request that acts: every answer but a cancel, Continue in Browser (which opens
    /// the step's page) and Resend Code (which asks for another text message).
    static func sendsTheRequest(_ answer: UIAAnswer) -> Bool {
        switch answer {
        case .cancel, .openBrowserPage, .resendPhoneCode: false
        case .password, .registrationToken, .acceptedTerms, .emailAddress, .emailConfirmed, .phoneNumber, .phoneCode, .phoneConfirmed,
            .browserFinished:
            true
        }
    }
}
