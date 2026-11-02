import FabricCore
import FabricJSON
import FabricSync
import Testing

/// The cursor's census meter (backbone 6.4, CR-W13-70): the to-device events of the unit it handed out last count in
/// `sync.toDevicePortions` until the next call, so the meter peaks at one portion (100 events) whatever the response
/// holds, and reads zero once the cursor was read to its end or dropped halfway.
struct SegmentCursorCensusTests {
    /// The cursor's meter.
    private static let portions = CensusName("sync.toDevicePortions")

    /// Responses of 150 and 1,200 to-device events both peak at one portion of 100 and end with nothing held.
    @Test func toDevicePortionsPeakAtOnePortionAndEndAtZero() throws {
        // Arrange
        let small = ResourceCensus.standalone()
        let large = ResourceCensus.standalone()

        // Act
        let smallUnits = try Self.readAll(toDevice: 150, census: small)
        let largeUnits = try Self.readAll(toDevice: 1_200, census: large)

        // Assert
        #expect(smallUnits == 2)
        #expect(largeUnits == 12)
        #expect(small.heldBytes(Self.portions).reading == HeldReading(current: 0, peak: 100, imbalances: 0))
        #expect(large.heldBytes(Self.portions).reading == HeldReading(current: 0, peak: 100, imbalances: 0))
    }

    /// A cursor dropped after its first unit, as the engine drops one whose transaction failed, gives back the portion it
    /// held.
    @Test func aCursorDroppedHalfwayReleasesItsPortion() throws {
        // Arrange
        let census = ResourceCensus.standalone()

        // Act
        let held = try Self.readFirst(toDevice: 250, census: census)

        // Assert
        #expect(held == 100)
        #expect(census.heldBytes(Self.portions).current == 0)
        #expect(census.heldBytes(Self.portions).reading.imbalances == 0)
    }

    /// Reads every unit of a response of `toDevice` events and no room, then asks once more; returns the unit count.
    private static func readAll(toDevice: Int, census: ResourceCensus) throws -> Int {
        var cursor = try cursor(toDevice: toDevice, census: census)
        var units = 0
        while try cursor.next() != nil {
            units += 1
        }
        return units
    }

    /// Reads the first unit only and returns the meter's reading then; the cursor goes when this returns.
    private static func readFirst(toDevice: Int, census: ResourceCensus) throws -> Int {
        var cursor = try cursor(toDevice: toDevice, census: census)
        _ = try cursor.next()
        return census.heldBytes(portions).current
    }

    /// A cursor over a response of `toDevice` events, counting in `census`.
    private static func cursor(toDevice: Int, census: ResourceCensus) throws -> SegmentCursor {
        let body = SyncBodies.response(rooms: [], toDevice: (0..<toDevice).map(SyncBodies.toDevice))
        let frame = try SyncBodies.incremental()
        let reader = try JSONStreamReader(body: .memory(body), layout: frame.budget.streamLayout)
        return try SegmentCursor(reader: reader, frame: frame, head: .apply(.memory(body)), census: census)
    }
}
