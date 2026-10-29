package import FabricAPI
package import FabricCore
internal import os

/// Network epochs, the path, and yields (ES 1.3.7, backbone 3.3; attacks R1-P11, R2-PERFORMANCE-03,
/// R3-PERFORMANCE-01, R3-PERFORMANCE-10).
extension RequestCoordinator {
    /// Follows the machine's network until `observations` ends or the caller is cancelled: the runtime runs
    /// this as a child task and feeds it PN's wake and path events. Wakes advance the epoch at once; path
    /// restorations and primary-interface changes after 2 s without further changes. The debounce timers are
    /// tracked child tasks of this call (backbone 3.7), so nothing outlives it. Every observation is counted in
    /// `networkFollowProgress` once applied, after its epoch advanced or its debounce timer started.
    ///
    /// The loop's own wait for the next observation is whatever `observations` makes it: a `TrackedStream` parks it as a
    /// tracked wait, so a manual clock sees quiescence between observations.
    package func follow<Observations: AsyncSequence<NetworkObservation, Never> & Sendable>(
        _ observations: Observations
    ) async {
        let clock = clock
        await withTrackedDiscardingTaskGroup(in: configuration.time.activity) { group in
            for await observation in observations {
                if let timer = await observe(observation) {
                    group.addTask("net.epoch.debounce") {
                        do {
                            try await clock.sleep(until: timer.due)
                        } catch {
                            return
                        }
                        await self.debounceElapsed(token: timer.token)
                    }
                }
                observationApplied()
            }
            group.cancelAll()
        }
    }

    /// How far `follow` has got: the observations it applied and where the epoch debounce stands now. A driver
    /// of observations and of the clock waits on this instead of counting scheduler turns.
    package var networkFollowProgress: NetworkFollowProgress {
        NetworkFollowProgress(observationsApplied: observationsApplied, debounce: debouncer.debounce(now: clock.now))
    }

    /// Counts one applied observation, saturating rather than trapping.
    private func observationApplied() {
        observationsApplied = observationsApplied == Int.max ? observationsApplied : observationsApplied + 1
    }

    /// Cancels every request of `account` in `rateClass` that has received no response byte, whatever its
    /// profile, and returns how many it cancelled; a response receiving bytes is left to finish (backbone 3.3:
    /// the yielding owner cancels its byte-less `/sync` at once and finishes a flowing one). The callers get
    /// `.cancelled`.
    @discardableResult
    package func cancelRequestsWithoutResponseBytes(of account: AccountKey, in rateClass: RateClass) -> Int {
        inFlight.all.filter { exchange in
            exchange.facts.scope == .account(account) && exchange.facts.rateClass == rateClass
                && exchange.activity.firstByteAt == nil && exchange.cancel(.yield)
        }.count
    }

    /// Whether a request carrying `trace` is in flight and has received its first response byte: its head, or body
    /// bytes. This is the byte rule `cancelRequestsWithoutResponseBytes` applies, so the sync engine's own yield
    /// decision agrees with it instead of waiting for a published body-byte count (backbone 3.3: a response whose head
    /// arrived has its server compute paid and is finished, not cancelled).
    package func hasResponseBytes(trace: TraceID) -> Bool {
        inFlight.all.contains { exchange in exchange.facts.trace.id == trace && exchange.activity.firstByteAt != nil }
    }

    /// This process became the owner of an account: retry attempt counts reset, at most once per 60 s
    /// (backbone 4.6), like on a network epoch.
    package func ownershipAcquired() {
        resetAttempts(now: clock.now)
    }

    /// Resets the attempt counts of running retry loops unless that happened less than 60 s ago, so a
    /// flapping path cannot hold backoff at its first step (attack R1-P11).
    private func resetAttempts(now: ClockReading) {
        guard lastAttemptReset.map({ $0.advanced(by: RetryPolicy.attemptResetInterval) <= now }) ?? true else {
            return
        }
        lastAttemptReset = now
        attemptResetGeneration += 1
    }

    /// Applies one observation and returns the debounce timer it asks for.
    private func observe(_ observation: NetworkObservation) async -> DebounceTimer? {
        let now = clock.now
        let effects = debouncer.observe(observation, now: now)
        if let condition = effects.pathChange {
            publish(connectivityModel.pathChanged(to: condition))
            signal.notify()
        }
        switch effects.action {
        case .none, .cancelSchedule:
            if case .pathSatisfied = observation {
                signal.notify()
            }
            return nil
        case .advanceNow(let cause):
            await advanceEpoch(cause)
            return nil
        case .schedule(let token, let due):
            return DebounceTimer(token: token, due: due)
        }
    }

    /// A debounce timer elapsed.
    private func debounceElapsed(token: Int) async {
        guard let cause = debouncer.fire(token: token, now: clock.now) else {
            return
        }
        await advanceEpoch(cause)
    }

    /// Advances the epoch: flush both sessions, cancel every read issued earlier that has no response byte or
    /// whose bytes stopped more than 5 s ago (a read receiving bytes keeps its own idle deadline), move open
    /// breakers to half-open, forget server errors in the negative cache, and reset retry attempt counts at
    /// most once per 60 s. Side effects are never cancelled: classification decides their outcome.
    private func advanceEpoch(_ cause: EpochCause) async {
        epoch = epoch.next
        let current = epoch
        Log.network.notice("network epoch \(current.description, privacy: .public): \(cause.name, privacy: .public)")
        await configuration.transport.flushConnections()
        let now = clock.now
        let cancelled = inFlight.all.filter { exchange in
            guard exchange.facts.epoch < current, exchange.facts.effect == .read else {
                return false
            }
            let activity = exchange.activity
            let stalled = activity.lastByteAt.map { $0.advanced(by: Self.stalledAfter) < now } ?? true
            return stalled && exchange.cancel(.epoch)
        }.count
        if cancelled > 0 {
            Log.network.info("network epoch \(current.description, privacy: .public) cancelled \(cancelled, privacy: .public) requests without bytes")
        }
        breakers.networkEpochAdvanced()
        negativeCache.networkEpochAdvanced()
        resetAttempts(now: now)
        epochUpdates.publish(EpochAdvance(epoch: current, cause: cause))
        signal.notify()
    }

    /// How long a read's bytes may have stopped before an epoch treats it like a read without bytes.
    static let stalledAfter: Duration = .seconds(5)
}

/// A debounce timer the follow loop runs.
private struct DebounceTimer: Sendable {
    /// The debouncer's token.
    let token: Int
    /// When it fires.
    let due: ClockReading
}
