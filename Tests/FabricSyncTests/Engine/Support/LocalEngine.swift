import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// A sync engine over a scratch account store with DC's modules and EI's `e2ee` module, answering its `/sync`
/// requests from a script instead of a server: the engine tests that need bodies no test server can produce
/// (members past a state part, catch-ups past a room segment, both under a lowered `SegmentBudget`) or exact failure
/// sequences run here.
///
/// The store is cloned from the process's template (`StoreTemplates`) on the test file system, and every clock of the
/// engine, the script's receipts among them, is the one manual time source `time`, which only the test moves. A run
/// ends where the script ends: `apply(through:)` starts an engine, waits until its request from the given token parks
/// on the scripted server (everything before it is applied) and stops it as a terminating process would, so the
/// requests and commits of a run are exactly the script's, with no polling and no wall-clock deadline.
///
/// The store has DC's projections over EI's decrypted payloads and the intent kinds the applier creates work through
/// (the shared-document edits among them, which an accepted direct invite queues for `m.direct`); it has no Olm
/// account, so to-device events are skipped by EI (none of these tests send any), and the binding table EI records
/// `device_since` in on a first batch that carries the server's time (`BindingStandInModule`).
///
/// ```swift
/// let local = try await LocalEngine.make()
/// local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
/// try await local.apply(through: "s1")
/// ```
struct LocalEngine: Sendable {
    /// The account's user.
    static let me = try! UserId("@me:example.org")

    /// The store.
    let fixture: SchemaFixture
    /// The writer.
    let writer: FencedWriter
    /// The readers.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// EI's ingest.
    let crypto: CryptoIngest
    /// EI's verification flows, which take the batches' in-room verification events (an in-room transport that sends
    /// nothing: these tests send nothing).
    let verification: VerificationService
    /// The scripted server.
    let server: ScriptedSyncServer
    /// The clocks of every engine of this store and of the script's receipts.
    let time: ManualTimeSource

    /// A fresh store and script, with `probes` registered after DC's projections and `room` as EI's in-room transport.
    static func make(probes: [any Projection] = [], room: any VerificationRoomTransport = UnavailableRoomTransport()) async throws -> LocalEngine {
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [BindingStandInModule.self, E2EEModule.self])
        let fixture = try SchemaFixture(rootURL: try TestScratch.newFolder(named: "engine"), modules: modules, creation: .useExisting)
        _ = try await StoreTemplates.createAccountStore(fixture.store, modules: modules, creator: .app)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(fixture.store, as: .app, wait: .immediate)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: words),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()), RoomListOrder(), SpaceGraph(),
        ] + probes
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: try ProjectionRegistry(projections), sealing: fixture.keys, feed: feed)
        let readers = try fixture.readers()
        let time = ManualTimeSource()
        let server = ScriptedSyncServer(receipts: time.continuous)
        let own = OwnDevice(user: me, device: try DeviceId("LOCALDEVICE"), account: fixture.store.account)
        var kinds = IntentKindRegistry()
        let steps = StateSnapshotSteps(sender: server, account: fixture.store.account, readers: readers, paths: fixture.store.paths, ingest: RoomStateIngest(account: me))
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        try kinds.register(
            UnignoreRefetchKind(
                sender: server, account: fixture.store.account, writer: writer,
                settlement: FetchedEventSettlement(account: me, payloads: NoStoredPayloads()), time: time.timeSource))
        try kinds.register(UnignoreMembershipKind(
                sender: server, account: fixture.store.account, kinds: kinds, time: time.timeSource, versions: AdvertisedVersions.unknown))
        try kinds.register(ResolveSendersKind(sender: server, account: fixture.store.account))
        try kinds.register(VerifyOwnMembershipKind(sender: server, account: fixture.store.account, user: me, kinds: kinds))
        try kinds.register(QueryKeysKind(device: own, sender: server))
        let editor = SharedDocumentEditor(account: me, accountKey: fixture.store.account, sender: server)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        let sources = DecryptionSources(events: StoredEncryptedEvents(), membership: LocalMembership(), relevance: LocalRelevance(), backup: NoKeyBackup())
        return LocalEngine(
            fixture: fixture, writer: writer, readers: readers, feed: feed, kinds: kinds,
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources),
            verification: VerificationService(
                device: own, creator: IntentCreator(kinds: kinds), clock: FixedHomeserverClock(), room: room,
                release: BlockedSendRelease(
                    context: EncryptionContext(
                        device: own, facts: DataCoreRoomFacts(account: me), policy: FixedSharingPolicy(.crossSignedOrIdentityless),
                        homeserverClock: FixedHomeserverClock(), time: time.timeSource),
                    kinds: kinds)),
            server: server, time: time)
    }

    /// The engine's parts for `role` (the app unless a test checks the agent's rules) on the store's manual clocks,
    /// with the attention facts of `contexts`, publishing typing and presence to `ephemeral`, stamping receipts with
    /// `machine`, segmenting by `budget` and logging to `log` (both the production values unless a test lowers a bound
    /// or records the lines), metering its cursors in `census` (one nobody reads unless a test counts them), settling
    /// rooms a continuity loss's skeleton leaves out as `absentRooms` says (a full account's list unless a test is a
    /// guest's).
    func parts(
        role: SyncRole = .app, observer: any SyncObserver = SilentSyncObserver(), contexts: CommitContextSource = .withoutAttention,
        ephemeral: EphemeralState = EphemeralState(), machine: MachineClock = .unavailable, budget: SegmentBudget = .standard,
        log: SyncLogSink = .unified, census: ResourceCensus = .standalone(), attendance: PresenceAttendance = .fixed(.present),
        absentRooms: AbsentRoomReconciliation = .joinedRoomsList
    ) -> SyncEngineParts {
        SyncEngineParts(
            store: fixture.store, writer: writer, readers: readers, sender: server, bytes: NoResponseBytes(), crypto: crypto,
            verification: verification, kinds: kinds, user: Self.me, role: role, time: time.timeSource, observer: observer, contexts: contexts,
            ephemeral: ephemeral, jitter: .none, machine: machine, absentRooms: absentRooms, budget: budget, log: log, census: census,
            attendance: attendance)
    }

    /// The engine's parts of the app role sending through `sender` instead of the scripted server, on `time`, publishing
    /// typing and presence to `ephemeral`.
    func parts(sender: any RequestSender, time: TimeSource, ephemeral: EphemeralState) -> SyncEngineParts {
        SyncEngineParts(
            store: fixture.store, writer: writer, readers: readers, sender: sender, bytes: NoResponseBytes(), crypto: crypto,
            verification: verification, kinds: kinds, user: Self.me, role: .app, time: time, observer: SilentSyncObserver(),
            contexts: .withoutAttention, ephemeral: ephemeral, jitter: .none, machine: .unavailable)
    }

    /// Starts an engine over `parts`, stopped through `stop` (which an observer of the test may hold), as a tracked
    /// task of the store's manual time source, so `time.settle()` and `time.advance(by:)` wait for it, and returns the
    /// running engine.
    func start(_ parts: SyncEngineParts, stop: SyncStopSwitch = SyncStopSwitch()) -> LocalRun {
        let engine = SyncEngine(parts: parts, stop: stop)
        let task = time.activity.root("sync.engine") { () async -> Result<SyncStopReason, SyncEngineFailure> in
            do throws(SyncEngineFailure) {
                return .success(try await engine.run())
            } catch {
                return .failure(error)
            }
        }
        return LocalRun(stop: stop, task: task, server: server, time: time)
    }

    /// Starts an engine of `role` reporting to `observer`, otherwise as `parts(...)` builds it.
    func start(
        role: SyncRole = .app, observer: any SyncObserver = SilentSyncObserver(), contexts: CommitContextSource = .withoutAttention,
        ephemeral: EphemeralState = EphemeralState(), machine: MachineClock = .unavailable, budget: SegmentBudget = .standard,
        log: SyncLogSink = .unified
    ) -> LocalRun {
        start(parts(role: role, observer: observer, contexts: contexts, ephemeral: ephemeral, machine: machine, budget: budget, log: log))
    }

    /// Runs an engine until its request from `token` (`nil`: the skeleton's, without `since`) parks at the end of the
    /// script, then stops it as a terminating process would and returns how it ended. Every response the script
    /// answered before that request has been applied; none is in flight when the stop lands. With `sleeps: .fail` an
    /// engine that waits on its clock first (a backoff) fails the run at once; with `.wake` each wait ends at its
    /// deadline, the clock moving by exactly the backoff.
    @discardableResult
    func apply(
        through token: String?, role: SyncRole = .app, observer: any SyncObserver = SilentSyncObserver(),
        contexts: CommitContextSource = .withoutAttention, ephemeral: EphemeralState = EphemeralState(), machine: MachineClock = .unavailable,
        budget: SegmentBudget = .standard, log: SyncLogSink = .unified, sleeps: EngineSleeps = .fail
    ) async throws(LocalEngineError) -> SyncStopReason {
        let run = start(role: role, observer: observer, contexts: contexts, ephemeral: ephemeral, machine: machine, budget: budget, log: log)
        return try await run.stop(whenParkedFrom: token, sleeps: sleeps)
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// The wait for the end of a room's state parts over this store, bounded on the store's clocks.
    var partsWait: StatePartsWait {
        StatePartsWait(readers: readers, feed: feed, time: time.timeSource)
    }
}

/// One engine running over a `LocalEngine`'s store (`LocalEngine.start`), stopped where the script ends.
struct LocalRun: Sendable {
    /// The engine's stop switch.
    let stop: SyncStopSwitch
    /// The engine's task, ending with its outcome.
    fileprivate let task: Task<Result<SyncStopReason, SyncEngineFailure>, Never>
    /// The scripted server it requests from.
    fileprivate let server: ScriptedSyncServer
    /// The store's manual clocks, which the engine waits on.
    fileprivate let time: ManualTimeSource

    /// Waits until a request of the engine parks, stops the engine as terminating and returns how it ended when that
    /// request is the one from `token`. Throws `parkedElsewhere` with the `since` of the requests parked when another
    /// one parked first (a park is final, so the run would never reach `token`), `endedBeforeParking` with the outcome
    /// when the engine ended first, and, under `sleeps: .fail`, `sleptBeforeParking` when it waited on its clock first.
    @discardableResult
    func stop(whenParkedFrom token: String?, sleeps: EngineSleeps = .fail) async throws(LocalEngineError) -> SyncStopReason {
        let outcome = await stop(at: .anyRequest, sleeps: sleeps)
        switch outcome {
        case .parked(let sinces, .success(let reason)) where sinces.contains(token):
            return reason
        case .parked(let sinces, let ended):
            throw sinces.contains(token) ? .endedBeforeParking(ended) : .parkedElsewhere(sinces, ended)
        case .endedFirst(let ended):
            throw .endedBeforeParking(ended)
        case .slept(let sleepers, let ended):
            throw .sleptBeforeParking(sleepers, ended)
        }
    }

    /// Waits until any request of the engine parks (the script ended) and stops it as terminating, or until the engine
    /// ends by itself first; returns the engine's outcome either way.
    func stopWhenScriptEnds(sleeps: EngineSleeps = .fail) async -> LocalRunEnd {
        await stop(at: .anyRequest, sleeps: sleeps)
    }

    /// The engine's own end, without stopping it.
    func end() async -> Result<SyncStopReason, SyncEngineFailure> {
        await task.value
    }

    /// Races a park matching `match` against the engine's own end and, under `sleeps: .fail`, against its first wait
    /// on the clock (under `.wake`, a waker ends each wait at its deadline meanwhile); on a park or a sleep, requests
    /// the terminating stop.
    private func stop(at match: ParkMatch, sleeps: EngineSleeps) async -> LocalRunEnd {
        let task = self.task
        let server = self.server
        let stop = self.stop
        let time = self.time
        let first = await withTaskGroup(of: LocalRunEvent.self) { group -> LocalRunEvent in
            group.addTask {
                switch await server.parked(match) {
                case .reached: .parked(server.parkedSinces)
                case .cancelled: .ended
                }
            }
            group.addTask {
                _ = await task.value
                return .ended
            }
            group.addTask {
                switch sleeps {
                case .fail:
                    switch await time.continuous.sleepers(atLeast: 1) {
                    case .reached: return .slept(time.sleepers)
                    case .cancelled: return .ended
                    }
                case .wake:
                    await Self.wake(time)
                    return .ended
                }
            }
            let first = await group.next() ?? .ended
            switch first {
            case .parked, .slept: stop.request(.terminating)
            case .ended: break
            }
            group.cancelAll()
            return first
        }
        let outcome = await task.value
        switch first {
        case .parked(let sinces): return .parked(sinces, outcome)
        case .ended: return .endedFirst(outcome)
        case .slept(let sleepers): return .slept(sleepers, outcome)
        }
    }

    /// Ends each wait on `time`'s continuous clock as soon as it parks, by advancing the clocks exactly to its deadline
    /// (backbone 3.7), until the calling task is cancelled: a backoff sequence runs in no wall time while every delay
    /// is still counted on the clock. The deadline is read once the engine is at rest, so a task still on its way to a
    /// shorter wait parks first and the clock never moves past it.
    private static func wake(_ time: ManualTimeSource) async {
        while !Task.isCancelled, case .reached = await time.continuous.sleepers(atLeast: 1) {
            await time.settle()
            guard let next = time.nextDeadline else {
                continue
            }
            await time.advance(by: next.after)
        }
    }
}

/// What a run does when its engine waits on the clock (a backoff) before the awaited request parks.
enum EngineSleeps: Sendable, Equatable {
    /// The run fails at once: the test expects no backoff.
    case fail
    /// The wait ends at its deadline: the clock moves by exactly the backoff.
    case wake
}

/// How a `LocalRun` ended.
enum LocalRunEnd: Sendable, Equatable {
    /// Requests parked (from these `since`s, `nil` for none) and the engine was stopped; its outcome (`terminating`
    /// unless it failed meanwhile).
    case parked([String?], Result<SyncStopReason, SyncEngineFailure>)
    /// The engine ended by itself before any matching request parked.
    case endedFirst(Result<SyncStopReason, SyncEngineFailure>)
    /// The engine waited on its clock before any matching request parked (these sleepers) and was stopped.
    case slept([SleeperInfo], Result<SyncStopReason, SyncEngineFailure>)
}

/// What a `LocalRun` race saw first.
private enum LocalRunEvent: Sendable, Equatable {
    /// A matching request parked; the `since` of every request parked then (read before the stop cancels them).
    case parked([String?])
    /// The engine waited on its clock: these sleepers.
    case slept([SleeperInfo])
    /// The engine ended, or the wait was cancelled.
    case ended
}

/// Why a local engine run failed.
enum LocalEngineError: Error, Equatable {
    /// The engine ended before the awaited request parked, with this outcome.
    case endedBeforeParking(Result<SyncStopReason, SyncEngineFailure>)
    /// Requests from other `since`s parked (these) instead of the awaited one, and the engine then ended so.
    case parkedElsewhere([String?], Result<SyncStopReason, SyncEngineFailure>)
    /// The engine waited on its clock (these sleepers) before the awaited request parked, and then ended so.
    case sleptBeforeParking([SleeperInfo], Result<SyncStopReason, SyncEngineFailure>)
}

/// Membership at an event, unknown in these tests.
struct LocalMembership: EventMembershipSource {
    /// Unknown.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<MembershipAtEvent> {
        .unknown(.notYetLoaded)
    }
}

/// Notification relevance, unknown in these tests.
struct LocalRelevance: NotificationRelevance {
    /// Unknown.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<EventRelevance> {
        .unknown(.notYetLoaded)
    }
}

/// Writes of a stored position.
extension LocalEngine {
    /// Writes the stored position directly, as an earlier build or another process left it.
    func storePosition(token: String, epoch: Int64, digest: [UInt8]) async throws {
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.execute(LocalPositionWrite.streaming, Parameters(token, epoch, digest), effect: .bookkeeping)
            try txn.setLifecycle(.initialized)
        }
    }
}

/// Writes a streaming `sync_position` row.
enum LocalPositionWrite: StoreStatement {
    /// The row.
    case streaming

    /// Token, epoch, digest.
    typealias Bindings = Parameters<String, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO sync_position (id, stream_phase, token, continuity_epoch, filter_digest) VALUES (1, 2, ?1, ?2, ?3)
        ON CONFLICT (id) DO UPDATE SET stream_phase = 2, token = excluded.token, continuity_epoch = excluded.continuity_epoch,
          filter_digest = excluded.filter_digest
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
