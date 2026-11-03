import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// The final segment's ranking as counted work (PN 1.7.5; backbone 9.1; BB-A22; docs/TESTING.md rules 3 and 4): a
/// catch-up's final segment ranks every pending candidate of the response, and must hold a few views per room, not
/// a view, a grant or an evaluated event per candidate. Counts replace the footprint readings of the deleted
/// `FinalSegmentFootprintTests`: the ledger's evaluations and per-room views (`LedgerMemory.catchUpWork`), the
/// ranker's views in the census (`notify.rankerViews`), and the size of one view.
@Suite(.scratchDirectory)
struct FinalSegmentWorkTests {
    /// The sender of every message.
    static let alice = try! UserId("@alice:example.org")
    /// The third member of every room, so no room is a two-member room.
    static let bob = try! UserId("@bob:example.org")
    /// Rooms of the response.
    static let rooms = 15
    /// Rooms per segment; the third segment is the final one.
    static let roomsPerSegment = 5
    /// An hour: every message is a catch-up candidate young enough for an individual slot.
    static let hour: Int64 = 60 * 60 * 1_000

    /// What one response's final segment did.
    struct Outcome: Equatable {
        /// The ledger's counted work.
        let work: CatchUpWork
        /// The ranker's views at most.
        let rankerViews: Int
        /// Individually presented catch-up events.
        let individual: Int
        /// Summary notifications.
        let summaries: Int
        /// Candidates counted by a summary.
        let summarised: Int
        /// Candidates still pending.
        let pending: Int
    }

    /// A catch-up response of 15 group rooms of `eventsPerRoom` young messages, applied as three segments of five
    /// rooms, the last one final, on a fresh store; returns what its final segment did.
    static func respond(eventsPerRoom: Int) async throws -> Outcome {
        let fixture = try await LedgerFixture.make()
        let ids = try (0..<rooms).map { try RoomId("!ranked\($0):example.org") }
        try await fixture.createRooms(ids, members: [alice, bob])
        for start in stride(from: 0, to: rooms, by: roomsPerSegment) {
            let timelines = ids[start..<(start + roomsPerSegment)].map { room in
                RoomTimeline(
                    room: room, events: (0..<eventsPerRoom).map { TestEvent.text("$\(room.rawValue.dropFirst())_\($0)", from: alice, "msg", age: hour) },
                    limited: false)
            }
            let last = start + roomsPerSegment == rooms
            let segment: BatchSegment = last ? .final(index: start / roomsPerSegment) : .partial(index: start / roomsPerSegment)
            try await fixture.syncMany(timelines, origin: LedgerOrigins.catchUp(segment, since: "night"))
        }
        let view = try await fixture.inspect(ids, events: [], presented: .rowsOnly)
        var individual = 0
        var summaries = 0
        for row in view.presented {
            switch try row.row.identifier.parts.subject {
            case .event: individual += 1
            case .summary: summaries += 1
            case .invite, .ring, .missedCall, .alert: break
            }
        }
        let states = view.candidates.values.flatMap(\.self).map(\.state)
        let outcome = Outcome(
            work: fixture.ledger.memory.catchUpWork,
            rankerViews: fixture.ledger.configuration.census.heldBytes(CensusName("notify.rankerViews")).reading.peak, individual: individual,
            summaries: summaries, summarised: states.filter { $0 == .summarised }.count, pending: states.filter { $0 == .pendingCatchUp }.count)
        await fixture.release()
        return outcome
    }

    /// A response of 15 rooms of 8 or of 16 messages: the final segment evaluates each of the 120 or 240 candidates
    /// once to rank it and only the 20 individual grants again to present them; it holds one room's views at a time
    /// (8 or 16), and the ranker keeps each room's best and its 3 slots, 60 views at both sizes; 20 individual
    /// presents, one summary per room, every other candidate summarised and none pending. Each size is its own case,
    /// so a case pays for one response; the expected outcome at each size is exact, so together the cases show the
    /// ranker's views and the grant evaluations do not grow with the response while the ranking evaluations do.
    @Test(arguments: [8, 16])
    func finalSegmentEvaluatesEachCandidateOnceAndHoldsOneRoomsViewsAtATime(eventsPerRoom: Int) async throws {
        // Arrange
        let slots = CatchUpPolicy.standard.individualPerRoom
        let candidates = Self.rooms * eventsPerRoom
        let expected = Outcome(
            work: CatchUpWork(rankingEvaluations: Int64(candidates), grantEvaluations: 20, peakRoomViews: eventsPerRoom), rankerViews: Self.rooms * (1 + slots),
            individual: 20, summaries: Self.rooms, summarised: candidates - 20, pending: 0)

        // Act
        let outcome = try await Self.respond(eventsPerRoom: eventsPerRoom)

        // Assert
        #expect(outcome == expected)
    }

    /// A ranking view is a few words (room, subject, order key, tweaks, size, age: 73 bytes), so holding one per kept
    /// candidate cannot hold an event's content: 80 bytes leave no room for a body, which takes a string's 16 bytes or an
    /// array's 8 more.
    @Test func rankingViewHoldsNoEventContent() {
        // Arrange
        let bound = 80

        // Act
        let size = MemoryLayout<CatchUpCandidate>.size

        // Assert
        #expect(size <= bound, "\(size) bytes")
    }
}
