package import FabricAccount
package import FabricCore
package import FabricNotify
internal import os

/// The agent's health notices while the app is closed (PN 1.10.3): one notification per degraded account ("Fabric
/// can't deliver new messages for @alice:example.org. Open Fabric to fix this."), withdrawn on recovery, re-posted
/// with an alert only for a different problem, and all removed as soon as a UI role holds `app.lock` (its banner takes
/// over); those return without an alert once the app quits if their problem is still there.
///
/// The noticer only decides what is wanted and when to reconcile; `HealthNotices` does the pass. What is wanted is
/// each registered account's most important problem on the process's `HealthBoard` (an account no source has reported
/// on since the process started is held, its delivered notice left as it is), without the shared permission
/// (a permission that does not allow posting stops every add instead), for accounts whose registry stage still
/// concerns the user (`active`, `softLoggedOut`, `retired`; never one being created or logged out). `catchingUp` is
/// progress, not a problem, so it never produces a notice.
///
/// A pass runs at start and after every trigger: a health change, an ownership change, a cross-process signal or a
/// system event the process runtime forwards (`poke()`), the app quitting (a `flock(app.lock, LOCK_SH)` wait on a
/// dedicated thread while the app runs, abandoned on cancellation), and, only after a pass that could not finish, a
/// retry after one minute of awake time. Nothing else is time-driven. While the app runs, a pass after the one that
/// set every notice aside touches neither the presenter nor `agent.sqlite`, so the app's frequent commit signals cost
/// nothing. While it does not, a pass whose wanted notices and held scopes equal those of the last pass that settled
/// them (it finished with no add waiting for the permission) touches neither either: only this noticer adds `fab1.h.`
/// notices and writes `health_notice`, and a notice the user removed stays removed, so such a pass would plan nothing.
/// The agent's own commit signals (one per committed `/sync` response) then cost a registry read, never a read of the
/// delivered list, which grows with every notification the account has shown (PN 1.15, BB CR-W11-24).
///
/// ```swift
/// let noticer = HealthNoticer(notices: notices, inputs: HealthNoticerInputs(environment: environment))
/// group.addTask { await noticer.run(ownership: coordinator.stateChanges()) }
/// noticer.poke()                      // a signal or a system event arrived
/// ```
package actor HealthNoticer {
    /// The awake time after which a pass that could not finish is tried again without a trigger.
    package static let retryAfter: Duration = .seconds(60)

    /// The reconciliation passes.
    private let notices: HealthNotices
    /// What the wanted notices are computed from.
    private let inputs: HealthNoticerInputs
    /// Woken by every trigger.
    private let triggers = WakeSignal()
    /// Woken when a pass finds `app.lock` held, so the app watcher waits for the app to quit.
    private let appSeen = WakeSignal()
    /// What the last pass left, so the passes the app's frequent signals trigger while it runs cost nothing.
    private var lastPass = LastNoticePass.other
    /// Whether a pass runs.
    private var passing = PassTurn.idle
    /// Passes waiting for the running one, oldest first.
    private var passWaiters: [TrackedResumer<Void, Never>] = []
    /// How the process's owners post (agent access 2.4): a `silent` process wants no health notice, so its passes
    /// withdraw any it showed and add none until the plan posts as usual again.
    private var posting = PostingProfile.standard

    /// A noticer reconciling through `notices` from `inputs`.
    package init(notices: HealthNotices, inputs: HealthNoticerInputs) {
        self.notices = notices
        self.inputs = inputs
    }

    /// Asks for a pass: something the wanted notices depend on may have changed.
    package nonisolated func poke() {
        triggers.notify()
    }

    /// Follows the process's posting profile (agent access 2.4, `OwnershipPlan.posting`): under `silent` no health
    /// notice is wanted; a change asks for a pass.
    package func post(as profile: PostingProfile) {
        guard profile != posting else {
            return
        }
        posting = profile
        lastPass = .other
        triggers.notify()
    }

    /// Reconciles until the calling task is cancelled, re-running on every trigger; `ownership` is the coordinator's
    /// state changes.
    package func run(ownership: TrackedStream<OwnershipChange>) async {
        let triggers = triggers
        let healthChanges = inputs.board.changes()
        await withTrackedTaskGroup(in: inputs.time.activity, of: Void.self) { group in
            group.addTask("healthNoticer.health") {
                for await _ in healthChanges {
                    triggers.notify()
                }
            }
            group.addTask("healthNoticer.ownership") {
                for await _ in ownership {
                    triggers.notify()
                }
            }
            group.addTask("healthNoticer.app") { [self] in await self.watchApp() }
            await reconcileUntilCancelled()
            group.cancelAll()
        }
    }

    /// One pass now: the notices wanted at this moment, reconciled (also what `run()` does per trigger). Passes never
    /// overlap: a pass that starts while another runs waits for it, so no pass adds on the strength of a delivered
    /// list another pass is changing, and no pass decides on an `app.lock` state another pass has moved past.
    @discardableResult
    package func pass() async -> HealthNoticePass {
        await enterPass()
        defer { leavePass() }
        guard case .notRunning = RoleLock.isAppRunning(inputs.paths) else {
            appSeen.notify()
            if case .setAsideForApp = lastPass {
                return .untouched
            }
            let setAside = await notices.setAside()
            lastPass = setAside.isComplete ? .setAsideForApp : .other
            return setAside
        }
        let previous = lastPass
        lastPass = .other
        switch await wantedNotices() {
        case .read(let wants):
            if case .settled(let settled) = previous, settled == wants {
                lastPass = previous
                return .untouched
            }
            let reconciled = await notices.reconcile(wanted: wants.wanted, holding: wants.held)
            lastPass = reconciled.settles ? .settled(wants) : .other
            return reconciled
        case .registryUnreadable(let failure):
            return HealthNoticePass(added: [], removed: [], recorded: 0, withheld: [], shortfalls: [.registryUnreadable(failure)])
        }
    }

    /// How many passes wait for the running one (diagnostics and tests).
    package var queuedPasses: Int {
        passWaiters.count
    }

    /// Waits until no other pass runs, then marks this one running.
    private func enterPass() async {
        guard case .running = passing else {
            passing = .running
            return
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in passWaiters.append(resumer) }
    }

    /// Hands the turn to the next waiting pass, or ends it.
    private func leavePass() {
        guard !passWaiters.isEmpty else {
            passing = .idle
            return
        }
        passWaiters.removeFirst().resume(returning: ())
    }

    /// Runs a pass per trigger until cancelled; after a pass that could not finish, also retries after
    /// `retryAfter` of awake time.
    private func reconcileUntilCancelled() async {
        let awake = OpenedClock.suspending(of: inputs.time)
        let triggers = triggers
        while !Task.isCancelled {
            let generation = triggers.generation
            if await pass().isComplete {
                await triggers.wait(since: generation)
            } else {
                _ = await awake.wait(for: Self.retryAfter, or: triggers, since: generation)
            }
        }
    }

    /// Triggers a pass whenever the app quits after a pass found it running; at most one lock wait at a time.
    private func watchApp() async {
        let paths = inputs.paths
        let census = inputs.census
        let appSeen = appSeen
        let triggers = triggers
        while !Task.isCancelled {
            let generation = appSeen.generation
            if case .running = RoleLock.isAppRunning(paths) {
                let quit = await AbandonableWork.run(
                    "healthNoticer.appQuit", { await RoleLock.waitForAppToQuit(paths) }, disposingLate: { _ in }, census: census)
                switch quit {
                case .finished: triggers.notify()
                case .abandoned: return
                }
                continue
            }
            await appSeen.wait(since: generation)
        }
    }

    /// The notices wanted now: none while the process posts silently (agent access 2.4); otherwise one per registered
    /// account whose own sources report a problem. An account no source
    /// has reported on since this process started is held: its health is not known yet, so a notice an earlier
    /// instance showed is neither withdrawn nor re-alerted before the account's first check (the custody check or the
    /// acquisition) reports.
    private func wantedNotices() async -> WantedNotices {
        if case .silent = posting {
            return .read(NoticeWants())
        }
        let rows: [RegisteredAccount]
        do {
            rows = try await inputs.registry.accounts()
        } catch {
            return .registryUnreadable(error)
        }
        var wants = NoticeWants()
        for row in rows where Self.concernsTheUser(row.stage) {
            let problem: DeliveryProblem
            switch await inputs.board.accountReading(of: row.key) {
            case .unreported:
                wants.held.insert(.account(row.key))
                continue
            case .healthy:
                continue
            case .problem(let reported):
                problem = reported
            }
            guard let code = try? HealthProblemCode(problem.code) else {
                Log.notifications.fault("health notices: a problem code is not a valid notice code: \(problem.code, privacy: .public)")
                continue
            }
            wants.wanted.append(HealthNotice(scope: .account(row.key), problem: code, text: .accountPaused(AccountLabel(user: row.userId))))
        }
        return .read(wants)
    }

    /// Whether an account at `stage` gets a notice for its problem: never while it is created or logged out (its
    /// notifications are being removed), nor at a stage a newer build wrote.
    private static func concernsTheUser(_ stage: AccountStage) -> Bool {
        switch stage {
        case .active, .softLoggedOut, .retired: true
        case .creating, .loggingOut, .unknown: false
        }
    }
}

/// What the noticer reads: the health model, the registry, the data root (for `app.lock`) and the awake clock of its
/// retry.
package struct HealthNoticerInputs: Sendable {
    /// The process's health model.
    package let board: HealthBoard
    /// `registry.sqlite`.
    package let registry: AccountRegistry
    /// The data root.
    package let paths: FabricPaths
    /// The clocks.
    package let time: TimeSource
    /// Where the noticer's abandonable `app.lock` wait counts (`tasks.abandoned`, backbone 6.4).
    package let census: ResourceCensus

    /// Inputs from their parts.
    package init(board: HealthBoard, registry: AccountRegistry, paths: FabricPaths, time: TimeSource, census: ResourceCensus = .standalone()) {
        self.board = board
        self.registry = registry
        self.paths = paths
        self.time = time
        self.census = census
    }

    /// The inputs of a process over `environment`.
    package init(environment: RuntimeEnvironment) {
        self.init(
            board: environment.board, registry: environment.registry, paths: environment.paths, time: environment.time,
            census: environment.resources)
    }
}

/// The wanted notices, or why they could not be computed.
private enum WantedNotices {
    /// Computed.
    case read(NoticeWants)
    /// The registry could not be read: the pass is retried.
    case registryUnreadable(RegistryFailure)
}

/// What one pass wants: the notices to show, and the scopes whose health is not known yet and stay as they are.
private struct NoticeWants: Equatable {
    /// One notice per account whose sources report a problem.
    var wanted: [HealthNotice] = []
    /// Accounts no source has reported on since the process started.
    var held: Set<HealthScope> = []
}

/// What the noticer's last pass left.
private enum LastNoticePass {
    /// Every notice was set aside because a UI role runs; only this noticer adds health notices and it adds none while
    /// the app runs, so further passes until the app quits would find nothing to do.
    case setAsideForApp
    /// The app does not run and these wants were reconciled with nothing left to do: the delivered notices match them
    /// and no add waits for the permission. A later pass with equal wants would plan nothing, so it reads nothing.
    case settled(NoticeWants)
    /// Anything else: the next pass reconciles.
    case other
}

/// Whether one of the noticer's passes runs.
private enum PassTurn {
    /// None runs.
    case idle
    /// One runs; others wait their turn.
    case running
}
