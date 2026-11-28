package import FabricAccount
package import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricRuntime
package import FabricStore
internal import FabricProtocol
package import FabricSync
internal import FabricWork
package import Foundation
internal import os

/// Settings › Accounts' email and phone (ES 1.4.7, `administrative_contact.yaml`; R165, R095, DESIGN 3.24.2): the
/// backend W14.9's Email and phone card and its sheets bind, without views.
///
/// - The list is `GET /account/3pid` (`AccountReads.contacts`), read when asked and after every change.
/// - Adding asks the homeserver to validate the address (`requestToken`, a new client secret, `send_attempt` 1). The
///   answer picks the next page: with a `submit_url` the user types the code, which goes there unchanged
///   (`ValidationTokens.submit`); without one the server confirms the address by itself and the user follows its link.
///   Resend asks again with the same client secret and the next `send_attempt`, so the session stays. Finishing adds
///   the validated address (`account.administrativeContact` add, its authentication through the panes' sheet); one
///   the server has not validated yet is `notValidatedYet`, and the session is kept for another try.
/// - Removing sends `delete3pidFromAccount` with `id_server` naming the account's identity server when one is chosen,
///   and tells whether the identity server could unbind it (`id_server_unbind_result`).
/// - Adding and removing follow `m.3pid_changes` on a legacy server and open the account page on an OAuth server
///   (`AccountManagementPolicy.contactChanges`); nothing is sent when the server withholds them.
/// - "Let people find me" binds an address at the account's identity server (its own validation session, then
///   `account.administrativeContact` bind) and unbinds it, offered only while an identity server is chosen or asked
///   for and `m.3pid_changes` does not forbid it (`contactBinding`).
///
/// A guest has none of these (`guest_access.md` lists no Admin Contact Information endpoint).
///
/// ```swift
/// let contacts = settings.contacts
/// guard case .enterCode(let pending) = await contacts.add(.phone(number)) else { return }
/// _ = await contacts.enterCode(typed, for: pending)
/// _ = await contacts.finishAdding(pending)
/// ```
package final class ContactSettings {
    /// Called after `contacts`, `changes` or `findMe` changed (the card redraws).
    package var changed: () -> Void = {}
    /// What the backend works with.
    let parts: ContactParts
    /// The account's addresses as last read.
    package private(set) var contacts = ContactList.notLoaded
    /// Why the last read did not answer while the list above is the one read before: the list stays, its changes are
    /// off and this is said under it with Try Again (C-283); nil once a read answered.
    package private(set) var contactsStale: NetworkFailure?
    /// The order of the reads of the list: Settings opening and each change read it, and a read that lands after a later
    /// one landed is dropped, so an address just added or removed never comes back as it was. A read that lands first is
    /// shown, so a caller that awaited a refresh reads its answer.
    private var contactsReads = ReadOrder()
    /// Runs once the list was read and before it lands (`reload`); nothing in the app. Tests hold a read here, as a slow
    /// server would, and let a later read land first.
    package var contactsRead: @MainActor () async -> Void = {}
    /// Whether the user may add and remove addresses, as last read.
    package private(set) var changes = AccountActionOffer.unknown
    /// Whether "Let people find me" is offered, as last read.
    package private(set) var findMe = FindMeOffer.unknown
    /// Whether the chosen identity server finds the account by each listed address, as last looked up.
    package internal(set) var findable: [String: FindMeLookup] = [:]
    /// The order of the find-me lookups: one that lands after a later one landed is dropped.
    var findableReads = ReadOrder()
    /// Runs once a find-me lookup answered and before its answer lands (`readFindable`); nothing in the app. Tests hold a
    /// lookup here, as a slow identity server would, and let a later one land first.
    package var findableRead: @MainActor () async -> Void = {}

    /// The backend over `parts`.
    package init(parts: ContactParts) {
        self.parts = parts
    }

    /// The backend of one account: its owner's operations, which open a browser step's page through `opener`, its
    /// reads and stored facts, its identity features, the panes' authentication sheet `stages`, the hosts a code may go
    /// to (`hosts`), and `open`, which opens the account page in the default browser.
    package static func composed(
        owner: OwnerAccess, readers: ReaderPool, feed: ChangeFeed, sender: any RequestSender, account: AccountKey, access: AccountAccess, user: UserId,
        homeserver: HomeserverURL, identity: AccountIdentity, stages: StageResponders, opener: any BrowserPageOpener,
        hosts: @escaping @Sendable () async -> ValidationHosts, open: @escaping (URL) -> Void, currentAccess: (() -> AccountAccess)? = nil
    ) -> ContactSettings {
        let facts = StoredPolicyFacts(readers: readers, access: access)
        return ContactSettings(
            parts: ContactParts(
                homeserver: homeserver, access: currentAccess ?? { access },
                operations: OwnerOperations(
                    owner: owner, readers: readers, feed: feed, context: UIAContext(homeserver: homeserver, user: .user(user.rawValue)), opener: opener),
                permissions: ServerAccountPermissions(stored: facts, sender: sender, scope: .account(account)),
                reads: AccountReads(context: OperationContext(sender: sender, account: account, user: user, homeserver: homeserver, facts: facts)),
                tokens: ValidationTokens(sender: sender), identity: identity, stages: stages, hosts: hosts, open: open, user: user))
    }

    /// Follows a change of the account's account data, its `m.identity_server` choice above all (made in Server Settings
    /// or by another client): what "Let people find me" offers is read again, and whom the identity server finds once
    /// it newly offers it (V1N-7: the card drew no box after a server was chosen, even when Settings opened again).
    package func accountDataChanged() async {
        let before = findMe
        let offers = await currentOffers()
        if offers.findMe != before, case .offered = offers.findMe {
            await readFindable()
        }
    }

    /// Reads what the server allows and the account's addresses again, then whom the identity server finds.
    package func refresh() async {
        _ = await currentOffers()
        await reload()
        await readFindable()
    }

    /// Starts adding `address`: asks the homeserver to validate it, unless the server withholds the change (an OAuth
    /// server's page then opens instead).
    package func add(_ address: ContactAddress) async -> ContactStart {
        if let refused = await refusal() {
            return refused
        }
        do throws(NetworkFailure) {
            return ContactStart(try await parts.tokens.requestContactValidation(address, at: parts.homeserver, trace: TraceID.random()))
        } catch {
            return .refused(ContactRefusal(error))
        }
    }

    /// Resend: asks the homeserver again for `pending`'s address in the same session.
    package func resend(_ pending: ContactValidation) async -> ContactStart {
        do throws(NetworkFailure) {
            return ContactStart(try await parts.tokens.resend(pending, at: parts.homeserver, trace: TraceID.random()))
        } catch {
            return .refused(ContactRefusal(error))
        }
    }

    /// Submits the code the user typed for `pending` to its `submit_url`, unchanged.
    package func enterCode(_ typed: String, for pending: ContactValidation) async -> ContactCodeOutcome {
        let code: ValidationCode
        do throws(ValidationCodeError) {
            code = try ValidationCode(typed)
        } catch {
            return .invalid(error)
        }
        do throws(NetworkFailure) {
            return .submitted(try await parts.tokens.submit(token: code, for: pending.session, hosts: await parts.hosts(), trace: TraceID.random()))
        } catch {
            return .failed(ContactRefusal(error))
        }
    }

    /// Adds `pending`'s validated address to the account (`account.administrativeContact` add), its authentication
    /// asked through the panes' sheet; the list is read again afterwards.
    package func finishAdding(_ pending: ContactValidation) async -> ContactChangeOutcome {
        if let refused = await refusal() {
            return ContactChangeOutcome(refused)
        }
        let end = await parts.operations.run(AdministrativeContactOperation.add(ValidatedContact(pending.session)), responder: parts.stages(.contacts))
        await parts.stages.ended(.contacts)
        if case .ended(.succeeded) = end {
            await reload()
        }
        return ContactChangeOutcome(end, receipt: nil)
    }

    /// Removes `contact` from the account (`delete3pidFromAccount`), unbinding it from the account's identity server
    /// when one is chosen; the list is read again afterwards.
    package func remove(_ contact: AccountContact) async -> ContactChangeOutcome {
        if let refused = await refusal() {
            return ContactChangeOutcome(refused)
        }
        let operation = AdministrativeContactOperation.remove(
            medium: Delete3pidFromAccountRequestMedium(wireValue: contact.medium.wireValue), address: contact.address,
            identityServer: await identityServer().map { UnbindTarget.named($0.serverName) } ?? .remembered)
        let run = await parts.operations.run(operation, ticket: OperationTicket.random(), responder: parts.stages(.contacts), progress: { _ in })
        await parts.stages.ended(.contacts)
        if case .ended(.succeeded) = run.end {
            await reload()
        }
        return ContactChangeOutcome(run.end, receipt: run.receipt)
    }

    /// Starts "Let people find me" for `contact`: opens a validation session at the account's identity server, asking
    /// for its terms through `terms` when it needs them. A listed phone number is in international form; `country` (the
    /// sheet's, the Mac's region by default) is the country the identity server reads it from.
    package func startFindMe(_ contact: AccountContact, country: String, terms: any IdentityTermsPresenter) async -> FindMeStart {
        guard case .offered = await currentOffers().findMe else {
            return .notOffered(findMe)
        }
        let target: IdentityValidationTarget
        switch contact.medium {
        case .email:
            target = .email(contact.address)
        case .msisdn:
            do throws(PhoneNumberError) {
                target = .phone(try PhoneNumber(country: country, number: "+" + contact.address))
            } catch {
                return .notOffered(.unknown)
            }
        case .unknown:
            return .notOffered(.unknown)
        }
        let validation: IdentityValidation
        do throws(AccountIdentityUnavailable) {
            validation = try await parts.identity.validation()
        } catch {
            return .ownerUnavailable
        }
        do throws(IdentityAccessFailure) {
            switch target {
            case .email(let address): return .validating(try await validation.requestEmail(address, interaction: .user(terms), trace: TraceID.random()))
            case .phone(let number): return .validating(try await validation.requestPhone(number, interaction: .user(terms), trace: TraceID.random()))
            }
        } catch {
            return .identityServerRefused(error)
        }
    }

    /// Finishes "Let people find me": submits the code the user typed, when they typed one, then binds the session's
    /// address at the identity server it was validated at.
    package func finishFindMe(_ session: IdentityValidationSession, code: String?, terms: any IdentityTermsPresenter) async -> FindMeOutcome {
        if let code, !code.isEmpty {
            let validation: IdentityValidation
            do throws(AccountIdentityUnavailable) {
                validation = try await parts.identity.validation()
            } catch {
                return .ownerUnavailable
            }
            do throws(IdentityAccessFailure) {
                guard try await validation.submit(code, for: session, interaction: .user(terms), trace: TraceID.random()) else {
                    return .wrongCode
                }
            } catch {
                return .identityServerRefused(error)
            }
        }
        let end = await parts.operations.run(AdministrativeContactOperation.bind(session.binding), responder: parts.stages(.contacts))
        await parts.stages.ended(.contacts)
        return FindMeOutcome(end)
    }

    /// Stops "Let people find me" for `contact`: unbinds it from the account's identity server at once.
    package func stopFindMe(_ contact: AccountContact) async -> FindMeOutcome {
        guard case .offered(let server) = await currentOffers().findMe else {
            return .notOffered(findMe)
        }
        let operation = AdministrativeContactOperation.unbind(
            medium: Unbind3pidFromAccountRequestMedium(wireValue: contact.medium.wireValue), address: contact.address,
            identityServer: .named(server.serverName))
        let end = await parts.operations.run(operation, responder: parts.stages(.contacts))
        await parts.stages.ended(.contacts)
        return FindMeOutcome(end)
    }

    /// The start's refusal when the server withholds adding and removing addresses, the account page opened for an OAuth
    /// server; none when the change may be sent.
    private func refusal() async -> ContactStart? {
        switch await currentOffers().changes {
        case .native:
            return nil
        case .accountPage(let url):
            Log.ui.notice("contact change opens the account page")
            parts.open(url)
            return .openedAccountPage(url)
        case .notOffered(let refusal):
            return .notPermittedByServer(refusal)
        case .needsFullAccount:
            return .needsFullAccount
        case .unknown:
            return .serverFactsUnknown
        }
    }

    /// Reads the list again. Reads may land in any order: one that lands after a later one landed is dropped.
    private func reload() async {
        let reading = contactsReads.begin()
        guard case .member = parts.access() else {
            contacts = .notLoaded
            changed()
            return
        }
        let read: ContactList
        do throws(NetworkFailure) {
            read = .loaded(try await parts.reads.contacts(trace: TraceID.random()))
        } catch {
            read = .failed(ContactRefusal(error))
        }
        await contactsRead()
        guard contactsReads.admits(reading) else {
            return
        }
        if case .failed(.failed(let failure)) = read, Self.isPassing(failure), case .loaded = contacts {
            contactsStale = failure
        } else {
            contacts = read
            contactsStale = nil
        }
        changed()
    }

    /// Whether `failure` says nothing about the list (no connection, no answer, a busy server), so the list read before
    /// stays shown rather than being replaced by the failure.
    static func isPassing(_ failure: NetworkFailure) -> Bool {
        switch failure {
        case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable: true
        default: false
        }
    }

    /// The account's chosen identity server, when one is chosen.
    private func identityServer() async -> IdentityServerURL? {
        guard case .server(let server) = await selection() else {
            return nil
        }
        return server
    }

    /// The account's identity server choice; none when the owner or the account data cannot be read now.
    private func selection() async -> IdentityServerSelection? {
        let session: IdentitySession
        do throws(AccountIdentityUnavailable) {
            session = try await parts.identity.session()
        } catch {
            return nil
        }
        do throws(IdentityAccessFailure) {
            return try await session.selection()
        } catch {
            return nil
        }
    }

    /// What the account is offered now, published when it changed.
    private func currentOffers() async -> ContactOffers {
        let policy = await parts.permissions.policy(trace: TraceID.random())
        let offers = ContactOffers(policy: policy, access: parts.access(), selection: await selection())
        if offers.changes != changes || offers.findMe != findMe {
            changes = offers.changes
            findMe = offers.findMe
            changed()
        }
        return offers
    }
}

/// What `ContactSettings` works with.
package struct ContactParts {
    /// The account's homeserver, which validates an address being added.
    package let homeserver: HomeserverURL
    /// Its access now: a guest has no addresses, and a guest's upgrade gives the account its addresses without a relaunch.
    package let access: () -> AccountAccess
    /// Its operations in the owner.
    package let operations: OwnerOperations
    /// What its server allows.
    package let permissions: ServerAccountPermissions
    /// Its reads (`GET /account/3pid`).
    package let reads: AccountReads
    /// The homeserver's validation-token requests.
    package let tokens: ValidationTokens
    /// Its identity features.
    package let identity: AccountIdentity
    /// The panes' authentication sheet.
    package let stages: StageResponders
    /// The hosts a typed code may go to.
    package let hosts: @Sendable () async -> ValidationHosts
    /// Opens the account page in the default browser.
    package let open: (URL) -> Void
    /// The account's user, whom a lookup of its addresses should find.
    package let user: UserId

    /// Parts of one account.
    package init(
        homeserver: HomeserverURL, access: @escaping () -> AccountAccess, operations: OwnerOperations, permissions: ServerAccountPermissions, reads: AccountReads,
        tokens: ValidationTokens, identity: AccountIdentity, stages: StageResponders, hosts: @escaping @Sendable () async -> ValidationHosts,
        open: @escaping (URL) -> Void, user: UserId
    ) {
        self.user = user
        self.homeserver = homeserver
        self.access = access
        self.operations = operations
        self.permissions = permissions
        self.reads = reads
        self.tokens = tokens
        self.identity = identity
        self.stages = stages
        self.hosts = hosts
        self.open = open
    }
}

/// What the account is offered of its addresses: adding and removing follow `contactChanges` (the OAuth account page,
/// or `m.3pid_changes`); "Let people find me" follows `contactBinding` (`m.3pid_changes` on every server) and the
/// account's identity server choice, offered at a chosen server, asked for first while the user has not chosen, and
/// absent under None (DESIGN 3.24.1).
nonisolated package struct ContactOffers: Sendable, Equatable {
    /// Adding and removing.
    package let changes: AccountActionOffer
    /// "Let people find me".
    package let findMe: FindMeOffer

    /// What `policy` offers an account of `access` whose identity server `selection` names (none when it cannot be read).
    package init(policy: AccountManagementPolicy, access: AccountAccess, selection: IdentityServerSelection?) {
        guard case .member = access else {
            changes = .needsFullAccount
            findMe = .needsFullAccount
            return
        }
        changes = AccountActionOffer(policy.contactChanges)
        switch policy.contactBinding {
        case .unknown:
            findMe = .unknown
        case .unavailable(let refusal):
            findMe = .notOffered(refusal)
        case .native, .accountManagement:
            switch selection {
            case .server(let server): findMe = .offered(server)
            case .unanswered: findMe = .askWhenNeeded
            case .disabled, .misconfigured: findMe = .noIdentityServer
            case .notYetKnown, .none: findMe = .unknown
            }
        }
    }
}

/// The account's addresses as the card shows them.
nonisolated package enum ContactList: Sendable, Equatable {
    /// Not read yet (or a guest, who has none).
    case notLoaded
    /// The server's list, in its order.
    case loaded([AccountContact])
    /// The read failed.
    case failed(ContactRefusal)
}

/// Whether "Let people find me" is offered.
nonisolated package enum FindMeOffer: Sendable, Equatable {
    /// At this identity server, the account's chosen one.
    case offered(IdentityServerURL)
    /// The user has not chosen an identity server yet: the identity question comes first (DESIGN 3.24.2).
    case askWhenNeeded
    /// The user chose no identity server (or `m.identity_server` names an unusable one).
    case noIdentityServer
    /// The server withholds binding (`m.3pid_changes` disabled).
    case notOffered(ServerRefusal)
    /// A guest has no addresses.
    case needsFullAccount
    /// Not known yet (the account data or the server's facts were not read).
    case unknown
}

/// How starting to add an address ended.
nonisolated package enum ContactStart: Sendable, Equatable {
    /// The server sent a code to type (its answer named a `submit_url`).
    case enterCode(ContactValidation)
    /// The server confirms the address by itself: the user follows its link (or answers its text), then finishes.
    case followTheLink(ContactValidation)
    /// The server refused the request.
    case refused(ContactRefusal)
    /// The server changes addresses on its account page, opened at this link; nothing was sent.
    case openedAccountPage(URL)
    /// The server does not let the user change addresses, for this reason; nothing was sent.
    case notPermittedByServer(ServerRefusal)
    /// The server's facts could not be read; nothing was sent.
    case serverFactsUnknown
    /// A guest adds no address.
    case needsFullAccount

    /// The page a validation's answer picks.
    init(_ validation: ContactValidation) {
        self = validation.session.submitURL == nil ? .followTheLink(validation) : .enterCode(validation)
    }
}

/// Why the server refused an address request, in the sheet's terms.
nonisolated package enum ContactRefusal: Sendable, Equatable {
    /// `M_THREEPID_IN_USE`: another account has the address.
    case inUse
    /// `M_THREEPID_DENIED`: the server does not accept this address.
    case denied
    /// `M_THREEPID_MEDIUM_NOT_SUPPORTED`: the server takes no addresses of this kind.
    case mediumNotSupported
    /// Any other failure, as classified.
    case failed(NetworkFailure)

    /// The refusal `failure` stands for.
    init(_ failure: NetworkFailure) {
        switch failure {
        case .rejected(let kind, _) where kind.specCode == "M_THREEPID_IN_USE": self = .inUse
        case .rejected(let kind, _) where kind.specCode == "M_THREEPID_DENIED": self = .denied
        case .rejected(let kind, _) where kind.specCode == "M_THREEPID_MEDIUM_NOT_SUPPORTED": self = .mediumNotSupported
        default: self = .failed(failure)
        }
    }
}

/// How a typed code's submission ended.
nonisolated package enum ContactCodeOutcome: Sendable, Equatable {
    /// The server answered the submission (validated, wrong code, expired, too many tries, untrusted URL, or no URL).
    case submitted(TokenSubmission)
    /// The typed code cannot be a code; nothing was sent.
    case invalid(ValidationCodeError)
    /// The submission failed.
    case failed(ContactRefusal)
}

/// How adding or removing an address ended.
nonisolated package enum ContactChangeOutcome: Sendable, Equatable {
    /// It was done; a removal says whether the identity server could unbind the address (none when not reported).
    case done(unbind: IdentityServerUnbindResult?)
    /// The server has not validated the address yet (`M_THREEPID_AUTH_FAILED`): the user follows the link first, and
    /// the session stays for another try.
    case notValidatedYet
    /// The server refused it.
    case refused(ContactRefusal)
    /// The user cancelled the authentication.
    case cancelled
    /// The server changes addresses on its account page, opened at this link; nothing was sent.
    case openedAccountPage(URL)
    /// The server does not let the user change addresses, for this reason; nothing was sent.
    case notPermittedByServer(ServerRefusal)
    /// The server's facts could not be read; nothing was sent.
    case serverFactsUnknown
    /// A guest changes no address.
    case needsFullAccount
    /// The operation ended another way, as its run says.
    case ended(OwnerOperationEnd)

    /// The outcome of a refusal before anything was sent.
    init(_ refused: ContactStart) {
        switch refused {
        case .openedAccountPage(let url): self = .openedAccountPage(url)
        case .notPermittedByServer(let refusal): self = .notPermittedByServer(refusal)
        case .needsFullAccount: self = .needsFullAccount
        case .refused(let refusal): self = .refused(refusal)
        case .serverFactsUnknown, .enterCode, .followTheLink: self = .serverFactsUnknown
        }
    }

    /// The outcome of an operation's run, with what its answer left.
    init(_ end: OwnerOperationEnd, receipt: OperationReceipt?) {
        switch end {
        case .ended(.succeeded):
            switch receipt {
            case .identityServerUnbind(let result): self = .done(unbind: result)
            case .none: self = .done(unbind: nil)
            }
        case .ended(.cancelled), .interrupted(.held):
            self = .cancelled
        case .ended(.failed(.rejected(let code), _)):
            switch code.rawValue {
            case "M_THREEPID_AUTH_FAILED": self = .notValidatedYet
            case "M_THREEPID_IN_USE": self = .refused(.inUse)
            case "M_THREEPID_DENIED": self = .refused(.denied)
            default: self = .ended(end)
            }
        case .ended(.failed(.notPermittedByServer, _)):
            self = .notPermittedByServer(.capability(.threePidChanges))
        case .ended, .interrupted(.mayHaveLeft), .notOwned, .storeUnreadable:
            self = .ended(end)
        }
    }
}

/// How starting "Let people find me" ended.
nonisolated package enum FindMeStart: Sendable, Equatable {
    /// The identity server opened this validation session; the user confirms it, then finishes.
    case validating(IdentityValidationSession)
    /// Not offered now, as `findMe` says.
    case notOffered(FindMeOffer)
    /// The identity server or the account's choice refused it.
    case identityServerRefused(IdentityAccessFailure)
    /// Another process owns the account now.
    case ownerUnavailable
}

/// How binding or unbinding an address ended.
nonisolated package enum FindMeOutcome: Sendable, Equatable {
    /// It was done.
    case done
    /// The identity server did not accept the code.
    case wrongCode
    /// Not offered now, as `findMe` says.
    case notOffered(FindMeOffer)
    /// The identity server or the account's choice refused it.
    case identityServerRefused(IdentityAccessFailure)
    /// Another process owns the account now.
    case ownerUnavailable
    /// The user cancelled the authentication.
    case cancelled
    /// The operation ended another way, as its run says (a homeserver that refuses binding ends with its code).
    case ended(OwnerOperationEnd)

    /// The outcome of a bind's or unbind's run.
    init(_ end: OwnerOperationEnd) {
        switch end {
        case .ended(.succeeded): self = .done
        case .ended(.cancelled), .interrupted(.held): self = .cancelled
        case .ended, .interrupted(.mayHaveLeft), .notOwned, .storeUnreadable: self = .ended(end)
        }
    }
}
