package import FabricCore
package import FabricStore
internal import FabricSync
internal import os

/// The owner's poster of one account (PN 1.8.3; backbone 3.6): makes the operating system's delivered notifications
/// of the account equal its presented rows. Built from the owner's `FencedWriter` when the lease is granted and
/// destroyed before the writer closes (PN 1.3.5); it is the only component that adds a notification of the account.
///
/// One pass:
///
/// 1. `D` := the delivered list, filtered to the account's prefix;
/// 2. after (1) returned, the live rows `L` in one snapshot (headers, no payloads);
/// 3. remove `D − L`;
/// 4. delivered rows of `L` that `D` lacks are dismissals, at once when this instance saw them listed or added them,
///    otherwise once they stayed missing for `AbsenceSightings.confirmAfter` (macOS lists an add some time after it
///    completed, so a new owner can miss the previous owner's last adds);
/// 5. pending rows, ring lane first, at most 64 adds (see `ReconcilerPlan`), whose payloads alone are opened, each
///    only at the revision `L` read (see `PresentedSnapshot`);
/// 6. one write transaction records the adds, dismissals and rejections, committed without a sync of its own
///    (`ReconcilerParts.records`, `CommitFlush.deferred`).
///
/// Each pass runs under the parts' activity assertion (PN 1.2.4: the agent is never napped inside a pass).
///
/// Passes never overlap, record included, so no pass plans while an earlier pass's adds are unrecorded. The record, the
/// poster's only commit, makes no sync of its own (PN 1.8.3, 1.15): a slow disk (attack X2's parallel writers, BB-A23)
/// stretches the power-safe commit of the sync batch that decided the adds, not the record, so the record holds neither
/// the owner's writer nor the next pass for an fsync. A power cut that loses a record leaves its adds' rows pending,
/// which the next instance inherits as stale and records from the delivered list without a second add, or adds
/// quietly (1.8.4).
///
/// Because it lists before it reads and adds only rows that were in `L`, a removal of step 3 can never remove a
/// notification it just posted (attack R1-IC-04), and a ring re-alert, a decision of the ledger, is added by the
/// same pass after the delivered list showed whether the user closed the ring (R3-NOTIFICATIONS-05).
///
/// Triggers: a committed change of `notificationLedger` (coalesced to 50 ms), component start, `wake(_:)` (wake,
/// activation), the 5-minute safety pass, the moment a waiting row becomes stale, and a presenter error (retried
/// under the backbone's retry policy; five minutes of awake time without progress while rows are pending is
/// `posterStalled`). A yielding owner calls `finalPass()` after cancelling `run()`; it is skipped for
/// `loggingOut`, whose notifications are only removed (PN 1.8.5).
///
/// ```swift
/// let reconciler = PresentationReconciler(parts: parts, time: .system)
/// try await reconciler.prepare()                 // before the sync loop starts: fixes the inherited set
/// group.addTask { try await reconciler.run() }   // cancelled with the lease
/// // yield: cancel run(), then
/// await reconciler.finalPass()
/// ```
package actor PresentationReconciler {
    /// The origin of the reconciler's record transactions.
    package static let job = JobName("notify.reconcile")
    /// How long ledger commits are coalesced before a pass.
    package static let coalescing: Duration = .milliseconds(50)
    /// The safety pass interval, in awake time.
    package static let safetyInterval: Duration = .seconds(300)
    /// Awake time without progress, with rows pending, after which the poster is stalled.
    package static let stallAfter: Duration = .seconds(300)
    /// The bound of the yielding owner's last pass.
    package static let finalPassBound: Duration = .seconds(1)

    /// What the reconciler works with.
    private let parts: ReconcilerParts
    /// The census its scans meter their pages in.
    private let census: ResourceCensus
    /// The clocks.
    private let time: TimeSource
    /// Continuous time: the coalescing delay, retries and the last pass's bound.
    private let continuous: OpenedClock
    /// Awake time: the timed pass's wait.
    private let suspending: OpenedClock
    /// Awake time since the instance started.
    private let awake: AwakeTimeline
    /// Wakes the loop.
    private let signal = ReconcileSignal()
    /// Whether the inherited set is fixed.
    private var preparation = Preparation.unprepared
    /// When this instance first saw each pending first present (updated in place by every pass).
    private var sightings = PendingSightings(inherited: [])
    /// What this instance knows of the delivered rows the delivered list lacks.
    private var absences = AbsenceSightings()
    /// The passes the presenter failed in a row.
    private var failures = FailureStreak.none
    /// The awake instant of the last pass that made progress.
    private var lastProgress: Duration = .zero
    /// What was last reported to the health model.
    private var progress = PosterProgress.progressing
    /// Whether a pass runs.
    private var passing = false
    /// Passes waiting for the running one, each a tracked wait (backbone 3.7).
    private var passWaiters: [TrackedResumer<Void, Never>] = []
    /// Where the loop of `run()` is: waiting for a signal, or anywhere else.
    private var parking = LoopParking.elsewhere
    /// The store work of this instance's preparation and passes so far (tests and diagnostics; nothing decides on it).
    package private(set) var work = ReconcilerWork()

    /// A reconciler over `parts`, timing on `time`, metering the pages of its scans in `census` (`notify.liveScanRows`,
    /// backbone 6.4).
    package init(parts: ReconcilerParts, time: TimeSource, census: ResourceCensus = .standalone()) {
        self.parts = parts
        self.time = time
        self.census = census
        continuous = OpenedClock.continuous(of: time)
        suspending = OpenedClock.suspending(of: time)
        awake = AwakeTimeline(clock: time.suspending)
    }

    /// Fixes the inherited set: the rows pending now were decided by a previous owner or process instance and count
    /// as stale. The owner calls it right after acquisition, before its first batch; `run()` and `pass()` call it
    /// when it has not run. It reads the pending rows alone (`PresentedSnapshot.inheritedFirstPresents`): the new
    /// owner prepares before it owns, so the delivered rows of a large backlog would lengthen the handover.
    package func prepare() async throws(StoreFailure) {
        guard case .unprepared = preparation else {
            return
        }
        let list = parts.list
        let build = parts.build
        let prefix = prefix
        let census = census
        let inherited = try await parts.readers.read { snapshot throws(StoreFailure) in
            StepCounted(
                value: try PresentedSnapshot.inheritedFirstPresents(
                    list: list, build: build, under: prefix, in: snapshot, census: census),
                steps: snapshot.statementSteps)
        }.value
        work.read(inherited.steps)
        sightings = PendingSightings(inherited: inherited.value)
        preparation = .prepared
    }

    /// Makes the next wait of `run()` end at once.
    package nonisolated func wake(_ trigger: ReconcileTrigger) {
        signal.notify()
    }

    /// Whether the loop of `run()` has nothing to do until a new trigger or its timed pass (PN 4.4 `reconciler` line):
    /// it waits for a signal, no pass runs, no trigger advanced the signal since the pass before that wait read it, and
    /// the change feed holds no ledger commit for it (one it holds is absorbed here, as the feed task would). So every
    /// trigger and commit before the call was handled by a pass that has ended, and no pass is running, coalescing,
    /// retrying or due at once. A test that changes what the next pass would do (PN-S4 gives the permission back so that only the
    /// yield's last pass adds) waits for this instead of the end of some pass, which an earlier trigger may have
    /// begun while a later one still schedules another.
    package func settlement() -> ReconcilerSettlement {
        guard case .awaitingSignal(let since, let feed, let timedPass) = parking, !passing, signal.isQuiet(since: since, absorbing: feed) else {
            return .working
        }
        let left = timedPass - awake.elapsed()
        guard left > .zero else {
            return .working
        }
        return .settled(timedPassIn: left)
    }

    /// Runs passes until the calling task is cancelled (the lease ends); throws when the store fails, `fenced`
    /// included, so the runtime treats it like its other owner loops. Both children are tracked tasks of the time
    /// source's activity (backbone 3.7).
    package func run() async throws(StoreFailure) {
        let subscription = parts.feed.subscribe([.notificationLedger])
        let signal = signal
        let end = await withTrackedTaskGroup(in: time.activity, of: LoopEnd.self) { group in
            group.addTask("notify.reconcile.feed") {
                for await _ in subscription.wakeups {
                    signal.absorb(subscription)
                }
                return .stopped
            }
            group.addTask("notify.reconcile.loop") {
                await self.loop(feed: subscription)
            }
            let first = await group.next() ?? .stopped
            group.cancelAll()
            return first
        }
        if case .failed(let failure) = end {
            throw failure
        }
    }

    /// The yielding owner's last pass, bounded at one second with the wait that follows it: once the bound passes, the
    /// pass stops at its next step (before an add or before its record), and whatever it added unrecorded is found in
    /// the delivered list by the next owner and recorded without a second add (PN 1.8.4). After the pass it waits,
    /// within the same bound, until the center lists this process's adds (`awaitListing()`): macOS lists an add some
    /// time after it completes, and the next owner's first pass read a recorded notification the list did not hold yet
    /// as dismissed by the user and removed it (acceptance E8, 2026-11-13).
    package func finalPass() async {
        let clock = continuous
        let presenter = parts.presenter
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("notify.reconcile.last") {
                do {
                    _ = try await self.pass(kind: .last)
                } catch {
                    Log.notifications.error("last reconciler pass failed: \(cases: error)")
                }
                await presenter.awaitListing()
            }
            group.addTask("notify.reconcile.lastBound") {
                try? await clock.sleep(for: Self.finalPassBound)
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// A logging-out owner's wait before it lets the account go (N-4): no last pass runs for `loggingOut` (PN 1.3.2), but
    /// the logout's wipe, perhaps in the other process, lists the delivered notifications to remove them, and macOS lists
    /// an add some time after it completes. So the owner waits until the center lists this process's adds
    /// (`awaitListing()`), bounded at `finalPassBound` on the same clock as the last pass; the wipe lists again later for
    /// an add macOS lists after the bound (`NotificationWipe`).
    package func awaitListingBeforeWipe() async {
        let clock = continuous
        let presenter = parts.presenter
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            group.addTask("notify.reconcile.listingBeforeWipe") {
                await presenter.awaitListing()
            }
            group.addTask("notify.reconcile.listingBeforeWipeBound") {
                try? await clock.sleep(for: Self.finalPassBound)
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// One pass (PN 1.8.3), returning once its record has committed. Passes never overlap: a pass that starts while
    /// another runs, its record commit included, waits for it.
    @discardableResult
    package func pass() async throws(StoreFailure) -> PassOutcome {
        try await pass(kind: .regular)
    }

    /// One pass of `kind`. A pass whose task is cancelled (the loop of a yielding owner) stops after its listing or
    /// its snapshot without opening a payload, removing, adding or recording: the owner's last pass follows at once and
    /// does that work, so a yield waits for one pass, not for the rest of a pass over a backlog and then another
    /// (backbone 9.1 handover budget, PN 1.3.2).
    private func pass(kind: PassKind) async throws(StoreFailure) -> PassOutcome {
        await enterPass()
        let held = parts.activity.begin(.reconcilerPass)
        defer {
            held.end()
            leavePass()
        }
        try await prepare()
        let delivered: [DeliveredNotification]
        do throws(PresenterFailure) {
            delivered = try await parts.presenter.delivered()
        } catch {
            let rows = try await parts.readers.read { snapshot throws(StoreFailure) in
                StepCounted(value: try PresentedSnapshot.hasPending(in: snapshot), steps: snapshot.statementSteps)
            }.value
            work.read(rows.steps)
            return await presenterFailed(rows.value)
        }
        guard !Task.isCancelled else {
            return PassOutcome(plan: nil, added: [], recorded: 0, next: .onSignal)
        }
        let listed = DeliveredList(delivered, under: prefix)
        let summary = try await scan(listed)
        guard !Task.isCancelled else {
            return PassOutcome(plan: nil, added: [], recorded: 0, next: .onSignal)
        }
        let now = awake.elapsed()
        sightings.observe(summary.firstPresents, at: now)
        let missing = absences.sort(summary.dismissed, at: now)
        let posting = await posting(summary.needsPermission)
        let observed = sightings
        let plan = try ReconcilerPlan(
            summary: summary, posting: posting, sightings: { observed.state(of: $0, at: now) }, under: prefix, waitingToBeListed: Set(missing.waiting))
        let opened = try await open(plan.adds)
        if !plan.removals.isEmpty {
            await parts.presenter.remove(plan.removals)
            for identifier in plan.removals {
                NotificationLog.removed(identifier, by: parts.poster, under: prefix)
            }
        }
        if NotifyCrashPoints.afterRemoveBeforePassEnd.reach() == .fail {
            return PassOutcome(plan: plan, added: [], recorded: 0, next: .onSignal)
        }
        let adds = await perform(opened.ready, kind: kind)
        absences.passed(listed: listed, added: adds.completed.map(\.revision.identifier))
        var record = ReconcilerRecord()
        record.adds = plan.recordedWithoutAdd.map { CompletedAdd(revision: $0, record: .pendingRow) } + adds.completed
        record.dismissals = plan.dismissals + opened.dismissals
        record.rejections = plan.rejections + opened.rejections + adds.refused
        guard adds.stop != .abandoned, !Task.isCancelled else {
            return PassOutcome(plan: plan, added: adds.requests, recorded: 0, next: .onSignal)
        }
        let recorded = try await write(record)
        logRecorded(record, alreadyDelivered: plan.recordedWithoutAdd)
        if case .presenterUnavailable = adds.stop {
            let failed = await presenterFailed(.pending)
            return PassOutcome(plan: plan, added: adds.requests, recorded: recorded, next: failed.next)
        }
        await progressed()
        return PassOutcome(plan: plan, added: adds.requests, recorded: recorded, next: next(after: plan, opened: opened))
    }

    /// The account's identifier prefix, under which the pass keys its rows.
    private var prefix: String {
        NotificationIdentifier.accountPrefix(parts.account)
    }

    /// `L` compared with `delivered`, read in one snapshot.
    private func scan(_ delivered: DeliveredList) async throws(StoreFailure) -> LiveSummary {
        let build = parts.build
        let list = parts.list
        let prefix = prefix
        let census = census
        let scanned = try await parts.readers.read { snapshot throws(StoreFailure) in
            StepCounted(
                value: try PresentedSnapshot.scan(
                    delivered, list: list, build: build, under: prefix, in: snapshot, census: census),
                steps: snapshot.statementSteps)
        }.value
        work.read(scanned.steps)
        return scanned.value
    }

    /// The planned adds with their payloads, read in one snapshot (none when nothing is planned).
    private func open(_ adds: [PlannedAdd]) async throws(StoreFailure) -> OpenedAdds {
        guard !adds.isEmpty else {
            return OpenedAdds()
        }
        let opened = try await parts.readers.read { snapshot throws(StoreFailure) in
            StepCounted(value: try PresentedSnapshot.open(adds, in: snapshot), steps: snapshot.statementSteps)
        }.value
        work.read(opened.steps)
        return opened.value
    }

    /// The permission for a pass: read (at most once a second) only when a first present waits to be added.
    private func posting(_ need: PermissionNeed) async -> PostingPermission {
        switch need {
        case .needed: await parts.authorization.read(.beforeAdds).posting
        case .notNeeded: .allowed
        }
    }

    /// Gives the presenter the planned adds in order; a refused request is rejected and the lane continues, an
    /// unavailable presenter stops the adds for a retry. A pass with adds reaches `notify.afterDecisionBeforeAdd`
    /// first: its rows are committed decisions no add has shown yet, and an armed `fail` rule abandons the pass
    /// unrecorded, as a kill there would.
    private func perform(_ planned: [OpenedAdd], kind: PassKind) async -> AddResults {
        var results = AddResults()
        if !planned.isEmpty, NotifyCrashPoints.afterDecisionBeforeAdd.reach() == .fail {
            results.stop = .abandoned
            return results
        }
        let hasMessages = planned.contains { $0.request.category.usesMessageTitle }
        let account = hasMessages ? await parts.accountForMessageSubtitle() : nil
        for (index, add) in planned.enumerated() {
            guard !Task.isCancelled else {
                results.stop = .cancelled
                return results
            }
            let request = PresenterRequest(
                presenting: add.request, sound: add.sound, interruption: add.interruption, renderer: parts.renderer,
                accountForSubtitle: account, isDirect: add.isDirect)
            do throws(PresenterFailure) {
                try await parts.presenter.add(request)
                NotificationLog.posted(add, by: parts.poster, under: prefix)
                results.requests.append(request)
                results.completed.append(CompletedAdd(revision: add.revision, record: add.record))
            } catch {
                switch error {
                case .refused:
                    Log.notifications.error("the presenter refused a request; its row is rejected")
                    results.refused.append(PresentedRejection(identifier: add.revision.identifier, reason: .presenterRejected))
                    continue
                case .unavailable:
                    results.stop = .presenterUnavailable
                    return results
                }
            }
            if NotifyCrashPoints.afterAddBeforeRecord(index).reach() == .fail {
                results.stop = .abandoned
                return results
            }
            if case .last = kind, index == 0, NotifyCrashPoints.midLastPass.reach() == .fail {
                results.stop = .abandoned
                return results
            }
        }
        return results
    }

    /// Records a pass in one transaction, through the parts' record committer: the owner's writer, without a sync of
    /// the commit's own (`CommitFlush.deferred`).
    private func write(_ record: ReconcilerRecord) async throws(StoreFailure) -> Int {
        guard !record.isEmpty else {
            return 0
        }
        let ledger = parts.ledger
        let build = parts.build
        let instant = time.continuousNow
        work.recordCommitted()
        return try await parts.records.commitRecord(
            .job(Self.job, TraceID.random()), context: CommitContext(attention: .none, now: instant, receivedAt: instant)
        ) { txn throws(StoreFailure) in
            try record.write(ledger: ledger, build: build, in: &txn)
        }
    }

    /// Logs what a committed record says beyond the adds, which were logged as they were made: the rows already
    /// delivered (recorded without a second add), the user's dismissals and the rejections.
    private func logRecorded(_ record: ReconcilerRecord, alreadyDelivered: [PresentedRevision]) {
        let poster = parts.poster
        let prefix = prefix
        for revision in alreadyDelivered {
            NotificationLog.alreadyDelivered(revision, by: poster, under: prefix)
        }
        for identifier in record.dismissals {
            NotificationLog.dismissed(identifier, by: poster, under: prefix)
        }
        for rejection in record.rejections {
            NotificationLog.rejected(rejection, by: poster, under: prefix)
        }
    }

    /// What follows a pass that completed.
    private func next(after plan: ReconcilerPlan, opened: OpenedAdds) -> NextPass {
        switch (plan.remainder, opened.remainder) {
        case (.more, _), (_, .more): return .immediately
        case (.none, .none): break
        }
        let prefix = prefix
        let due = [sightings.nextStaleness(of: plan.waiting.map { PresentedKey($0, under: prefix) }), absences.nextConfirmation].compactMap { $0 }.min()
        if let due {
            return .at(due)
        }
        return .onSignal
    }

    /// Handles a presenter failure: reads the permission again, backs off, and reports a stall once rows have been
    /// pending for five minutes of awake time without a pass that made progress (with nothing pending, the stall
    /// clock does not run).
    private func presenterFailed(_ rows: PendingRows) async -> PassOutcome {
        let attempt: RetryAttempt
        switch failures {
        case .none: attempt = .first
        case .failing(let previous): attempt = previous.next
        }
        failures = .failing(attempt)
        await parts.authorization.read(.presenterError)
        switch (rows, progress) {
        case (.nonePending, _):
            lastProgress = awake.elapsed()
        case (.pending, .progressing) where awake.elapsed() - lastProgress >= Self.stallAfter:
            progress = .stalled
            Log.notifications.error("poster stalled: no progress for five minutes with rows pending")
            await parts.health?.posterProgressChanged(.stalled, account: parts.account)
        case (.pending, _):
            break
        }
        let delay = RetryPolicy.backoff(profile: .userVisible, attempt: attempt, jitter: .random())
        return PassOutcome(plan: nil, added: [], recorded: 0, next: .retry(after: delay))
    }

    /// Notes a pass that made progress.
    private func progressed() async {
        failures = .none
        lastProgress = awake.elapsed()
        if case .stalled = progress {
            progress = .progressing
            await parts.health?.posterProgressChanged(.progressing, account: parts.account)
        }
    }

    /// Waits until no other pass runs.
    private func enterPass() async {
        guard passing else {
            passing = true
            return
        }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            passWaiters.append(resumer)
        }
    }

    /// Hands the pass to the next waiter, or ends it.
    private func leavePass() {
        guard !passWaiters.isEmpty else {
            passing = false
            return
        }
        passWaiters.removeFirst().resume(returning: ())
    }

    /// Passes and waits until cancelled or the store fails; `feed` is the subscription whose commits signal it.
    private func loop(feed: ChangeSubscription) async -> LoopEnd {
        var next = NextPass.immediately
        var generation = signal.generation
        while !Task.isCancelled {
            await wait(for: next, since: generation, feed: feed)
            guard !Task.isCancelled else {
                break
            }
            do {
                // Read before the pass so a commit signalled while it runs wakes the next wait.
                generation = signal.generation
                next = try await pass().next
            } catch {
                Log.notifications.error("reconciler stopped: \(cases: error)")
                return .failed(error)
            }
        }
        return .stopped
    }

    /// Waits as `next` says, then coalesces commits for 50 ms when a signal ended the wait; the timed pass (the safety
    /// pass, a waiting row becoming stale) runs at its instant. While it waits for a signal, `parking` says so
    /// (`settlement()`). The wait for a trigger or the timed pass is one `OpenedClock.wait(for:or:since:)` on awake
    /// time, two tracked children of which the first to end decides.
    private func wait(for next: NextPass, since generation: Int, feed: ChangeSubscription) async {
        let timeout: Duration
        switch next {
        case .immediately:
            return
        case .onSignal:
            timeout = Self.safetyInterval
        case .at(let instant):
            timeout = max(instant - awake.elapsed(), .zero)
        case .retry(let delay):
            try? await continuous.sleep(for: delay)
            return
        }
        parking = .awaitingSignal(since: generation, feed: feed, timedPass: awake.elapsed() + timeout)
        let woken = await suspending.wait(for: timeout, or: signal.wake, since: generation)
        parking = .elsewhere
        switch woken {
        case .signalled:
            try? await continuous.sleep(for: Self.coalescing)
        case .deadline, .cancelled:
            return
        }
    }
}

/// Whether the reconciler's loop has work before a new trigger (`PresentationReconciler.settlement()`).
package enum ReconcilerSettlement: Sendable, Equatable {
    /// A pass runs or is due: the loop is passing, coalescing, retrying or about to pass again, a trigger or a
    /// commit arrived since its last pass read the signal, its timed pass is due, another caller's pass runs, or the
    /// loop does not run at all.
    case working
    /// The loop waits for a trigger, none arrived, and its timed pass (the safety pass, or the moment a waiting row
    /// becomes stale) is this much awake time away.
    case settled(timedPassIn: Duration)
}

/// Where the reconciler's loop is.
private enum LoopParking: Sendable {
    /// Anywhere but its wait for a signal.
    case elsewhere
    /// In its wait for a signal past `since`, fed by `feed`, until the awake instant `timedPass` of the instance.
    case awaitingSignal(since: Int, feed: ChangeSubscription, timedPass: Duration)
}

/// Whether the inherited set is fixed.
private enum Preparation: Sendable {
    /// Not yet.
    case unprepared
    /// Fixed: the reconciler's `sightings` hold the inherited rows.
    case prepared
}

/// The presenter failures of consecutive passes, for the backoff.
private enum FailureStreak: Sendable {
    /// The last pass did not fail.
    case none
    /// Passes failed in a row; the last was this attempt.
    case failing(RetryAttempt)
}

/// Whether rows wait for the presenter when it fails.
enum PendingRows: Sendable {
    /// Rows are pending: the stall clock runs.
    case pending
    /// Nothing is pending.
    case nonePending
}

/// A regular pass or the yielding owner's last.
private enum PassKind: Sendable {
    /// A pass of the loop or of a caller.
    case regular
    /// The last pass before the writer closes.
    case last
}

/// The adds of one pass.
private struct AddResults: Sendable {
    /// Requests the presenter accepted.
    var requests: [PresenterRequest] = []
    /// Their records.
    var completed: [CompletedAdd] = []
    /// Requests the presenter refused.
    var refused: [PresentedRejection] = []
    /// Why the adds stopped early.
    var stop = AddStop.finished
}

/// Why a pass's adds ended.
private enum AddStop: Sendable, Equatable {
    /// Every planned add was tried.
    case finished
    /// The presenter did not answer.
    case presenterUnavailable
    /// The task was cancelled (the last pass's bound passed).
    case cancelled
    /// A crash point abandoned the pass before its record.
    case abandoned
}

/// How the loop ended.
private enum LoopEnd: Sendable {
    /// Cancelled with the lease, or the feed ended.
    case stopped
    /// The store failed.
    case failed(StoreFailure)
}
