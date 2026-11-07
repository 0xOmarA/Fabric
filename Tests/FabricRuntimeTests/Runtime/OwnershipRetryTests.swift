import FabricAccount
import FabricCore
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Testing

/// A transient failure on the way to owning an account is tried again on backbone 4.6's backoff, in the app and the
/// agent alike (backbone 3.3, 5.2; PN 1.3.2; CR-W13-163): the production `ProcessRuntime` of each role over a
/// `RuntimeUnit` with one signed-in account, every clock one `ManualTimeSource` the test alone moves, and the backoff
/// jitter fixed, so the first retry comes exactly 2 s after the failure. One read or store open fails in-process (the
/// account's registry row through `AccountSetFaults`, the custody check's binding read through `BindingFaults`, the
/// lease's first store write through a test-VFS I/O error); the account must be owned once the backoff passed, with no
/// safety pass, no registry change and no other signal. A refusal that no wait resolves (a corrupt store) is not read
/// again before a change.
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
        #expect([readsAtLaunch, readsAfterTheFirstBackoff, readsJustBeforeTheSecondBackoff] == [1, 2, 2])
        #expect(owned.isOwning, "after the second backoff: \(owned)")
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

    /// The custody check finds the store's binding unreadable because the store is corrupt: a damaged file is no
    /// transient failure (backbone 5.2: `corrupt` on a `salvageReadOnly` store is `storageFatal`), so the account waits
    /// on custody and the binding is not read again for the whole time before the first safety pass.
    @Test(arguments: [RuntimeRole.app, .agent])
    func aCorruptStoreFoundByTheCustodyCheckIsNotCheckedAgainBeforeSomethingChanges(role: RuntimeRole) async throws {
        // Arrange
        let bindings = BindingFaults()
        bindings.failRead(1, with: .corrupt)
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

    /// Signs an account in for a process of `role` whose account set and rows are read as `accountSet` says, whose
    /// custody checks read bindings from `bindings`, and whose store meets `store`, and launches the process.
    static func start(
        role: RuntimeRole, accountSet: UnitAccountSet = .registry, bindings: any BindingSource = StoreBindingReader(profile: .host),
        store: StoreFault = .none
    ) async throws -> RetryRig {
        let time = ManualTimeSource()
        let passes = CountingSafetyPasses()
        let unit = try await RuntimeUnit.make(
            role: role, time: time.timeSource, safetyPasses: passes, accountSet: accountSet, syncJitter: .none, bindings: bindings)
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
        }
        let runtime = try unit.processRuntime()
        let running = time.activity.root("test.runtime") { await runtime.run() }
        return RetryRig(time: time, unit: unit, account: registered.key, runtime: runtime, running: running, passes: passes, world: world)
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
