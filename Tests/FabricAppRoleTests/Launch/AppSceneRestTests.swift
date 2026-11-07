import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// What the app role's scene does when it rests (ES 1.13.5, CR-W13-91): a scene, whatever its wire, lets the timers due
/// within its rest patience run and fails a wait whose condition still does not hold at rest, at once; it rests only
/// with every exchange its process has on the wire held by its wire (CR-W13-168); and the held wire holds every request
/// until a script answers it or the test fails it, and answers a held request when its answer is scripted later.
@MainActor
@Suite(.scratchDirectory)
struct AppSceneRestTests {
    /// A launched homeserver scene whose condition never holds comes to rest with its requests parked at the server and
    /// fails the wait there, with the rest's issue, its clock moved by no more than the rest patience.
    @Test func homeserverSceneFailsAWaitAtRestWhenItsConditionNeverHolds() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()

        // Act
        let settled = await scene.settleEnding { false }
        let failure = scene.failure(of: settled)
        let offset = scene.time.continuous.now.offset
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(settled == .resting)
        #expect(failure?.hasPrefix("the scene came to rest before the condition held") == true)
        #expect(offset <= scene.patience)
        #expect(end == .quit)
    }

    /// A launched scene on the held wire whose condition never holds comes to rest with its requests held and fails the
    /// wait there, its requests still held and its clock moved by no more than the rest patience.
    @Test func heldWireSceneFailsAWaitAtRestWithItsRequestsHeld() async throws {
        // Arrange
        let scene = try AppScene()
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")

        // Act
        let settled = await scene.settleEnding { false }
        let held = scene.transport.heldKeys
        let continuous = scene.time.continuous.now.offset
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(settled == .resting)
        #expect(held.contains("\(HTTPMethod.get) /_matrix/client/v3/sync"))
        #expect(continuous <= scene.patience)
        #expect(end == .quit)
    }

    /// A timer due within the rest patience runs at rest: a wait for the end of a 100 ms sleep on the scene's clock ends
    /// with the clock exactly 100 ms on and no issue.
    @Test func timerDueWithinTheRestPatienceRunsAtRest() async throws {
        // Arrange
        let scene = try AppScene()
        let clock = scene.time.timeSource.continuous
        let ended = SceneOutcome<Bool>()
        let sleeping: @MainActor () async -> Void = {
            ended.value = (try? await clock.sleep(for: .milliseconds(100))) != nil
        }
        _ = scene.time.activity.root("test.shortTimer", operation: sleeping)

        // Act
        await scene.settle { ended.value != nil }

        // Assert
        #expect(ended.value == true)
        #expect(scene.time.continuous.now.offset == .milliseconds(100))
    }

    /// A timer due beyond the rest patience is the test's to advance: a wait for the end of a 2 s sleep fails at rest with
    /// the clock where it was, and the sleep ends once the test moves the clock.
    @Test func timerDueBeyondTheRestPatienceFailsTheWaitAtRest() async throws {
        // Arrange
        let scene = try AppScene()
        let clock = scene.time.timeSource.continuous
        let ended = SceneOutcome<Bool>()
        let sleeping: @MainActor () async -> Void = {
            ended.value = (try? await clock.sleep(for: .seconds(2))) != nil
        }
        _ = scene.time.activity.root("test.longTimer", operation: sleeping)

        // Act
        let settled = await scene.settleEnding { ended.value != nil }
        let offsetAtRest = scene.time.continuous.now.offset
        await scene.time.advance(by: .seconds(2))

        // Assert
        #expect(settled == .resting)
        #expect(offsetAtRest == .zero)
        #expect(ended.value == true)
    }

    /// An unscripted request is held, never failed by the wire itself; an answer scripted later for its path answers it.
    @Test func unscriptedRequestIsHeldUntilAnAnswerIsScriptedForItsPath() async throws {
        // Arrange
        let wake = WakeSignal()
        let transport = HeldTransport(wake: wake, waiter: SceneWaiter())
        let exchange = RecordedExchange(wake: wake)
        _ = transport.start(Self.request("/_matrix/client/v3/room_keys/version"), observer: exchange)
        let heldBefore = transport.heldCount
        let finishedBefore = exchange.completions

        // Act
        transport.answer(.get, "/_matrix/client/v3/room_keys/version", status: 404, body: #"{"errcode":"M_NOT_FOUND"}"#)
        await exchange.untilFinished()

        // Assert
        #expect(heldBefore == 1)
        #expect(finishedBefore.isEmpty)
        #expect(exchange.completions == ["response"])
        #expect(transport.heldCount == 0)
    }

    /// The test takes the network away by failing what the wire holds: each held request fails as not connected, and
    /// a request cancelled before ends cancelled and is not failed again.
    @Test func failingTheHeldRequestsFailsEachAsNotConnectedAndSkipsACancelledOne() async throws {
        // Arrange
        let wake = WakeSignal()
        let transport = HeldTransport(wake: wake, waiter: SceneWaiter())
        let failed = RecordedExchange(wake: wake)
        let cancelled = RecordedExchange(wake: wake)
        _ = transport.start(Self.request("/_matrix/client/v3/keys/query"), observer: failed)
        let handle = transport.start(Self.request("/_matrix/client/v3/pushrules/"), observer: cancelled)
        handle.cancel()

        // Act
        let count = transport.failHeld()

        // Assert
        #expect(count == 1)
        #expect(failed.completions == ["notConnected"])
        #expect(cancelled.completions == ["cancelled"])
        #expect(transport.heldCount == 0)
    }

    /// A standing `/sync` answer with data is the batch that leads to its `next_batch`: a poll from an earlier position
    /// gets it, a poll from that position is held, as a server holds a long poll with nothing new, and a later answer
    /// with newer data answers the held poll. A wire that served the same batch again would keep sync applying it in a
    /// loop that never parks, so the scene would not rest.
    @Test func standingSyncAnswerWithDataIsHeldForAPollFromItsOwnPosition() async throws {
        // Arrange
        let wake = WakeSignal()
        let transport = HeldTransport(wake: wake, waiter: SceneWaiter())
        let earlier = RecordedExchange(wake: wake)
        let fromItsOwn = RecordedExchange(wake: wake)
        transport.answer(.get, Self.syncPath, status: 200, body: Self.batch(next: "s2"))
        _ = transport.start(Self.request("\(Self.syncPath)?since=s1"), observer: earlier)
        await earlier.untilFinished()

        // Act
        _ = transport.start(Self.request("\(Self.syncPath)?since=s2"), observer: fromItsOwn)
        let heldFromItsOwn = transport.heldCount
        let finishedFromItsOwn = fromItsOwn.completions
        transport.answer(.get, Self.syncPath, status: 200, body: Self.batch(next: "s3"))
        await fromItsOwn.untilFinished()

        // Assert
        #expect(earlier.completions == ["response"])
        #expect(heldFromItsOwn == 1)
        #expect(finishedFromItsOwn.isEmpty)
        #expect(fromItsOwn.completions == ["response"])
        #expect(transport.heldCount == 0)
    }

    /// A standing `/sync` answer that carries only the position the poll came from is a poll with nothing new, which
    /// sync's non-advancing guard spaces on the clock: the wire answers it, holding nothing (a poll it held would end
    /// failed as not connected when the test takes the network away).
    @Test func standingEmptySyncAnswerIsServedToAPollFromItsOwnPosition() async throws {
        // Arrange
        let wake = WakeSignal()
        let transport = HeldTransport(wake: wake, waiter: SceneWaiter())
        let poll = RecordedExchange(wake: wake)
        transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"s1"}"#)

        // Act
        _ = transport.start(Self.request("\(Self.syncPath)?since=s1"), observer: poll)
        let failedAsHeld = transport.failHeld()
        await poll.untilFinished()

        // Assert
        #expect(failedAsHeld == 0)
        #expect(poll.completions == ["response"])
    }

    /// A launched scene on the held wire rests with every exchange its process has on the wire held by the wire, and
    /// only then (CR-W13-168): the rest's reading counts the held requests on both sides.
    @Test func heldWireSceneRestsWithEveryExchangeOnTheWireHeldByTheWire() async throws {
        // Arrange
        let scene = try AppScene()
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()

        // Act
        let settled = await scene.rest()
        let exchanges = scene.exchanges
        let held = scene.transport.heldCount
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(settled == .resting)
        #expect(exchanges == SceneExchanges(onTheWire: held, heldByWire: held))
        #expect(held > 0)
        #expect(end == .quit)
    }

    /// A launched homeserver scene rests with every exchange its process has on the wire parked at the server, and only
    /// then (CR-W13-168): the wire counts what the server received until the server answers it back, so the server-fact
    /// reads it answers at once count on neither side.
    @Test func homeserverSceneRestsWithEveryExchangeOnTheWireParkedAtTheServer() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let absent = ServerOutcome.response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "not served here"))
        scene.server.answerAlways(RequestPattern(.get, "/_matrix/client/v3/capabilities"), with: absent)
        scene.server.answerAlways(RequestPattern(.get, "/_matrix/client/v1/media/config"), with: absent)
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()

        // Act
        let settled = await scene.rest()
        let exchanges = scene.exchanges
        let parked = scene.server.parked.count
        let answered = scene.server.exchanges.count - parked
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(settled == .resting)
        #expect(exchanges == SceneExchanges(onTheWire: parked, heldByWire: parked))
        #expect(parked > 0)
        #expect(answered > 0)
        #expect(end == .quit)
    }

    /// A request the process started that a gate no activity tracks holds back from the wire makes the scene's rest fail
    /// with one exchange more on the wire than the wire holds, without moving the clock (CR-W13-168); once the gate lets
    /// it through, the scene rests.
    @Test func aRequestHeldBetweenTheProcessAndItsWireFailsTheScenesRest() async throws {
        // Arrange
        let gate = SceneHandOffGate(holding: Self.syncPath)
        let scene = try AppScene(handOff: { gate.transport(over: $0) })
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let beforeTheRest = scene.time.continuous.now.offset

        // Act
        let settled = await scene.rest()
        let heldByWire = scene.transport.heldCount
        let heldAtTheGate = gate.heldCount
        let atTheFailure = scene.time.continuous.now.offset
        let released = gate.open()
        let after = await scene.rest()
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(settled == .exchangesUnmatched(SceneExchanges(onTheWire: heldByWire + 1, heldByWire: heldByWire)))
        #expect(heldAtTheGate == 1)
        #expect(atTheFailure == beforeTheRest)
        #expect(released == 1)
        #expect(after == .resting)
        #expect(end == .quit)
    }

    /// The client API's `/sync` path.
    static let syncPath = "/_matrix/client/v3/sync"

    /// A `/sync` answer leading to `next` with one joined room's message.
    static func batch(next: String) -> String {
        #"{"next_batch":"\#(next)","rooms":{"join":{"!room:fabric.test":{"timeline":{"events":[{"event_id":"$\#(next):fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000000000,"content":{"msgtype":"m.text","body":"hi"}}]}}}}}"#
    }

    /// A `GET` of the scene's homeserver to `path` (with its query, if any), with no credential.
    static func request(_ path: String) -> TransportRequest {
        TransportRequest(
            method: .get, url: URL(string: "https://fabric.test\(path)") ?? URL(filePath: "/"), headers: [], authorization: .none, body: .none,
            session: .api, backstop: .none, destination: .memory)
    }
}

/// A gate between a scene's process and its wire that no activity tracks: it holds every request for one path until
/// `open()`, which hands them on from the calling task, standing for a hand-off FabricNet's activity does not count (a
/// callback, a detached task). Requests for other paths, and every request once it is open, go straight on. This
/// target does not link FabricTestDoubles, so it keeps its own copy of `HandOffGate`.
private final class SceneHandOffGate: Sendable {
    /// The path it holds while closed.
    private let path: String
    /// Whether it is closed, and what it holds.
    private let state = Mutex(SceneGateState())

    /// A closed gate holding the requests for `path`.
    init(holding path: String) {
        self.path = path
    }

    /// The process's transport through the gate, over `wire`.
    func transport(over wire: any HTTPTransport) -> any HTTPTransport {
        SceneGatedTransport(gate: self, wire: wire)
    }

    /// The requests held now.
    var heldCount: Int {
        state.withLock { $0.held.count }
    }

    /// Opens the gate and hands every held request on to its wire from the calling task; how many.
    func open() -> Int {
        let held = state.withLock { state -> [SceneGatedRequest] in
            state.phase = .open
            defer { state.held = [] }
            return state.held
        }
        for request in held {
            request.handle.started(request.wire.start(request.request, observer: request.observer))
        }
        return held.count
    }

    /// Hands `request` to `wire` now, or holds it while the gate is closed and it is for the gate's path.
    fileprivate func start(_ request: TransportRequest, observer: any TransportObserver, wire: any HTTPTransport) -> any TransportHandle {
        let handle = SceneGatedHandle()
        let holding = state.withLock { state -> Bool in
            guard case .closed = state.phase, request.url.path(percentEncoded: false) == path else {
                return false
            }
            state.held.append(SceneGatedRequest(request: request, observer: observer, wire: wire, handle: handle))
            return true
        }
        if !holding {
            handle.started(wire.start(request, observer: observer))
        }
        return handle
    }
}

/// Whether a `SceneHandOffGate` holds requests.
private enum SceneGatePhase {
    /// It holds the requests for its path.
    case closed
    /// Everything goes straight on.
    case open
}

/// What a `SceneHandOffGate` holds.
private struct SceneGateState {
    /// Closed until opened.
    var phase = SceneGatePhase.closed
    /// The requests held, oldest first.
    var held: [SceneGatedRequest] = []
}

/// A request a gate holds, with the wire it goes on to.
private struct SceneGatedRequest: Sendable {
    /// The request.
    let request: TransportRequest
    /// FabricNet's exchange.
    let observer: any TransportObserver
    /// The scene's wire.
    let wire: any HTTPTransport
    /// The handle FabricNet holds.
    let handle: SceneGatedHandle
}

/// The process's transport through a `SceneHandOffGate`.
private struct SceneGatedTransport: HTTPTransport {
    /// The gate.
    let gate: SceneHandOffGate
    /// The scene's wire.
    let wire: any HTTPTransport

    /// Hands `request` to the gate.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        gate.start(request, observer: observer, wire: wire)
    }

    /// Nothing is pooled.
    func flushConnections() async {}
}

/// The handle of a gated request: cancels the wire's handle once the request went on, or as it goes on.
private final class SceneGatedHandle: TransportHandle {
    /// The wire's handle, once the request went on, and whether FabricNet cancelled first.
    private let state = Mutex(SceneGatedHandleState())

    /// A handle of a request not yet sent on.
    init() {}

    /// The request went on with `handle`; a cancellation that came first cancels it now.
    func started(_ handle: any TransportHandle) {
        let cancelled = state.withLock { state -> Bool in
            state.inner = handle
            return state.cancelled
        }
        if cancelled {
            handle.cancel()
        }
    }

    /// Cancels the request on the wire, or once it goes on.
    func cancel() {
        let inner = state.withLock { state -> (any TransportHandle)? in
            state.cancelled = true
            return state.inner
        }
        inner?.cancel()
    }
}

/// A gated handle's state.
private struct SceneGatedHandleState {
    /// The wire's handle, once the request went on.
    var inner: (any TransportHandle)?
    /// Whether FabricNet cancelled.
    var cancelled = false
}

/// One exchange's observer that records how it finished, and the status and body text of an answer, and wakes the test.
final class RecordedExchange: TransportObserver {
    /// How the exchange finished, in order (it finishes once).
    private let finished = Mutex<[String]>([])
    /// The answers it finished with, each its status and body text.
    private let answered = Mutex<[String]>([])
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

    /// The answers the exchange finished with so far, each as its status, a space and its body text.
    var answers: [String] {
        answered.withLock { $0 }
    }

    /// Nothing to record.
    func transportReceivedHead() {}

    /// Nothing to record.
    func transportReceived(byteCount: Int) {}

    /// Nothing to record.
    func transportSent(totalBytes: Int64) {}

    /// Records the completion: a failure as not connected, anything else by its kind, and an answer's status and body.
    func transportFinished(_ completion: TransportCompletion) {
        let name: String =
            switch completion {
            case .failed(.notConnectedToInternet, _): "notConnected"
            case .failed: "failed"
            case .cancelled: "cancelled"
            case .response: "response"
            }
        if case .response(let response) = completion {
            let text: String =
                switch response.body {
                case .memory(let bytes): String(decoding: bytes, as: UTF8.self)
                case .source: "a body read by range"
                }
            answered.withLock { $0.append("\(response.status) \(text)") }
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
