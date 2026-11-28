internal import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricWork

/// The readiness waits of `sync.sendRoomEvent` (backbone 4.4, attack R3-INTEGRITY-11): each writes nothing, parks
/// nothing, and is repeated by whichever owner resumes the step.
///
/// | Step | Waits for |
/// |------|-----------|
/// | `awaitPrerequisites` after it found one unmet | a commit after which the prerequisites read differently on a snapshot, the custody mirror writable again, or 30 s |
/// | `prepareShares` after EI answered `waiting` | a commit after the step's own that changed more than outgoing rows, seen from the step's commit on by the send's latch (`ShareWaitWatches`), which keeps no record and ends when the send leaves the step; or EI's recheck time (at most 10 s) |
/// | `encrypt` | the custody mirror writable and the identity gate confirmed (EI 1.7), then the key-share intents settled, each at most 60 s; shares still pending after the encrypted send's server bound in time online end the send not sent (`ShareSettlement.step`) |
/// | `transmit` of ciphertext | `CustodyMirror.ensure(atLeast:)` with the committed watermark (DC 12.2) |
///
/// A wait that ends without its condition lets the step run again, which looks again and waits again; nothing
/// depends on the wait having seen every commit. Commits that only changed outgoing rows of rooms (the waiting
/// steps' own writes, other rooms' sends) never end a wait, so two waiting sends cannot wake each other forever.
struct SendReadiness {
    /// The dependencies.
    let context: SendContext

    /// The longest prerequisite wait.
    static let prerequisiteBound = Duration.seconds(30)
    /// The longest share wait.
    static let shareBound = Duration.seconds(10)
    /// The longest custody or key-share wait before `encrypt`.
    static let encryptBound = Duration.seconds(60)

    /// Waits until `step` of `payload` can make progress. Looks up the send's share watch first, whatever the step, so a
    /// watch the send no longer needs leaves the feed, and every wait sweeps the watches of sends no longer pending
    /// (`ShareWaitWatches`); a share wait hands its watch back when it ends.
    func await(_ step: SendRoomEventStep, _ payload: SendRoomEventPayload) async {
        let watches = context.shareWatches
        let latch = await watches.latch(for: payload.transaction, since: Self.shareWait(of: step, payload.stage), readers: context.readers)
        defer {
            if let latch {
                watches.finished(latch, of: payload.transaction)
            }
        }
        switch (step, payload.stage) {
        case (.awaitPrerequisites, .waiting):
            await prerequisites(payload)
        case (.prepareShares, .sharing(_, let recheck)):
            await relevantCommit(on: latch, within: Self.bound(recheck))
        case (.encrypt, .prepared(let shares)):
            await custodyWritable()
            await settled(shares.dependencies)
        case (.transmit, .frozen(let frozen)):
            if case .watermark(let watermark) = frozen.custody {
                _ = await context.custody.awaitMirrored(watermark)
            }
        default:
            return
        }
    }

    /// Waits until the prerequisites read differently than they did when the step stopped, or the bound.
    private func prerequisites(_ payload: SendRoomEventPayload) async {
        let subscription = context.feed.subscribeToEveryCommit()
        let gate = SendGate(context: context)
        let readers = context.readers
        guard let unmet = (try? await readers.read({ snapshot throws(StoreFailure) in try gate.evaluate(payload, in: snapshot) }).value),
            Self.waits(unmet)
        else {
            return
        }
        let custody = context.custody
        let changed: @Sendable () async -> Void = {
            for await _ in subscription.wakeups {
                guard Self.relevant(subscription.drain()) else {
                    continue
                }
                let verdict = try? await readers.read({ snapshot throws(StoreFailure) in try gate.evaluate(payload, in: snapshot) }).value
                if verdict != unmet {
                    return
                }
            }
        }
        guard case .wait(.custodyMirrorWritable) = unmet else {
            await SendRace.first(within: Self.prerequisiteBound, time: context.time, changed)
            return
        }
        await SendRace.first(within: Self.prerequisiteBound, time: context.time, changed, or: { await custody.awaitOutboundAllowed() })
    }

    /// Waits for the send's latch, which a commit later than the step's own that changed more than outgoing rows of rooms
    /// sets (`ShareWaitWatches`), or `bound`: a relevant commit that came before this wait began ends it at once, and a
    /// release of the watch (the send cancelled, edited or failed meanwhile) ends it too. Without a latch (the step ran in
    /// another process, or the watch was released) nothing tells what happened since the step, so the step runs again at
    /// once and opens one.
    private func relevantCommit(on latch: CommitLatch?, within bound: Duration) async {
        guard let latch, !latch.isSet else {
            return
        }
        await SendRace.first(within: bound, time: context.time) {
            for await _ in latch.wakeups where latch.isSet {
                return
            }
        }
    }

    /// The commit a share wait of `step` at `stage` waits after: the `since` of a `prepareShares` wait, absent for every
    /// other wait.
    private static func shareWait(of step: SendRoomEventStep, _ stage: SendStage) -> CommitSeq? {
        guard case .prepareShares = step, case .sharing(let since, _) = stage else {
            return nil
        }
        return since
    }

    /// Waits for the custody mirror and the identity gate, or the bound.
    private func custodyWritable() async {
        let custody = context.custody
        await SendRace.first(within: Self.encryptBound, time: context.time) {
            await custody.awaitOutboundAllowed()
        }
    }

    /// Waits until every key-share intent of `dependencies` settled, or the bound.
    private func settled(_ dependencies: [IntentID]) async {
        guard !dependencies.isEmpty else {
            return
        }
        let subscription = context.feed.subscribeToEveryCommit()
        let readers = context.readers
        let check: @Sendable () async -> Bool = {
            let progress = try? await readers.read({ snapshot throws(StoreFailure) in try ShareSettlement.of(dependencies, in: snapshot) }).value
            return progress != .pending
        }
        guard await !check() else {
            return
        }
        await SendRace.first(within: Self.encryptBound, time: context.time) {
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                if await check() {
                    return
                }
            }
        }
    }

    /// Whether `verdict` is one the step waits on without a request.
    private static func waits(_ verdict: GateVerdict) -> Bool {
        switch verdict {
        case .wait, .awaitCreation: true
        case .ready, .fetchEncryption, .fetchMembers, .notJoined, .refuse, .withhold: false
        }
    }

    /// Whether any of `records` changed something besides outgoing rows of rooms (`relevant(_:)` of one record).
    static func relevant(_ records: [CommitRecord]) -> Bool {
        records.contains { relevant($0) }
    }

    /// Whether `record` changed something besides outgoing rows of rooms: an intent's state outside a room lane (EI's
    /// queries, claims and to-device sends mark `outgoing` at the account), sync, membership, trust.
    static func relevant(_ record: CommitRecord) -> Bool {
        record.changes.marks.contains { kind, scopes in
            kind != .outgoing || scopes.contains(.account)
        }
    }

    /// The wait a share recheck asks for, never longer than the share bound.
    private static func bound(_ recheck: ShareRecheck) -> Duration {
        switch recheck {
        case .onStoreChange: shareBound
        case .onStoreChangeOrAfter(let after): min(after, shareBound)
        }
    }
}

/// Races waits against a bound inside a tracked task group: the first to finish ends the race and the others are
/// cancelled (backbone 6.4: structured children only; 3.7: the children are tracked tasks of the injected time's
/// activity, so a manual clock sees the race park and moves the bound only when the test advances it).
enum SendRace {
    /// Returns when `wait` or the bound on `time`'s continuous clock finishes, whichever is first.
    static func first(within bound: Duration, time: TimeSource, _ wait: @escaping @Sendable () async -> Void) async {
        await race([wait], within: bound, time: time)
    }

    /// Returns when `first`, `second` or the bound on `time`'s continuous clock finishes, whichever is first.
    static func first(
        within bound: Duration, time: TimeSource, _ first: @escaping @Sendable () async -> Void, or second: @escaping @Sendable () async -> Void
    ) async {
        await race([first, second], within: bound, time: time)
    }

    /// The race of `waits` and the bound.
    private static func race(_ waits: [@Sendable () async -> Void], within bound: Duration, time: TimeSource) async {
        let clock = OpenedClock.continuous(of: time)
        await withTrackedTaskGroup(in: time.activity, of: Void.self) { group in
            for wait in waits {
                group.addTask("send.readiness.wait") { await wait() }
            }
            group.addTask("send.readiness.bound") { try? await clock.sleep(for: bound) }
            _ = await group.next()
            group.cancelAll()
        }
    }
}
