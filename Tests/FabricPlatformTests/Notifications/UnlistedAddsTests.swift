import FabricCore
import FabricNotify
import FabricPlatform
import Testing

/// A presenter's own adds that Notification Center has not listed yet (acceptance E8, 2026-11-13): macOS completes an
/// add before it lists the notification, and a reconciler pass in between read the notification it had just added as
/// dismissed by the user, then removed it. The delivered list reports such an add until the center lists it, for at
/// most `UnlistedAdds.grace`.
struct UnlistedAddsTests {
    /// Notification `n`.
    static func entry(_ n: Int) throws -> DeliveredNotification {
        DeliveredNotification(identifier: try NotificationIdentifier("fab1.unlisted.\(n)"), marker: .plain)
    }

    /// The instant `seconds` after the clock's origin.
    static func at(_ seconds: Double) -> ClockReading {
        ClockReading(sinceOrigin: .milliseconds(Int64(seconds * 1_000)))
    }

    /// An add the center does not list yet is reported delivered beside what it lists; once the center lists it, it
    /// is reported once, not twice, and forgotten.
    @Test func addNotListedYetIsReportedUntilTheCenterListsIt() throws {
        // Arrange
        var unlisted = UnlistedAdds()
        let earlier = try Self.entry(1)
        let added = try Self.entry(2)
        unlisted.added(added, at: Self.at(5))

        // Act
        let beforeListing = unlisted.merged(with: [earlier], at: Self.at(5.3))
        let afterListing = unlisted.merged(with: [earlier, added], at: Self.at(6))
        let later = unlisted.merged(with: [earlier], at: Self.at(7))

        // Assert
        #expect(beforeListing == [earlier, added])
        #expect(afterListing == [earlier, added])
        #expect(later == [earlier])
        #expect(unlisted.count == 0)
    }

    /// An add the center never lists is reported for the grace only, so a notification the user dismissed before the
    /// center's listing caught up is still learned as dismissed; one the presenter removed is forgotten at once.
    @Test func addIsReportedForTheGraceOnlyAndARemovalForgetsIt() throws {
        // Arrange
        var unlisted = UnlistedAdds()
        let kept = try Self.entry(1)
        let taken = try Self.entry(2)
        unlisted.added(kept, at: Self.at(0))
        unlisted.added(taken, at: Self.at(0))
        unlisted.removed([taken.identifier])

        // Act
        let withinGrace = unlisted.merged(with: [], at: Self.at(9.999))
        let atGrace = unlisted.merged(with: [], at: Self.at(10))

        // Assert
        #expect(withinGrace == [kept])
        #expect(atGrace.isEmpty)
    }

    /// A replacement of a notification the center has not listed yet waits for that listing (C-221): macOS dropped a
    /// catch-up summary it was given again about 0.1 s after its first add, both the first and the replacement, so a
    /// person back after a gap saw neither; a second later it keeps it. Only that identifier waits, and only for the grace.
    @Test func aReplacementWaitsUntilTheCenterListsTheFirstAdd() throws {
        // Arrange
        var unlisted = UnlistedAdds()
        let summary = try Self.entry(1)
        let other = try Self.entry(2)
        unlisted.added(summary, at: Self.at(5))

        // Act
        let beforeListing = unlisted.awaitsListing(summary.identifier, at: Self.at(5.1))
        let another = unlisted.awaitsListing(other.identifier, at: Self.at(5.1))
        _ = unlisted.merged(with: [summary], at: Self.at(5.4))
        let afterListing = unlisted.awaitsListing(summary.identifier, at: Self.at(5.5))
        unlisted.added(summary, at: Self.at(20))
        let pastGrace = unlisted.awaitsListing(summary.identifier, at: Self.at(30))

        // Assert
        #expect(beforeListing)
        #expect(!another)
        #expect(!afterListing)
        #expect(!pastGrace)
    }
}
