import FabricCore
import FabricNotify
import FabricPush
import FabricStore
import Testing

/// The ranker's census meter (backbone 6.4, CR-W13-70): the views it keeps (each room's best candidate and the ones that
/// may take an individual slot) count in `notify.rankerViews` while it ranks, exactly rooms × (1 + individual slots)
/// when every room has young candidates enough to fill its slots, whatever else each room holds, and none once the
/// ranker is gone.
struct FinalSegmentRankerCensusTests {
    /// The ranker's meter.
    private static let views = CensusName("notify.rankerViews")

    /// Fifty rooms of 4 young candidates and fifty rooms of 40 keep the same views, exactly each room's best and one per
    /// individual slot of the standard policy (50 × (1 + 3) = 200), and the meter is back at zero once each ranker is gone.
    @Test func keptViewsDoNotGrowWithTheCandidatesOfARoomAndAreReleasedWithTheRanker() throws {
        // Arrange
        let few = ResourceCensus.standalone()
        let many = ResourceCensus.standalone()

        // Act
        let fewHeld = try Self.rank(rooms: 50, candidatesPerRoom: 4, census: few)
        let manyHeld = try Self.rank(rooms: 50, candidatesPerRoom: 40, census: many)

        // Assert
        let kept = 50 * (1 + CatchUpPolicy.standard.individualPerRoom)
        #expect(fewHeld == kept)
        #expect(manyHeld == kept)
        #expect(few.heldBytes(Self.views).reading == HeldReading(current: 0, peak: kept, imbalances: 0))
        #expect(many.heldBytes(Self.views).reading == HeldReading(current: 0, peak: kept, imbalances: 0))
    }

    /// Ranks `rooms` rooms of `candidatesPerRoom` young highlights each and returns the views held before the ranker
    /// finished; the ranker goes when this returns.
    private static func rank(rooms: Int, candidatesPerRoom: Int, census: ResourceCensus) throws -> Int {
        var ranker = FinalSegmentRanker(policy: .standard, budget: EpisodeBudget(used: 0, perRoom: [:], sound: .unused), census: census)
        var subject: Int64 = 1
        for index in 0..<rooms {
            let room = try RoomNid(Int64(index + 1))
            var members: [CatchUpCandidate] = []
            for order in 0..<candidatesPerRoom {
                members.append(
                    CatchUpCandidate(
                        room: room, subject: subject, order: [UInt8(truncatingIfNeeded: order)], highlight: .highlight, sound: .standard,
                        roomSize: .other, age: EventAge.atReceipt(reportedMilliseconds: 1_000, window: .unobserved)))
                subject += 1
            }
            _ = ranker.add(members, roomGrants: 0)
        }
        let held = census.heldBytes(views).current
        _ = ranker.finish()
        return held
    }
}
