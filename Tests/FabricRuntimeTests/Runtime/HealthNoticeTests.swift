import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The agent's health notices while the app is closed (PN 1.10.2, 1.10.3; PN-S14, PN-S38, PN-S39, PN-S42, PN-S59):
/// one alerting notice per degraded account, withdrawn on recovery and while a UI role holds `app.lock`, re-posted
/// only for a different problem, never re-alerted by a recreated `agent.sqlite`, and never added while the permission
/// does not allow posting. The last test runs the agent's whole process runtime, which must show the notice.
@Suite(.scratchDirectory)
struct HealthNoticeTests {
    /// A stalled account gets one alerting notice under `fab1.h.<AccountKey>` carrying its problem, recorded shown.
    @Test
    func aDegradedAccountIsAlertedOnceAndRecordedShown() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)

        // Act
        let pass = await rig.noticer.pass()
        let records = try await rig.store.healthNoticeRecords()

        // Assert
        let adds = await rig.center.adds
        #expect(pass.added == [try rig.identifier])
        #expect(adds.map(\.identifier) == [try rig.identifier])
        #expect(adds.first?.sound == .standard)
        #expect(adds.first?.marker == (try rig.marker("syncStalled")))
        #expect(records == [try rig.record("syncStalled", .shown)])
    }

    /// The same problem seen by later passes is neither added nor alerted again.
    @Test
    func laterPassesOverTheSameProblemAddNothing() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)
        await rig.noticer.pass()

        // Act
        let second = await rig.noticer.pass()
        let third = await rig.noticer.pass()

        // Assert
        #expect(second.added.isEmpty)
        #expect(third.added.isEmpty)
        #expect(await rig.center.adds.count == 1)
    }

    /// A pass that confirms the notice already shown writes no `health_notice` row.
    @Test
    func aPassThatConfirmsTheShownNoticeWritesNoRecord() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)
        let first = await rig.noticer.pass()

        // Act
        let second = await rig.noticer.pass()

        // Assert
        #expect(first.recorded == 1)
        #expect(second.recorded == 0)
        #expect(try await rig.store.healthNoticeRecords() == [try rig.record("syncStalled", .shown)])
    }

    /// Once a pass settled the wanted notice, later passes with the same wanted notice read neither the delivered list
    /// nor `agent.sqlite` (an idle agent's own commit signals each trigger one, PN 1.15, BB CR-W11-24); a different
    /// problem is reconciled again.
    @Test
    func aSettledNoticeIsListedAgainOnlyWhenItsProblemChanges() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)
        await rig.noticer.pass()

        // Act
        let settled = [await rig.noticer.pass(), await rig.noticer.pass()]
        let listingsWhileSettled = await rig.center.listings
        await rig.report(.storageUnavailable(.full), from: .ownership)
        let changed = await rig.noticer.pass()

        // Assert
        #expect(settled == [.untouched, .untouched])
        #expect(listingsWhileSettled == 1)
        #expect(changed.added == [try rig.identifier])
        #expect(await rig.center.listings == 2)
        #expect(try await rig.store.healthNoticeRecords() == [try rig.record("storageUnavailable.full", .shown)])
    }

    /// A healthy account's passes, as an idle agent's commit signals trigger them, list the delivered notifications
    /// once: the first settles, and the others read nothing.
    @Test
    func aHealthyAccountsTwentyPassesListTheDeliveredNotificationsOnce() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.clear(.sync)

        // Act
        var passes: [HealthNoticePass] = []
        for _ in 0..<20 {
            passes.append(await rig.noticer.pass())
        }

        // Assert
        #expect(passes.allSatisfy { $0.settles })
        #expect(passes.dropFirst().allSatisfy { $0 == .untouched })
        #expect(await rig.center.listings == 1)
    }

    /// A pass with nothing to add never reads the permission; one with an add reads it once.
    @Test
    func thePermissionIsReadOnlyByAPassThatAdds() async throws {
        // Arrange
        let rig = try await NoticeRig.make()

        // Act
        await rig.noticer.pass()
        let readsWhileHealthy = await rig.center.authorizationReads
        await rig.report(.syncStalled, from: .sync)
        await rig.noticer.pass()

        // Assert
        #expect(readsWhileHealthy == 0)
        #expect(await rig.center.authorizationReads == 1)
        #expect(await rig.center.adds.map(\.identifier) == [try rig.identifier])
    }

    /// A pass started while another is listing waits for it, so the notice is added once and the delivered list is
    /// never read by two passes at once.
    @Test
    func aPassStartedDuringAListingWaitsForItAndTheNoticeIsAddedOnce() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)
        rig.center.holdListings()
        let noticer = rig.noticer
        let first = rig.time.activity.root("test.firstPass") { await noticer.pass() }
        await rig.center.untilListingsHeld(1)
        let second = rig.time.activity.root("test.secondPass") { await noticer.pass() }
        await rig.time.settle()
        let queuedWhileListing = await noticer.queuedPasses
        let listingsWhileHeld = await rig.center.listings

        // Act
        rig.center.releaseListings()
        let passes = [await first.value, await second.value]

        // Assert
        #expect(queuedWhileListing == 1)
        #expect(listingsWhileHeld == 1)
        #expect(passes.flatMap(\.added) == [try rig.identifier])
        #expect(await rig.center.adds.count == 1)
        #expect(await rig.center.mostListingsAtOnce == 1)
    }

    /// Recovery removes the notice and records it withdrawn.
    @Test
    func aRecoveredAccountsNoticeIsRemovedAndRecordedWithdrawn() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)
        await rig.noticer.pass()
        await rig.clear(.sync)

        // Act
        let pass = await rig.noticer.pass()
        let records = try await rig.store.healthNoticeRecords()

        // Assert
        #expect(pass.removed == [try rig.identifier])
        #expect(await rig.center.deliveredIdentifiers.isEmpty)
        #expect(records == [try rig.record("syncStalled", .withdrawn)])
    }

    /// A more important problem replaces the delivered notice with a new alert carrying the new problem.
    @Test
    func aMoreImportantProblemReplacesTheNoticeWithANewAlert() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)
        await rig.noticer.pass()
        await rig.report(.storageUnavailable(.full), from: .ownership)

        // Act
        await rig.noticer.pass()
        let records = try await rig.store.healthNoticeRecords()

        // Assert
        let adds = await rig.center.adds
        #expect(adds.map(\.identifier) == [try rig.identifier, try rig.identifier])
        #expect(adds.last?.sound == .standard)
        #expect(adds.last?.marker == (try rig.marker("storageUnavailable.full")))
        #expect(records == [try rig.record("storageUnavailable.full", .shown)])
    }

    /// An agent whose `agent.sqlite` was recreated empty finds the notice in the delivered list and only records it.
    @Test
    func anEmptyRecreatedAgentFileOnlyRecordsTheDeliveredNotice() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.catchUpKeepsFailing, from: .ownership)
        await rig.noticer.pass()
        let recreated = try await rig.recreatedAgent()

        // Act
        let pass = await recreated.pass()

        // Assert
        #expect(pass.added.isEmpty)
        #expect(await rig.center.adds.count == 1)
        #expect(await rig.center.deliveredIdentifiers == [try rig.identifier.rawValue])
    }

    /// While a UI role holds `app.lock` every notice is removed and recorded set aside, and the passes its signals
    /// trigger afterwards read nothing.
    @Test
    func aRunningAppSetsEveryNoticeAsideAndLaterPassesReadNothing() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)
        await rig.noticer.pass()
        let app = try await rig.launchApp()
        defer { app.release() }

        // Act
        let withdrawn = await rig.noticer.pass()
        let listingsAfterWithdrawal = await rig.center.listings
        let later = await rig.noticer.pass()
        let records = try await rig.store.healthNoticeRecords()

        // Assert
        #expect(withdrawn.removed == [try rig.identifier])
        #expect(later.removed.isEmpty)
        #expect(await rig.center.listings == listingsAfterWithdrawal)
        #expect(records == [try rig.record("syncStalled", .setAside)])
    }

    /// A notice removed while the app ran comes back quietly once it quits when its problem is still there, so the
    /// user is alerted once per problem however often the app opens and closes.
    @Test
    func aNoticeSetAsideForTheAppReturnsQuietlyOnceItQuits() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.catchUpKeepsFailing, from: .ownership)
        await rig.noticer.pass()
        let app = try await rig.launchApp()
        await rig.noticer.pass()
        app.release()

        // Act
        let restored = await rig.noticer.pass()
        let records = try await rig.store.healthNoticeRecords()

        // Assert
        let adds = await rig.center.adds
        #expect(restored.added == [try rig.identifier])
        #expect(adds.map(\.sound) == [.standard, .none])
        #expect(adds.map(\.interruption) == [.active, .passive])
        #expect(await rig.center.deliveredIdentifiers == [try rig.identifier.rawValue])
        #expect(records == [try rig.record("catchUpKeepsFailing", .shown)])
    }

    /// The running noticer posts the notice as soon as the app quits, woken by its wait on `app.lock`.
    @Test
    func theRunningNoticerPostsTheNoticeOnceTheAppReleasesItsLock() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        let app = try await rig.launchApp()
        await rig.report(.sessionEnded, from: .session)
        let ownership = TrackedStream<OwnershipChange>.makeStream()
        let noticer = rig.noticer
        let running = rig.time.activity.root("test.noticer") { await noticer.run(ownership: ownership.stream) }
        await rig.noticer.pass()
        let addsWhileAppRuns = await rig.center.adds.count

        // Act
        app.release()
        await rig.center.addsReached(1)
        running.cancel()
        ownership.continuation.finish()
        await running.value

        // Assert
        let adds = await rig.center.adds
        #expect(addsWhileAppRuns == 0)
        #expect(adds.map(\.identifier) == [try rig.identifier])
        #expect(adds.first?.marker == (try rig.marker("sessionEnded")))
    }

    /// A denied permission stops every add and records nothing shown; after the grant the notice alerts.
    @Test
    func aDeniedPermissionAddsAndRecordsNothingUntilItIsGranted() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.center.setAuthorization(.denied)
        await rig.report(.syncStalled, from: .sync)

        // Act
        let denied = await rig.noticer.pass()
        let recordsWhileDenied = try await rig.store.healthNoticeRecords()
        await rig.center.setAuthorization(.authorized)
        await rig.unit.environment.authorization.read(.wake)
        let granted = await rig.noticer.pass()

        // Assert
        #expect(denied.added.isEmpty)
        #expect(recordsWhileDenied.isEmpty)
        #expect(granted.added == [try rig.identifier])
        #expect(await rig.center.adds.first?.sound == .standard)
    }

    /// A failed add leaves the scope unrecorded and is made by the next pass.
    @Test
    func aFailedAddIsLeftUnrecordedAndMadeByTheNextPass() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.center.setAdds(.fail)
        await rig.report(.posterStalled, from: .poster)

        // Act
        let failed = await rig.noticer.pass()
        let recordsAfterFailure = try await rig.store.healthNoticeRecords()
        await rig.center.setAdds(.succeed)
        let retried = await rig.noticer.pass()

        // Assert
        #expect(failed.shortfalls == [.addFailed(.account(rig.account.key), .presenter(.unavailable(.timedOut)))])
        #expect(recordsAfterFailure.isEmpty)
        #expect(retried.added == [try rig.identifier])
        #expect(try await rig.store.healthNoticeRecords() == [try rig.record("posterStalled", .shown)])
    }

    /// An account entering logout loses its notice although its problem is still on the board.
    @Test
    func anAccountEnteringLogoutLosesItsNotice() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.syncStalled, from: .sync)
        await rig.noticer.pass()
        try await rig.unit.beginLogout(rig.account.key)

        // Act
        let pass = await rig.noticer.pass()

        // Assert
        #expect(pass.removed == [try rig.identifier])
        #expect(await rig.center.deliveredIdentifiers.isEmpty)
    }

    /// A restarted agent (a new process: a fresh health board and a recreated `agent.sqlite`) whose account no source
    /// has reported on yet leaves the notice an earlier instance showed in place, and once the account's check
    /// reports the same problem it records it shown without a second add or a removal (PN 1.10.3, PN-S42).
    @Test
    func aRestartedAgentHoldsTheNoticeUntilItsAccountIsReported() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.storageUnavailable(.full), from: .ownership)
        await rig.noticer.pass()
        let board = HealthBoard()
        let restarted = try await rig.restartedAgent(board: board)

        // Act
        let beforeReport = await restarted.noticer.pass()
        await board.report(.problem(.storageUnavailable(.full)), from: .custody, account: rig.account.key)
        let afterReport = await restarted.noticer.pass()

        // Assert
        #expect(beforeReport.removed.isEmpty)
        #expect(afterReport.removed.isEmpty)
        #expect(afterReport.added.isEmpty)
        #expect(await rig.center.adds.count == 1)
        #expect(await rig.center.deliveredIdentifiers == [try rig.identifier.rawValue])
        #expect(try await restarted.store.healthNoticeRecords() == [try rig.record("storageUnavailable.full", .shown)])
    }

    /// A restarted agent whose account's first check reports it healthy withdraws the notice an earlier instance
    /// showed: holding lasts only until the account is reported.
    @Test
    func aRestartedAgentWithdrawsTheNoticeOnceItsAccountReportsHealthy() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        await rig.report(.storageUnavailable(.full), from: .ownership)
        await rig.noticer.pass()
        let board = HealthBoard()
        let restarted = try await rig.restartedAgent(board: board)
        await board.report(.clear, from: .custody, account: rig.account.key)

        // Act
        let pass = await restarted.noticer.pass()

        // Assert
        #expect(pass.removed == [try rig.identifier])
        #expect(await rig.center.deliveredIdentifiers.isEmpty)
    }

    /// The agent's process runtime (writing `agent.sqlite`) shows the notice of an account it cannot own whose problem
    /// is on its health board, without anything but the runtime running.
    @Test
    func theAgentsProcessRuntimeShowsTheNoticeOfAnAccountItCannotOwn() async throws {
        // Arrange
        let rig = try await NoticeRig.make()
        let holder = try await rig.unit.holdLockElsewhere(rig.account.key)
        let runtime = try ProcessRuntime(environment: rig.unit.environment, agentStatus: .writing(rig.store), logouts: rig.unit.logouts)
        let running = rig.time.activity.root("test.agent") { await runtime.run() }

        // Act
        await rig.report(.sessionEnded, from: .session)
        await rig.center.addsReached(1)
        await runtime.quit(.terminating)
        holder.release()
        await running.value

        // Assert
        let adds = await rig.center.adds
        #expect(adds.map(\.identifier) == [try rig.identifier])
        #expect(adds.first?.marker == (try rig.marker("sessionEnded")))
        #expect(try await rig.store.healthNoticeRecords() == [try rig.record("sessionEnded", .shown)])
    }
}
