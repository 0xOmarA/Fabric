import FabricAppRole
import FabricCore
import FabricNotify
import FabricRuntime
import FabricTestScratchTesting
import Synchronization
import Testing

/// Quit never waits on the background item (PN 1.2.3): the agent registrar's passes run beside the runtime, outside the
/// task group the quit waits for, so a launchd or Service Management call still unanswered when the person quits (a
/// removal launchd answers only once the agent exited, up to 20 s) is left in launchd's hands and the app ends at once.
@MainActor
@Suite(.scratchDirectory)
struct QuitRegistrationTests {
    /// A registration launchd has not answered yet when the person quits: the app's run ends without it, the call stays
    /// with launchd, and nothing else is asked of launchd after the quit.
    @Test func quitDoesNotWaitOnARegistrationInFlight() async throws {
        // Arrange
        let launchd = HeldRegistration()
        let own = RegistrationStamp(build: BuildStamp(bytes: [1, 2, 1]), path: BundlePath(stored: "/Applications/Fabric.app"))
        let open = try await OpenWindow.launch(rooms: 1, registration: .reconcile(launchd, own: own))
        await open.scene.settle { launchd.held == 1 }

        // Act
        let progress = await open.composition.quit()
        await open.scene.settle { open.composition.phase == .ended }
        let phase = open.composition.phase
        let calls = launchd.calls
        launchd.release()
        await open.close()

        // Assert
        #expect(progress == .stopping)
        #expect(phase == .ended)
        #expect(calls == ["register"])
    }
}

/// A background item whose `register()` launchd answers only when the test releases it, cancelled caller or not, as
/// launchd answers a call whoever stopped listening.
final class HeldRegistration: AgentRegistration {
    /// The calls, by name.
    private let log = Mutex<[String]>([])
    /// The calls waiting for their answer, and whether the test released them.
    private let waiting = Mutex(HeldCalls())

    /// The calls so far.
    var calls: [String] {
        log.withLock { $0 }
    }

    /// The calls waiting now.
    var held: Int {
        waiting.withLock { $0.resumers.count }
    }

    /// Answers every waiting call and every later one.
    func release() {
        let resumers = waiting.withLock { calls -> [TrackedResumer<Void, Never>] in
            calls.released = true
            defer { calls.resumers = [] }
            return calls.resumers
        }
        resumers.forEach { _ = $0.resume(returning: ()) }
    }

    /// Not registered: the registrar registers.
    func status() async -> AgentRegistrationStatus {
        .notRegistered
    }

    /// Waits for the test's release; cancelling the caller does not end the wait.
    func register() async throws(AgentRegistrationError) {
        log.withLock { $0.append("register") }
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            let now = waiting.withLock { calls -> Bool in
                guard !calls.released else {
                    return true
                }
                calls.resumers.append(resumer)
                return false
            }
            if now {
                _ = resumer.resume(returning: ())
            }
        }
    }

    /// Records the call.
    func unregister() async throws(AgentRegistrationError) {
        log.withLock { $0.append("unregister") }
    }

    /// Records the call.
    func openLoginItemsSettings() async {
        log.withLock { $0.append("openLoginItemsSettings") }
    }
}

/// The held calls of a `HeldRegistration`.
private struct HeldCalls {
    /// The waiting calls' resumers.
    var resumers: [TrackedResumer<Void, Never>] = []
    /// Whether the test released them.
    var released = false
}
