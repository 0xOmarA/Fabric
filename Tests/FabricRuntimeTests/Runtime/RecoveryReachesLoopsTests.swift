import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// A recovery reaches the background part's sync loop through the runtime's own path for system events (L-1, L-5):
/// `ProcessRuntime` hears the event from its `SystemEvents`, records it in the process's conditions, and the owner's
/// follower asks the sync engine to retry (`SyncStopSwitch.retrySoon()`). Over `RuntimeUnit` in the agent role, with a
/// homeserver that refuses every connection at once, so the engine's pauses after connection failures are exactly the
/// policy's on the manual clock.
@Suite(.scratchDirectory)
struct RecoveryReachesLoopsTests {
    /// Refused at 0 s (three times: two at once, then a 2 s pause), at 2 s and at 6 s, the engine waits 8 s. A wake
    /// arriving as a system event (or the person bringing Fabric forward) sends `/sync` at once, with the clock where it was, and the streak starts again: two
    /// more at once, the third waiting. A change of the network's interface at the same moment, within a minute of the
    /// wake, sends nothing.
    @Test(arguments: [RecoveryEvent.wake, .pathReturned, .interfaceChanged, .personActed])
    func aRecoveryEndsTheSyncPauseOfTheBackgroundPart(_ recovery: RecoveryEvent) async throws {
        // Arrange
        let time = ManualTimeSource()
        let refusing = RefusingHomeserver()
        let events = ScriptedSystemEvents()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource, sender: refusing, syncJitter: .none, systemEvents: events)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        events.send(.path(.satisfied(PrimaryInterface(name: "en0"))))
        await recorder.waitForOwning()
        await time.settle()
        if case .pathReturned = recovery {
            events.send(.path(.unsatisfied))
            await time.settle()
        }
        await time.advance(by: .seconds(2))
        await time.settle()
        await time.advance(by: .seconds(4))
        await time.settle()
        let inTheEightSecondPause = refusing.syncRequests
        let clockBefore = time.continuous.now.offset

        // Act
        if let event = recovery.event {
            events.send(event)
        } else {
            await runtime.activated()
        }
        await time.settle()
        let afterTheRecovery = refusing.syncRequests
        events.send(.path(.satisfied(PrimaryInterface(name: "utun9"))))
        await time.settle()
        let afterASecondChange = refusing.syncRequests
        let clockAfter = time.continuous.now.offset
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(inTheEightSecondPause == 5)
        #expect(afterTheRecovery == 8)
        #expect(afterASecondChange == 8)
        #expect(clockAfter == clockBefore)
    }
}

/// The recoveries a test sends.
enum RecoveryEvent: Sendable, CustomStringConvertible {
    /// The Mac woke.
    case wake
    /// The path returned after it was lost.
    case pathReturned
    /// The satisfied path moved to another interface (a VPN connected).
    case interfaceChanged
    /// The person brought Fabric forward (`ProcessRuntime.activated()`, the app's `applicationDidBecomeActive`).
    case personActed

    /// The system event, none for the person's act.
    var event: SystemEvent? {
        switch self {
        case .wake: .didWake
        case .pathReturned: .path(.satisfied(PrimaryInterface(name: "en0")))
        case .interfaceChanged: .path(.satisfied(PrimaryInterface(name: "utun3")))
        case .personActed: nil
        }
    }

    var description: String {
        switch self {
        case .wake: "wake"
        case .pathReturned: "pathReturned"
        case .interfaceChanged: "interfaceChanged"
        case .personActed: "personActed"
        }
    }
}

/// System events the test sends, in order, to the one runtime that listens.
final class ScriptedSystemEvents: SystemEvents {
    /// The stream.
    private let stream: TrackedStream<SystemEvent>
    /// Its continuation.
    private let continuation: TrackedStream<SystemEvent>.Continuation

    /// No event yet.
    init() {
        let pair = TrackedStream<SystemEvent>.makeStream()
        stream = pair.stream
        continuation = pair.continuation
    }

    /// The events.
    func events() -> TrackedStream<SystemEvent> {
        stream
    }

    /// Sends `event`.
    func send(_ event: SystemEvent) {
        continuation.yield(event)
    }
}

/// A homeserver whose every connection is refused at once; it counts the `/sync` requests.
final class RefusingHomeserver: RequestSender {
    /// `/sync` requests so far.
    private let syncs = Mutex(0)

    /// Nothing refused yet.
    init() {}

    /// `/sync` requests so far.
    var syncRequests: Int {
        syncs.withLock { $0 }
    }

    /// Refuses the connection.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if endpoint is Sync {
            syncs.withLock { $0 += 1 }
        }
        throw .connectivity(.refused)
    }

    /// Refuses the connection.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if endpoint is Sync {
            syncs.withLock { $0 += 1 }
        }
        throw .connectivity(.refused)
    }
}
