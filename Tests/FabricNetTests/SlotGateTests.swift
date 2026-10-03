import FabricAPI
import FabricCore
@testable import FabricNet
import Testing

/// The concurrency slots of `RateClassGate` driven directly, so issue and arrival can be interleaved with a
/// release at a chosen point.
struct SlotGateTests {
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
