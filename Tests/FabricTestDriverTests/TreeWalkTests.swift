@testable import FabricTestDriver
import Foundation
import Testing

/// `TreeWalk` and `Sequence.until`: the deadline bounds the walk and every search over it, and the walk reads only as
/// much of the tree as a search needs.
@MainActor
struct TreeWalkTests {
    /// A search whose predicate never matches, over a tree too large to finish, ends at its deadline although both the
    /// children reads and the predicate's own reads are slow, and starts its predicate at most once after the deadline.
    @Test func searchOverSlowTreeStopsAtItsDeadline() {
        // Arrange
        let log = ReadLog()
        let root = FakeNode(depth: 0, fanOut: 4, readDelay: .milliseconds(5), log: log)
        let deadline = Deadline.after(milliseconds: 200)
        let walk = TreeWalk(root: root, rootInclusion: .excluded, maxDepth: 64, limit: 100_000, deadline: deadline)
        var predicateStarts: [ContinuousClock.Instant] = []

        // Act
        let found = walk.first { node in
            predicateStarts.append(.now)
            return node.slowLabel == "match"
        }
        let finished = ContinuousClock.now

        // Assert
        #expect(found == nil)
        #expect(finished - deadline.instant < .milliseconds(100))
        #expect(predicateStarts.filter { $0 >= deadline.instant }.count <= 1)
        #expect(predicateStarts.count > 1)
    }

    /// A search over elements a walk found earlier, run through `until`, stops reading their slow attributes at the
    /// deadline instead of reading every element.
    @Test func searchOverFoundElementsStopsAtItsDeadline() {
        // Arrange
        let log = ReadLog()
        let candidate = FakeNode(depth: 1, fanOut: 0, readDelay: .milliseconds(5), log: log)
        let candidates = Array(repeating: candidate, count: 1000)
        let deadline = Deadline.after(milliseconds: 100)

        // Act
        let matching = Array(candidates.until(deadline).filter { $0.slowLabel == "match" })
        let finished = ContinuousClock.now

        // Assert
        #expect(matching.isEmpty)
        #expect(finished - deadline.instant < .milliseconds(100))
        #expect(log.labelReads < 100)
    }

    /// A search that matches a child of the root reads the root's children only, never a deeper level.
    @Test func searchMatchingAChildReadsNoDeeperLevel() {
        // Arrange
        let log = ReadLog()
        let root = FakeNode(depth: 0, fanOut: 3, readDelay: .zero, log: log)
        let walk = TreeWalk(
            root: root, rootInclusion: .excluded, maxDepth: 8, limit: 1000, deadline: .after(milliseconds: 5000))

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
        let log = ReadLog()
        let root = FakeNode(depth: 0, fanOut: 2, readDelay: .zero, log: log)
        let walk = TreeWalk(
            root: root, rootInclusion: .included, maxDepth: 2, limit: 1000, deadline: .after(milliseconds: 5000))

        // Act
        let depths = walk.map(\.depth)

        // Assert
        #expect(depths == [0, 1, 1, 2, 2, 2, 2])
        #expect(log.childrenReads == 3)
    }

    /// The walk hands out no more elements than its limit.
    @Test func walkStopsAtItsLimit() {
        // Arrange
        let log = ReadLog()
        let root = FakeNode(depth: 0, fanOut: 5, readDelay: .zero, log: log)
        let walk = TreeWalk(
            root: root, rootInclusion: .excluded, maxDepth: 8, limit: 7, deadline: .after(milliseconds: 5000))

        // Act
        let depths = walk.map(\.depth)

        // Assert
        #expect(depths == [1, 1, 1, 1, 1, 2, 2])
    }
}

/// An endless tree with a fixed fan-out whose reads take `readDelay`, counted in a shared `ReadLog`.
@MainActor
private struct FakeNode: TreeNode {
    /// The level below the root.
    let depth: Int
    /// How many children every element has.
    let fanOut: Int
    /// How long every read takes.
    let readDelay: Duration
    /// Where reads are counted.
    let log: ReadLog

    /// The children, read slowly.
    var children: [FakeNode] {
        log.childrenReads += 1
        Thread.sleep(forTimeInterval: readDelay.seconds)
        return Array(
            repeating: FakeNode(depth: depth + 1, fanOut: fanOut, readDelay: readDelay, log: log), count: fanOut)
    }

    /// An attribute read slowly, which never says "match".
    var slowLabel: String {
        log.labelReads += 1
        Thread.sleep(forTimeInterval: readDelay.seconds)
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

/// A duration as seconds, for `Thread.sleep`.
extension Duration {
    /// The duration in seconds.
    fileprivate var seconds: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
