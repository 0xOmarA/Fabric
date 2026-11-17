import FabricAgentRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStringsBase
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PN 1.4's update notice (U-B-2): an agent that stops so launchd starts the build on disk leaves "Fabric was updated.
/// Open Fabric once to keep notifications working when it is closed." with the notification center, to show 20 s later;
/// the next agent to start withdraws it, so it shows only when no agent of the new build came back.
@Suite(.scratchDirectory)
struct UpdateNoticeTests {
    /// A delivering agent that finds an update on disk schedules the notice before it stops; an agent of the new build
    /// withdraws it as it starts (and every agent withdraws at its start, whether or not one was left).
    @Test func anAgentStoppingForAnUpdateLeavesTheNoticeAndTheNextAgentWithdrawsIt() async {
        // Arrange
        let update = BuildStamp(bytes: Array(repeating: 2, count: 16))
        let old = LifecycleRig([.read(.wanted)], disk: .read(update))
        let next = LifecycleRig([.read(.wanted)])

        // Act
        let oldExit = await old.run([.diskChanged, .terminate])
        let nextExit = await next.run([.terminate])

        // Assert
        #expect(oldExit == .updated)
        #expect(await old.notice.calls == ["withdraw", "schedule"])
        #expect(old.runtimes.events == ["started", "stopped", "ran"])
        #expect(nextExit == .terminated)
        #expect(await next.notice.calls == ["withdraw"])
    }

    /// An agent that delivers nothing (idle because another copy is registered) leaves no notice when it stops for an
    /// update: its stop leaves no notification missing.
    @Test func anIdleAgentStoppingForAnUpdateLeavesNoNotice() async {
        // Arrange
        let update = BuildStamp(bytes: Array(repeating: 2, count: 16))
        let rig = LifecycleRig([.read(.dormant(.notTheRegisteredCopy))], disk: .read(update))

        // Act
        let exit = await rig.run([.diskChanged, .terminate])

        // Assert
        #expect(exit == .updated)
        #expect(await rig.notice.calls == ["withdraw"])
    }

    /// The notice is the agent-scope health notice with its words, shown 20 s after it is added; none is added while
    /// the app runs (its window says what happens); the withdrawal removes the agent-scope identifier, shown or waiting.
    @Test func theNoticeShowsTwentySecondsLaterWithItsWordsUnlessTheAppRuns() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "update-notice"))
        let center = NoticeCenter()
        let notice = PresenterUpdateNotice(presenter: center, renderer: NotificationTextRenderer(resolver: .main), paths: paths)

        // Act
        await notice.schedule()
        let added = await center.added
        let app = await RoleLock.acquireApp(paths, retryFor: .zero, time: ManualTimeSource().timeSource)
        await notice.schedule()
        let addedWhileTheAppRuns = await center.added
        await notice.withdraw()
        let removed = await center.removed
        if case .acquired(let lock) = app {
            lock.release()
        }

        // Assert
        #expect(added.map(\.identifier.rawValue) == ["fab1.h.agent"])
        #expect(added.first?.timing == .after(.seconds(20)))
        #expect(added.first?.content.body == "Fabric was updated. Open Fabric once to keep notifications working when it is closed.")
        #expect(added.first?.marker == .healthNotice(HealthNoticeTag(scope: .agent, problem: try HealthProblemCode("agentOutdated"))))
        #expect(addedWhileTheAppRuns.count == 1)
        #expect(removed == [["fab1.h.agent"]])
    }
}

/// A notification center that records the requests added and the identifiers removed.
actor NoticeCenter: NotificationPresenter {
    /// The requests added, in order.
    private(set) var added: [PresenterRequest] = []
    /// The identifiers of each removal, in order.
    private(set) var removed: [[String]] = []

    /// Posting is allowed.
    func authorization() async -> PresenterAuthorization {
        .authorized
    }

    /// Never asked here.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        .granted
    }

    /// Nothing is listed.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        []
    }

    /// Records the request.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        added.append(request)
    }

    /// Records the identifiers.
    func remove(_ identifiers: [NotificationIdentifier]) async {
        removed.append(identifiers.map(\.rawValue))
    }
}
