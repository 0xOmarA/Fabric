internal import FabricStore
package import FabricCore
internal import Observation

/// One account's session as the banner, the sign-in surfaces and the retired-session sheet render it (ES 1.4.2,
/// 1.8.11).
///
/// The model reads `SessionFacts` off the main actor and derives `SessionPresentation`; it reads again on every
/// credential change (a new generation, or credentials readable again after a locked Keychain), on every registry
/// change (`accountsChanged`) and on every change of the account's restriction (CR-W12-72). Reads finish out of order, so a read applies only when no later read has
/// applied (Law 19). The actions it offers follow the state: re-authentication only for a soft logout, the
/// retired-session review only for a retired store, and nothing that signs in while credentials are merely
/// unavailable (C56). The model deletes nothing; the sheet's confirmed removal is the only path to deletion (C59).
///
/// ```swift
/// let session = SessionModel(account: key, facts: facts, removal: JournalSessionRemoval(journal: journal))
/// if session.actions.contains(.reviewRetiredSession) { session.presentRetiredSessionSheet() }
/// ```
package final class SessionModel: Observable {
    /// The account.
    package let account: AccountKey
    /// Where facts come from.
    private let facts: any SessionFactsSource
    /// The confirmed removal of a retired session.
    private let removal: any SessionRemoval
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The listener tasks.
    private let tasks = ModelTasks()
    /// The number of the last read started.
    private var lastRead: UInt64 = 0
    /// The number of the read whose result is shown.
    private var shownRead: UInt64 = 0
    /// The state as last read.
    private var storedState = SessionModelState.loading
    /// The retired-session sheet, when shown.
    private var storedSheet = SessionSheet.hidden
    /// The restriction as last read.
    private var storedRestriction = RestrictionFact.unrestricted

    /// A model for `account`: it subscribes to both change streams first, then reads.
    package init(account: AccountKey, facts: any SessionFactsSource, removal: any SessionRemoval) {
        self.account = account
        self.facts = facts
        self.removal = removal
        let credentialChanges = facts.credentialChanges(of: account)
        let signals = facts.processSignals()
        let restrictionChanges = facts.restrictionChanges()
        tasks.spawn { [weak self] in
            for await _ in credentialChanges {
                await self?.reload()
            }
        }
        tasks.spawn { [weak self] in
            for await signal in signals where signal == .accountsChanged {
                await self?.reload()
            }
        }
        tasks.spawn { [weak self] in
            for await changed in restrictionChanges where changed == account {
                await self?.reload()
            }
        }
        tasks.spawn { [weak self] in
            await self?.reload()
        }
    }

    /// Stops following the account's credentials, the process's signals and the restrictions (the account left).
    package func stop() {
        tasks.cancelAll()
    }

    /// The listeners still running (tests check it returns to zero once stopped).
    package var runningTasks: Int {
        tasks.count
    }

    /// The session state as last read.
    package var state: SessionModelState {
        registrar.access(self, keyPath: \.state)
        return storedState
    }

    /// The account's restriction as last read, with the server's reason, which the locked views and the suspended card
    /// quote (DESIGN 3.20.5, 3.20.6); `state` says only which restriction applies.
    package var restriction: RestrictionFact {
        registrar.access(self, keyPath: \.restriction)
        return storedRestriction
    }

    /// The retired-session sheet, when shown.
    package var sheet: SessionSheet {
        registrar.access(self, keyPath: \.sheet)
        return storedSheet
    }

    /// What the session surfaces offer in the current state.
    package var actions: [SessionAction] {
        switch state {
        case .account(.softLoggedOut): [.reauthenticateSameDevice]
        case .account(.deviceRevoked), .account(.retired): [.reviewRetiredSession]
        case .account(.active), .account(.credentialsUnavailable), .account(.restricted), .account(.signingOut),
            .account(.signingIn), .account(.unsupportedStage), .loading, .notRegistered, .registryUnreadable:
            []
        }
    }

    /// Reads the facts and shows them unless a later read was shown first.
    package func reload() async {
        lastRead &+= 1
        let number = lastRead
        let lookup = await facts.lookup(account)
        guard number > shownRead else {
            return
        }
        shownRead = number
        let restriction: RestrictionFact =
            switch lookup {
            case .registered(let facts): facts.restriction
            case .notRegistered, .registryUnreadable: .unrestricted
            }
        if restriction != storedRestriction {
            registrar.withMutation(of: self, keyPath: \.restriction) {
                storedRestriction = restriction
            }
        }
        let next = SessionModelState(lookup)
        guard next != storedState else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.state) {
            storedState = next
        }
        if case .shown = storedSheet, !actions.contains(.reviewRetiredSession) {
            setSheet(.hidden)
        }
    }

    /// Shows the retired-session sheet; does nothing unless the store is retired.
    package func presentRetiredSessionSheet() {
        guard actions.contains(.reviewRetiredSession), case .hidden = storedSheet else {
            return
        }
        setSheet(.shown(RetiredSessionSheet(account: account, removal: removal)))
    }

    /// Hides the sheet without acting on it.
    package func hideSheet() {
        setSheet(.hidden)
    }

    /// Replaces the sheet.
    private func setSheet(_ sheet: SessionSheet) {
        registrar.withMutation(of: self, keyPath: \.sheet) {
            storedSheet = sheet
        }
    }
}

/// What the session model shows.
package enum SessionModelState: Equatable {
    /// The first read has not finished.
    case loading
    /// The account's session state.
    case account(SessionPresentation)
    /// The registry holds no row: the account's logout finished.
    case notRegistered
    /// The registry cannot be read; nothing is concluded from that (C56).
    case registryUnreadable(StoreUnavailability)

    /// The state of a lookup.
    init(_ lookup: SessionLookup) {
        switch lookup {
        case .registered(let facts): self = .account(SessionPresentation(facts))
        case .notRegistered: self = .notRegistered
        case .registryUnreadable(let reason): self = .registryUnreadable(reason)
        }
    }
}

/// An action the session surfaces offer.
package enum SessionAction: Equatable {
    /// Sign in again as the same user and device, keeping store and keys (soft logout, A5).
    case reauthenticateSameDevice
    /// Open the retired-session sheet: sign in with a new device, keep the old store for history, or remove it.
    case reviewRetiredSession
}

/// Whether the retired-session sheet is shown.
package enum SessionSheet {
    /// Not shown.
    case hidden
    /// Shown, with its model.
    case shown(RetiredSessionSheet)
}
