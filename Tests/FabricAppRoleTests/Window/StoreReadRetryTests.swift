@testable import FabricAppRole
import FabricCore
import FabricStore
import Synchronization
import Testing

/// A store read the window shows at once is made again once when it fails (`StoreReadRetry`, the once-and-order audit's
/// Y-57 and Y-58: the profile card and the Shared Conversations page).
@Suite
struct StoreReadRetryTests {
    /// A read that fails once, then reads.
    final class Reads: Sendable {
        /// The reads made so far.
        let made = Mutex(0)
        /// How many of the first reads fail.
        let failing: Int

        /// Reads whose first `failing` fail.
        init(failing: Int) {
            self.failing = failing
        }

        /// One read: a failure while any of the first `failing` is left, then 7.
        func read() throws -> Int {
            let number = made.withLock { made in
                made += 1
                return made
            }
            guard number > failing else {
                throw StoreFailure.busy
            }
            return 7
        }
    }

    /// The first read failed and the second read: its value, after two reads.
    @Test func aReadThatFailsOnceIsReadAgain() async {
        // Arrange
        let reads = Reads(failing: 1)

        // Act
        let value = await StoreReadRetry.once { try reads.read() }

        // Assert
        #expect(value == 7)
        #expect(reads.made.withLock { $0 } == 2)
    }

    /// A read that reads at once is not made again; one that fails twice gives nothing after two reads.
    @Test func aReadIsMadeAtMostTwice() async {
        // Arrange
        let first = Reads(failing: 0)
        let never = Reads(failing: 3)

        // Act
        let read = await StoreReadRetry.once { try first.read() }
        let failed = await StoreReadRetry.once { try never.read() }

        // Assert
        #expect(read == 7)
        #expect(first.made.withLock { $0 } == 1)
        #expect(failed == nil)
        #expect(never.made.withLock { $0 } == 2)
    }
}
