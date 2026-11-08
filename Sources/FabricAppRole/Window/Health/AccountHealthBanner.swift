package import FabricStore
package import FabricAPI
package import FabricAccount
package import AppKit
package import FabricCore
internal import FabricE2EE
package import FabricPresentation
package import FabricRuntime
package import FabricUI
internal import os

/// The one banner above the timeline for the shown account (ES 1.8.11): FabricUI's `HealthBannerModel` fed with the
/// account's facts whenever one changes, and its view in the pane's banner area while a banner is selected.
///
/// | Fact | Source |
/// |---|---|
/// | Session | `SessionModel` over the registry, EI's credential source and the composition's `RestrictionBoard` |
/// | Delivery | the process's `HealthBoard` for the account (storage, integrity, ownership, sealing key, sync, poster, the shared permission), and the agent's registration while background delivery is on (approval, not running) |
/// | Connectivity | the network path of PN's system events: offline from the instant the path was lost |
/// | Identity | the security overview's `OwnIdentityState` |
///
/// Nothing is read before `start()` (after the first frame, ES 1.9). The model picks the most severe banner and waits
/// out the offline grace period itself.
///
/// ```swift
/// let health = AccountHealthBanner(account: key, inputs: inputs, security: { settings.security }, actions: actions)
/// health.changed = { session.bannerChanged() }
/// health.start()
/// ```
package final class AccountHealthBanner {
    /// The banner's model.
    package let model: HealthBannerModel
    /// The banner's view controller, built with the first banner (no SwiftUI view precedes the first frame, C83).
    private var hosted: NSViewController?
    /// Carries out the banner's button.
    private let actions: any BannerActions
    /// The account.
    private let account: AccountKey
    /// Where the facts come from.
    private let inputs: HealthInputs
    /// The account's session, followed from `start()` on.
    private var session: SessionModel?
    /// Gives the account's security overview (shared with the security pane), read from `start()` on.
    private let securitySource: () -> SecurityModel
    /// The account's security overview, once started.
    private var security: SecurityModel?
    /// The facts as last read.
    private var delivery = DeliveryHealth.healthy
    /// The network path as last reported.
    private var connectivity = ConnectivityFact.online
    /// The listeners.
    private let tasks = ModelTasks()
    /// Whether `start()` ran.
    private var started = false
    /// Called when the selected banner changed.
    package var changed: () -> Void = {}
    /// The account's session as last read (`active` until read), which the window's locked state follows.
    package private(set) var presentation = SessionPresentation.active
    /// Called when `presentation` changed.
    package var presentationChanged: (SessionPresentation) -> Void = { _ in }
    /// The selection last shown.
    package private(set) var selection = BannerSelection.none

    /// The banner of `account` over `inputs`, its identity from the overview `security` gives, its button carried out
    /// by `actions`.
    ///
    /// The presentation starts from the lock the composition's restriction board holds for the account, which it reads
    /// from the registry before the first frame, so a window showing a locked account after a relaunch is locked from
    /// its first frame ([S20], DESIGN.md 3.3.5) rather than once the session's registry read lands.
    package init(account: AccountKey, inputs: HealthInputs, security: @escaping () -> SecurityModel, actions: any BannerActions) {
        self.account = account
        self.inputs = inputs
        securitySource = security
        self.actions = actions
        model = HealthBannerModel(time: inputs.time)
        if case .restricted(.locked, _) = inputs.restrictions.report(of: account) {
            presentation = .restricted(.locked)
        }
    }

    /// Starts following the account's facts.
    package func start() {
        guard !started else {
            return
        }
        started = true
        security = securitySource()
        session = SessionModel(
            account: account,
            facts: RegistrySessionFacts(
                registry: inputs.registry, credentials: inputs.credentials, signals: inputs.signals, restrictions: inputs.restrictions),
            removal: JournalSessionRemoval(journal: inputs.journal))
        observeModels()
        let board = inputs.board
        let account = account
        let changes = board.changes()
        let agents = inputs.agent.changes()
        let events = inputs.systemEvents.events()
        tasks.spawn { [weak self] in
            await self?.readDelivery()
            for await snapshot in changes where snapshot.account == account {
                await self?.readDelivery()
            }
        }
        tasks.spawn { [weak self] in
            for await _ in agents {
                await self?.readDelivery()
            }
        }
        tasks.spawn { [weak self] in
            for await event in events {
                guard case .path(let status) = event else {
                    continue
                }
                self?.pathChanged(status)
            }
        }
    }

    /// The banner's view while a banner is selected.
    package var view: NSView? {
        guard case .banner = selection else {
            return nil
        }
        if let hosted {
            return hosted.view
        }
        let made = FormHosting.healthBanner(model, actions: actions)
        hosted = made
        return made.view
    }

    /// Reads the account's delivery health, with the agent's registration problems while background delivery is on.
    private func readDelivery() async {
        let health = await inputs.board.health(of: account)
        let preference: BackgroundDeliveryPreference
        switch try? await inputs.preferences.backgroundDelivery() {
        case .some(.known(let known)): preference = known
        case .some(.unrecognized), .none: preference = .off
        }
        delivery = Self.delivery(health, agent: inputs.agent.reading, preference: preference)
        refresh()
    }

    /// The delivery fact: the board's problem first; a healthy board with background delivery on and an agent the
    /// registrar found unable to run reports the agent's problem (PN 1.10.1: agent problems are delivery problems).
    package static func delivery(_ health: DeliveryHealth, agent: AgentStatusReading, preference: BackgroundDeliveryPreference) -> DeliveryHealth {
        guard case .on = preference, case .state(let state) = agent else {
            return health
        }
        switch (health, state) {
        case (.degraded, _):
            return health
        case (.healthy, .needsApproval), (.catchingUp, .needsApproval), (.healthy, .notRunning), (.catchingUp, .notRunning):
            guard case .unavailable(let problem) = state.availability else {
                return health
            }
            return .degraded(problem)
        case (.healthy, _), (.catchingUp, _):
            return health
        }
    }

    /// The network path changed: offline from now, or online again.
    private func pathChanged(_ status: PathStatus) {
        switch (status, connectivity) {
        case (.unsatisfied, .online): connectivity = .offline(since: inputs.time.continuousNow)
        case (.unsatisfied, .offline): return
        case (.satisfied, _): connectivity = .online
        }
        refresh()
    }

    /// Follows the session and the security overview through Observation.
    private func observeModels() {
        withObservationTracking {
            _ = session?.state
            _ = security?.content
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.observeModels()
                }
            }
        }
        refresh()
    }

    /// Hands the current facts to the model and tells the session when the selected banner changed.
    private func refresh() {
        let sessionFact: SessionPresentation =
            switch session?.state {
            case .some(.account(let presentation)): presentation
            case .some(.loading), .none: presentation
            case .some(.notRegistered), .some(.registryUnreadable): .active
            }
        let identity: OwnIdentityState =
            switch security?.content {
            case .some(.loaded(let overview)), .some(.failedKeeping(let overview, _)): overview.identity
            case .some(.loading), .some(.failed), .none: .loading
            }
        model.update(BannerFacts(session: sessionFact, delivery: delivery, connectivity: connectivity, identity: identity, now: inputs.time.continuousNow))
        if sessionFact != presentation {
            presentation = sessionFact
            presentationChanged(sessionFact)
        }
        followSelection()
    }

    /// Tells the session when the model's selection changed (the model also re-selects by itself after the offline
    /// grace period).
    private func followSelection() {
        let next = withObservationTracking {
            model.state
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.followSelection()
                }
            }
        }
        guard next != selection else {
            return
        }
        selection = next
        changed()
    }
}

/// Where the banner's facts come from: the process's health board, registry, credential source, signals, restriction
/// board, logout journal, background-delivery preference, agent registration, system events and clocks.
package struct HealthInputs {
    /// The process's delivery health.
    package let board: HealthBoard
    /// The account registry.
    package let registry: AccountRegistry
    /// EI's credential source.
    package let credentials: any CredentialSource
    /// The process's signals.
    package let signals: any ProcessSignals
    /// The composition's one restriction board (CR-W12-72).
    package let restrictions: RestrictionBoard
    /// The logout journal.
    package let journal: RegistryJournalRunner
    /// The background-delivery preference.
    package let preferences: DevicePreferences
    /// The agent registration as last seen.
    package let agent: AgentStatusBoard
    /// Sleep, wake, session and network path changes.
    package let systemEvents: any SystemEvents
    /// The process's clocks.
    package let time: TimeSource

    /// Inputs of their values.
    package init(
        board: HealthBoard, registry: AccountRegistry, credentials: any CredentialSource, signals: any ProcessSignals,
        restrictions: RestrictionBoard, journal: RegistryJournalRunner, preferences: DevicePreferences, agent: AgentStatusBoard,
        systemEvents: any SystemEvents, time: TimeSource
    ) {
        self.board = board
        self.registry = registry
        self.credentials = credentials
        self.signals = signals
        self.restrictions = restrictions
        self.journal = journal
        self.preferences = preferences
        self.agent = agent
        self.systemEvents = systemEvents
        self.time = time
    }
}
