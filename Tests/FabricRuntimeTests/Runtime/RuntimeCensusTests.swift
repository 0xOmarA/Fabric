import FabricCore
@testable import FabricRuntime
import Testing

/// FabricRuntime's census choke points (backbone 6.4, CR-W13-70): the lease census's watched leases
/// (`leases.tracked`) and the ledger timer's schedule (`deadlines.ledger`, kept in `CountedEntries`) each count while held
/// and return to the baseline once released.
struct RuntimeCensusTests {
    /// The account every lease of these tests belongs to.
    private static func account() throws -> AccountKey {
        try AccountKey("0123456789abcdef0123456789abcdef")
    }

    /// A lease counts from its enrolment; once it ended and its component is gone, the next audit drops it and the count
    /// is back where it started, while a lease whose component outlives it stays counted.
    @Test func endedLeaseWhoseComponentsAreGoneLeavesTheCountAtTheNextAudit() throws {
        // Arrange
        let resources = ResourceCensus.standalone()
        let census = LeaseCensus(resources: resources)
        let account = try Self.account()
        var component: LeaseComponentProbe? = LeaseComponentProbe()
        let survivor = LeaseComponentProbe()
        let before = resources.snapshot()
        let released = CensusComponent("released", try #require(component))
        census.enroll(CensusLease(account: account, generation: try OwnershipGeneration(1), components: [released]))
        census.enroll(CensusLease(account: account, generation: try OwnershipGeneration(2), components: [CensusComponent("survivor", survivor)]))
        let enrolled = resources.snapshot()[.live(CensusName("leases.tracked"))]

        // Act
        census.ended(account, generation: try OwnershipGeneration(1))
        census.ended(account, generation: try OwnershipGeneration(2))
        component = nil
        census.audit()
        let afterAudit = resources.snapshot()[.live(CensusName("leases.tracked"))]
        withExtendedLifetime(survivor) {}

        // Assert
        #expect(enrolled == 2)
        #expect(afterAudit == 1)
        #expect(try resources.snapshot().difference(from: before).moves == [
            CensusMove(measure: .live(CensusName("leases.tracked")), before: 0, after: 1)
        ])
    }

    /// The ledger timer's schedule counts each deadline it holds; removing one moves the count by one, replacing one
    /// moves nothing, and the schedule's end takes the rest out.
    @Test func ledgerScheduleCountsItsDeadlinesUntilItGoes() throws {
        // Arrange
        let resources = ResourceCensus.standalone()
        let measure = CensusMeasure.live(CensusName("deadlines.ledger"))
        var schedule: CountedEntries<Int, String>? = CountedEntries(counting: resources.counter(CensusName("deadlines.ledger")))
        let before = resources.snapshot()

        // Act
        schedule?[1] = "due"
        schedule?[2] = "due"
        schedule?[3] = "due"
        schedule?[2] = "fired"
        let held = resources.snapshot()[measure]
        schedule?[1] = nil
        let afterRemoval = resources.snapshot()[measure]
        schedule = nil

        // Assert
        #expect(held == 3)
        #expect(afterRemoval == 2)
        #expect(try resources.snapshot().difference(from: before).isEmpty)
    }
}

/// An owner component a test releases at will.
private final class LeaseComponentProbe: Sendable {}
