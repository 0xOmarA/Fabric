import FabricCore
@testable import FabricNotify
import Testing

/// A pending first present's staleness (PN 1.8.1, 1.8.3): the instant the reconciler times its next pass for is the
/// instant the row turns stale, so a timed pass there finds it stale and no pass is timed for that instant again.
struct PendingSightingsTests {
    /// A row first seen at 10 s of awake time is fresh a nanosecond before 130 s, the instant `nextStaleness` names,
    /// and stale at that instant.
    @Test func rowFirstSeenIsStaleExactlyAtTheInstantItsNextStalenessNames() throws {
        // Arrange
        let key = PresentedKey.verbatim(try NotificationIdentifier("fab1.pending-sightings"))
        var sightings = PendingSightings(inherited: [])
        sightings.observe([FirstPresent(key: key, listing: .unlisted)], at: .seconds(10))

        // Act
        let due = sightings.nextStaleness(of: [key])
        let justBefore = sightings.state(of: key, at: .seconds(130) - .nanoseconds(1))
        let atDue = sightings.state(of: key, at: due ?? .zero)

        // Assert
        #expect(due == .seconds(130))
        #expect(justBefore == .fresh)
        #expect(atDue == .stale)
    }
}
