import FabricAPI
import FabricAppRole
import FabricCore
import FabricNet
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// What the app role's scene does when it rests (ES 1.13.5, CR-W13-91): a homeserver scene fails a wait whose condition
/// does not hold at rest, at once; a counting scene on its own clock moves the clock to its next deadline at rest; and
/// the counting wire holds a repeated unscripted request until the scene rests or its clock moves, so a component that
/// retries at once never keeps the scene from resting.
@MainActor
@Suite(.scratchDirectory)
struct AppSceneRestTests {
    /// A launched homeserver scene whose condition never holds comes to rest with its requests parked at the server and
    /// fails the wait there, with one issue and without moving its clock.
    @Test func homeserverSceneFailsAWaitAtRestWhenItsConditionNeverHolds() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()

        // Act
        await withKnownIssue {
            await scene.settle { false }
        }
        let offset = scene.time.continuous.now.offset
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(offset == .zero)
        #expect(end == .quit)
    }

    /// A launched counting scene on its own clock, waiting for its clock to move, rests and passes the clock's next
    /// deadline: the wait ends with no issue and the clock stands at a deadline a sleeper had.
    @Test func countingSceneOnItsOwnClockPassesItsNextDeadlineAtRest() async throws {
        // Arrange
        let scene = try AppScene()
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()

        // Act
        await scene.settle { scene.time.continuous.now.offset > .zero || scene.time.suspending.now.offset > .zero }
        let moved = scene.time.continuous.now.offset
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(moved > .zero)
        #expect(end == .quit)
    }

    /// The counting wire fails the first unscripted request to a path at once and holds a second one to the same path at
    /// the same clock reading, until the scene fails the held ones as it rests.
    @Test func repeatedUnscriptedRequestIsHeldUntilTheSceneFailsItAtRest() async throws {
        // Arrange
        let wake = WakeSignal()
        let transport = CountingTransport(wake: wake) { .zero }
        let first = RecordedExchange(wake: wake)
        let second = RecordedExchange(wake: wake)

        // Act
        _ = transport.start(Self.request("/_matrix/client/v3/room_keys/version"), observer: first)
        await first.untilFinished()
        _ = transport.start(Self.request("/_matrix/client/v3/room_keys/version"), observer: second)
        let heldBeforeRest = transport.parkedCount
        let finishedBeforeRest = second.completions.count
        let failedAtRest = transport.failParked()

        // Assert
        #expect(first.completions == ["notConnected"])
        #expect(heldBeforeRest == 1)
        #expect(finishedBeforeRest == 0)
        #expect(failedAtRest == 1)
        #expect(second.completions == ["notConnected"])
        #expect(transport.parkedCount == 0)
    }

    /// A held request fails as soon as a request starts after the scene's clock moved, with no rest in between.
    @Test func heldRequestFailsOnceTheClockHasMoved() async throws {
        // Arrange
        let wake = WakeSignal()
        let reading = Mutex(Duration.zero)
        let transport = CountingTransport(wake: wake) { reading.withLock { $0 } }
        let first = RecordedExchange(wake: wake)
        let held = RecordedExchange(wake: wake)
        let later = RecordedExchange(wake: wake)
        _ = transport.start(Self.request("/_matrix/client/v3/sync"), observer: first)
        await first.untilFinished()
        _ = transport.start(Self.request("/_matrix/client/v3/sync"), observer: held)
        let heldBeforeTheMove = transport.parkedCount

        // Act
        reading.withLock { $0 = .seconds(2) }
        _ = transport.start(Self.request("/_matrix/client/v3/keys/query"), observer: later)
        await held.untilFinished()
        await later.untilFinished()

        // Assert
        #expect(heldBeforeTheMove == 1)
        #expect(held.completions == ["notConnected"])
        #expect(later.completions == ["notConnected"])
        #expect(transport.parkedCount == 0)
    }

    /// An unscripted `GET` to `path` of the scene's homeserver.
    static func request(_ path: String) -> TransportRequest {
        TransportRequest(
            method: .get, url: URL(string: "https://fabric.test\(path)") ?? URL(filePath: "/"), headers: [], authorization: .none, body: .none,
            session: .api, backstop: .none, destination: .memory)
    }
}

/// One exchange's observer that records how it finished and wakes the test.
final class RecordedExchange: TransportObserver {
    /// How the exchange finished, in order (it finishes once).
    private let finished = Mutex<[String]>([])
    /// Woken when it finishes.
    private let wake: WakeSignal

    /// An exchange not finished yet, waking `wake` when it finishes.
    init(wake: WakeSignal) {
        self.wake = wake
    }

    /// How the exchange finished so far.
    var completions: [String] {
        finished.withLock { $0 }
    }

    /// Nothing to record.
    func transportReceivedHead() {}

    /// Nothing to record.
    func transportReceived(byteCount: Int) {}

    /// Nothing to record.
    func transportSent(totalBytes: Int64) {}

    /// Records the completion: a failure as not connected, anything else by its kind.
    func transportFinished(_ completion: TransportCompletion) {
        let name: String =
            switch completion {
            case .failed(.notConnectedToInternet, _): "notConnected"
            case .failed: "failed"
            case .cancelled: "cancelled"
            case .response: "response"
            }
        finished.withLock { $0.append(name) }
        wake.notify()
    }

    /// Returns once the exchange finished, or when the calling task is cancelled.
    func untilFinished() async {
        while !Task.isCancelled {
            let generation = wake.generation
            if !completions.isEmpty {
                return
            }
            await wake.wait(since: generation)
        }
    }
}
