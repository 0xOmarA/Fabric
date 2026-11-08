import FabricCore
import FabricNotify
import FabricRuntime
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The UI role's activation (PN 1.8.1): the process runtime reads the permission for it, and the interface role asks
/// for a permission that is still `notDetermined`; nothing else in the runtime ever asked (PN-S13).
@Suite(.scratchDirectory)
struct ActivationPermissionTests {
    /// An app process whose permission was never decided asks for it when it is activated, and not before: once the
    /// launch's read is made and every task settled (a request the launch marked due would have been made by then),
    /// nothing was asked.
    @Test
    func activationOfTheUIRoleRequestsAnUndecidedPermission() async throws {
        // Arrange
        let presenter = UndecidedPresenter()
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(presenting: .given(presenter), time: time.timeSource)
        let runtime = try unit.processRuntime()
        let running = time.activity.root("test.runtime") { await runtime.run() }
        await presenter.waitForFirstRead()
        await time.settle()
        let requestsBeforeActivation = await presenter.requests

        // Act
        await runtime.activated()
        await presenter.waitForRequest()
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(requestsBeforeActivation == 0)
        #expect(await presenter.requests == 1)
    }
}

/// A presenter whose permission is `notDetermined` until asked, and that tells waiters about its first read and about
/// each request. Its waits end when the waiting task is cancelled; a runtime that never reads or never asks leaves the
/// test waiting, which the runner's no-progress watchdog reports with this wait.
private actor UndecidedPresenter: NotificationPresenter {
    /// Requests made so far.
    private(set) var requests = 0
    /// Reads made so far.
    private var reads = 0
    /// Woken by every read and every request.
    private let changed = WakeSignal()

    /// `notDetermined` until a request was made, then `authorized`.
    func authorization() async -> PresenterAuthorization {
        reads += 1
        changed.notify()
        return requests == 0 ? .notDetermined : .authorized
    }

    /// Records the request; the user allows.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        requests += 1
        changed.notify()
        return .granted
    }

    /// Nothing delivered.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        []
    }

    /// Accepts the add.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {}

    /// Nothing to remove.
    func remove(_ identifiers: [NotificationIdentifier]) async {}

    /// Returns once the permission was read at least once (the process start's read), or the task is cancelled.
    func waitForFirstRead() async {
        while reads == 0, !Task.isCancelled {
            let generation = changed.generation
            await changed.wait(since: generation)
        }
    }

    /// Returns once a request was made, or the task is cancelled.
    func waitForRequest() async {
        while requests == 0, !Task.isCancelled {
            let generation = changed.generation
            await changed.wait(since: generation)
        }
    }
}
