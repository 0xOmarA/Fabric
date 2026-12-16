import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The ownership coordinator against real stores and locks (backbone 3.2, 3.3; PN 1.3.2; EI 1.7, 1.11): the stage
/// re-check under the lock, the wipe's lease handed over without a second open, the immediate yield of an account
/// entering `loggingOut`, and the custody mirror finishing before the writer closes. The homeserver never answers,
/// so every request the runtime makes waits until the runtime cancels it. Every clock is a manual source the test
/// alone moves, so no Keychain or teardown deadline passes unless a test advances past it.
@Suite(.scratchDirectory)
struct OwnershipCoordinatorTests {
    /// Another process holds the lock; the app asks it to yield and blocks for the lock. While it blocks the account
    /// enters `loggingOut`; when the holder lets go the app takes the lock, reads the stage again under it and
    /// releases it without ever owning the account.
    @Test
    func aLockTakenAfterTheAccountEnteredLogoutIsReleasedWithoutOwning() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        let holder = try await unit.holdLockElsewhere(account.key)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }
        await recorder.waitFor { $0 == .observing(.waitingForYield) }
        try await unit.beginLogout(account.key)

        // Act
        holder.release()
        let history = await recorder.waitFor { $0 == .observing(.blocked(.stageNotOwnable)) }
        let lockFree = try await unit.lockIsFree(account.key)
        await coordinator.yieldAll(.terminating)
        await running.value

        // Assert
        #expect(unit.platform.posted.contains(.yieldRequested(account.key)))
        #expect(history.filter(\.isOwning).isEmpty)
        #expect(history.last == .observing(.blocked(.stageNotOwnable)))
        #expect(lockFree)
    }

    /// An account whose sign-out finished (the journal removed its registry row) ends its ownership loop by itself, with
    /// no quit: gone is gone. A loop that read the missing row as "not ownable now" would wait for the next change for the
    /// life of the process, one more loop in the app and the background part for every account ever signed out.
    @Test
    func theLoopOfAnAccountWhoseRegistryRowIsGoneEndsWithoutAQuit() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.beginLogout(account.key)
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let ended = Mutex(false)
        let running = time.activity.root("test.coordinator") {
            await coordinator.run(account)
            ended.withLock { $0 = true }
        }
        await recorder.waitFor { $0 == .observing(.blocked(.stageNotOwnable)) }

        // Act
        for step in [LogoutStep.savingServerLogout, .wipingLocal, .serverLogout] {
            guard case .found(let row) = try await unit.registry.account(account.key),
                case .applied = try await unit.registry.transition(account.key, from: row.sequence, to: .loggingOut(step))
            else {
                throw RuntimeUnitError.registry
            }
        }
        guard case .found(let last) = try await unit.registry.account(account.key) else {
            throw RuntimeUnitError.registry
        }
        _ = try await unit.registry.remove(account.key, expected: last.sequence)
        await coordinator.changed(account.key)
        await time.settle()
        let endedByItself = ended.withLock { $0 }
        let slotLeft = await coordinator.runtime(of: account.key) != nil
        await coordinator.yieldAll(.terminating)
        await running.value

        // Assert
        #expect(endedByItself)
        #expect(!slotLeft)
    }

    /// The account is owned in this process when the journal's wipe asks for its lease: the runtime tears down and
    /// hands over its held lock, so no second `owner.lock` is opened, no yield is requested, and the lock stays held
    /// until the wipe releases it.
    @Test
    func theWipeTakesOverTheOwnersHeldLockWithoutASecondOpen() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }
        await recorder.waitForOwning()
        try await unit.beginLogout(account.key)

        // Act
        let lease = try await coordinator.acquireForWipe(account.key)
        let origin = (lease as? CoordinatorWipeLease)?.origin
        let freeWhileHeld = try await unit.lockIsFree(account.key)
        await lease.release()
        let freeAfterRelease = try await unit.lockIsFree(account.key)
        await recorder.waitFor { $0 == .observing(.blocked(.stageNotOwnable)) }
        await coordinator.yieldAll(.terminating)
        await running.value

        // Assert
        #expect(origin == .ownLockHandedOver)
        #expect(!unit.platform.posted.contains(.yieldRequested(account.key)))
        #expect(!freeWhileHeld)
        #expect(freeAfterRelease)
    }

    /// The process owns the account, its `/sync` request waits for a first byte that never comes, and its reconciler's
    /// pass waits in the delivered list. The account enters `loggingOut` while the journal is held at its pending-logout
    /// item, so only the owner's own yield can act: it yields at once as a logout (its requests cancelled by the stop,
    /// never by a requested yield's byte-less cancellation, and no reconciler last pass reads the delivered list again),
    /// after waiting once for the center to list its adds, so the wipe finds the last of them (N-4). Then the journal of
    /// the same process takes the lock and wipes the account locally.
    @Test
    func anOwnerYieldsAsALogoutAtOnceWhenItsAccountEntersLoggingOut() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        let pendingLogout = unit.namespace.pendingLogoutItem(account.key)
        unit.keychain.holdWrites(to: pendingLogout)
        unit.presenter.listings.hold(after: 1)
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        await unit.server.waitForRequests(1)
        await unit.presenter.listings.waitForReads(2)
        let listingsBeforeLogout = unit.presenter.listings.count

        // Act
        try await unit.beginLogout(account.key)
        let history = await recorder.waitFor { $0 == .observing(.blocked(.stageNotOwnable)) }
        let listingsAfterYield = unit.presenter.listings.count
        let listingWaits = await unit.presenter.listingWaits
        let cancelledByYield = unit.server.cancelledByYield
        let storeKeptByHeldJournal = unit.storeExists(account.key)
        unit.presenter.listings.open()
        unit.keychain.openWrites(to: pendingLogout)
        try await unit.waitForStage(account.key, .loggingOut(.serverLogout))
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(history.filter(\.isOwning).count == 1)
        #expect(history.last == .observing(.blocked(.stageNotOwnable)))
        #expect(listingsAfterYield == listingsBeforeLogout)
        #expect(listingWaits == 1)
        #expect(cancelledByYield == 0)
        #expect(storeKeptByHeldJournal)
        #expect(!unit.storeExists(account.key))
        #expect(await unit.presenter.adds == 0)
    }

    /// The store's watermark is ahead of the Keychain item, so the new owner's custody mirror writes it at once; the
    /// write is in flight (held at the Keychain, its 2 s deadline never reached on the manual clock) when the process
    /// quits. Once the teardown has gone as far as it can (the tracked tasks settled, the held write the only wait left),
    /// the owner's loops have stopped but the writer keeps the lock until the write lands; then the lock is released and
    /// the item records the store's watermark.
    @Test
    func aQuitKeepsTheLockUntilTheInFlightCustodyMirrorLands() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.advanceStoreWatermark(account.key)
        unit.keychain.hold()
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        await unit.keychain.waitForHeldUpdate()

        // Act
        await runtime.quit(.terminating)
        await time.settle()
        let lockedWhileWriting = try await !unit.lockIsFree(account.key)
        let mirroredWhileWriting = unit.mirroredWatermark(of: account.key)
        unit.keychain.open()
        await running.value

        // Assert
        #expect(lockedWhileWriting)
        #expect(mirroredWhileWriting == 0)
        #expect(try await unit.lockIsFree(account.key))
        #expect(unit.mirroredWatermark(of: account.key) >= 1)
    }

    /// As above, and the mirror write's caller waits past its 2 s background deadline on the runtime's clock (the
    /// caller hears `unavailable`) before the process quits: a Keychain call is never cancelled, so the teardown still
    /// waits for the running write once the tasks settled, the lock stays held until it lands, and then the item records
    /// the watermark.
    @Test
    func aMirrorWritePastItsDeadlineStillHoldsTheLockUntilItLands() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.advanceStoreWatermark(account.key)
        unit.keychain.hold()
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await recorder.waitForOwning()
        await unit.keychain.waitForHeldUpdate()
        await time.advance(by: .seconds(2))

        // Act
        await runtime.quit(.terminating)
        await time.settle()
        let lockedWhileWriting = try await !unit.lockIsFree(account.key)
        let mirroredWhileWriting = unit.mirroredWatermark(of: account.key)
        unit.keychain.open()
        await running.value

        // Assert
        #expect(lockedWhileWriting)
        #expect(mirroredWhileWriting == 0)
        #expect(try await unit.lockIsFree(account.key))
        #expect(unit.mirroredWatermark(of: account.key) >= 1)
    }

    /// Every intent kind the account's runtime registers passes the registration checks of backbone 4.3 (lint L13: no
    /// kind that may park on the user in an automatic lane), so the composition builds and the owner runs with every
    /// kind of DC, EI and ES registered.
    @Test
    func theOwnerRegistersEveryExpectedIntentKindPastTheLaneCheck() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }

        // Act
        let history = await recorder.waitFor { state in state.isOwning || state == .observing(.blocked(.composition)) }
        let registered = await coordinator.runtime(of: account.key)?.kinds.registeredKinds ?? []
        await coordinator.yieldAll(.terminating)
        await running.value

        // Assert
        #expect(history.last?.isOwning == true)
        #expect(RuntimeKinds.expected.subtracting(registered).isEmpty)
        #expect(registered.count > RuntimeKinds.expected.count)
    }

    /// PN 1.3.2: an owner asked to yield is published as `yielding(.requested)` as soon as its run sees the request,
    /// between its `owning` state and what follows the release (here the app's next acquisition), so the host's
    /// ownership events and `agent.sqlite` show the yield while the lease still tears down.
    @Test
    func aRequestedYieldIsPublishedOnceBetweenTwoOwnings() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let recorder = OwnershipRecorder(coordinator, account: account.key)
        let running = time.activity.root("test.coordinator") { await coordinator.run(account) }
        let owned = await recorder.waitForOwning()

        // Act
        await coordinator.yield(account.key, reason: .requested)
        let history = await recorder.waitFor { $0.isOwning && $0 != owned.last }
        await coordinator.yieldAll(.terminating)
        await running.value

        // Assert
        #expect(history.drop { !$0.isOwning }.dropFirst().first == .yielding(.requested))
        #expect(history.filter { $0 == .yielding(.requested) }.count == 1)
        #expect(history.filter(\.isOwning).count == 2)
    }
}
