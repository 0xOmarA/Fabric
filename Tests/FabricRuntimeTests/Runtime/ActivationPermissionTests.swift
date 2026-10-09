import FabricCore
import FabricNotify
import FabricRuntime
import FabricTestScratchTesting
import Testing

/// The UI role's activation (PN 1.8.1): the process runtime reads the permission for it, and the interface role asks
/// for a permission that is still `notDetermined`; nothing else in the runtime ever asked (PN-S13).
@Suite(.scratchDirectory)
struct ActivationPermissionTests {
    /// An app process whose permission was never decided asks for it when it is activated, and not before.
    @Test(.timeLimit(.minutes(1)))
    func activationOfTheUIRoleRequestsAnUndecidedPermission() async throws {
        // Arrange
        let presenter = UndecidedPresenter()
        let unit = try await RuntimeUnit.make(presenting: .given(presenter))
        let runtime = try unit.processRuntime()
        let running = Task { await runtime.run() }
        await presenter.waitForFirstRead()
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
/// each request.
private actor UndecidedPresenter: NotificationPresenter {
    /// Requests made so far.
    private(set) var requests = 0
    /// Reads made so far.
    private var reads = 0
    /// Waiters for the first read.
    private var readWaiters: [CheckedContinuation<Void, Never>] = []
    /// Waiters for a request.
    private var requestWaiters: [CheckedContinuation<Void, Never>] = []

    /// `notDetermined` until a request was made, then `authorized`.
    func authorization() async -> PresenterAuthorization {
        reads += 1
        readWaiters.forEach { $0.resume() }
        readWaiters = []
        return requests == 0 ? .notDetermined : .authorized
    }

    /// Records the request; the user allows.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        requests += 1
        requestWaiters.forEach { $0.resume() }
        requestWaiters = []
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

    /// Returns once the permission was read at least once (the process start's read).
    func waitForFirstRead() async {
        guard reads == 0 else {
            return
        }
        await withCheckedContinuation { readWaiters.append($0) }
    }

    /// Returns once a request was made.
    func waitForRequest() async {
        guard requests == 0 else {
            return
        }
        await withCheckedContinuation { requestWaiters.append($0) }
    }
}
