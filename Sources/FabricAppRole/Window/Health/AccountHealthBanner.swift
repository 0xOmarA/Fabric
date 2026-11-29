package import FabricStore
package import FabricAPI
package import FabricAccount
internal import AppKit
package import FabricCore
internal import FabricE2EE
package import FabricPresentation
package import FabricRuntime
package import FabricUI
internal import Foundation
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
/// out the offline grace period itself. The delivery facts reach the model through a `DeliveryNoticeHold`: a delivery
/// state is drawn only once it has held for `DeliveryNoticeHold.settle` and stays at least `minimumShown`, so a health
/// that flips and flips back draws no card, line or banner and announces nothing. The account's opening wait (a
/// session read of "interaction required" alone, `HealthBanner.waitsForOpening`) reaches it through an
/// `OpeningWaitHold`: its line shows once the wait has lasted a second and stays at least a second. One wake serves both
/// holds.
///
/// ```swift
/// let health = AccountHealthBanner(account: key, inputs: inputs, security: { settings.security }, actions: actions)
/// health.changed = { session.bannerChanged() }
/// health.start()
/// ```
package final class AccountHealthBanner {
    /// The banner's model.
    package let model: HealthBannerModel
    /// Carries out the banner's buttons.
    package let actions: any BannerActions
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
    /// The delivery facts read from the board, held before the window shows them.
    private var hold = DeliveryNoticeHold()
    /// The account's opening wait, held before the window shows it.
    private var openingHold = OpeningWaitHold.openingWait()
    /// When the delivery hold's next decision is due, absent while none waits.
    private var deliveryDue: ContinuousClock.Instant?
    /// When the opening hold's next decision is due, absent while none waits.
    private var openingDue: ContinuousClock.Instant?
    /// Wakes both holds at the earlier instant either's next decision is due.
    private let holdWake = ModelTasks()
    /// The clock the hold is read on.
    private let clock: OpenedClock
    /// The board's delivery health as the hold shows it: what the notifications pane says (`AccountSettings`), so no place
    /// in the app reacts to a health that came and went.
    package private(set) var heldHealth = DeliveryHealth.healthy
    /// Called whenever `heldHealth` changed.
    package var heldHealthChanged: () -> Void = {}
    /// Whether the window shows the sheet of an encryption action begun over it, where a new recovery key shows with I
    /// Saved It: the reminder that the key is not saved waits meanwhile (N28M-23: the banner under the Your recovery key
    /// sheet already said the key was not saved). A key kept with no sheet up still has its reminder.
    package var encryptionSheetShows = false {
        didSet {
            if encryptionSheetShows != oldValue {
                refresh()
            }
        }
    }
    /// The delivery health of the latest read of the board that landed, before the hold: what the hold is timing now.
    /// Tests wait for it before they move the clock by the hold, since the hold starts when the read lands, not when the
    /// board changed.
    package private(set) var lastRead = DeliveryHealth.healthy
    /// The facts as last shown.
    private var delivery = DeliveryHealth.healthy
    /// Every delivery problem as last read, the ones `delivery` hides included.
    private var problems: [DeliveryProblem] = []
    /// The refused changes of the person's settings the footer says, oldest first: one per setting, the latest refusal's.
    private var refusals: [RefusedChange] = []
    /// Failed forwards the sidebar owns after their source card closes, oldest first.
    private var forwardFailures: [FailedForward] = []

    /// One failed operation and the remedy that still belongs to it.
    private struct FailedForward {
        /// The identity shared by the display, dismissal and retry.
        let id: UUID
        /// The reason and confirmed destination as the sidebar says them.
        let text: String
        /// Repeats only the work of this operation, after another eligibility check.
        let retry: (() -> Void)?
    }
    /// The catch-up's progress as last read.
    private var catchingUp: CatchUpProgress?
    /// The network path as last reported.
    private var connectivity = ConnectivityFact.online
    /// Called when the network path goes or comes back, so the window's call items follow it: Join answers nothing
    /// offline (3.25.1, 3.25.2).
    package var connectivityChanged: () -> Void = {}

    /// Whether the network path is gone: the placing items and Join are disabled (3.25.1).
    package var isOffline: Bool {
        if case .offline = connectivity { true } else { false }
    }

    /// How the account stands towards a call ringing for it (`RingResponse`): whether it can send and whether it is
    /// online. Told to `ringStandingChanged` at once whenever it changes, before the window hears of any change.
    package var ringStanding: RingStanding {
        RingStanding(sending: sending, connection: isOffline ? .offline : .online)
    }
    /// Called when `ringStanding` changed, so the account's ring mirror, the header's Join and Window › Answer Call and
    /// Decline Call follow it.
    package var ringStandingChanged: () -> Void = {}
    /// The standing last told to `ringStandingChanged`.
    private var toldRingStanding = RingStanding.ready

    /// Whether the account can send anything now (DESIGN.md 3.25.3, 3.29.6): not while the server locked or suspended it
    /// (as this process's board or the registry last learned), its sign-in ended (signed out, asked to sign in again,
    /// its device revoked or its store retired, signing in or out), its secrets cannot be read, or a newer Fabric wrote
    /// its store. A registry that cannot be read leaves the decision to the server.
    ///
    /// The account's opening wait (`HealthBanner.waitsForOpening`: this process has not opened the account's store yet)
    /// counts only once the window shows it (`OpeningWaitHold`); until then it reads as a session not read yet. Right
    /// after a launch the first session read can land before the store is opened, and a mirror shown for a ring was taken
    /// away and drawn again a moment later, its Join and Window › Answer Call with it.
    package var sending: AccountSending {
        guard case .unrestricted = restriction, !storeIsNewer else {
            return .cannotSend
        }
        let presentation: SessionPresentation? =
            switch session?.state {
            case .some(.account(let presentation)) where HealthBanner.waitsForOpening(presentation) && !openingHold.shown: loadingFact
            case .some(.account(let presentation)): presentation
            case .some(.loading), .none: loadingFact
            case .some(.notRegistered): nil
            case .some(.registryUnreadable): .active
            }
        return presentation == .active ? .maySend : .cannotSend
    }

    /// The account's session as last read, nil before the health started: what `sending` and the banners read.
    package var sessionState: SessionModelState? {
        session?.state
    }
    /// Called when `storeIsNewer` changes, so the room pane follows it.
    package var storeStandingChanged: () -> Void = {}

    /// Whether the account's store was written by a newer version of Fabric (`StorageProblem.readOnly`): this build may
    /// not own or write it, so nothing can be sent, and the room pane shows why in place of the message box.
    package var storeIsNewer: Bool {
        Self.storeIsNewer(problems)
    }

    /// Whether `problems` hold a store written by a newer version.
    package static func storeIsNewer(_ problems: [DeliveryProblem]) -> Bool {
        problems.contains { problem in
            if case .storageUnavailable(.readOnly) = problem { true } else { false }
        }
    }
    /// Whether the account is a full one now (a guest has no identity or recovery to be reminded of).
    private let fullAccount: () -> Bool

    /// The listeners.
    private let tasks = ModelTasks()
    /// Whether `start()` ran.
    private var started = false
    /// Whether `stop()` ran: no hold is woken again, whatever refreshes the facts after it.
    private var stopped = false
    /// Called when the selected banner changed.
    package var changed: () -> Void = {}
    /// The selection last shown.
    package private(set) var selection = BannerSelection.none
    /// The card and the footer's lines last shown (DESIGN.md 3.20.1).
    package private(set) var tiers = HealthTiers.none
    /// The restriction last told to the window.
    private var shownRestriction = RestrictionFact.unrestricted
    /// The number of the latest read of the delivery facts: the board's changes and the agent's are read by two loops side
    /// by side, so a read that lands after a later one started is dropped and an older health never replaces a newer one.
    private var deliveryReading = 0
    /// Runs once the delivery facts were read and before they land (`readDelivery`); nothing in the app. Tests hold a read
    /// here, as a busy Mac would, and let a later read land first.
    package var deliveryRead: @MainActor () async -> Void = {}

    /// The banner of `account` over `inputs`, its identity from the overview `security` gives, its button carried out
    /// by `actions`.
    package init(
        account: AccountKey, inputs: HealthInputs, security: @escaping () -> SecurityModel, actions: any BannerActions,
        fullAccount: @escaping () -> Bool = { false }
    ) {
        self.fullAccount = fullAccount
        self.account = account
        self.inputs = inputs
        securitySource = security
        self.actions = actions
        model = HealthBannerModel(time: inputs.time, reminders: inputs.reminders, account: account.rawValue)
        clock = .continuous(of: inputs.time)
    }

    /// Stops following the account's facts (the account left): its listeners, the hold's wake, the model's grace wait and
    /// its session's end; a reading still in flight is dropped when it finishes, and a later start does nothing.
    package func stop() {
        started = true
        stopped = true
        forwardFailures.removeAll()
        tasks.cancelAll()
        holdWake.cancelAll()
        model.stop()
        session?.stop()
    }

    /// The listeners still running, the model's grace wait and the session's included (tests check it returns to zero
    /// once stopped).
    package var runningTasks: Int {
        tasks.count + holdWake.count + model.runningTasks + (session?.runningTasks ?? 0)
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
        let changes = board.detailChanges()
        let agents = inputs.agent.changes()
        let events = inputs.systemEvents.events()
        let restrictions = inputs.restrictions.changes()
        tasks.spawn { [weak self] in
            await self?.readDelivery()
            for await changed in changes where changed == account {
                await self?.readDelivery()
            }
        }
        tasks.spawn { [weak self] in
            for await _ in agents {
                await self?.readDelivery()
            }
        }
        // The window's locked state follows the board itself: a lock reported while another state shows over it (a soft
        // logout, credentials that need the user) changes neither the session's state nor the card.
        tasks.spawn { [weak self] in
            for await changed in restrictions where changed == account {
                self?.changed()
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

    /// The account's lock or suspension and the server's reason: what this process's restriction board reported, else
    /// what the session read from the registry, where another process (the agent, while it owns the account) stores a
    /// lock it learned. The board seeds itself from the registry only at launch, so without the registry's read a lock
    /// stored later by another process would leave the window drawing the list and a live composer (DESIGN.md 3.20.6).
    package var restriction: RestrictionFact {
        inputs.restrictions.report(of: account) ?? session?.restriction ?? .unrestricted
    }

    /// The user closed the card of `banner`: it no longer ranks this launch (3.20.4).
    package func dismiss(_ banner: HealthBanner) {
        if case .changeNotSaved(let change) = banner {
            refusals.removeAll { $0 == change }
            refresh()
            return
        }
        if case .forwardFailure(let notice) = banner {
            forwardFailures.removeAll { $0.id == notice.id }
            refresh()
            return
        }
        model.dismiss(banner)
    }

    /// Keeps a forward's result here until the person retries or dismisses it.
    func rememberForwardFailure(id: UUID, text: String, retry: (() -> Void)?) {
        guard !stopped else { return }
        forwardFailures.removeAll { $0.id == id }
        forwardFailures.append(FailedForward(id: id, text: text, retry: retry))
        refresh()
    }

    /// Claims one failed forward before running its retry, so another press cannot submit the same copy.
    func retryForward(_ id: UUID) {
        guard sending == .maySend, let index = forwardFailures.firstIndex(where: { $0.id == id }),
            let retry = forwardFailures[index].retry
        else { return }
        forwardFailures.remove(at: index)
        refresh()
        retry()
    }

    /// The server refused `change` while no pane followed it: the footer says it until the person closes it, in place of
    /// an earlier refusal of the same setting (`RefusedSettingEdits`).
    package func refused(_ change: RefusedChange) {
        refusals.removeAll { $0.setting == change.setting }
        refusals.append(change)
        refresh()
    }

    /// Reads the account's delivery health and every problem beside it, with the agent's registration problems while
    /// background delivery is on. Reads run side by side (one at each change of the board, one at each change of the
    /// agent) and may land in any order: only the latest one started is kept.
    private func readDelivery() async {
        deliveryReading += 1
        let reading = deliveryReading
        let health = await inputs.board.health(of: account)
        let boardProblems = await inputs.board.problems(of: account)
        let progress = await inputs.board.catchUp(of: account)
        let preference = Self.backgroundPreference(try? await inputs.preferences.backgroundDelivery())
        let facts = DeliveryNoticeFacts(
            health: health, delivery: Self.delivery(health, agent: inputs.agent.reading, preference: preference),
            problems: Self.problems(boardProblems, agent: inputs.agent.reading, preference: preference), catchingUp: progress)
        await deliveryRead()
        // The banner may have stopped while the reads were awaited: a cancelled listener's reading still finishes.
        guard !stopped, deliveryReading == reading else {
            return
        }
        lastRead = facts.delivery
        deliveryDue = hold.read(facts, at: inputs.time.continuousNow)
        showHeld()
    }

    /// Hands the facts the delivery hold shows to the model when they changed, and wakes the holds at the earlier of their
    /// next decisions; nothing once stopped.
    private func showHeld() {
        guard !stopped else {
            return
        }
        let shown = hold.shown
        if shown.health != heldHealth {
            heldHealth = shown.health
            heldHealthChanged()
        }
        if shown.delivery != delivery || shown.problems != problems || shown.catchingUp != catchingUp {
            let wasNewer = storeIsNewer
            delivery = shown.delivery
            problems = shown.problems
            catchingUp = shown.catchingUp
            refresh()
            if storeIsNewer != wasNewer {
                storeStandingChanged()
            }
        }
        wakeHolds()
    }

    /// Wakes both holds at the earlier of their next decisions, replacing any earlier wake: each decides again, the
    /// opening line follows its hold, and the delivery facts `showHeld()`. Nothing is woken once stopped: the session's
    /// last change after the account left refreshes the facts, and a wake armed then would outlive the account.
    private func wakeHolds() {
        holdWake.cancelAll()
        guard !stopped, let next = [deliveryDue, openingDue].compactMap({ $0 }).min() else {
            return
        }
        let wait = next - inputs.time.continuousNow
        let clock = clock
        holdWake.spawn(tracked: inputs.time.activity, "health.deliveryHold") { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: max(wait, .zero))
            } catch {
                return
            }
            guard let self else {
                return
            }
            let now = self.inputs.time.continuousNow
            let opening = self.openingHold.shown
            self.deliveryDue = self.hold.decide(at: now)
            self.openingDue = self.openingHold.decide(at: now)
            if self.openingHold.shown != opening {
                self.refresh()
            }
            self.showHeld()
        }
    }

    /// The background-delivery preference the banner judges by: a code a newer build wrote is off, as the agent treats
    /// it; one that could not be read (nil) is its default, on, so the helper's problems show rather than hide behind an
    /// "off" nobody chose.
    package static func backgroundPreference(_ reading: PreferenceReading?) -> BackgroundDeliveryPreference {
        switch reading {
        case .known(let known)?: known
        case .unrecognized?: .off
        case nil: .on
        }
    }

    /// Every delivery problem: the board's, and the agent's registration problem while background delivery is on and
    /// the registrar found the agent unable to run or is putting this build's in place of another build's
    /// (`agentOutdated`, PN 1.4) (PN 1.10.1), whatever else the board holds.
    package static func problems(_ board: [DeliveryProblem], agent: AgentStatusReading, preference: BackgroundDeliveryPreference) -> [DeliveryProblem] {
        guard case .on = preference, case .state(let state) = agent, case .unavailable(let problem) = state.availability, !board.contains(problem) else {
            return board
        }
        switch state {
        case .needsApproval, .notRunning, .updating: return board + [problem]
        default: return board
        }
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
        case (.healthy, .needsApproval), (.catchingUp, .needsApproval), (.healthy, .notRunning), (.catchingUp, .notRunning), (.healthy, .updating),
            (.catchingUp, .updating):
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
        case (.satisfied, .online):
            refresh()
            return
        case (.satisfied, .offline): connectivity = .online
        }
        refresh()
        connectivityChanged()
    }

    /// Follows the session and the security overview through Observation. A change of the account's restriction tells
    /// the window even when no card or line changes, since the lock draws the window's locked state, not a card.
    private func observeModels() {
        let restriction = withObservationTracking {
            _ = session?.state
            _ = security?.content
            return restriction
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    guard let self, !self.stopped else {
                        return
                    }
                    self.observeModels()
                }
            }
        }
        refresh()
        if restriction != shownRestriction {
            shownRestriction = restriction
            changed()
        }
    }

    /// The session's fact before its first registry read: the lock the composition's restriction board holds for the
    /// account, which it reads from the registry before the first frame, so a locked account is locked from the first
    /// frame after a relaunch ([S20], DESIGN.md 3.3.5, 3.20.6), and active otherwise.
    private var loadingFact: SessionPresentation {
        if case .restricted(.locked, _) = inputs.restrictions.report(of: account) { .restricted(.locked) } else { .active }
    }

    /// Hands the current facts to the model and tells the session when the selected banner changed; nothing once stopped,
    /// so the model starts no grace wait and the opening hold no wake for an account that left.
    private func refresh() {
        guard !stopped else {
            return
        }
        let sessionFact: SessionPresentation =
            switch session?.state {
            case .some(.account(let presentation)): presentation
            case .some(.loading), .none: loadingFact
            case .some(.notRegistered), .some(.registryUnreadable): .active
            }
        let overview: SecurityOverview? =
            switch security?.content {
            case .some(.loaded(let overview)), .some(.failedKeeping(let overview, _)): overview
            case .some(.loading), .some(.failed), .none: nil
            }
        let identity = overview?.identity ?? .loading
        let encryption = overview.flatMap {
            fullAccount()
                ? EncryptionSetup(
                    recovery: $0.recovery, recoveryKeyNotSaved: $0.recoveryKeyNotSaved && !encryptionSheetShows, keys: $0.keyStorage,
                    identitySetupWaitsForYou: $0.identityPublishing == .waitingForYou(answerable: true))
                : nil
        }
        let opening = openingHold.shown
        let due = openingHold.read(HealthBanner.waitsForOpening(sessionFact), at: inputs.time.continuousNow)
        let mayRetry = sending == .maySend
        model.update(
            BannerFacts(
                session: sessionFact, delivery: delivery, connectivity: connectivity, identity: identity, now: inputs.time.continuousNow, problems: problems,
                catchingUp: catchingUp, encryption: encryption, opening: openingHold.shown, refusals: refusals,
                forwardFailures: forwardFailures.map {
                    ForwardFailureNotice(id: $0.id, text: $0.text, offersRetry: mayRetry && $0.retry != nil)
                }))
        followSelection()
        tellRingStanding()
        if due != openingDue || openingHold.shown != opening {
            openingDue = due
            wakeHolds()
        }
    }

    /// Tells `ringStandingChanged` when the account's standing towards its rings changed since it was last told.
    private func tellRingStanding() {
        let standing = ringStanding
        guard standing != toldRingStanding else {
            return
        }
        toldRingStanding = standing
        ringStandingChanged()
    }

    /// Tells the session when the model's selection or tiers changed (the model also re-selects by itself after the
    /// offline grace period).
    private func followSelection() {
        let (next, nextTiers) = withObservationTracking {
            (model.state, model.tiers)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    guard let self, !self.stopped else {
                        return
                    }
                    self.followSelection()
                }
            }
        }
        guard next != selection || nextTiers != tiers else {
            return
        }
        selection = next
        tiers = nextTiers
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
    /// Where the encryption reminders each account closed are kept across launches.
    package let reminders: any ClosedReminders

    /// Inputs of their values; closed reminders in memory unless `reminders` keeps them.
    package init(
        board: HealthBoard, registry: AccountRegistry, credentials: any CredentialSource, signals: any ProcessSignals,
        restrictions: RestrictionBoard, journal: RegistryJournalRunner, preferences: DevicePreferences, agent: AgentStatusBoard,
        systemEvents: any SystemEvents, time: TimeSource, reminders: any ClosedReminders = MemoryClosedReminders()
    ) {
        self.reminders = reminders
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

