import FabricAPI
import FabricCore
@testable import FabricNet
import Testing

/// The concurrency slots of `RateClassGate` driven directly, so issue and arrival can be interleaved with a
/// release at a chosen point.
struct SlotGateTests {
    /// Scrolling can queue more thumbnails than fit in the pool. Opening the next
    /// photo must not wait behind a thumbnail even when both prefetch slots are in use.
    @Test func aFullGalleryStillLetsTheReaderOpenAPhoto() async throws {
        // Arrange
        let gate = RateClassGate()
        let key = SlotKey(scope: .account(try AccountKey("0123456789abcdef0123456789abcdef")), rateClass: .mediaDownload)
        var held: [SlotGrant] = []
        for _ in 0..<2 { held.append(try await gate.acquire(key, priority: .prefetch)) }
        for _ in 0..<5 { held.append(try await gate.acquire(key, priority: .visible)) }
        let first = try await gate.acquire(key, priority: .userInitiated)
        let mark = gate.queueChanges.generation
        let waiting = Task { try await gate.acquire(key, priority: .visible) }
        defer { waiting.cancel() }
        await gate.queueChanges.wait(since: mark)

        // Act
        gate.release(first)
        let queued = gate.queued(key)
        let photo = queued == 1 ? try await gate.acquire(key, priority: .userInitiated) : nil
        let full = gate.running(key)
        if let photo { gate.release(photo) }
        gate.release(held.removeLast())
        let thumbnail = try await waiting.value
        gate.release(thumbnail)
        for grant in held { gate.release(grant) }

        // Assert
        #expect(queued == 1)
        #expect(photo != nil)
        #expect(full == 8)
        #expect(gate.running(key) == 0)
        #expect(gate.queued(key) == 0)
    }

    /// History sync and notification fills both paginate. When they queue behind an open
    /// message, releasing that message must leave room for the reader's next jump or scroll.
    @Test(arguments: [RequestPriority.maintenance, .prefetch])
    func paginationKeepsRoomForTheReader(_ background: RequestPriority) async throws {
        // Arrange
        let gate = RateClassGate()
        let key = SlotKey(scope: .account(try AccountKey("0123456789abcdef0123456789abcdef")), rateClass: .pagination)
        let history = try await gate.acquire(key, priority: .maintenance)
        let notifications = try await gate.acquire(key, priority: .prefetch)
        let more = try await gate.acquire(key, priority: .maintenance)
        let message = try await gate.acquire(key, priority: .userInitiated)
        let mark = gate.queueChanges.generation
        let waiting = Task { try await gate.acquire(key, priority: background) }
        defer { waiting.cancel() }
        await gate.queueChanges.wait(since: mark)

        // Act
        gate.release(message)
        let queued = gate.queued(key)
        let visible = queued == 1 ? try await gate.acquire(key, priority: .visible) : nil
        let full = gate.running(key)
        if let visible { gate.release(visible) }
        gate.release(history)
        let resumed = try await waiting.value
        gate.release(resumed)
        gate.release(more)
        gate.release(notifications)

        // Assert
        #expect(queued == 1)
        #expect(visible != nil)
        #expect(full == 4)
        #expect(gate.queued(key) == 0)
        #expect(gate.running(key) == 0)
    }

    /// A ticket issued while its pool still held a slot, whose caller arrives only after that slot was
    /// returned and the idle pool dropped, never shares its number with a later request: the running count
    /// stays equal to the holders, at the class's capacity, and one holder leaving frees exactly one slot.
    @Test func releaseBetweenIssueAndArrivalNeverReusesATicket() async throws {
        // Arrange
        let gate = RateClassGate()
        let key = SlotKey(scope: .account(try AccountKey("0123456789abcdef0123456789abcdef")), rateClass: .fetch)
        let first = try await gate.acquire(key, priority: .visible)
        let lateTicket = gate.issueTicket(key)

        // Act
        gate.release(first)
        let late = try await gate.wait(for: lateTicket, priority: .visible)
        var held = [late]
        for _ in 1..<6 {
            held.append(try await gate.acquire(key, priority: .visible))
        }
        let runningWhenFull = gate.running(key)
        gate.release(late)
        let runningAfterLateLeaves = gate.running(key)

        // Assert
        #expect(runningWhenFull == 6)
        #expect(Set(held.map(\.ticket)).count == 6)
        #expect(runningAfterLateLeaves == 5)
    }
}
