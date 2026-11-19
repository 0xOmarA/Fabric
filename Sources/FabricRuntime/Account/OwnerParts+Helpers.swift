internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricNotify
internal import FabricStore
internal import FabricSync
internal import FabricWork
internal import os

/// The owner's helper tasks and its handling of system events (PN 1.3.6; EI 1.7, 1.10).
extension OwnerParts {
    /// The owner's helpers: the watchdog, the stream freshness's following of the process's path (CR-W13-164) and of the
    /// coordinator's connectivity of the account's homeserver (CR-W13-169), the custody mirror (a lag inherited from the
    /// previous lease is written at once, then after every commit) and its state, the conditions, the credential store's
    /// follow-ups, the recoveries of the sync, the bootstrap and the job drain, the refresh timer, the announcement of the
    /// first segment of the lease and of every wake, the wakeup forwarders, the cross-process commit signal, and in the
    /// agent the `app.lock` check at every commit.
    ///
    /// Building the helpers takes the subscriptions of every helper that follows a source which replays nothing: the
    /// feed's for the commit follower, the poster, the custody mirror and the credential store, the lease's moments for
    /// the refresh timer, the mirror's state for the custody, and the process's conditions and the account's credential
    /// generations for the work conditions. The lease's first `/sync` asks the server not to wait (`timeout = 0`), so a
    /// subscription taken inside a helper's task could miss the first commit or event of the lease. (The freshness's
    /// path and connectivity followers, the sealing-key follower and the refresh timer's follower of the refresher's
    /// schedules (`target.scheduleChanges()`, taken at the start of `ProactiveRefreshTimer.run`) subscribe in their own
    /// tasks: each reads its source's current value after subscribing, the timer the token's `phase()` at every pass,
    /// which loses nothing.) The lease builds the helpers before it starts its sync loop, which takes the returned
    /// `built` and cannot be made without it. The ledger's deadline timer, a loop and not a helper, watches for the
    /// lease's first final segment from when it is built (`LedgerDeadlines`).
    func helpers(
        teardown: @escaping @Sendable (TeardownRequest) -> Void, requested: @escaping @Sendable () -> TeardownRequest?
    ) -> LeaseHelpers {
        let owner = self
        let account = context.key
        let credentials = environment.credentials
        let custodian = environment.custodian
        let poster = CommitSignalPoster(
            feed: feed, signals: environment.signals, account: account, clock: .continuous(of: environment.time))
        let commits = feed.subscribeToEveryCommit()
        let mirrorCommits = feed.subscribeToEveryCommit()
        let credentialCommits = feed.subscribeToEveryCommit()
        let mirrorStates = mirror.stateChanges()
        let processEvents = processConditions.subscribe()
        let generations = credentials.generationChanges(account)
        let recoveries = processConditions.subscribe()
        var helpers: [@Sendable () async -> Void] = [
            { await owner.watchdog.watch() },
            { await owner.freshness.follow(owner.processConditions) },
            { await owner.freshness.follow(owner.environment.network.connectivity, of: owner.context.account.homeserver) },
            { await owner.mirror.follow(mirrorCommits) },
            { await owner.mirror.commitObserved() },
            { await owner.custody.followMirror(mirrorStates) },
            { await owner.conditions.follow(processEvents) },
            { await owner.conditions.follow(generations, of: account, in: credentials) },
            { await owner.followRecoveries(recoveries) },
            { await credentials.follow(account, commits: credentialCommits) },
            { await credentials.follow(account, sealingKey: custodian.sealingKey(for: account)) },
            {
                for await _ in owner.importTrigger.wakeups {
                    owner.importWakeups.publish(())
                }
            },
            { await owner.followCommits(commits, teardown: teardown) },
            { await owner.firstSegments.run() },
            { await poster.run() },
        ]
        if case .app = context.role.behaviour, case .member = context.access {
            let attendance = AttendancePresence(
                attendance: environment.attendance, user: context.user, account: account, sender: context.sender, readers: readers, ephemeral: ephemeral)
            let reports = ephemeral.changes()
            let choices = feed.subscribeToEveryCommit()
            helpers.append { await attendance.run() }
            helpers.append { await attendance.followDemand(reports) }
            helpers.append {
                for await _ in choices.wakeups {
                    _ = choices.drain()
                    await attendance.refreshDemand()
                }
            }
        }
        if case .agent(let store, _) = crashLoop {
            helpers.append { await owner.publishYieldLiveness(store: store, requested: requested) }
        }
        // No window runs in the background part, so every live call of this Mac it finds is one no window owns: it is
        // hung up once per lease (`OrphanCallHangUps`).
        if case .agent = context.role.behaviour {
            let orphans = OrphanCallHangUps(readers: readers, submitter: submitter, importPasses: importer.passEnds, mac: environment.time.mac)
            helpers.append { await orphans.run() }
        }
        if case .running(let refresher) = refresher {
            let timer = ProactiveRefreshTimer(refresher: refresher, time: environment.time)
            let moments = refreshMoments.subscribe()
            helpers.append { await timer.run(moments) }
        }
        return LeaseHelpers(tasks: helpers, built: HelpersBuilt())
    }

    /// Hands every recovery of the process's conditions (the network path returned, its primary interface changed, the
    /// Mac woke: backbone 4.6's attempt reset triggers, which the intent engine follows from the same conditions) to the
    /// lease's loops that pace themselves: the sync engine and the bootstrap job (`SyncStopSwitch.retrySoon()`) and the
    /// deferred-job drain (`drainRecoveries`, then a wakeup). Each admits at most one recovery a minute
    /// (`RecoveryResets`): an admitted one ends its pause, so it tries once at once and falls back to its growing pause if
    /// that fails.
    func followRecoveries(_ events: TrackedStream<WorkConditionEvent>) async {
        for await event in events {
            switch event {
            case .path(.satisfied), .networkChanged, .wake:
                stop.retrySoon()
                drainRecoveries.request()
                drainWakeups.publish(())
            case .path(.unsatisfied), .credentials, .retryNow:
                break
            }
        }
    }

    /// Follows commits for the lease: every commit wakes the drain; the first committed final segment clears the agent's
    /// crash-loop count; in the agent a UI role holding `app.lock` at a commit boundary is handled like `yieldRequested`
    /// (backbone 3.3: a lost signal costs at most the response in flight), unless the environment's owner never yields
    /// at its boundaries (the test host that ignores yields). `subscription` is the feed's subscription to every commit,
    /// taken when the helpers were built. The refresh timer hears of the first segment of the lease and of every wake
    /// from `firstSegments`, not from here.
    func followCommits(_ subscription: ChangeSubscription, teardown: @escaping @Sendable (TeardownRequest) -> Void) async {
        var firstSegment = FirstSegment.awaiting
        for await _ in subscription.wakeups {
            let records = subscription.drain()
            drainWakeups.publish(())
            if case .awaiting = firstSegment, records.contains(where: Self.isFinalSegment) {
                firstSegment = .committed
                await crashLoop.finalSegmentCommitted(context.key)
            }
            if case .agent = context.role.behaviour, case .atBoundaries = environment.boundaryYield,
                case .running = RoleLock.isAppRunning(environment.paths)
            {
                teardown(TeardownRequest(reason: .requested, lock: .release))
            }
        }
    }

    /// While the agent yields on request and finishes a response, bumps `agent_account.yield_liveness` at most once
    /// per second for every byte or committed segment, which the app's escalation reads as liveness (PN 1.3.3).
    func publishYieldLiveness(store: AgentStatusStore, requested: @escaping @Sendable () -> TeardownRequest?) async {
        let clock = OpenedClock.continuous(of: environment.time)
        var lastBump = Duration.zero - .seconds(1)
        while !Task.isCancelled {
            let generation = watchdog.reportGeneration
            await watchdog.waitForReport(since: generation)
            guard let request = requested(), request.reason == .requested else {
                continue
            }
            let now = clock.elapsed()
            guard now - lastBump >= .seconds(1) else {
                continue
            }
            lastBump = now
            do {
                try await store.bumpYieldLiveness(context.key)
            } catch {
                Log.ownership.error("yield liveness could not be published: \(cases: error)")
            }
        }
    }

    /// The part of a system event the lease must handle before the network hears of it (PN 1.3.6; EI 1.10): a wake
    /// arms the refresh timer's wait for the wake's first segment and publishes its `didWake` (`FirstSegmentWatch.woke()`).
    /// The process calls it before it sends the wake to the network control, which restarts `/sync` at once: armed
    /// later, the wait could miss a catch-up answered at once, and a token due after the wake would wait for the next
    /// segment, up to one long poll.
    func systemEventArriving(_ event: SystemEvent) {
        if case .didWake = event {
            firstSegments.woke()
        }
    }

    /// Hands a system event to the lease's components (PN 1.3.6), after `systemEventArriving(_:)`; a wake or an unlock
    /// retries an unavailable custody mirror (EI 1.7: there is no timer loop).
    func systemEvent(_ event: SystemEvent) async {
        switch event {
        case .didWake: await mirror.retry(after: .wake)
        case .sessionActive: await mirror.retry(after: .sessionUnlocked)
        case .path, .willSleep, .sessionInactive, .displaysAsleep, .displaysAwake: break
        }
        switch event {
        case .path(.satisfied):
            watchdog.pathChanged(.satisfied)
            refreshMoments.publish(.pathChanged)
        case .path(.unsatisfied):
            watchdog.pathChanged(.unsatisfied)
            refreshMoments.publish(.pathChanged)
        case .didWake:
            reconciler.wake(.wake)
        case .willSleep:
            refreshMoments.publish(.willSleep)
        case .sessionActive, .sessionInactive, .displaysAsleep, .displaysAwake:
            break
        }
    }
}

/// A lease's helper tasks, built with every subscription they follow, and the proof that they were built.
struct LeaseHelpers: Sendable {
    /// The tasks, which the lease runs until it stops them.
    let tasks: [@Sendable () async -> Void]
    /// What the sync loop takes (`OwnerParts.syncLoop(_:after:)`).
    let built: HelpersBuilt
}

/// Proof that a lease built its helpers, so their subscriptions exist: only `OwnerParts.helpers(teardown:requested:)`
/// makes one, and the sync loop cannot be made without one, so the lease cannot start its loop first.
struct HelpersBuilt: Sendable {
    /// Made by `helpers(teardown:requested:)` only.
    fileprivate init() {}
}
