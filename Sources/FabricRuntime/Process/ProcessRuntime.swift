package import FabricAccount
package import FabricCore
internal import FabricNet
internal import FabricNotify
internal import FabricStore
internal import FabricSync
internal import os
internal import Synchronization

/// One process's runtime, the same code in both roles and in the test host (`ProcessRuntime(role:)`, backbone 1.1;
/// PN 1.2.5): it runs the ownership of every account the registry lists, the logout journal, the custody retry on
/// late Keychain answers (EI 1.6), the cross-process signals, the operating-system events, the safety pass, the permission monitor, the launch-time prefix sweep, and
/// in the agent the status rows of `agent.sqlite` and the health notices shown while the app is closed (PN 1.10.3).
///
/// The role decides only priority (the app owns every account while it runs, the agent only while no app holds
/// `app.lock`), the attention source (the app's facts, none in the agent), presence (`online` or `offline` on
/// `/sync`), the drain policy, and the response routing, which the role's composition root wires around the
/// runtime with `accounts`.
///
/// ```swift
/// let runtime = try ProcessRuntime(environment: environment, agentStatus: .reading(agentStore))
/// group.addTask { await runtime.run() }
/// await runtime.quit(.terminating)            // applicationShouldTerminate, SIGTERM
/// ```
package actor ProcessRuntime {
    /// The 5-minute safety pass, in awake time (backbone 2.5, 4.2; PN 1.15).
    package static let safetyInterval: Duration = .seconds(300)

    /// The environment.
    package nonisolated let environment: RuntimeEnvironment
    /// The ownership coordinator.
    package nonisolated let coordinator: OwnershipCoordinator
    /// Each account's readers and inbox for the rest of the process.
    package nonisolated let accounts: ProcessAccounts
    /// The process's path and wakes.
    package nonisolated let conditions: ProcessConditions
    /// The logout journal.
    package nonisolated let journal: RegistryJournalRunner
    /// `agent.sqlite`, as this role uses it.
    private let agentStatus: AgentStatusAccess
    /// The agent's health notices (none in other roles).
    private let notices: ProcessHealthNotices
    /// Woken when the account set may have changed or the process quits.
    private let accountsChanged = WakeSignal()
    /// Whether the process quits.
    private var quitting = QuitState.running
    /// The registry retirements this process shows as `storeIntegrity`, kept across failed reads (C15).
    private var retirements = RetirementDisplay()

    /// A runtime over `environment`.
    package init(environment: RuntimeEnvironment, agentStatus: AgentStatusAccess, logouts: PendingServerLogouts) throws(CompositionFailure) {
        self.init(
            environment: environment, agentStatus: agentStatus,
            parts: try ProcessParts.build(environment: environment, agentStatus: agentStatus, logouts: logouts))
    }

    /// A runtime over built parts.
    private init(environment: RuntimeEnvironment, agentStatus: AgentStatusAccess, parts: ProcessParts) {
        self.environment = environment
        self.agentStatus = agentStatus
        conditions = parts.conditions
        coordinator = parts.coordinator
        accounts = parts.accounts
        journal = parts.journal
        notices = parts.notices
    }

    /// Runs until `quit` was called and every account's lease ended. In the app role it first finishes or undoes every
    /// account creation an earlier process left `creating` (EI 1.9 `CreationRecovery`, PN 1.3.3), before the
    /// coordinator acquires anything.
    ///
    /// The process signals are subscribed first, before anything reads the registry (`SignalSubscriptions`): a change
    /// of the account set that commits after the first read of it and whose `accountsChanged` comes before the helper
    /// that follows the signals has started would otherwise be lost, and the account would get no ownership loop until
    /// the next change or safety pass (BB 2.5).
    ///
    /// Only what ownership needs first stands in front of the account loop, each a local step of a few milliseconds: the
    /// subscriptions, the creation recovery (no account is acquired while a creation an earlier process left may still
    /// be undone), the prefix sweep (it removes only notifications of accounts no process may own, before any owner
    /// posts) and the permission read. The sweep of ended processes' decrypted files lists the whole temporary folder,
    /// which takes seconds on a busy Mac with tens of thousands of entries; it runs beside the loop at background
    /// priority, since it deletes only the folders of processes that no longer run, never this one's, and nothing waits
    /// for it. Run in front, a sign-in during it left the new account unowned and its window waiting until it ended.
    package func run() async {
        let subscriptions = SignalSubscriptions(environment.signals)
        let recovered = await recoverCreations()
        let helpers = await helpers(subscriptions)
        await prefixSweep()
        _ = await environment.authorization.read(.processStart)
        await withTrackedTaskGroup(in: environment.time.activity, of: ProcessChild.self) { group in
            for helper in helpers {
                group.addTask("process.\(helper.label)") {
                    await helper.run()
                    return .helper
                }
            }
            if !recovered {
                group.addTask("process.creationRecovery") {
                    await self.recoverCreationsAgain()
                    return .helper
                }
            }
            let (start, temporary) = (environment.plaintextSweep, environment.temporary)
            group.addTask("process.plaintextSweep", priority: .background) {
                await start.wait()
                if !Task.isCancelled {
                    Self.sweepPlaintext(temporary)
                }
                return .helper
            }
            // Each account's ownership loop runs in a discarding group of its own, so a loop that ended (its account gone
            // from the registry: signed out, removed or never created) leaves nothing behind in the process; the loop
            // reports its key, which `running` then forgets.
            let startsPair = TrackedStream<RegisteredAccount>.makeStream()
            let (starts, startsFeed) = (startsPair.stream, startsPair.continuation)
            let ended = Mutex<Set<AccountKey>>([])
            let coordinator = coordinator
            let activity = environment.time.activity
            group.addTask("process.accounts") {
                await withTrackedDiscardingTaskGroup(in: activity) { loops in
                    for await account in starts {
                        loops.addTask("ownership.account") {
                            await coordinator.run(account)
                            _ = ended.withLock { $0.insert(account.key) }
                        }
                    }
                }
                return .accounts
            }
            var running: Set<AccountKey> = []
            var retry = AccountSetRetry()
            var shownFailure: String?
            // A cancelled task ends the loop: every wait below returns at once in it, so a loop that went on would read
            // the account set again and again without waiting (2026-11-13: an abandoned test app's loop read and logged
            // an unreadable registry 299,648 times in two minutes).
            while case .running = quitting, !Task.isCancelled {
                let generation = accountsChanged.generation
                let read = await accountSet()
                await showRetirements(after: read)
                running.subtract(ended.withLock { ended in
                    defer { ended = [] }
                    return ended
                })
                for account in Self.ownable(read) where !running.contains(account.key) {
                    running.insert(account.key)
                    startsFeed.yield(account)
                }
                let wake = retry.wake(after: read, jitter: .random())
                shownFailure = Self.logReadingChange(read, wake: wake, shown: shownFailure)
                await waitForAccountChange(since: generation, wake: wake)
            }
            startsFeed.finish()
            while let child = await group.next() {
                if case .accounts = child {
                    break
                }
            }
            group.cancelAll()
        }
    }

    /// Deletes the temporary plaintext folders of processes that no longer run, which a crash or a kill during an
    /// upload into an unencrypted room left behind (DC 12.5).
    private static func sweepPlaintext(_ root: TemporaryPlaintextRoot) {
        let removed = root.sweepEnded()
        if removed > 0 {
            Log.ownership.notice("removed the temporary plaintext of \(removed, privacy: .public) processes that ended")
        }
        // The one listing of the temporary folder itself, for the `Fabric-<pid>` folders builds before `Fabric/<pid>/`
        // left there; it must never run on a path a person waits on.
        let legacy = root.sweepLegacy()
        if legacy > 0 {
            Log.ownership.notice("removed \(legacy, privacy: .public) temporary plaintext folders of older builds")
        }
    }

    /// The app's creation recovery at launch (EI 1.9): local only, no request; a row whose store cannot be read stays for
    /// the next launch, and a creation this process started before its runtime (a sign-in through a held runtime) is
    /// skipped. The agent never creates accounts and never runs it. False when the registry could not be read, which
    /// `recoverCreationsAgain()` then retries.
    private func recoverCreations() async -> Bool {
        guard case .app = environment.role.behaviour else {
            return true
        }
        guard let resolutions = await environment.creationRecovery.recoverInterruptedIfReadable() else {
            return false
        }
        if !resolutions.isEmpty {
            Log.ownership.notice("creation recovery resolved \(resolutions.count, privacy: .public) interrupted creations")
        }
        await environment.creationRecoveries.recovered(resolutions)
        return true
    }

    /// The launch's creation recovery found the registry unreadable: it is tried again after 2 s, 4 s, 8 s and so on,
    /// capped at 600 s, on the process's clock, until the registry reads, so an interrupted creation is resolved in this
    /// run rather than at the next launch.
    private func recoverCreationsAgain() async {
        var failures = 1
        while !Task.isCancelled {
            let delay = RetryPolicy.backoff(profile: .bestEffort, attempt: (try? RetryAttempt(min(failures, 30))) ?? .first, jitter: .none)
            do {
                try await environment.time.continuous.sleep(for: delay)
            } catch {
                return
            }
            if await recoverCreations() {
                return
            }
            failures += 1
        }
    }

    /// Applies the standing's ownership plan (agent access 2.3, 2.4): the accounts the coordinator may acquire and how
    /// their owners post, which the health notices follow too (a silent process shows none). The account loops keep
    /// running; an account the scope leaves out waits `outOfScope`, so an on-demand episode acquires and releases
    /// accounts as demand changes without restarting.
    package func apply(_ plan: OwnershipPlan) async {
        await coordinator.apply(plan)
        if case .agent(let noticer) = notices {
            await noticer.post(as: plan.posting)
        }
    }

    /// The UI role became active (PN 1.8.1, 1.8.3): the permission is read for the activation, which asks for it while
    /// it is `notDetermined` (the interface role's rule), and every owned account's reconciler passes at once. The app
    /// role calls it at each activation, its launch included; the agent role is never activated.
    package func activated() async {
        _ = await environment.authorization.read(.activation)
        for runtime in await coordinator.ownedRuntimes() {
            runtime.activated()
        }
    }

    /// Yields every account for `reason` and ends `run()` once every lease ended (the app quits, the agent stops).
    package func quit(_ reason: YieldReason) async {
        quitting = .quitting
        await coordinator.yieldAll(reason)
        accountsChanged.notify()
    }

    /// The process's helper loops. The agent's status rows follow the coordinator and the board from here, before
    /// `run()` starts any account (`AccountReports`), so nothing the runtime reports first is missed; so do the stored
    /// account locks (`StoredLocks`, CR-W12-72). The signals and the platform's come from `subscriptions`, made when
    /// `run()` started.
    private func helpers(_ subscriptions: SignalSubscriptions) async -> [ProcessHelper] {
        let environment = environment
        let lateAnswers = environment.custodian.lateAnswers()
        let incoming = subscriptions.incoming
        var helpers: [ProcessHelper] = [
            ProcessHelper("authorization") { await environment.authorization.run() },
            ProcessHelper("logoutJournal") { [journal] in await journal.run() },
            ProcessHelper("lateKeychainAnswers") { [coordinator] in await Self.retryOnLateAnswers(lateAnswers, coordinator: coordinator) },
            ProcessHelper("signals") { [self] in await self.handleSignals(incoming) },
            ProcessHelper("systemEvents") { [self] in await self.handleSystemEvents() },
            ProcessHelper("safetyPasses") { [self] in await self.safetyPasses() },
        ]
        if let platform = subscriptions.platform {
            helpers.append(ProcessHelper("platformSignals") { await platform.loopback.forwardPlatform(platform.incoming) })
        }
        let restrictions = environment.restrictions.signals()
        let locks = StoredLocks(registry: environment.registry)
        helpers.append(ProcessHelper("storedLocks") { await locks.follow(restrictions) })
        if case .writing(let store) = agentStatus {
            let reports = await AccountReports.open(coordinator: coordinator, board: environment.board)
            let writer = AgentAccountWriter(store: store, coordinator: coordinator, board: environment.board)
            helpers.append(ProcessHelper("accountReports") { await reports.run(into: writer) })
        }
        if case .app = environment.role.behaviour {
            let ownership = coordinator.stateChanges()
            helpers.append(ProcessHelper("guestUpgradeRecovery") { [self] in await self.recoverGuestUpgrades(ownership) })
            let attendance = environment.attendance
            let clock = OpenedClock.continuous(of: environment.time)
            helpers.append(ProcessHelper("attendance") { await attendance.run(clock: clock) })
        }
        if case .agent(let noticer) = notices {
            let ownership = coordinator.stateChanges()
            helpers.append(ProcessHelper("healthNotices") { await noticer.run(ownership: ownership) })
        }
        return helpers
    }

    /// Wakes the ownership loop of every account whose sealing-key read answered after a caller's deadline (EI 1.6:
    /// a waiting account retries "when the outstanding call returns"), so an account blocked on custody because the
    /// launch read missed its deadline runs its custody check again without waiting for another process's signal, a
    /// wake or the safety pass. `answers` is subscribed before any account's loop starts, so no answer is missed.
    private static func retryOnLateAnswers(_ answers: TrackedStream<AccountKey>, coordinator: OwnershipCoordinator) async {
        for await account in answers {
            Log.ownership.info("a late Keychain answer wakes an account's ownership loop")
            await coordinator.changed(account)
        }
    }

    /// The upgrade of this process's guests (EI 1.36): the app's Accounts pane and upgrade sheet reach it here, through
    /// the process runtime that owns the guests, opening browser stages through `authenticator`.
    package nonisolated func guestUpgrade(authenticator: any WebAuthenticator) -> GuestUpgrade {
        GuestUpgrade(environment: environment, coordinator: coordinator, authenticator: authenticator)
    }

    /// The removal of this process's guests (EI 1.36): the Accounts pane's model and FabricHost's `removeAccount` line
    /// reach it here, over the process's logout journal.
    package nonisolated func guestRemoval(roomReads: GuestRoomReads? = nil) -> GuestRemoval {
        GuestRemoval(environment: environment, journal: journal, roomReads: roomReads)
    }

    /// Checks the upgrade journal of every guest the app acquires (EI 1.36 "Recovery"): the app checks it whenever it
    /// acquires the account, in the guest's queue, so never while an attempt of that guest runs.
    private func recoverGuestUpgrades(_ ownership: TrackedStream<OwnershipChange>) async {
        let upgrade = GuestUpgrade(environment: environment, coordinator: coordinator, authenticator: NoRecoveryBrowser())
        for await change in ownership {
            guard case .owning = change.state, case .found(let row) = try? await environment.registry.account(change.account),
                case .guest = row.access
            else {
                continue
            }
            let outcome = await upgrade.recover(change.account)
            if outcome != .nothingToDo {
                Log.ownership.notice("a guest's upgrade journal was recovered at acquisition")
            }
        }
    }

    /// Handles the cross-process signals (backbone 2.5, 3.3; PN 1.3.2), `incoming` as `run()` subscribed them.
    private func handleSignals(_ incoming: TrackedStream<ProcessSignal>) async {
        for await signal in incoming {
            defer { notices.poke() }
            switch signal {
            case .storeCommitted(let account), .ownershipReleased(let account):
                await coordinator.changed(account)
            case .commandsSubmitted(let account):
                await coordinator.runtime(of: account)?.commandsSubmitted()
            case .yieldRequested(let account):
                if case .agent = environment.role.behaviour {
                    await coordinator.yield(account, reason: .requested)
                }
            case .accountsChanged:
                await yieldUnownableAccounts()
                await coordinator.changedAll()
                accountsChanged.notify()
            case .agentAccessChanged:
                await coordinator.agentAccessChanged()
            case .agentStatusChanged, .activationRequested, .sealingAccessRequested, .logExportRequested, .logExportWritten, .quitRequested:
                break
            }
        }
    }

    /// Yields at once every owned account whose stage became `loggingOut` (EI 1.11 `stoppingOwners`, PN 1.3.2): its
    /// `/sync` work is cancelled, no reconciler last pass runs, the custody mirror finishes and the lock is released.
    /// An owned account the registry retired (a revoked device, EI 1.11) yields with `retired`: a response receiving
    /// bytes is finished first, and the stage re-check keeps every process from owning it again. An owned account whose
    /// access changed (a guest's upgrade, EI 1.36 step 6) yields with `accessChanged` and is acquired again at once with
    /// the owner built for its new access; running work is never re-composed in place.
    private func yieldUnownableAccounts() async {
        guard let rows = try? await environment.registry.accounts() else {
            return
        }
        for row in rows {
            switch row.stage {
            case .loggingOut:
                await coordinator.yield(row.key, reason: .loggingOut)
                await accounts.forget(row.key)
            case .retired:
                await coordinator.yield(row.key, reason: .retired)
            case .active, .softLoggedOut:
                if let runtime = await coordinator.runtime(of: row.key), runtime.composedAccess != AccessProfile(row.access) {
                    await coordinator.yield(row.key, reason: .accessChanged)
                }
            case .creating, .unknown:
                break
            }
        }
    }

    /// Feeds the operating-system events to the coordinator's network epochs, the work conditions, every owned
    /// account and the waiting acquisitions (PN 1.3.6), one event at a time (`handle(_:owned:network:)`).
    private func handleSystemEvents() async {
        let observations = TrackedStream<NetworkObservation>.makeStream()
        let continuation = observations.continuation
        let control = environment.network.control
        await withTrackedTaskGroup(in: environment.time.activity, of: Void.self) { group in
            group.addTask("process.network") { await control.follow(observations.stream) }
            for await event in environment.systemEvents.events() {
                defer { notices.poke() }
                conditions.record(event)
                if let change = event.attendanceChange {
                    environment.attendance.sessionChanged(change)
                }
                await handle(event, owned: await coordinator.ownedRuntimes()) { continuation.yield($0) }
            }
            continuation.finish()
            group.cancelAll()
        }
    }

    /// Hands one system event to the accounts in `owned`, to `network` (the network control's feed) and to the waiting
    /// acquisitions. Each account first hears the event's first part (`AccountRuntime.systemEventArriving(_:)`: a wake
    /// arms the account's wait for the wake's first segment), then `network` its network observation, if it has one,
    /// then each account the rest (`AccountRuntime.systemEvent(_:)`). The control restarts `/sync` at a wake, and a
    /// catch-up answered at once can commit before any later step of the event runs: armed after it, the wait would
    /// miss that segment, and a token due after the wake would wait for the next one, up to one long poll.
    func handle(_ event: SystemEvent, owned: [AccountRuntime], network: @Sendable (NetworkObservation) -> Void) async {
        for runtime in owned {
            runtime.systemEventArriving(event)
        }
        if let observation = event.networkObservation {
            network(observation)
        }
        for runtime in owned {
            await runtime.systemEvent(event)
        }
        switch event {
        case .didWake, .sessionActive:
            await coordinator.changedAll()
            _ = await environment.authorization.read(.wake)
        case .willSleep, .sessionInactive, .displaysAsleep, .displaysAwake, .path:
            break
        }
    }

    /// The 5-minute safety pass: every owned account imports and drains, every waiting account re-reads, the lease
    /// census reports owner components that outlived their lease, and then the environment's observer hears it (the agent's disk-build check, PN 1.4), on this wakeup rather than one of its own.
    private func safetyPasses() async {
        let awake = OpenedClock.suspending(of: environment.time)
        while !Task.isCancelled {
            do {
                try await awake.sleep(for: Self.safetyInterval)
            } catch {
                return
            }
            for runtime in await coordinator.ownedRuntimes() {
                runtime.safetyPass()
            }
            await coordinator.changedAll()
            _ = await environment.authorization.read(.safetyPass)
            accountsChanged.notify()
            notices.poke()
            environment.census.audit()
            await environment.safetyPasses.safetyPassRan()
        }
    }

    /// The registry's accounts, or why they cannot be read now (`AccountSetRetry` decides when they are read again).
    private func accountSet() async -> AccountSetRead {
        do throws(RegistryFailure) {
            return .read(try await environment.accountSetSource.accounts())
        } catch {
            return .unreadable(error)
        }
    }

    /// Logs a change in whether the account set can be read, once per change: the first failed read and every failure
    /// that differs from the one logged last, and the first read that succeeds after them. A failure that stays the same
    /// is not news, so a registry that stays unreadable logs once however often it is read again. Returns the failure
    /// now shown, none once a read succeeded.
    private static func logReadingChange(_ read: AccountSetRead, wake: AccountSetWake, shown: String?) -> String? {
        guard case .unreadable(let failure) = read else {
            if shown != nil {
                Log.ownership.notice("the registry can be read again")
            }
            return nil
        }
        let described = String(describing: failure)
        if described != shown {
            logUnreadable(described, wake: wake)
        }
        return described
    }

    /// Logs a failed read of the account set and when it is read again.
    private static func logUnreadable(_ failure: String, wake: AccountSetWake) {
        switch wake {
        case .onChangeOrAfter(let delay):
            Log.ownership.error(
                "the registry could not be read; keeping the shown account set and reading it again in \(cases: delay) or at the next change: \(failure, privacy: .public)"
            )
        case .onChange:
            Log.ownership.error(
                "the registry could not be read; keeping the shown account set until the next change: \(failure, privacy: .public)")
        }
    }

    /// Waits for an `accountsChanged` after `generation` (a signal, a safety pass or the quit), or for `wake`'s
    /// backoff on the continuous clock (backbone 3.7), whichever comes first.
    private func waitForAccountChange(since generation: Int, wake: AccountSetWake) async {
        let accountsChanged = accountsChanged
        switch wake {
        case .onChange:
            await accountsChanged.wait(since: generation)
        case .onChangeOrAfter(let delay):
            let clock = OpenedClock.continuous(of: environment.time)
            _ = await clock.wait(for: delay, or: accountsChanged, since: generation)
        }
    }

    /// The accounts this process may start owning: `active` or `softLoggedOut` in the registry with an access this build
    /// knows (EI 1.36: an access a newer build wrote is not loadable); none from a failed read, which never stops an
    /// ownership already running.
    private static func ownable(_ read: AccountSetRead) -> [RegisteredAccount] {
        guard case .read(let rows) = read else {
            return []
        }
        return rows.filter { row in
            switch (row.stage, row.access) {
            case (.active, .member), (.active, .guest), (.softLoggedOut, .member), (.softLoggedOut, .guest): true
            case (.creating, _), (.retired, _), (.loggingOut, _), (.unknown, _), (_, .unknown): false
            }
        }
    }

    /// Shows every retired account's retirement as `storeIntegrity` in this process (C13: the problem is raised in
    /// both processes). The custody check that retires an account reports it in the process that ran the check, but
    /// a process started afterwards runs no ownership loop for a retired account and so no check; the registry stage
    /// is what it reads instead. An account that left `retired` (its removal's logout began) stops showing it; a
    /// failed read keeps every retirement shown (`RetirementDisplay`, C15).
    private func showRetirements(after read: AccountSetRead) async {
        for report in retirements.reports(after: read) {
            await environment.board.report(report.report, from: .custody, account: report.account)
        }
    }

    /// The launch-time prefix sweep (PN 1.8.5): the delivered notifications of every account no process may own
    /// are removed; an unknown stage is never swept.
    private func prefixSweep() async {
        guard let rows = try? await environment.registry.accounts() else {
            return
        }
        var standings: [AccountKey: RegistryStanding] = [:]
        for row in rows {
            standings[row.key] =
                switch row.stage {
                case .active, .softLoggedOut: .mayBeOwned
                case .creating, .retired, .loggingOut: .cannotBeOwned
                case .unknown: .unrecognizedStage
                }
        }
        let removed = await PrefixSweep(presenter: environment.presenter).run(standings: standings)
        if !removed.isEmpty {
            Log.notifications.notice("prefix sweep removed \(removed.count, privacy: .public) notifications of accounts no process may own")
        }
    }
}

/// How this role uses `agent.sqlite`.
package enum AgentStatusAccess: Sendable {
    /// Not at all (hosts and tests without an agent).
    case none
    /// The app reads the agent's rows (yield liveness for the escalation).
    case reading(AgentStatusStore)
    /// The agent writes its rows (the crash-loop count, ownership and health).
    case writing(AgentStatusStore)
}

/// Whether the process quits.
private enum QuitState: Sendable {
    /// Running.
    case running
    /// Quitting: no new acquisition; `run()` ends when every lease ended.
    case quitting
}

/// The process signals a runtime follows, subscribed when its `run()` starts, before it reads the registry (backbone
/// 2.5): the process's own and the other processes' (`incoming`, which the `signals` helper handles) and, when the
/// environment's signals are a `LoopbackSignals`, the platform's, which the `platformSignals` helper forwards to them.
///
/// A subscription receives only what is posted after it is made. Made inside the helpers' own tasks, which start once
/// the account-set loop is already reading, they could come after a sign-in committed past that read and posted its
/// `accountsChanged`: the loop would then wait for a change that had already happened. Made here, every post after the
/// start is kept in the streams until the helpers read them.
private struct SignalSubscriptions: Sendable {
    /// Every later signal, posted in this process or forwarded from the platform.
    let incoming: TrackedStream<ProcessSignal>
    /// The loopback and its platform's later signals, absent when the signals are not a `LoopbackSignals`.
    let platform: PlatformSubscription?

    /// Subscribes to `signals` and, for a `LoopbackSignals`, to its platform, now.
    init(_ signals: any ProcessSignals) {
        incoming = signals.incoming()
        platform = (signals as? LoopbackSignals).map { PlatformSubscription(loopback: $0, incoming: $0.platformIncoming()) }
    }
}

/// A loopback and its platform's signals, subscribed before the forwarding helper runs.
private struct PlatformSubscription: Sendable {
    /// The loopback the signals are forwarded into.
    let loopback: LoopbackSignals
    /// The platform's later signals.
    let incoming: TrackedStream<ProcessSignal>
}

/// One helper loop of the process runtime, named for its tracked task's label (`process.<label>`), which a hang report
/// and `Activity.snapshot` show (backbone 3.7).
private struct ProcessHelper: Sendable {
    /// The helper's name.
    let label: String
    /// The loop; it returns when its source ends or its task is cancelled.
    let run: @Sendable () async -> Void

    /// A helper named `label` running `run`.
    init(_ label: String, run: @escaping @Sendable () async -> Void) {
        self.label = label
        self.run = run
    }
}

/// How a child of the process runtime ended.
private enum ProcessChild: Sendable {
    /// A helper loop.
    case helper
    /// The accounts' ownership loops, all ended.
    case accounts
}

/// The recovery of an upgrade sends no UIA request, so it opens no browser sheet.
struct NoRecoveryBrowser: WebAuthenticator {
    /// No sheet is ever opened.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}
