import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricRichText
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// One ownership of Alice's store with the send pipeline wired as the account runtime will wire it (DC 12,
/// backbone 10.3): DC's projections, the sync engine's kinds, EI's kinds with the encryption service, EI's
/// verification flows over DC's in-room transport (EI 1.24), the shared-document edits, the typing and presence kinds with their
/// handlers (DC 12.1), the send kinds and their
/// command handlers, and the inbox with its submitter and importer. The engines run in `running(_:)`; leaving it stops them the way a killed process stops, so whatever
/// step was in flight never records.
///
/// Every component runs on the fixture's clocks (`fixture.net.clocks`), which only the test moves, and reads the
/// homeserver's time from the `Date` headers of the answers (`ServerDateSender`), never from this Mac's clock
/// (docs/TESTING.md 2): a backoff fires only when the test advances the clocks by it, and a wait reads at the owner's
/// commits (`untilCommitted`) or at the recorder's and the mirror's own events, never on a timer.
struct SendOwner: Sendable {
    /// The fixture.
    let fixture: EngineFixture
    /// The fenced writer.
    let writer: FencedWriter
    /// Reader snapshots.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// EI's ingest.
    let crypto: CryptoIngest
    /// EI's verification flows, sending in-room events through `VerificationRoomSends`.
    let verification: VerificationService
    /// Alice's device.
    let own: OwnDevice
    /// The test's controls, shared by every owner of the test.
    let setup: SendSetup
    /// The sender every kind and the sync engine use: the test's recorder, with each answer's `Date` fed to this
    /// owner's homeserver clock.
    let sender: ServerDateSender
    /// The inbox submitter.
    let submitter: InboxCommandSubmitter
    /// The importer.
    let importer: CommandImporter
    /// The inbox.
    let inbox: InboxWriter
    /// The account's staging folder.
    let staging: URL

    /// Acquires ownership as the app and builds the owner, writing the identity binding and Alice's Olm account
    /// the first time, and has its homeserver clock observe the server's time (`observeServerTime()`).
    static func acquire(_ fixture: EngineFixture, setup: SendSetup) async throws -> SendOwner {
        let lease = try await FileLeaseAcquirer(modules: fixture.modules).acquire(fixture.store, as: .app, wait: .immediate)
        let owner = try await make(fixture: fixture, lease: lease, setup: setup)
        try await owner.prepareIdentity()
        try await owner.observeServerTime()
        return owner
    }

    /// Reads the server's versions through `sender`, so the owner's homeserver clock holds the answer's `Date` before
    /// any engine runs, as the account runtime's sender has once its first answers came back. A fresh clock knows
    /// nothing, and an encrypted send waits for the homeserver's time (`homeserverTimeUnknown`) until a commit or a
    /// 1 s recheck on the fixture's clocks, which the tests never move; a restarted owner whose sync is off or brings
    /// no news would wait for good.
    func observeServerTime() async throws {
        _ = try await sender.read(GetVersions(), scope: own.scope, options: ReadOptions(base: SendOptions(trace: TraceID.random())))
    }

    /// Builds the owner's parts over `lease`.
    private static func make(fixture: EngineFixture, lease: consuming OwnershipLease, setup: SendSetup) async throws -> SendOwner {
        let net = fixture.net
        let me = net.alice.userID
        let own = OwnDevice(user: me, device: net.alice.deviceID, account: net.account)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let projections: [any Projection] = [
            RelationsIndex(ownUser: me, plaintext: DecryptedRelationPlaintext()),
            RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: words),
            UnreadCounts(account: me, plaintext: DecryptedRelationPlaintext()), RoomListOrder(), SpaceGraph(),
        ]
        let feed = ChangeFeed()
        ScenarioAudit.register(store: fixture.store, sealing: fixture.keys, projections: projections)
        let writer = try FencedWriter(store: fixture.store, lease: lease, registry: try ProjectionRegistry(projections), sealing: fixture.keys, feed: feed)
        let readers = try ReaderPool(store: fixture.store, connections: ReaderCount(3), profile: .host, sealing: fixture.keys)
        let time = net.clocks.timeSource
        let sender = ServerDateSender(base: setup.sender, time: net.clocks)
        let custody = setup.custody
        var kinds = IntentKindRegistry()
        let steps = StateSnapshotSteps(sender: sender, account: net.account, readers: readers, paths: fixture.store.paths, ingest: RoomStateIngest(account: me))
        try kinds.register(RepairRoomKind(steps: steps, account: me, projections: projections))
        try kinds.register(RefreshRoomStateKind(steps: steps))
        try kinds.register(ResolveSendersKind(sender: sender, account: net.account))
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: readers))
        try kinds.register(RequestKeyKind(device: own, sender: sender, custody: custody))
        try kinds.register(RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        let encryptionContext = EncryptionContext(device: own, facts: DataCoreRoomFacts(account: me), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: sender.clock, time: time)
        try kinds.register(CompleteSharesKind(context: encryptionContext, creator: IntentCreator(kinds: kinds)))
        let editor = SharedDocumentEditor(account: me, accountKey: net.account, sender: sender)
        try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
        try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
        try kinds.register(PublishTypingKind(account: me, accountKey: net.account, sender: sender))
        try kinds.register(PublishPresenceKind(account: me, accountKey: net.account, sender: sender))
        let staging = fixture.store.paths.staging
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let encryption = EncryptionService(context: encryptionContext, creator: IntentCreator(kinds: kinds))
        let context: (VerificationService) -> SendContext = { verification in
            SendContext(
                device: own, sender: sender, transfers: net.coordinator, facts: DataCoreRoomFacts(account: me), encryption: encryption,
                verification: verification, custody: custody, readers: readers, feed: feed, staging: staging, temporary: setup.temporary,
                uploadLimit: FixedUploadLimit(limit: setup.uploadLimit), versions: ServerAskedVersions(sender: sender, scope: own.scope),
                homeserverClock: sender.clock, time: time)
        }
        var complete = kinds
        try SendPipeline(context: context(Self.unwired(own, kinds: kinds, encryption: encryptionContext, clock: sender.clock))).register(into: &complete)
        let creator = IntentCreator(kinds: complete)
        let verification = VerificationService(
            device: own, creator: creator, clock: sender.clock, room: VerificationRoomSends(account: me, creator: creator),
            release: BlockedSendRelease(context: encryptionContext, kinds: complete))
        let pipeline = SendPipeline(context: context(verification))
        try pipeline.register(into: &kinds)
        var handlers = CommandHandlerRegistry()
        try pipeline.register(into: &handlers, kinds: kinds)
        try OwnEphemeralImport(kinds: kinds).register(into: &handlers)
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: ConnectionProfile(.app), sealing: fixture.keys, modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: net.account, role: .app, signals: SendQuietSignals(), localImports: ImportTrigger())
        let sources = DecryptionSources(events: StoredEncryptedEvents(), membership: VisibleMembershipAtEvent(), relevance: NotifyingRelevance(), backup: NoKeyBackup())
        return SendOwner(
            fixture: fixture, writer: writer, readers: readers, feed: feed, kinds: kinds,
            crypto: CryptoIngest(device: own, creator: IntentCreator(kinds: kinds), sources: sources), verification: verification, own: own,
            setup: setup, sender: sender, submitter: submitter,
            importer: CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: time), inbox: inbox, staging: staging)
    }

    /// The verification flows of the first registration pass, which only completes the registry the real flows'
    /// creator needs (as the account runtime's assembly does in two passes).
    private static func unwired(_ own: OwnDevice, kinds: IntentKindRegistry, encryption: EncryptionContext, clock: any HomeserverClock) -> VerificationService {
        VerificationService(
            device: own, creator: IntentCreator(kinds: kinds), clock: clock, room: UnavailableRoomTransport(),
            release: BlockedSendRelease(context: encryption, kinds: kinds))
    }

    /// Writes the identity binding and Alice's Olm account the first time the store is owned.
    private func prepareIdentity() async throws {
        let own = self.own
        let creator = IntentCreator(kinds: kinds)
        try await write { txn throws(StoreFailure) in
            guard try txn.query(SendBindingProbe.any, NoBindings()).isEmpty else {
                return
            }
            try txn.execute(TestBinding.insert, NoBindings(), effect: .bookkeeping)
            _ = try KeyMaintenance(creator: creator).createAccount(for: own, in: &txn)
        }
    }

    /// Runs the intent engine and, unless `sync` is `off`, the sync engine while `body` runs, then stops both as a killed
    /// process stops: nothing in flight records.
    ///
    /// Both run as tracked work of the fixture's clocks: the intent engine as `work.intentEngine` (the root
    /// `IntentEngine.runUntilQuiescent()` starts, held here so `SendRun.engineStopped()` can await it), the sync engine
    /// as `sync.engine`; `body` starts once the clocks settled. So `clocks.settle()` returns only once what a step woke
    /// has parked again, and a wait at the owner's commits (`untilCommitted`) can tell work that went idle from work
    /// still applying. A backoff or an observation deadline fires only when the test advances the clocks.
    ///
    /// While sync runs, its long poll is a wait on the outside, so a commit wait never fails at idle. A test whose check
    /// is a fact only sync brings runs with sync `off` and syncs at a fixed point with `SendRun.syncPass(_:)`: the wait
    /// that reads the fact then fails at idle when it is missing, never at the runner's watchdog.
    @discardableResult
    func running<Value: Sendable>(sync: SyncMode = .on, _ body: @Sendable (SendRun) async throws -> Value) async throws -> Value {
        let clocks = fixture.net.clocks
        let engine = IntentEngine(writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: setup.conditions, time: clocks.timeSource, jitter: .none)
        let engineRun = clocks.activity.root("work.intentEngine") { () async -> Void in
            do throws(WorkStop) {
                try await engine.run()
            } catch {
                return
            }
        }
        let syncRun: SendSyncRun? =
            switch sync {
            case .on: startSync(sending: sender)
            case .off: nil
            }
        await clocks.settle()
        let result: Result<Value, any Error>
        do {
            result = .success(try await body(SendRun(owner: self, engine: engine, engineRun: engineRun, sync: syncRun)))
        } catch {
            result = .failure(error)
        }
        engineRun.cancel()
        await engineRun.value
        if let syncRun {
            _ = await syncRun.stop()
        }
        return try result.get()
    }

    /// Starts the sync engine over this owner's parts, sending through `sender`, on a fresh stop, as a tracked task of
    /// the fixture's clocks (`sync.engine`), as `EngineOwner.startTracked` does.
    private func startSync(sending sender: any RequestSender) -> SendSyncRun {
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: parts(sending: sender), stop: stop)
        let task = fixture.net.clocks.activity.root("sync.engine") { () async -> Result<SyncStopReason, SyncEngineFailure> in
            do throws(SyncEngineFailure) {
                return .success(try await engine.run())
            } catch {
                return .failure(error)
            }
        }
        return SendSyncRun(stopSwitch: stop, task: task)
    }

    /// Runs a fresh sync engine until it has applied the answer to its first request, then stops it as a terminating
    /// process does and settles the clocks (`SendRun.syncPass(_:)`).
    ///
    /// A new engine's first request asks the server not to wait (an immediate incremental request, or the skeleton of a
    /// store that never synced), so tuwunel answers it at once with everything it holds past the stored position, and
    /// the engine plans its next request only once that answer committed: the pass ends when the engine's second
    /// `/sync` request is recorded (`SyncRecordingSender`), a long poll the stop cancels before it brings anything. It
    /// fails at once with `SendSyncPassFailure.idle` when the work goes idle first (the answer failed and the engine
    /// backs off on the fixture's clocks, or it stopped), and with `.engineFailed` when the engine ended with a failure.
    fileprivate func syncPass(_ what: String) async throws {
        let clocks = fixture.net.clocks
        let recorder = SyncRecordingSender(sender)
        let run = startSync(sending: recorder)
        var idle: SendSyncPassFailure?
        do throws(SyncRecordingFailure) {
            try await PendingWaits.shared.awaiting(what) { () async throws(SyncRecordingFailure) in
                try await recorder.untilSyncs(atLeast: 2, failingAtIdle: clocks.activity)
            }
        } catch {
            switch error {
            case .idle(let built, _): idle = .idle(what, requests: built, clocks: clocks.report.description)
            }
        }
        let end = await run.stop()
        if let idle {
            throw idle
        }
        if case .failure(let failure) = end {
            throw SendSyncPassFailure.engineFailed(what, String(describing: failure))
        }
        await clocks.settle()
    }

    /// The sync engine's parts over this owner, sending through `sender`.
    private func parts(sending sender: any RequestSender) -> SyncEngineParts {
        SyncEngineParts(
            store: fixture.store, writer: writer, readers: readers, sender: sender, bytes: CoordinatorBytes(coordinator: fixture.net.coordinator),
            crypto: crypto, verification: verification, kinds: kinds, user: fixture.alice, role: .app, time: fixture.net.clocks.timeSource,
            observer: SilentSyncObserver(), ephemeral: EphemeralState(), jitter: .none)
    }

    /// Submits `send` as the UI does (echo first, then the inbox) and imports it as the owner does.
    @discardableResult
    func submit(_ send: SendRoomEventCommand) async throws -> TransactionId {
        _ = try await SendSubmitter(submitter: submitter, submissions: setup.submissions).submit(send, origin: .ui)
        _ = try await importer.importPending()
        return send.transaction
    }

    /// Submits a command of another kind on `lane` and imports it; returns the intent it becomes.
    @discardableResult
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane, origin: CommandOrigin = .ui) async throws -> IntentID {
        let command = try Command(payload, lane: lane, origin: origin)
        _ = try await submitter.submit(command)
        _ = try await importer.importPending()
        return IntentID(command.id)
    }

    /// The repository over this owner.
    var repository: OutgoingRepository {
        OutgoingRepository(readers: readers, submissions: setup.submissions, inbox: .inbox(inbox))
    }

    /// The outgoing row of `transaction`.
    func outgoing(_ transaction: TransactionId) async throws -> OutgoingLookup {
        try await read { snapshot throws(StoreFailure) in try OutgoingRows.record(of: transaction, in: snapshot) }
    }

    /// The decoded payload of a send intent.
    func sendPayload(_ intent: IntentID) async throws -> IntentPayloadLookup<SendRoomEventPayload> {
        try await read { snapshot throws(StoreFailure) in try IntentRecords.payload(of: intent, as: SendRoomEventKind.self, in: snapshot) }
    }

    /// The header of an intent.
    func intent(_ intent: IntentID) async throws -> IntentLookup<IntentHeader> {
        try await read { snapshot throws(StoreFailure) in try IntentRecords.header(of: intent, in: snapshot) }
    }

    /// Runs the intent engine, with sync off, until no live intent of `prefix` is left, and stops it
    /// (`EngineOwner.settleIntents`): the wait reads at the owner's commits and fails at once when the fixture's work
    /// went idle with such an intent still live (a retry the test has not advanced to, a request that never comes), so
    /// it never needs a deadline.
    func settle(prefix: String) async throws {
        let engine = IntentEngine(
            writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: setup.conditions, time: fixture.net.clocks.timeSource, jitter: .none)
        let pattern = prefix + "%"
        do {
            _ = try await engine.runUntilQuiescent()
            _ = try await untilCommitted("every \(prefix) intent settles") { snapshot throws(StoreFailure) -> Bool? in
                try snapshot.query(LiveIntentsOfKind.live, pattern).isEmpty ? true : nil
            }
        } catch {
            await engine.stop()
            throw error
        }
        await engine.stop()
    }

    /// The first non-nil value of `read` over a snapshot, read now and after each commit of the owner's writer (a copy
    /// of `EngineOwner.untilCommitted`).
    ///
    /// It fails at once with `EngineCommitWaitFailure.idle` when the fixture's tracked work (the engines of `running`,
    /// the coordinator) is idle, no task busy and none waiting on the outside, and one more read still finds nothing:
    /// nothing can commit then without a new stimulus. While the sync engine runs its long poll is such an outside
    /// wait, so the wait cannot fail at idle then: a wait a test relies on reads for an arrival or a terminal fact the
    /// defect it guards against still brings, and the test's `#expect` checks the value. A fact only sync brings is
    /// read with sync off after `SendRun.syncPass(_:)`, so its absence fails at idle. A wait that never ends is
    /// registered with `PendingWaits` under `what`, so the runner's hang report names it.
    func untilCommitted<Value: Sendable>(
        _ what: String, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value?
    ) async throws -> Value {
        let readers = self.readers
        return try await untilCommittedReading(what) { () async throws(StoreFailure) -> Value? in
            try await readers.read(read).value
        }
    }

    /// `untilCommitted(_:_:)` over a read that takes more than one snapshot (the repository's room items beside a
    /// row), called now and after each commit of the owner's writer; it fails at idle the same way.
    func untilCommittedReading<Value: Sendable>(
        _ what: String, _ read: @escaping @Sendable () async throws(StoreFailure) -> Value?
    ) async throws -> Value {
        let clocks = fixture.net.clocks
        let feed = self.feed
        do {
            return try await PendingWaits.shared.awaiting(what) { () async throws(CommitWaitFailure<StoreFailure>) -> Value in
                try await CommitWait.until(feed: feed, idle: clocks.activity, read)
            }
        } catch .idle {
            throw EngineCommitWaitFailure.idle(what, clocks: clocks.report.description)
        } catch .read(let failure) {
            throw failure
        } catch {
            throw EngineCommitWaitFailure.stoppedWaiting(what)
        }
    }

    /// How far the fixture's clocks must move to wake the intent engine's first retry timer (`work.intent.retryTimer`),
    /// `nil` when none sleeps. Read it once `clocks.settle()` returned after the commit of the failed attempt; with
    /// jitter `.none` it is the kind's backoff for that attempt. The sync engine's request deadline sleeps on the same
    /// clocks, so a test never advances by the clocks' next deadline.
    func retryDelay() -> Duration? {
        let clocks = fixture.net.clocks
        return clocks.sleepers.first { $0.label == "work.intent.retryTimer" }.map { sleeper in
            sleeper.deadline - clocks.clock(of: sleeper.clock).now.offset
        }
    }

    /// Releases ownership (the writer closes and the lock goes).
    func release() async {
        await writer.release()
    }

    /// Runs `body` in one fenced write.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = fixture.net.clocks.timeSource.continuousNow
        return try await writer.write(.commandImport(.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body).value
    }

    /// Runs `body` on a reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }
}

/// What a test controls across the owners of one store: the recording sender, the custody mirror, the path, the
/// server's upload limit, the in-memory echoes and the temporary plaintext folder.
struct SendSetup: Sendable {
    /// The coordinator behind the recorder.
    let sender: SendRecorder
    /// The custody mirror.
    let custody: ControlledCustody
    /// The engine's path.
    let conditions: SwitchedConditions
    /// The server's upload limit.
    let uploadLimit: UploadLimit
    /// This process's echoes.
    let submissions: OutgoingSubmissions
    /// Where decrypt-for-upload writes.
    let temporary: TemporaryPlaintextRoot

    /// The controls of `fixture` with a writable mirror, a satisfied path and an unknown upload limit.
    init(_ fixture: EngineFixture, uploadLimit: UploadLimit = .unknown, temporary: URL) {
        sender = SendRecorder(base: fixture.net.coordinator)
        custody = ControlledCustody()
        conditions = SwitchedConditions()
        self.uploadLimit = uploadLimit
        submissions = OutgoingSubmissions()
        self.temporary = TemporaryPlaintextRoot(url: temporary)
    }
}

/// Whether the sync engine runs beside the intent engine.
enum SyncMode: Sendable {
    /// It runs.
    case on
    /// Only the intent engine runs.
    case off
}

/// The engines of one `running(_:)` scope.
struct SendRun: Sendable {
    /// The owner.
    let owner: SendOwner
    /// The intent engine.
    let engine: IntentEngine
    /// Its tracked run (`work.intentEngine`), which ends by itself when the engine loses ownership (a crash point).
    let engineRun: Task<Void, Never>
    /// The sync engine's run, absent when the scope runs with sync off.
    let sync: SendSyncRun?

    /// Syncs once at a fixed point of a scope that runs with sync off: a fresh sync engine sends one request that asks
    /// tuwunel not to wait, applies its answer and is stopped before its next request brings anything, then the clocks
    /// settle (`SendOwner.syncPass`). Everything the server held when the pass began is then in the store as far as sync
    /// stores it, and the intent engine has seen that commit (an observation confirmed, an outgoing row reconciled),
    /// so the commit wait that reads the fact next fails at idle when it is missing, never at the runner's watchdog. It
    /// throws `SendSyncPassFailure` at once when the answer never commits; `.syncRunning` when the scope's own sync
    /// runs, since one store has one sync loop.
    func syncPass(_ what: String) async throws {
        guard sync == nil else {
            throw SendSyncPassFailure.syncRunning(what)
        }
        try await owner.syncPass(what)
    }

    /// Waits until the intent engine stopped by itself (an armed crash point ends the run as a lost lease does): the
    /// tracked run's end, registered with `PendingWaits`, never a timer.
    func engineStopped() async {
        let run = engineRun
        await PendingWaits.shared.awaiting("the intent engine stops") { await run.value }
    }

    /// Waits until the intent engine stopped by itself (`engineStopped()`), or, at once, until `transaction`'s send
    /// stops before that (`SendOwner.untilStuck`: the row or another item of its room needs the user, or an intent
    /// sleeps its retry timer), which it throws (`SendPhaseWaitFailure`). The side that loses ends: the read for a stop
    /// is cancelled, and a send that stopped first stops the engine as a kill, as leaving `running` does next, because
    /// awaiting the tracked run does not end at a cancellation.
    ///
    /// A test that arms a crash point awaits the engine's end, which only the crash point brings: a send that fails,
    /// parks or backs off before it would hold the wait until the runner's watchdog while sync's long poll keeps the
    /// work from going idle. The race is deterministic: a crash point throws `.ownershipLost`, which ends the engine
    /// without committing anything, so no item becomes failed or parked and no retry timer sleeps after it. Run it
    /// with sync on: with sync off the engine's end leaves the work idle, and the read for a stop would race it there.
    func engineStopped(unlessStuck transaction: TransactionId, _ what: String) async throws {
        let owner = self.owner
        let run = engineRun
        let ended = await withTaskGroup(of: EngineStopRace.self, returning: EngineStopRace.self) { group in
            group.addTask {
                await self.engineStopped()
                return .engineStopped
            }
            group.addTask {
                do {
                    try await owner.untilStuck(transaction, what)
                } catch {
                    return .stuck(error)
                }
            }
            let first = await group.next() ?? .stuck(EngineCommitWaitFailure.stoppedWaiting(what))
            group.cancelAll()
            if case .stuck = first {
                run.cancel()
            }
            return first
        }
        switch ended {
        case .engineStopped:
            return
        case .stuck(let failure):
            throw failure
        }
    }
}

/// How the first side of `SendRun.engineStopped(unlessStuck:_:)` ended.
private enum EngineStopRace: Sendable {
    /// The intent engine stopped by itself; the read for a stop was cancelled, and its end is discarded.
    case engineStopped
    /// The send stopped first, with this failure (`SendOwner.untilStuck`).
    case stuck(any Error)
}

/// Why `SendRun.syncPass(_:)` ended without the answer to its first request committed.
enum SendSyncPassFailure: Error {
    /// The fixture's work went idle with `requests` `/sync` requests recorded, fewer than the two that show the first
    /// answer committed; `clocks` is what the fixture's clocks held then.
    case idle(String, requests: Int, clocks: String)
    /// The engine ended with this failure.
    case engineFailed(String, String)
    /// The scope's own sync engine runs.
    case syncRunning(String)
}

/// A sync engine running as tracked work of the fixture's clocks.
struct SendSyncRun: Sendable {
    /// Its stop.
    let stopSwitch: SyncStopSwitch
    /// Its task, whose value is the engine's end.
    let task: Task<Result<SyncStopReason, SyncEngineFailure>, Never>

    /// Requests a terminating stop and returns the engine's end once it has stopped; again after a stop, the same end.
    func stop() async -> Result<SyncStopReason, SyncEngineFailure> {
        stopSwitch.request(.terminating)
        return await task.value
    }
}

/// Whether the identity binding exists.
private enum SendBindingProbe: StoreQuery {
    /// Any row.
    case any

    /// No parameters.
    typealias Bindings = NoBindings
    /// A row's ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT id FROM identity_binding" }
    /// `account`.
    var module: SchemaModuleID { .account }
}
