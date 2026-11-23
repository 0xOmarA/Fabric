import FabricCore
import Testing

@testable import FabricAppRole

/// "Keep all encrypted history" writes one at a time per account, so the newest click always ends on the store (C-273).
@MainActor
struct RetentionChoiceQueueTests {
    /// Two clicks in one frame: the first writes, the second waits as the newest choice and is written once the first
    /// ends with the store holding the older value; the third answer ends the queue.
    @Test func twoClicksInOneFrameEndOnTheNewestChoice() throws {
        // Arrange
        let queue = RetentionChoiceQueue()
        let key = try AccountKey(String(repeating: "a", count: 32))

        // Act
        let first = queue.request(true, for: key)
        let second = queue.request(false, for: key)
        let next = queue.finished(for: key, stored: true, failed: false)
        let done = queue.finished(for: key, stored: false, failed: false)
        let fresh = queue.request(true, for: key)

        // Assert
        #expect(first && !second)
        #expect(next == false)
        #expect(done == nil)
        #expect(fresh)
    }

    /// A refused write or an unreadable store ends the queue, never writing again by itself; a click back to the stored
    /// value while the write runs needs no second write.
    @Test func aFailedWriteOrAClickBackStopsTheQueue() throws {
        // Arrange
        let queue = RetentionChoiceQueue()
        let key = try AccountKey(String(repeating: "b", count: 32))

        // Act
        _ = queue.request(true, for: key)
        let failed = queue.finished(for: key, stored: false, failed: true)
        _ = queue.request(true, for: key)
        let unread = queue.finished(for: key, stored: nil, failed: false)
        _ = queue.request(true, for: key)
        _ = queue.request(false, for: key)
        _ = queue.request(true, for: key)
        let clickedBack = queue.finished(for: key, stored: true, failed: false)

        // Assert
        #expect(failed == nil)
        #expect(unread == nil)
        #expect(clickedBack == nil)
        #expect(queue.request(false, for: key))
    }
}
