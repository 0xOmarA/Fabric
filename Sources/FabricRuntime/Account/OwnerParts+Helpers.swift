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
    /// follow-ups, the refresh timer, the wakeup forwarders, the cross-process commit signal, and in the agent the
    /// `app.lock` check at every commit.
    ///
    /// Building the helpers takes their subscriptions: the commit follower's and the poster's to the feed, and the
    /// refresh timer's to the lease's moments. The lease builds the helpers before its sync loop starts, and that loop's
    /// first request asks the server not to wait (`timeout = 0`), so a subscription taken inside a helper's task could
    /// miss the first commit. The timer would then never hear that the first segment committed, and would not refresh
    /// the token at half its lifetime until a path change or a wake.
    func helpers(
        teardown: @escaping @Sendable (TeardownRequest) -> Void, requested: @escaping @Sendable () -> TeardownRequest?
    ) -> [@Sendable () async -> Void] {
        let owner = self
        let account = context.key
        let credentials = environment.credentials
        let custodian = environment.custodian
        let poster = CommitSignalPoster(
            feed: feed, signals: environment.signals, account: account, clock: .continuous(of: environment.time))
        let commits = feed.subscribeToEveryCommit()
        var helpers: [@Sendable () async -> Void] = [
            { await owner.watchdog.watch() },
            { await owner.freshness.follow(owner.processConditions) },
            { await owner.freshness.follow(owner.environment.network.connectivity, of: owner.context.account.homeserver) },
            { await owner.mirror.follow(owner.feed) },
            { await owner.mirror.commitObserved() },
            { await owner.custody.followMirror() },
            { await owner.conditions.follow(process: owner.processConditions) },
            { await owner.conditions.follow(credentials.generationChanges(account)) },
            { await credentials.follow(account, feed: owner.feed) },
            { await credentials.follow(account, sealingKey: custodian.sealingKey(for: account)) },
            {
                for await _ in owner.importTrigger.wakeups {
                    owner.importWakeups.publish(())
                }
            },
            { await owner.followCommits(commits, teardown: teardown) },
            { await poster.run() },
        ]
        if case .agent(let store, _) = crashLoop {
            helpers.append { await owner.publishYieldLiveness(store: store, requested: requested) }
        }
        if case .running(let refresher) = refresher {
            let timer = ProactiveRefreshTimer(refresher: refresher, time: environment.time)
            let moments = refreshMoments.subscribe()
            helpers.append { await timer.run(moments) }
        }
        return helpers
    }

    /// Follows commits for the lease: every commit wakes the drain; the first committed final segment is a refresh
    /// moment and clears the agent's crash-loop count; in the agent a UI role holding `app.lock` at a commit boundary
    /// is handled like `yieldRequested` (backbone 3.3: a lost signal costs at most the response in flight), unless the
    /// environment's owner never yields at its boundaries (the test host that ignores yields). `subscription` is the
    /// feed's subscription to every commit, taken when the helpers were built.
    func followCommits(_ subscription: ChangeSubscription, teardown: @escaping @Sendable (TeardownRequest) -> Void) async {
        var firstSegment = FirstSegment.awaiting
        for await _ in subscription.wakeups {
            let records = subscription.drain()
            drainWakeups.publish(())
            if case .awaiting = firstSegment, records.contains(where: Self.isFinalSegment) {
                firstSegment = .committed
                refreshMoments.publish(.firstSegmentCommitted)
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
                Log.ownership.error("yield liveness could not be published: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Hands a system event to the lease's components (PN 1.3.6); a wake or an unlock retries an unavailable custody
    /// mirror (EI 1.7: there is no timer loop).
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
            refreshMoments.publish(.didWake)
        case .willSleep:
            refreshMoments.publish(.willSleep)
        case .sessionActive, .sessionInactive, .displaysAsleep, .displaysAwake:
            break
        }
    }
}
