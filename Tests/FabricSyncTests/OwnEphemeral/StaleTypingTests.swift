import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// A typing notice is never shown late (audit row 9, `ConnectivityBounds.typing`): a "typing" whose newest state is five
/// seconds old before it could go out is dropped, as is one made before the owner started (a quit or a crash), and only
/// a "stopped" is still sent late, since it only clears what the server may show. The engine runs on the harness's
/// manual clocks with its network path switched by the test.
@Suite(.serialized, .scratchDirectory)
struct StaleTypingTests {
    /// The room the tests type in.
    static let room = try! RoomId("!typing:example.org")

    /// Offline for five seconds after the person typed: the notice is dropped, and nothing is sent when the path returns.
    @Test func aTypingNoticeOfflineForFiveSecondsIsDropped() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let path = TypingPath(.unsatisfied)
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing)])
        let engine = try await harness.startEngine(conditions: path, time: harness.time)

        // Act
        await harness.time.advance(by: .seconds(5))
        _ = try await engine.runUntilQuiescent()
        let left = try await harness.intents()
        path.set(.satisfied)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()

        // Assert
        #expect(left.isEmpty)
        #expect(harness.server.typing.isEmpty)
    }

    /// Offline for 4.9 seconds: the notice still goes when the path returns.
    @Test func aTypingNoticeOfflineForLessThanFiveSecondsGoes() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let path = TypingPath(.unsatisfied)
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing)])
        let engine = try await harness.startEngine(conditions: path, time: harness.time)

        // Act
        await harness.time.advance(by: .milliseconds(4_900))
        _ = try await engine.runUntilQuiescent()
        path.set(.satisfied)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()

        // Assert
        #expect(harness.server.typing == [ServedTyping(room: Self.room, typing: true, timeout: 10_000)])
    }

    /// A notice queued before the owner started is never sent, though only one second old: the app quit or crashed with
    /// it unsent, and the owner that starts next is online.
    @Test func aTypingNoticeFromBeforeARelaunchIsNeverSent() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing)])
        let relaunched = ManualTimeSource(macStart: MacClock.reference.advanced(by: .seconds(1)))

        // Act
        let engine = try await harness.startEngine(conditions: TypingPath(.satisfied), time: relaunched)
        let left = try await harness.intents()
        await engine.stop()

        // Assert
        #expect(harness.server.typing.isEmpty)
        #expect(left.isEmpty)
    }

    /// A notice queued two seconds before the owner started is never sent, though the Mac's clock was set back an hour
    /// in between, so the wall clock reads the notice as made after the start: "made before this engine started" is judged
    /// on the notice's mark on the continuous clock, never on a wall instant.
    @Test func aTypingNoticeFromBeforeARelaunchIsNeverSentWhenTheClockWasSetBack() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing)])
        let bound = TestBoundClock(time: harness.time.timeSource)
        await harness.time.advance(by: .seconds(2))
        bound.setWall(by: .seconds(-3_600))

        // Act
        let engine = try await harness.startEngine(conditions: TypingPath(.satisfied), time: harness.time, wallClock: bound.clock)
        let left = try await harness.intents()
        await engine.stop()

        // Assert
        #expect(harness.server.typing.isEmpty)
        #expect(left.isEmpty)
    }

    /// The person typed, then stopped, offline; ten seconds later the path returns: the stop is sent, the start never.
    @Test func aLateStopIsStillSent() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let path = TypingPath(.unsatisfied)
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing)])
        let engine = try await harness.startEngine(conditions: path, time: harness.time)
        await harness.time.advance(by: .seconds(1))
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .stopped)])
        _ = try await engine.runUntilQuiescent()

        // Act
        await harness.time.advance(by: .seconds(10))
        _ = try await engine.runUntilQuiescent()
        path.set(.satisfied)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()

        // Assert
        #expect(harness.server.typing == [ServedTyping(room: Self.room, typing: false, timeout: nil)])
    }

    /// The person keeps typing offline: a newer "typing" four seconds after the first renews the notice, so it is not
    /// dropped at the first one's five seconds, and goes when the path returns two seconds later.
    @Test func aRenewedNoticeIsJudgedByItsNewestState() async throws {
        // Arrange
        let harness = try await EphemeralHarness.make(room: Self.room)
        let path = TypingPath(.unsatisfied)
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing)])
        let engine = try await harness.startEngine(conditions: path, time: harness.time)
        await harness.time.advance(by: .seconds(4))
        try await harness.submitThenImport([SetTypingCommand(room: Self.room, typing: .typing)])
        _ = try await engine.runUntilQuiescent()

        // Act
        await harness.time.advance(by: .seconds(2))
        _ = try await engine.runUntilQuiescent()
        path.set(.satisfied)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()

        // Assert
        #expect(harness.server.typing == [ServedTyping(room: Self.room, typing: true, timeout: 10_000)])
    }
}

/// The engine's path as a test switches it: every engine run gets its own event stream.
private final class TypingPath: WorkConditions {
    /// The path.
    private let path: Mutex<PathStatus>
    /// The live streams.
    private let streams = TrackedFanOut<WorkConditionEvent>(buffering: .unbounded)

    /// A path starting at `initial`.
    init(_ initial: PathStatus) {
        path = Mutex(initial)
    }

    /// The path now.
    func current() -> WorkConditionSnapshot {
        WorkConditionSnapshot(path: path.withLock { $0 }, credentials: CredentialEpoch(1))
    }

    /// A stream of the changes from now on.
    func events() -> TrackedStream<WorkConditionEvent> {
        streams.subscribe()
    }

    /// Switches the path.
    func set(_ status: PathStatus) {
        path.withLock { $0 = status }
        streams.publish(.path(status))
    }
}
