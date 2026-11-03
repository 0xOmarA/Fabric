@testable import FabricTestDriver
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// `TreeWalk` and `Sequence.until`: the deadline bounds the walk and every search over it, and the walk reads only as
/// much of the tree as a search needs.
@MainActor
struct TreeWalkTests {
    /// A search whose predicate never matches, over a tree too large to finish, ends at its deadline although both the
    /// children reads and the predicate's own reads are slow (each read moves the hand clock 5 ms), and starts its
    /// predicate at most once after the deadline. The deadline (210 ms) falls inside a level: a fan-out of four costs a
    /// children read and four label reads, 25 ms, so a walk that handed out the rest of a level after the deadline
    /// would start predicates past it.
    @Test func searchOverSlowTreeStopsAtItsDeadline() {
        // Arrange
        let clock = HandClock()
        let log = ReadLog()
        let root = FakeNode(depth: 0, fanOut: 4, readCost: .milliseconds(5), clock: clock, log: log)
        let deadline = Deadline.after(milliseconds: 210, on: clock.deadlineClock)
        let walk = TreeWalk(root: root, rootInclusion: .excluded, maxDepth: 64, limit: 100_000, deadline: deadline)
        var predicateStarts: [ContinuousClock.Instant] = []

        // Act
        let found = walk.first { node in
            predicateStarts.append(clock.now)
            return node.slowLabel == "match"
        }
        let finished = clock.now

        // Assert
        #expect(found == nil)
        #expect(finished >= deadline.instant)
        #expect(finished - deadline.instant <= .milliseconds(5))
        #expect(predicateStarts.filter { $0 >= deadline.instant }.count <= 1)
        #expect(predicateStarts.count == 33)
    }

    /// A search over elements a walk found earlier, run through `until`, stops reading their slow attributes at the
    /// deadline instead of reading every element: with 5 ms per read and a 100 ms deadline, exactly 20 are read.
    @Test func searchOverFoundElementsStopsAtItsDeadline() {
        // Arrange
        let clock = HandClock()
        let log = ReadLog()
        let candidate = FakeNode(depth: 1, fanOut: 0, readCost: .milliseconds(5), clock: clock, log: log)
        let candidates = Array(repeating: candidate, count: 1000)
        let deadline = Deadline.after(milliseconds: 100, on: clock.deadlineClock)

        // Act
        let matching = Array(candidates.until(deadline).filter { $0.slowLabel == "match" })
        let finished = clock.now

        // Assert
        #expect(matching.isEmpty)
        #expect(finished == deadline.instant)
        #expect(log.labelReads == 20)
    }

    /// A search that matches a child of the root reads the root's children only, never a deeper level.
    @Test func searchMatchingAChildReadsNoDeeperLevel() {
        // Arrange
        let clock = HandClock()
        let log = ReadLog()
        let root = FakeNode(depth: 0, fanOut: 3, readCost: .zero, clock: clock, log: log)
        let walk = TreeWalk(
            root: root, rootInclusion: .excluded, maxDepth: 8, limit: 1000, deadline: .after(milliseconds: 5000, on: clock.deadlineClock))

        // Act
        let found = walk.first { $0.depth == 1 }

        // Assert
        #expect(found?.depth == 1)
        #expect(log.childrenReads == 1)
    }

    /// The walk hands out the root first when it is included, then each level in full before the next, and stops at the
    /// depth bound.
    @Test func walkHandsOutLevelsInOrderWithinTheDepthBound() {
        // Arrange
        let clock = HandClock()
        let log = ReadLog()
        let root = FakeNode(depth: 0, fanOut: 2, readCost: .zero, clock: clock, log: log)
        let walk = TreeWalk(
            root: root, rootInclusion: .included, maxDepth: 2, limit: 1000, deadline: .after(milliseconds: 5000, on: clock.deadlineClock))

        // Act
        let depths = walk.map(\.depth)

        // Assert
        #expect(depths == [0, 1, 1, 2, 2, 2, 2])
        #expect(log.childrenReads == 3)
    }

    /// The walk hands out no more elements than its limit.
    @Test func walkStopsAtItsLimit() {
        // Arrange
        let clock = HandClock()
        let log = ReadLog()
        let root = FakeNode(depth: 0, fanOut: 5, readCost: .zero, clock: clock, log: log)
        let walk = TreeWalk(
            root: root, rootInclusion: .excluded, maxDepth: 8, limit: 7, deadline: .after(milliseconds: 5000, on: clock.deadlineClock))

        // Act
        let depths = walk.map(\.depth)

        // Assert
        #expect(depths == [1, 1, 1, 1, 1, 2, 2])
    }
}

/// An endless tree with a fixed fan-out whose reads each move the hand clock by `readCost`, counted in a shared
/// `ReadLog`.
@MainActor
private struct FakeNode: TreeNode {
    /// The level below the root.
    let depth: Int
    /// How many children every element has.
    let fanOut: Int
    /// How long every read takes on the hand clock.
    let readCost: Duration
    /// The clock every read moves.
    let clock: HandClock
    /// Where reads are counted.
    let log: ReadLog

    /// The children, read slowly.
    var children: [FakeNode] {
        log.childrenReads += 1
        clock.advance(by: readCost)
        return Array(
            repeating: FakeNode(depth: depth + 1, fanOut: fanOut, readCost: readCost, clock: clock, log: log), count: fanOut)
    }

    /// An attribute read slowly, which never says "match".
    var slowLabel: String {
        log.labelReads += 1
        clock.advance(by: readCost)
        return "element"
    }
}

/// The reads a fake tree served.
@MainActor
private final class ReadLog {
    /// How many times children were read.
    var childrenReads = 0
    /// How many times the slow label was read.
    var labelReads = 0
}

/// A continuous clock the test moves by hand, synchronously, from inside a read: the deadline reads it, so a slow
/// read is time passing without any waiting. It starts at a manual clock's reading, never the real clock's.
private final class HandClock: Sendable {
    /// The reading the clock starts at.
    private let start = ManualTimeSource().continuous.continuousInstant
    /// The time moved so far.
    private let elapsed = Mutex<Duration>(.zero)

    /// The current reading.
    var now: ContinuousClock.Instant {
        start + elapsed.withLock { $0 }
    }

    /// The clock as deadlines read it.
    var deadlineClock: DeadlineClock {
        DeadlineClock { [self] in now }
    }

    /// Moves the clock forward by `duration`.
    func advance(by duration: Duration) {
        elapsed.withLock { $0 += duration }
    }
}
