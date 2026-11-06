import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The launch's activation (PN 1.8.1, PN-S13): AppKit activates the app before the composition opened the process, and
/// that activation still asks for a notification permission nobody decided yet, once the runtime runs and never before
/// the first frame.
///
/// The scene runs on its manual clock with the in-process homeserver, so its rest is exact: a launch that never requests
/// fails at rest at once. The presenter records the launch milestones already recorded at each request, so the order is
/// the one the launch made, whatever the test read afterwards.
@MainActor
@Suite(.scratchDirectory)
struct LaunchActivationTests {
    /// The app becomes active while it is still launching (no process, no runtime yet); once the runtime started, the
    /// activation reads the undecided permission and requests it, exactly once, and nothing asked before the first frame.
    @Test func activationDuringTheLaunchRequestsTheUndecidedPermissionOnceTheRuntimeRuns() async throws {
        // Arrange
        let presenter = UndecidedPresenter()
        let scene = try AppScene(presenter: presenter, wire: .homeserver)
        presenter.follow(scene.milestones)
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!active:fabric.test"), name: "Active")], in: account.key)
        let composition = scene.composition()

        // Act
        await composition.activated()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { presenter.requests.count >= 1 }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(presenter.requests.count == 1)
        #expect(presenter.requests.first?.contains("firstFrame") == true)
        #expect(presenter.requests.first?.contains("runtimeStarted") == true)
        #expect(end == .quit)
    }
}

/// A presenter whose permission is `notDetermined` until a request was made; each request records the kinds of the
/// launch milestones recorded before it. Its record is behind a lock, so the test reads it without awaiting the actor.
private actor UndecidedPresenter: NotificationPresenter {
    /// The milestone kinds recorded before each request, in request order, and the launch's milestones.
    private nonisolated let state = Mutex(UndecidedPresenterState())

    /// No request yet, following no launch.
    init() {}

    /// Follows `milestones`, the launch whose milestones each request records.
    nonisolated func follow(_ milestones: RecordedMilestones) {
        state.withLock { $0.milestones = milestones }
    }

    /// The milestone kinds recorded before each request so far.
    nonisolated var requests: [Set<String>] {
        state.withLock { $0.requests }
    }

    /// `notDetermined` until a request was made, then `authorized`.
    func authorization() async -> PresenterAuthorization {
        state.withLock { $0.requests.isEmpty } ? .notDetermined : .authorized
    }

    /// Records the request with the milestones before it; the user allows.
    func requestAuthorization() async -> AuthorizationRequestOutcome {
        state.withLock { state in
            state.requests.append(Set(state.milestones?.milestones.map(\.kind) ?? []))
        }
        return .granted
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

/// What an `UndecidedPresenter` saw.
private struct UndecidedPresenterState: Sendable {
    /// The milestone kinds recorded before each request.
    var requests: [Set<String>] = []
    /// The launch it follows.
    var milestones: RecordedMilestones?
}
