import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The launch's activation (PN 1.8.1, PN-S13): AppKit activates the app before the composition opened the process, and
/// that activation still asks for a notification permission nobody decided yet, once the runtime runs and never before
/// the first frame.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct LaunchActivationTests {
    /// The app becomes active while it is still launching (no process, no runtime yet); once the runtime started, the
    /// activation reads the undecided permission and requests it, exactly once, and nothing asked before the first frame.
    @Test func activationDuringTheLaunchRequestsTheUndecidedPermissionOnceTheRuntimeRuns() async throws {
        // Arrange
        let presenter = UndecidedPresenter()
        let scene = try AppScene(presenter: presenter)
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!active:fabric.test"), name: "Active")], in: account.key)
        let composition = scene.composition()

        // Act
        await composition.activated()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let requestsAtFirstFrame = await presenter.requests
        await scene.milestones.waitFor("runtimeStarted")
        await presenter.waitForRequest()
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(requestsAtFirstFrame == 0)
        #expect(await presenter.requests == 1)
        #expect(end == .quit)
    }
}

/// A presenter whose permission is `notDetermined` until a request was made, telling waiters about each request.
///
/// A wait ends at the first request or when the waiting task is cancelled (the suite's time limit), so a launch that
/// never requests fails the test instead of hanging the suite.
private actor UndecidedPresenter: NotificationPresenter {
    /// Requests made so far.
    private(set) var requests = 0
    /// Waiters for a request, by number.
    private var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    /// The number of the last waiter.
    private var lastWaiter = 0

    /// `notDetermined` until a request was made, then `authorized`.
    func authorization() async -> PresenterAuthorization {
        requests == 0 ? .notDetermined : .authorized
    }

    /// Records the request; the user allows.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        requests += 1
        waiters.values.forEach { $0.resume() }
        waiters = [:]
        return .granted
    }

    /// Returns once a request was made, or once the calling task is cancelled.
    func waitForRequest() async {
        guard requests == 0 else {
            return
        }
        lastWaiter += 1
        let number = lastWaiter
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                waiters[number] = continuation
            }
        } onCancel: {
            Task { await self.cancelWaiter(number) }
        }
    }

    /// Ends the wait of waiter `number`, whose task was cancelled, if no request ended it first.
    private func cancelWaiter(_ number: Int) {
        waiters.removeValue(forKey: number)?.resume()
    }

    /// Nothing delivered.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] {
        []
    }

    /// Nothing is shown.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {}

    /// Nothing to remove.
    func remove(_ identifiers: [NotificationIdentifier]) async {}
}
