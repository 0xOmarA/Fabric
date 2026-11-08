package import FabricCore
package import FabricNotify
package import FabricStore
internal import os

/// The one timer actor of the notification ledger (PN 1.3.5, 1.7.6, 1.9, 1.7.3): one per owned account, built
/// with the owner components and gone with the lease, committing each due deadline as a `notify.deadlinesDue` job
/// transaction through the ledger.
///
/// | Deadline | Clock | Set from |
/// |---|---|---|
/// | decryption grace (8 s) | awake | a live candidate first seen waiting for decryption in this lease |
/// | context grace (30 s) | awake | a candidate seen waiting for context (restarts at a new owner) |
/// | update grace (30 s) | awake | a shown placeholder whose update the ledger holds for its sender's device list (restarts at a new owner) |
/// | ring re-alert (every 25 s) | awake | a ringing call, from its present decision (first 25 s after a new owner's first committed segment) |
/// | ring end | continuous | `notify_ring.ends_at` against the homeserver's clock |
/// | verification-alert expiry | continuous | `notify_alert.expires_at` against the homeserver's clock |
///
/// Candidates waiting when the lease begins were decided by a previous owner whose arrival instants are gone: their
/// decryption grace is treated as expired at once (the conservative path of PN 1.7.6), and the ledger presents what
/// that decides silently, since no owner remembers the arrival (CR-W7-12). Open rings wait for the new owner's first
/// committed final segment (spec: signal only after a completed sync), whose `Date` gives the homeserver's time:
/// `resumeRings` continues each ring with at least 10 s left or ends it as `expired` (PN 1.9 "Owner change"). The timer
/// watches for that segment from when it is built, with the owner and before the lease starts its sync loop: the
/// lease's first `/sync` asks the server not to wait, so its final segment can commit before `run()` starts, and a
/// watch that began there would leave rings and alerts waiting for the next final segment, up to one long poll later
/// (an incoming call would ring late at launch). There is no `RingAlerter`: a re-alert is a ledger decision the
/// reconciler adds after reading the delivered list, so the reconciler stays the only component that ever adds
/// (round 3: R3-NOTIFICATIONS-05). A verification alert's expiry is placed on the continuous clock anew at every pass
/// from the homeserver's time then, so a `Date` that moved the homeserver's time ahead brings it nearer (CR-W13-158).
/// Each deadline fires at most once per lease (a candidate the ledger leaves waiting, such as one whose envelope is
/// silent, is not retried), re-alerts excepted, which repeat while the ring rings.
///
/// ```swift
/// let deadlines = LedgerDeadlines(ledger: ledger, writer: writer, readers: readers, feed: feed, homeserver: clock, time: time)
/// group.addTask { try await deadlines.run() }   // cancelled with the lease
/// ```
package actor LedgerDeadlines {
    /// How long a live undecryptable candidate waits for its key.
    package static let decryptionGrace: Duration = .seconds(8)
    /// How long an undetermined candidate waits for its push context.
    package static let contextGrace: Duration = .seconds(30)
    /// How often a ringing call re-alerts, in awake time.
    package static let reAlertInterval: Duration = .seconds(25)

    /// The ledger, whose transactions decide.
    private let ledger: NotificationLedger
    /// The owner's writer.
    private let writer: FencedWriter
    /// The owner's readers.
    private let readers: ReaderPool
    /// The writer's change feed.
    private let feed: ChangeFeed
    /// The homeserver's clock.
    private let homeserver: any HomeserverClock
    /// Awake time: graces and re-alerts.
    private let awake: OpenedClock
    /// Continuous time: ring ends and alert expiries.
    private let continuous: OpenedClock
    /// The process's clocks: the `now` of the timer's transactions (backbone 3.7).
    private let time: TimeSource
    /// Every deadline known in this lease and where it stands, counted in the composition's census (`deadlines.ledger`,
    /// backbone 6.4): a deadline whose candidate was decided leaves at the next refresh, and none outlive the timer.
    private let schedule: CountedEntries<LedgerDeadline, DeadlineStanding>
    /// Whether the lease's first committed final segment was seen (rings and alerts wait for it).
    private var phase = LeasePhase.awaitingFirstSegment
    /// Set by the lease's first committed final segment; registered when the timer is built, so it sees a segment that
    /// commits before `run()` subscribes. `nil` once the segment was seen or the timer stopped.
    private var firstSegment: CommitLatch?
    /// Woken by commits.
    private let committed = WakeSignal()

    /// A timer over `ledger` committing through `writer`, counting its deadlines and its clocks' sleepers in `census`.
    package init(
        ledger: NotificationLedger, writer: FencedWriter, readers: ReaderPool, feed: ChangeFeed, homeserver: any HomeserverClock, time: TimeSource,
        census: ResourceCensus = .standalone()
    ) {
        self.ledger = ledger
        self.writer = writer
        self.readers = readers
        self.feed = feed
        self.homeserver = homeserver
        awake = OpenedClock.suspending(of: time).counted(in: census)
        continuous = OpenedClock.continuous(of: time).counted(in: census)
        self.time = time
        schedule = CountedEntries(counting: census.counter(CensusName("deadlines.ledger")))
        firstSegment = feed.latch { record in Self.isFinalSegment(record) }
    }

    /// Runs until the calling task is cancelled (the lease ends); throws when the store fails, `fenced` included. A run
    /// that stopped leaves the feed; one that failed keeps watching for the first segment for the supervisor's next run.
    package func run() async throws(StoreFailure) {
        let subscription = feed.subscribeToEveryCommit()
        try await adoptInherited()
        let firstSegment = firstSegment
        let end = await withTrackedTaskGroup(in: time.activity, of: DeadlineLoopEnd?.self) { group in
            if let firstSegment {
                group.addTask("ledgerDeadlines.firstSegment") {
                    for await _ in firstSegment.wakeups where firstSegment.isSet {
                        break
                    }
                    await self.firstSegmentLatched(firstSegment)
                    return nil
                }
            }
            group.addTask("ledgerDeadlines.commits") {
                for await _ in subscription.wakeups {
                    await self.commitsArrived(subscription.drain())
                }
                return .stopped
            }
            group.addTask("ledgerDeadlines.loop") { await self.loop() }
            var first = DeadlineLoopEnd.stopped
            while let next = await group.next() {
                if let next {
                    first = next
                    break
                }
            }
            group.cancelAll()
            return first
        }
        if case .failed(let failure) = end {
            throw failure
        }
        leaveFirstSegmentWatch()
    }

    /// The deadlines currently scheduled, by kind (diagnostics and tests).
    package var scheduled: [LedgerDeadline] {
        schedule.entries.compactMap { deadline, standing in
            switch standing {
            case .due: deadline
            case .fired, .awaitingHomeserverTime: nil
            }
        }
    }

    /// The candidates a previous owner left waiting: decryption graces expire at once, context graces restart, and
    /// the placeholders whose update it held are held again, their graces restarting at the first refresh.
    private func adoptInherited() async throws(StoreFailure) {
        let ledger = ledger
        let pending = try await readers.read { snapshot throws(StoreFailure) in
            try ledger.adoptHeldUpdates(in: snapshot)
            return try LedgerInspection.pendingDeadlines(in: snapshot)
        }.value
        let now = awake.elapsed()
        for deadline in pending {
            switch deadline {
            case .decryptionGrace: schedule[deadline] = .due(DueReading(clock: .awake, reading: now))
            case .contextGrace: schedule[deadline] = .due(DueReading(clock: .awake, reading: now + Self.contextGrace))
            case .updateGrace, .ringEnd, .ringReAlert, .alertExpiry: break
            }
        }
    }

    /// Records arriving commits: the first committed final segment resumes rings and alerts, and every ledger
    /// change may add or remove deadlines. A final segment among them counts as well as the latch does: after a failed
    /// run, the latch's wakeups may have ended with that run's cancellation.
    private func commitsArrived(_ records: [CommitRecord]) {
        if records.contains(where: Self.isFinalSegment) {
            firstSegmentCommitted()
        }
        committed.notify()
    }

    /// The latch of the first segment was set (or its wakeups ended): when it is still the one watched and set, the
    /// segment counts and the loop passes.
    private func firstSegmentLatched(_ latch: CommitLatch) {
        guard firstSegment === latch, latch.isSet else {
            return
        }
        firstSegmentCommitted()
        committed.notify()
    }

    /// The lease's first final segment committed: rings and alerts resume at the next pass.
    private func firstSegmentCommitted() {
        leaveFirstSegmentWatch()
        if case .awaitingFirstSegment = phase {
            phase = .firstSegmentCommitted
        }
    }

    /// Stops watching for the first segment and leaves the feed.
    private func leaveFirstSegmentWatch() {
        firstSegment?.cancel()
        firstSegment = nil
    }

    /// Passes and waits until cancelled or the store fails.
    private func loop() async -> DeadlineLoopEnd {
        while !Task.isCancelled {
            let generation = committed.generation
            do {
                try await pass()
            } catch {
                Log.notifications.error("ledger deadlines stopped: \(String(describing: error), privacy: .public)")
                return .failed(error)
            }
            await wait(since: generation)
        }
        return .stopped
    }

    /// One pass: resume rings after the first segment, refresh the schedule from the store, fire what is due.
    private func pass() async throws(StoreFailure) {
        if case .firstSegmentCommitted = phase {
            phase = .resumed
            try await resumeRings()
        }
        try await refresh()
        let due = dueNow()
        guard !due.isEmpty else {
            return
        }
        let ledger = ledger
        let instant = time.continuousNow
        _ = try await writer.write(
            .job(NotificationLedger.deadlinesJob, TraceID.random()), context: CommitContext(attention: .none, now: instant, receivedAt: instant)
        ) { txn throws(StoreFailure) in
            try ledger.deadlinesDue(due, in: &txn)
        }
        let now = awake.elapsed()
        for deadline in due {
            if case .ringReAlert = deadline {
                schedule[deadline] = .due(DueReading(clock: .awake, reading: now + Self.reAlertInterval))
            } else {
                schedule[deadline] = .fired
            }
        }
    }

    /// The new owner's ring resumption, in one job transaction (PN 1.9 "Owner change").
    private func resumeRings() async throws(StoreFailure) {
        let ledger = ledger
        let homeserverNow = homeserver.now
        let instant = time.continuousNow
        let resumed = try await writer.write(
            .job(NotificationLedger.deadlinesJob, TraceID.random()), context: CommitContext(attention: .none, now: instant, receivedAt: instant)
        ) { txn throws(StoreFailure) in
            try ledger.resumeRings(homeserverNow: homeserverNow, in: &txn)
        }.value
        let continuousNow = continuous.elapsed()
        let awakeNow = awake.elapsed()
        for ring in resumed {
            schedule[.ringEnd(room: ring.room, callId: ring.callId)] = .due(DueReading(clock: .continuous, reading: continuousNow + ring.remaining))
            schedule[.ringReAlert(room: ring.room, callId: ring.callId)] = .due(DueReading(clock: .awake, reading: awakeNow + Self.reAlertInterval))
        }
    }

    /// Adds the deadlines the store now holds that the schedule lacks and drops those it no longer holds.
    private func refresh() async throws(StoreFailure) {
        let ledger = ledger
        let state = try await readers.read { snapshot throws(StoreFailure) in
            StoredDeadlines(
                pending: try ledger.pendingDeadlines(in: snapshot), rings: try snapshot.query(RingEndsQuery.open, NoBindings()),
                alerts: try snapshot.query(AlertExpiriesQuery.shown, NoBindings()))
        }.value
        let awakeNow = awake.elapsed()
        var present: Set<LedgerDeadline> = []
        for deadline in state.pending {
            present.insert(deadline)
            switch deadline {
            case .decryptionGrace where schedule[deadline] == nil:
                schedule[deadline] = .due(DueReading(clock: .awake, reading: awakeNow + Self.decryptionGrace))
            case .contextGrace where schedule[deadline] == nil, .updateGrace where schedule[deadline] == nil:
                schedule[deadline] = .due(DueReading(clock: .awake, reading: awakeNow + Self.contextGrace))
            case .ringEnd(let room, let callId) where phase == .resumed:
                present.insert(.ringReAlert(room: room, callId: callId))
                if schedule[deadline] == nil || schedule[deadline] == .awaitingHomeserverTime {
                    schedule[deadline] = standing(until: state.rings.first { $0.room == room.value && $0.callId == callId }?.endsAt)
                }
                if schedule[.ringReAlert(room: room, callId: callId)] == nil {
                    schedule[.ringReAlert(room: room, callId: callId)] = .due(DueReading(clock: .awake, reading: awakeNow + Self.reAlertInterval))
                }
            case .alertExpiry(let key) where phase == .resumed:
                // Placed anew at every pass: a later `Date` that put the homeserver's time ahead of the estimate the
                // last placement used brings the expiry nearer, so the alert is withdrawn by the homeserver's clock and
                // not by this process's (an estimate never moves back, so the placement never moves later).
                if schedule[deadline] != .fired {
                    schedule[deadline] = standing(until: state.alerts.first { $0.key == key.bytes }?.expiresAt)
                }
            case .decryptionGrace, .contextGrace, .updateGrace, .ringEnd, .ringReAlert, .alertExpiry:
                break
            }
        }
        for deadline in schedule.keys where !present.contains(deadline) {
            schedule[deadline] = nil
        }
    }

    /// When a homeserver-clock deadline falls on the continuous clock; waits for the time while it is unknown.
    private func standing(until instant: ServerInstant?) -> DeadlineStanding {
        guard let instant else {
            return .due(DueReading(clock: .continuous, reading: continuous.elapsed()))
        }
        guard case .known(let now) = homeserver.now else {
            return .awaitingHomeserverTime
        }
        return .due(DueReading(clock: .continuous, reading: continuous.elapsed() + max(now.duration(to: instant), .zero)))
    }

    /// The deadlines due now on their clocks.
    private func dueNow() -> [LedgerDeadline] {
        let awakeNow = awake.elapsed()
        let continuousNow = continuous.elapsed()
        return schedule.entries.compactMap { deadline, standing in
            guard case .due(let due) = standing else {
                return nil
            }
            switch due.clock {
            case .awake: return due.reading <= awakeNow ? deadline : nil
            case .continuous: return due.reading <= continuousNow ? deadline : nil
            }
        }.sorted { "\($0)" < "\($1)" }
    }

    /// Waits for a commit after `generation`, or the earliest due reading on either clock.
    private func wait(since generation: Int) async {
        let dues = schedule.entries.values.compactMap { standing -> DueReading? in
            if case .due(let due) = standing { due } else { nil }
        }
        let nextAwake = dues.filter { $0.clock == .awake }.map(\.reading).min()
        let nextContinuous = dues.filter { $0.clock == .continuous }.map(\.reading).min()
        let committed = committed
        let awake = awake
        let continuous = continuous
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("ledgerDeadlines.commit") { await committed.wait(since: generation) }
            if let nextAwake {
                group.addTask("ledgerDeadlines.awakeDue") { try? await awake.sleep(until: ClockReading(sinceOrigin: nextAwake)) }
            }
            if let nextContinuous {
                group.addTask("ledgerDeadlines.continuousDue") { try? await continuous.sleep(until: ClockReading(sinceOrigin: nextContinuous)) }
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// Whether a commit applied a sync response's final segment.
    private static func isFinalSegment(_ record: CommitRecord) -> Bool {
        if case .syncBatch(_, _, .final, _) = record.origin {
            return true
        }
        return false
    }
}

/// Where one deadline stands.
private enum DeadlineStanding: Sendable, Equatable {
    /// Due at this reading.
    case due(DueReading)
    /// Its homeserver-clock instant waits for the homeserver's time.
    case awaitingHomeserverTime
    /// Fired in this lease.
    case fired
}

/// A due reading on one of the two clocks.
private struct DueReading: Sendable, Equatable {
    /// Which clock.
    let clock: DeadlineClock
    /// The reading.
    let reading: Duration
}

/// The clock a deadline is measured on.
private enum DeadlineClock: Sendable, Equatable {
    /// Awake time (`SuspendingClock`).
    case awake
    /// Continuous time (`ContinuousClock`).
    case continuous
}

/// Whether the lease's first committed final segment was seen.
private enum LeasePhase: Sendable, Equatable {
    /// Not yet: rings and alerts wait.
    case awaitingFirstSegment
    /// Seen; rings are resumed at the next pass.
    case firstSegmentCommitted
    /// Rings were resumed.
    case resumed
}

/// How the timer's tasks ended.
private enum DeadlineLoopEnd: Sendable {
    /// Cancelled with the lease, or the feed ended.
    case stopped
    /// The store failed.
    case failed(StoreFailure)
}

/// What one refresh read.
private struct StoredDeadlines: Sendable {
    /// The pending deadlines' identities, the ledger's held updates among them.
    let pending: [LedgerDeadline]
    /// The open rings' ends.
    let rings: [RingEndRow]
    /// The shown alerts' expiries.
    let alerts: [AlertExpiryRow]
}
