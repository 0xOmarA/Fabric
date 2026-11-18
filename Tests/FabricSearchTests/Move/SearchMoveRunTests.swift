import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Synchronization
import Testing

/// The move as the owner runs it: at the pace the conditions set, the open conversation first, to its end; a damaged
/// page ends the run for a new file; a cancelled run leaves the file where a later run continues.
@Suite(.scratchDirectory)
struct SearchMoveRunTests {
    /// A run held by a search, then paced by typing and the battery, steps only when the pace allows, waits exactly the
    /// pace's durations on the world's clock, and moves every event of the account by its end.
    @Test func aRunStepsOnlyAtThePacesMomentsAndMovesEverything() async throws {
        // Arrange
        let store = try await Self.storeOfTwoConversations()
        let writer = RecordingMoveWriter()
        let world = ScriptedMoveWorld(script: [
            SearchMoveConditions(power: .mains, sinceInput: nil, searching: true),
            SearchMoveConditions(power: .mains, sinceInput: .milliseconds(500), searching: false),
            SearchMoveConditions(power: .battery, sinceInput: .seconds(10), searching: false),
        ])
        let run = SearchMoveRun(move: SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice), world: world)

        // Act
        let end = try await run.run()
        await store.close()

        // Assert
        #expect(end == .finished)
        #expect(world.waitsForChange == 1)
        #expect(world.sleeps.first == .milliseconds(1_500))
        #expect(world.sleeps.dropFirst().allSatisfy { $0 == .seconds(1) })
        #expect(world.sleeps.count == world.stepsAllowed)
        #expect(writer.batches.flatMap(\.events).count == 400)
    }

    /// The conversation the person has open is walked before any other.
    @Test func theOpenConversationIsWalkedFirst() async throws {
        // Arrange
        let store = try await Self.storeOfTwoConversations()
        let writer = RecordingMoveWriter()
        let open = TestIDs.room("run-b")
        let world = ScriptedMoveWorld(script: [SearchMoveConditions(power: .mains, sinceInput: nil, searching: false)], open: [open])
        let run = SearchMoveRun(move: SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice), world: world)

        // Act
        _ = try await run.run()
        await store.close()

        // Assert
        #expect(writer.batches.first?.conversation == open)
        #expect(writer.batches.prefix { $0.conversation == open }.last?.done == true)
    }

    /// A page of the file that fails its seal ends the run with `damaged`, after which nothing more is written.
    @Test func aDamagedPageEndsTheRunForANewFile() async throws {
        // Arrange
        let store = try await Self.storeOfTwoConversations()
        let writer = RecordingMoveWriter(failingBatch: 1)
        let world = ScriptedMoveWorld(script: [SearchMoveConditions(power: .mains, sinceInput: nil, searching: false)])
        let run = SearchMoveRun(move: SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice), world: world)

        // Act
        let end = try await run.run()
        await store.close()

        // Assert
        #expect(end == .damaged)
        #expect(writer.batches.count == 1)
    }

    /// A cancelled run (a quit, the lease's end) stops between steps, and a new run continues where the file says,
    /// writing every event once over both.
    @Test func aCancelledRunIsContinuedByTheNextOne() async throws {
        // Arrange
        let store = try await Self.storeOfTwoConversations()
        let writer = RecordingMoveWriter()
        let mains = SearchMoveConditions(power: .mains, sinceInput: nil, searching: false)
        let move = SearchMove(readers: store.readers, writer: writer, me: SearchStore.alice)
        let cancelling = ScriptedMoveWorld(script: [mains], cancelAfterSteps: 2)

        // Act
        let task = Task { try await SearchMoveRun(move: move, world: cancelling).run() }
        cancelling.hold(task)
        let first = try await task.value
        let afterFirst = writer.batches.count
        let second = try await SearchMoveRun(move: move, world: ScriptedMoveWorld(script: [mains])).run()
        await store.close()

        // Assert
        #expect(first == .cancelled)
        #expect(afterFirst == 1)
        #expect(second == .finished)
        #expect(writer.batches.flatMap(\.events).count == 400)
        #expect(Set(writer.batches.flatMap(\.events)).count == 400)
    }

    /// Two conversations of 200 events each.
    static func storeOfTwoConversations() async throws -> SearchStore {
        let store = try await SearchStore.make()
        for (index, name) in ["run-a", "run-b"].enumerated() {
            try await store.store((0..<200).map { TestEvent.text("run\(index)-\($0)", "word \($0)", at: Int64($0)) }, in: TestIDs.room(name))
        }
        return store
    }
}

/// A world a test scripts: the conditions in order (the last one repeating), the open conversations, and a clock
/// that records each wait and returns at once; it can cancel the run's task after a number of steps.
final class ScriptedMoveWorld: SearchMoveWorld {
    /// The conditions still to answer.
    private let script: Mutex<[SearchMoveConditions]>
    /// The open conversations.
    private let open: [RoomId]
    /// The waits asked for, in order.
    private let waited = Mutex<[Duration]>([])
    /// How many times the run waited for the conditions to change.
    private let changes = Mutex(0)
    /// Steps the pace allowed (each `openConversations` call is one step).
    private let steps = Mutex(0)
    /// After how many steps the run's task is cancelled.
    private let cancelAfterSteps: Int?
    /// The run's task, for cancelling.
    private let task = Mutex<Task<SearchMoveRunEnd, any Error>?>(nil)
    /// Opens once the test holds the run's task, so a world that cancels never reads its conditions before.
    private let held: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation)

    /// A world answering `script`, with `open` conversations.
    init(script: [SearchMoveConditions], open: [RoomId] = [], cancelAfterSteps: Int? = nil) {
        self.script = Mutex(script)
        self.open = open
        self.cancelAfterSteps = cancelAfterSteps
        held = AsyncStream<Void>.makeStream()
        if cancelAfterSteps == nil {
            held.continuation.finish()
        }
    }

    /// Keeps the run's `task` to cancel, and lets the run read its conditions.
    func hold(_ task: Task<SearchMoveRunEnd, any Error>) {
        self.task.withLock { $0 = task }
        held.continuation.finish()
    }

    /// The waits asked for.
    var sleeps: [Duration] { waited.withLock { $0 } }
    /// How many times the run waited for a change.
    var waitsForChange: Int { changes.withLock { $0 } }
    /// The steps the pace allowed.
    var stepsAllowed: Int { steps.withLock { $0 } }

    /// The next scripted conditions; the last repeats.
    func conditions() async -> SearchMoveConditions {
        for await _ in held.stream {}
        return script.withLock { script in
            script.count > 1 ? script.removeFirst() : script[0]
        }
    }

    /// Counts the wait.
    func conditionsChange() async {
        changes.withLock { $0 += 1 }
    }

    /// Records the wait.
    func sleep(for duration: Duration) async {
        waited.withLock { $0.append(duration) }
    }

    /// The open conversations; counts a step and cancels the run when its count is reached.
    func openConversations() async -> [RoomId] {
        let count = steps.withLock { steps in
            steps += 1
            return steps
        }
        if let cancelAfterSteps, count >= cancelAfterSteps {
            task.withLock { $0?.cancel() }
        }
        return open
    }
}
