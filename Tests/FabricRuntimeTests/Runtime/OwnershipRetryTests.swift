import FabricAccount
import FabricCore
import FabricRuntime
import FabricSQLite
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// A transient failure on the way to owning an account is tried again on backbone 4.6's backoff, in the app and the
/// agent alike (backbone 3.3, 5.2; PN 1.3.2; CR-W13-163): the production `ProcessRuntime` of each role over a
/// `RuntimeUnit` with one signed-in account, every clock one `ManualTimeSource` the test alone moves, and the backoff
/// jitter fixed, so the first retry comes exactly 2 s after the failure. One read or store open fails in-process (the
/// account's registry row through `AccountSetFaults`, the custody check's binding read through `BindingFaults`, the
/// lease's first store write through a test-VFS I/O error, the agent owner's inbox open through a folder where its file
/// goes); the account must be owned once the backoff passed, with no safety pass, no registry change and no other
/// signal, and an agent's owner start that failed in the process is never counted as a crash loop. A refusal that no
/// wait resolves (a corrupt store or projection, an unavailable sealing key) is not read again before a change.
@Suite(.scratchDirectory)
struct OwnershipRetryTests {
    /// The first backoff of the `mustSucceed` profile with the jitter fixed at 1 (backbone 4.6: 1 s × 2¹).
    static let firstBackoff = Duration.seconds(2)

    /// The account's registry row read fails `busy`, either at the stage check before the lease or at the re-check
    /// under the lock: the account waits `registryUnreadable` (never `stageNotOwnable`, a stage nobody read), still at
    /// 1 ms before the backoff, and is owned at exactly 2 s. Under the lock the attempt released the lock first, or the
    /// process's own next lease would find it held.
    @Test(arguments: [RuntimeRole.app, .agent], RowReadStep.allCases)
    func aRegistryRowReadThatFailsBusyIsReadAgainAfterTheBackoffAndTheAccountIsOwned(role: RuntimeRole, step: RowReadStep) async throws {
        // Arrange
        let faults = AccountSetFaults()
        faults.failRowRead(step.ordinal, with: .store(.busy))
        let rig = try await RetryRig.start(role: role, accountSet: .faulted(faults))

        // Act
        let run = await rig.retryOnce(showingOn: .ownership)

        // Assert
        #expect(run.blocked == .observing(.blocked(.registryUnreadable(.store(.busy)))))
        #expect(run.justBeforeTheBackoff == run.blocked)
        #expect(run.afterTheBackoff.isOwning, "after the backoff: \(run.afterTheBackoff)")
        #expect(run.safetyPasses == 0)
    }

    /// The custody check reads the Keychain item and then the store's binding, which fails `busy` past its
    /// `busy_timeout`: the account waits on custody with the storage problem shown, still at 1 ms before the backoff,
    /// and at exactly 2 s the check runs again, finds the store usable, clears the problem and the account is owned.
    @Test(arguments: [RuntimeRole.app, .agent])
    func aCustodyCheckWhoseBindingReadFailsBusyRunsAgainAfterTheBackoffAndTheAccountIsOwned(role: RuntimeRole) async throws {
        // Arrange
        let bindings = BindingFaults()
        bindings.failRead(1, with: .busy)
        let rig = try await RetryRig.start(role: role, bindings: bindings)

        // Act
        let run = await rig.retryOnce(showingOn: .custody)

        // Assert
        #expect(run.blocked == .observing(.blocked(.custody)))
        #expect(run.shownWhileBlocked == .problem(.storageUnavailable(.unavailable)))
        #expect(run.justBeforeTheBackoff == run.blocked)
        #expect(run.afterTheBackoff.isOwning, "after the backoff: \(run.afterTheBackoff)")
        #expect(run.shownAfter == .clear)
        #expect(run.safetyPasses == 0)
    }

    /// The lease's first write to the account store (the ownership generation's bump) fails with an I/O error: the
    /// acquirer releases the lock and refuses with the store failure, the account waits on the acquisition with the
    /// storage problem shown, still at 1 ms before the backoff, and at exactly 2 s the lease is taken, the problem is
    /// cleared and the account is owned.
    @Test(arguments: [RuntimeRole.app, .agent])
    func aLeaseWhoseStoreWriteFailsIsTakenAgainAfterTheBackoffAndTheAccountIsOwned(role: RuntimeRole) async throws {
        // Arrange
        let rig = try await RetryRig.start(role: role, store: .ioErrorAtFirstWrite)

        // Act
        let run = await rig.retryOnce(showingOn: .ownership)

        // Assert
        #expect(run.blocked == .observing(.blocked(.acquisition(.store(.io(code: RetryRig.writeError))))))
        #expect(run.shownWhileBlocked == .problem(.storageUnavailable(.unavailable)))
        #expect(run.justBeforeTheBackoff == run.blocked)
        #expect(run.afterTheBackoff.isOwning, "after the backoff: \(run.afterTheBackoff)")
        #expect(run.shownAfter == .clear)
        #expect(run.safetyPasses == 0)
    }

    /// The registry row stays unreadable for two reads: the second read comes 2 s after the first and fails too, the
    /// third 4 s after the second (backbone 4.6's doubling, the failed attempts counted in a row), and that one finds
    /// the row, so the account is owned.
    @Test
    func aRegistryRowThatStaysUnreadableIsReadAgainAfterTwoAndThenFourSeconds() async throws {
        // Arrange
        let faults = AccountSetFaults()
        faults.failRowRead(1, with: .store(.io(code: 10)))
        faults.failRowRead(2, with: .store(.io(code: 10)))
        let rig = try await RetryRig.start(role: .app, accountSet: .faulted(faults))

        // Act
        await rig.rest()
        let readsAtLaunch = faults.rowReads
        await rig.time.advance(by: Self.firstBackoff)
        await rig.rest()
        let readsAfterTheFirstBackoff = faults.rowReads
        await rig.time.advance(by: Self.firstBackoff * 2 - .milliseconds(1))
        await rig.rest()
        let readsJustBeforeTheSecondBackoff = faults.rowReads
        await rig.time.advance(by: .milliseconds(1))
        await rig.rest()
        let owned = await rig.state()
        await rig.quit()

        // Assert
        #expect(readsAtLaunch == 1)
        #expect(readsAfterTheFirstBackoff == 2)
        #expect(readsJustBeforeTheSecondBackoff == 2)
        #expect(owned.isOwning, "after the second backoff: \(owned)")
    }

    /// Acquisition leaves no search file when using the blind index or when the selected search file engine is
    /// unavailable. In either case there is no search owner to use the file.
    @Test(arguments: [SearchEngineChoice.blindIndex, .searchFile])
    func acquisitionWithoutASearchFileOwnerLeavesNoSearchFile(choice: SearchEngineChoice) async throws {
        // Arrange
        let rig = try await RetryRig.start(role: .app, search: choice)
        let paths = StoreLocation(root: rig.unit.paths, account: rig.account).paths
        let files = ["", "-wal", "-shm"].map { paths.searchFile.path(percentEncoded: false) + $0 }

        // Act
        await rig.rest()
        let owned = await rig.state()
        let handed = await rig.runtime.coordinator.runtime(of: rig.account)?.searchFile
        await rig.quit()
        let present = files.filter { FileManager.default.fileExists(atPath: $0) }

        // Assert
        #expect(owned.isOwning, "\(owned)")
        #expect(present.isEmpty, "\(present)")
        #expect(handed == nil)
    }

    /// A first launch with the search file chosen (`SearchEngineChoice.searchFile`) creates it beside the store once
    /// the account is owned, and the store gains none of its tables. The owner hands the search side the file
    /// (`AccountRuntime.searchFile`): a writer connection with it attached for writing at version 1, and its readers.
    /// Fails if acquisition did not open the file, created any of its tables in the account store, or the runtime
    /// handed out no file.
    @Test
    func theFirstOwnedLaunchOnTheSearchFileCreatesItBesideTheStore() async throws {
        // Arrange
        let rig = try await RetryRig.start(role: .app, search: .searchFile, searchEngine: RecordingOwnerEngine())
        let paths = StoreLocation(root: rig.unit.paths, account: rig.account).paths

        // Act
        await rig.rest()
        let owned = await rig.state()
        let handed = await rig.runtime.coordinator.runtime(of: rig.account)?.searchFile
        var handedVersion: Int64?
        var readyForLiveMessages = false
        if let handed {
            let file = handed.file
            readyForLiveMessages = try await file.readers.read { snapshot throws(StoreFailure) in
                try SearchMoveMirror.moved(in: snapshot) == file.identity.salt
            }.value
            let connection = try handed.writerConnection()
            handedVersion = try await connection.read { txn throws(StoreFailure) in try txn.query(SearchFileVersionQuery.version, NoBindings()).first }
            await connection.close()
        }
        await rig.quit()
        let created = FileManager.default.fileExists(atPath: paths.searchFile.path(percentEncoded: false))
        let store = try SQLiteConnection(path: paths.store.path(percentEncoded: false), mode: .readOnly)
        let select = try store.prepareUncached(
            "SELECT count(*) FROM sqlite_schema WHERE name IN ('search_record', 'search_text', 'search_meta', 'move_conversation', 'recent_search')")
        _ = try select.step()
        let searchTablesInTheStore = select.column(at: 0)
        store.close()

        // Assert
        #expect(owned.isOwning, "\(owned)")
        #expect(created)
        #expect(searchTablesInTheStore == .integer(0))
        #expect(handedVersion == 1)
        #expect(readyForLiveMessages)
    }

    /// The agent's store stays busy: every binding read fails, so the custody check is run again on the growing backoff
    /// (2 s, 4 s, 8 s, ...) and the account is never owned. The retries do not push the agent's `ownershipUnavailable`
    /// back (PN 1.10.2): it is shown at exactly two minutes of awake time after the first failed attempt, and not 1 ms
    /// before.
    @Test
    func anAgentWhoseStoreStaysBusyReportsOwnershipUnavailableAtTwoMinutesDespiteTheRetries() async throws {
        // Arrange
        let bindings = BindingFaults()
        for ordinal in 1...20 {
            bindings.failRead(ordinal, with: .busy)
        }
        let rig = try await RetryRig.start(role: .agent, bindings: bindings)
        await rig.rest()

        // Act
        await rig.time.advance(by: OwnershipCoordinator.ownershipUnavailableAfter - .milliseconds(1))
        await rig.rest()
        let shownJustBefore = await rig.unit.environment.board.report(of: .ownership, account: rig.account)
        await rig.time.advance(by: .milliseconds(1))
        await rig.rest()
        let shownAtTwoMinutes = await rig.unit.environment.board.report(of: .ownership, account: rig.account)
        let state = await rig.state()
        await rig.quit()

        // Assert
        #expect(shownJustBefore == .clear)
        #expect(shownAtTwoMinutes == .problem(.ownershipUnavailable))
        #expect(state == .observing(.blocked(.custody)))
    }

    /// The agent's owner keeps failing to start after the lease, the schema steps and the first transaction passed: a
    /// folder stands where the account's inbox file goes, so each inbox open fails `io`. The process never dies, so
    /// none of these starts counts toward the crash loop (PN 1.10.2): the attempt is retried at 2 s, 6 s and 14 s and
    /// waits on the failed start each time, never as `catchUpKeepsFailing`, with `agent.sqlite` holding no count. Once
    /// the folder is gone, the fifth attempt comes after the fourth failure's 16 s backoff, owns the account, and is
    /// the one start counted.
    @Test
    func anAgentWhoseOwnerKeepsFailingToStartCountsNoCrashLoopAndOwnsOnceTheInboxOpens() async throws {
        // Arrange
        let rig = try await RetryRig.start(role: .agent, store: .inboxObstructed, status: .written)
        let fifthBackoff = Self.firstBackoff * 8

        // Act
        await rig.rest()
        var states = [await rig.state()]
        var shown = [await rig.unit.environment.board.report(of: .ownership, account: rig.account)]
        for backoff in [Self.firstBackoff, Self.firstBackoff * 2, Self.firstBackoff * 4] {
            await rig.time.advance(by: backoff)
            await rig.rest()
            states.append(await rig.state())
            shown.append(await rig.unit.environment.board.report(of: .ownership, account: rig.account))
        }
        let countedWhileFailing = try await rig.catchUpRecord()
        try rig.removeObstacle()
        await rig.time.advance(by: fifthBackoff - .milliseconds(1))
        await rig.rest()
        let justBeforeTheFifthAttempt = await rig.state()
        await rig.time.advance(by: .milliseconds(1))
        await rig.rest()
        let owned = await rig.state()
        let countedOnceOwned = try await rig.catchUpRecord()
        await rig.quit()

        // Assert
        #expect(states == Array(repeating: .observing(.blocked(.composition)), count: 4))
        #expect(shown == Array(repeating: .problem(.storageUnavailable(.unavailable)), count: 4))
        #expect(countedWhileFailing == .none)
        #expect(justBeforeTheFifthAttempt == .observing(.blocked(.composition)))
        #expect(owned.isOwning, "after the fifth attempt: \(owned)")
        #expect(countedOnceOwned.starts == 1)
    }

    /// The custody check finds the store's binding unreadable with a failure that time alone does not end (backbone
    /// 5.2): a corrupt store (`storageFatal` on a `salvageReadOnly` store), a corrupt projection (only an owner rebuilds
    /// it, and none exists before the start) or an unavailable sealing key (its unlock, wake or answer wakes the loop,
    /// EI 1.6). The account waits on custody and the binding is not read again for the whole time before the first
    /// safety pass.
    @Test(arguments: [RuntimeRole.app, .agent], OwnershipRetryTests.failuresNoWaitEnds)
    func aBindingReadFailureThatTimeDoesNotEndIsNotReadAgainBeforeSomethingChanges(role: RuntimeRole, failure: StoreFailure) async throws {
        // Arrange
        let bindings = BindingFaults()
        bindings.failRead(1, with: failure)
        let rig = try await RetryRig.start(role: role, bindings: bindings)

        // Act
        await rig.rest()
        let blocked = await rig.state()
        await rig.time.advance(by: ProcessRuntime.safetyInterval - .milliseconds(1))
        await rig.rest()
        let stillBlocked = await rig.state()
        let reads = bindings.reads
        await rig.quit()

        // Assert
        #expect(blocked == .observing(.blocked(.custody)))
        #expect(stillBlocked == blocked)
        #expect(reads == 1)
    }

    /// The store failures a backoff never retries: only a change ends their wait.
    static let failuresNoWaitEnds: [StoreFailure] = [.corrupt, .corruptProjection(ProjectionName("RoomSummary")), .sealingKeyUnavailable(.locked)]
}

/// Which of the coordinator's two reads of an account's registry row fails.
enum RowReadStep: CaseIterable, Sendable {
    /// The stage check before the lease (the first row read of the attempt).
    case beforeTheLease
    /// The stage re-check under the lock (the second).
    case underTheLock

    /// The row read's number in the account's first attempt.
    var ordinal: Int {
        switch self {
        case .beforeTheLease: 1
        case .underTheLock: 2
        }
    }
}

/// A fault in the account store's files.
private enum StoreFault {
    /// None.
    case none
    /// The first counted write, truncate, sync or delete of the store's folder after launch fails with its I/O error.
    case ioErrorAtFirstWrite
    /// A folder stands where the account's inbox file goes, so every open of the inbox fails as an open of a file that
    /// cannot be opened (`io`) until the test removes it; the account store itself opens and writes as usual.
    case inboxObstructed
}

/// Whether the rig's process writes the agent's `agent.sqlite`.
private enum StatusFile {
    /// It keeps none: no crash-loop count and no notices.
    case none
    /// It writes one, as the production agent does: the crash-loop count and the health notices.
    case written
}

/// The rig's `agent.sqlite`, when its process writes one.
private enum KeptStatus {
    /// The process keeps none.
    case none
    /// The process writes this one.
    case kept(AgentStatusStore)
}

/// A rig asked for what it was not set up with.
private enum RigMisuse: Error {
    /// The process keeps no `agent.sqlite`.
    case noStatusFile
}

extension CatchUpRecord {
    /// The ownerships counted toward the crash loop: none without a count.
    fileprivate var starts: Int {
        switch self {
        case .none: 0
        case .counting(let count): count.starts
        }
    }
}

/// The test-VFS world the rig keeps registered while it runs (a world is registered only while someone holds it).
private enum HeldWorld {
    /// No world.
    case none
    /// This world over the account's store folder.
    case held(SQLiteTestWorld)
}

/// What one account's ownership was before, just before and after the first backoff, and what its health showed.
private struct RetryRun {
    /// The state once the process came to rest after the failed attempt.
    let blocked: OwnershipState
    /// The health source's report then.
    let shownWhileBlocked: SourceReport
    /// The state 1 ms before the backoff.
    let justBeforeTheBackoff: OwnershipState
    /// The state once the process came to rest at the backoff.
    let afterTheBackoff: OwnershipState
    /// The health source's report then.
    let shownAfter: SourceReport
    /// The safety passes that ran.
    let safetyPasses: Int
}

/// The production process runtime of one role over a `RuntimeUnit`, owning (or trying to own) one signed-in account.
/// An agent owns only initialised stores, so the rig marks the store initialised before launch, as an app's first sync
/// leaves it.
private struct RetryRig {
    /// The extended code of a failed write (`SQLITE_IOERR_WRITE`), the test VFS's I/O error for a write.
    static let writeError: Int32 = 778
    /// The external waits only something outside the process ends: the homeserver's requests, which never answer.
    static let outsideWaits: Set<String> = ["silentHomeserver.request"]

    /// Every clock of the process.
    let time: ManualTimeSource
    /// The unit.
    let unit: RuntimeUnit
    /// The account.
    let account: AccountKey
    /// The runtime.
    let runtime: ProcessRuntime
    /// The runtime's run.
    let running: Task<Void, Never>
    /// The safety passes the runtime ran.
    let passes: CountingSafetyPasses
    /// The world over the store's folder, while a fault needs one.
    let world: HeldWorld
    /// The agent's `agent.sqlite`, when the process writes one.
    let status: KeptStatus

    /// Signs an account in for a process of `role` whose account set and rows are read as `accountSet` says, whose
    /// custody checks read bindings from `bindings`, whose store meets `store` and which writes `agent.sqlite` as
    /// `status` says, and launches the process.
    static func start(
        role: RuntimeRole, accountSet: UnitAccountSet = .registry, bindings: any BindingSource = StoreBindingReader(profile: .host),
        store: StoreFault = .none, status: StatusFile = .none, search: SearchEngineChoice = .blindIndex,
        searchEngine: (any SearchFileEngineMaking)? = nil
    ) async throws -> RetryRig {
        let time = ManualTimeSource()
        let passes = CountingSafetyPasses()
        let unit = try await RuntimeUnit.make(
            role: role, time: time.timeSource, safetyPasses: passes, accountSet: accountSet, syncJitter: .none, bindings: bindings,
            search: search, searchEngine: searchEngine)
        let registered = try await unit.signIn()
        if case .agent = role {
            try await unit.writeAsOwner(of: registered.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        }
        let world: HeldWorld
        switch store {
        case .none:
            world = .none
        case .ioErrorAtFirstWrite:
            let folder = try TestStorage.world(at: StoreLocation(root: unit.paths, account: registered.key).paths.directory)
            folder.arm([SQLiteFaultRule(at: .first, .ioError)])
            world = .held(folder)
        case .inboxObstructed:
            try InboxObstacle(of: StoreLocation(root: unit.paths, account: registered.key).paths).place()
            world = .none
        }
        let kept: KeptStatus
        let runtime: ProcessRuntime
        switch status {
        case .none:
            kept = .none
            runtime = try unit.processRuntime()
        case .written:
            let file = try await AgentStatusStore.open(unit.paths, profile: .host)
            kept = .kept(file)
            runtime = try unit.processRuntime(agentStatus: .writing(file))
        }
        let running = time.activity.root("test.runtime") { await runtime.run() }
        return RetryRig(
            time: time, unit: unit, account: registered.key, runtime: runtime, running: running, passes: passes, world: world, status: kept)
    }

    /// Removes the folder `StoreFault.inboxObstructed` put where the inbox file goes, so the next open creates the file.
    func removeObstacle() throws {
        try InboxObstacle(of: StoreLocation(root: unit.paths, account: account).paths).remove()
    }

    /// The account's crash-loop count in the process's `agent.sqlite`.
    func catchUpRecord() async throws -> CatchUpRecord {
        guard case .kept(let file) = status else {
            throw RigMisuse.noStatusFile
        }
        return try await file.catchUpRecord(of: account)
    }

    /// Lets the process come to rest after the failed attempt, moves the clock to 1 ms before the first backoff and then
    /// to it, reading the account's state and what `source` shows on its health at each rest, and quits.
    func retryOnce(showingOn source: HealthSource) async -> RetryRun {
        await rest()
        let blocked = await state()
        let shownWhileBlocked = await unit.environment.board.report(of: source, account: account)
        await time.advance(by: OwnershipRetryTests.firstBackoff - .milliseconds(1))
        await rest()
        let justBefore = await state()
        await time.advance(by: .milliseconds(1))
        await rest()
        let after = await state()
        let shownAfter = await unit.environment.board.report(of: source, account: account)
        await quit()
        return RetryRun(
            blocked: blocked, shownWhileBlocked: shownWhileBlocked, justBeforeTheBackoff: justBefore, afterTheBackoff: after, shownAfter: shownAfter,
            safetyPasses: passes.count)
    }

    /// Returns once no tracked task is busy and every external wait is one only the outside ends: a lease's local work
    /// on its thread and a Keychain call have answered.
    func rest() async {
        _ = await time.activity.quiescent(waitingOnlyOn: Self.outsideWaits)
    }

    /// The account's ownership state now.
    func state() async -> OwnershipState {
        await runtime.coordinator.state(of: account)
    }

    /// Quits the process and waits for its run to end.
    func quit() async {
        await runtime.quit(.terminating)
        await running.value
    }
}

/// The search file's version, read through the search side's writing connection.
enum SearchFileVersionQuery: StoreQuery {
    /// The version.
    case version

    /// No parameters.
    typealias Bindings = NoBindings
    /// `user_version`.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "PRAGMA search.user_version" }
    /// The search file's module.
    var module: SchemaModuleID { .searchFile }
}

/// The runtime's half of the search file's running (`docs/research/search-spec-proposal.md#the-search-engine-contract`): with the switch on the
/// search file and an engine linked, the owner registers the engine's stage with the store's projections and runs the
/// engine's owner work with its own handle and every store commit, until the lease ends; with the shipped engine it
/// makes no owner at all. The engine is a recording stand-in, so what the runtime hands it is what is seen.
@Suite(.scratchDirectory, .serialized)
struct SearchFileOwnerRuntimeTests {
    /// The owned account's store runs the engine's stage, and the engine's work runs once with the owner's own search
    /// file handle, wakes after a store commit the owner makes, and ends when the process quits. Fails if the stage
    /// were not composed (outbox rows would never be written), if the work were not started or got another handle, if
    /// its commits were not the lease's (no drain would follow a commit), or if the work outlived the lease.
    @Test func theOwnerRunsTheEnginesWorkOnItsFileAndItsCommits() async throws {
        // Arrange
        let engine = RecordingOwnerEngine()
        let rig = try await RetryRig.start(role: .app, search: .searchFile, searchEngine: engine)
        await rig.rest()
        let runtime = try #require(await rig.runtime.coordinator.runtime(of: rig.account))
        let handle = try #require(runtime.searchFile)
        let wakeupsBefore = engine.owner.wakeups

        // Act
        try await runtime.writer.write(
            .job(JobName("test.searchFileCommit"), TraceID.random()),
            context: CommitContext(attention: .none, now: rig.time.timeSource.continuousNow, receivedAt: rig.time.timeSource.continuousNow)
        ) { txn throws(StoreFailure) in
            try txn.execute(SearchOwnerTestWrite.mark, NoBindings(), effect: .bookkeeping)
        }.value
        await rig.rest()
        let wakeupsAfter = engine.owner.wakeups
        let names = runtime.projectionNames
        let ranOn = engine.owner.handles
        await rig.quit()

        // Assert
        #expect(engine.accounts == [rig.account])
        #expect(names.contains(RecordingStage.name))
        #expect(ranOn.count == 1)
        #expect(ranOn.first === handle)
        #expect(wakeupsAfter > wakeupsBefore)
        #expect(engine.owner.ended == 1)
    }

    /// With the blind index chosen, a linked search file engine is never asked for an owner: no stage,
    /// no work. Fails if the owner were made whatever the switch says.
    @Test func theBlindIndexMakesNoFileOwner() async throws {
        // Arrange
        let engine = RecordingOwnerEngine()
        let rig = try await RetryRig.start(role: .app, search: .blindIndex, searchEngine: engine)

        // Act
        await rig.rest()
        let names = await rig.runtime.coordinator.runtime(of: rig.account)?.projectionNames ?? []
        await rig.quit()

        // Assert
        #expect(engine.accounts.isEmpty)
        #expect(!names.contains(RecordingStage.name))
        #expect(engine.owner.handles.isEmpty)
    }
}

/// A search file engine whose owner's side records what the runtime hands it.
final class RecordingOwnerEngine: SearchFileEngineMaking {
    /// The one owner it gives.
    let owner = RecordingFileOwner()
    /// The accounts it made an owner for.
    private let made = Mutex<[AccountKey]>([])

    /// The accounts it made an owner for, in order.
    var accounts: [AccountKey] { made.withLock { $0 } }

    /// A search that never covers a scope, so today's engine answers.
    func account(_ parts: AccountSearchParts) -> any SearchFileSearch {
        UncoveringSearch()
    }

    /// The recording owner.
    func owner(account: AccountKey, user: UserId) -> (any SearchFileOwner)? {
        made.withLock { $0.append(account) }
        return owner
    }
}

/// An owner's side that records its runs: the handle of each, the commits it woke for, and how many ended.
final class RecordingFileOwner: SearchFileOwner {
    /// What it saw.
    private let seen = Mutex<(handles: [SearchFileHandle], wakeups: Int, ended: Int)>(([], 0, 0))
    /// The stage.
    let stage: any Projection = RecordingStage()

    /// The handles of its runs.
    var handles: [SearchFileHandle] { seen.withLock { $0.handles } }
    /// The commits its runs woke for.
    var wakeups: Int { seen.withLock { $0.wakeups } }
    /// The runs that ended.
    var ended: Int { seen.withLock { $0.ended } }

    /// Records the handle, then each commit, until cancelled.
    func run(_ work: SearchFileOwnerWork) async {
        seen.withLock { $0.handles.append(work.handle) }
        for await _ in work.commits.wakeups {
            _ = work.commits.drain()
            seen.withLock { $0.wakeups += 1 }
        }
        seen.withLock { $0.ended += 1 }
    }

    /// Nothing.
    func signOut() async {}
}

/// A stage that derives nothing, so the test sees whether the composition registered it.
struct RecordingStage: Projection {
    /// `RecordingSearchStage`.
    static let name = ProjectionName("RecordingSearchStage")
    /// Where the writer's stage runs.
    static let stage = ProjectionStage.deferredMarks
    /// The timeline.
    static let inputs: Set<InputKind> = [.timeline]
    /// As the writer's stage.
    static let output = InputKind.searchCoverage

    /// Nothing.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {}
    /// Nothing.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}
    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}

/// A search file engine's search that covers nothing.
struct UncoveringSearch: SearchFileSearch {
    /// Never.
    func covers(_ scope: SearchScope, visible: SearchVisibility) async -> Bool { false }
    /// Not reached: nothing is covered.
    func pager() -> any MessageSearchPaging { NoPages() }
    /// No words.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord] { [] }
}

/// Pages that are never asked for.
struct NoPages: MessageSearchPaging {
    /// Superseded.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome { .superseded }
    /// No counts.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? { nil }
}

/// One bookkeeping write that changes no searchable input.
enum SearchOwnerTestWrite: StoreStatement {
    /// The write.
    case mark

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL: a `search_state` row nothing reads.
    var sql: StaticString { "INSERT OR REPLACE INTO search_state (key, value) VALUES ('test.searchFileCommit', 1)" }
    /// The search module.
    var module: SchemaModuleID { .search }
}
