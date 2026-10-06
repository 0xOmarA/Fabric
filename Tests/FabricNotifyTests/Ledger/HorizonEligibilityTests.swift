import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN-T14: eligibility is first placement in main at or above the horizon, whatever the writer (PN 1.7.3, C1,
/// R1-IC-01, R2-INTEGRITY-01).
@Suite(.scratchDirectory)
struct HorizonEligibilityTests {
    /// The other member.
    static let alice = try! UserId("@alice:example.org")
    /// The room.
    static let room = try! RoomId("!history:example.org")

    /// The server's timeline: 60 events, every seventh sent by the user.
    static func serverTimeline(seed: UInt64) -> [TestEvent] {
        (0..<60).map { index in
            TestEvent.text("$s\(seed)e\(index)", from: index % 7 == 6 ? LedgerFixture.me : alice, "event \(index)", age: 1_000)
        }
    }

    /// Property over random interleavings of stream segments (some limited), notification gap-fill, visible-gap and
    /// bootstrap pages, `/context` islands, events fetched by ID without placement, and held-sync permalinks (an
    /// island of events newer than the live end, then the sync response overlapping it): after every sync
    /// transaction every event of its batch is in main; every event placed in main at or above the horizon, not
    /// sent by the user, has exactly one candidate; events below the horizon, events only in islands and unplaced
    /// events have none.
    @Test(arguments: Array(UInt64(1)...UInt64(20)))
    func horizonEligibilityIsPlacementOnce(seed: UInt64) async throws {
        // Arrange
        var generator = SeededGenerator(seed: seed)
        let server = Self.serverTimeline(seed: seed)
        let index = Dictionary(uniqueKeysWithValues: server.enumerated().map { ($0.element.id, $0.offset) })
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice], origin: LedgerOrigins.initialSkeleton(.partial(index: 0)))
        try await fixture.sync(Self.room, Array(server[15..<20]), limited: true, origin: LedgerOrigins.initialSkeleton())
        var tail = 20
        var violations: [String] = []

        // Act
        for step in 0..<30 {
            let operation = Int.random(in: 0..<10, using: &generator)
            switch operation {
            case 0...3 where tail < server.count:
                let count = Swift.min(Int.random(in: 1...5, using: &generator), server.count - tail)
                let batch = Array(server[tail..<(tail + count)])
                let limited = Int.random(in: 0..<10, using: &generator) < 3
                let delivered = limited ? Array(batch.suffix(Swift.min(2, batch.count))) : batch
                if delivered.count >= 3, Int.random(in: 0..<5, using: &generator) == 0 {
                    try await fixture.island(Self.room, [delivered[1]], focus: delivered[1].id)
                }
                try await fixture.sync(Self.room, delivered, limited: limited, origin: LedgerOrigins.stream(.continuous(span: .seconds(5)), since: "t\(step)"))
                let main = Set(try await fixture.mainEvents(Self.room))
                for event in delivered {
                    if let nid = try await fixture.eventNid(event.id), !main.contains(nid) {
                        violations.append("step \(step): batch event \(event.id) not in main")
                    }
                }
                tail += count
            case 4...6:
                guard let range = try await Self.randomGapRange(fixture, server: server, index: index, generator: &generator) else {
                    continue
                }
                let size = Int.random(in: 1...4, using: &generator)
                let page = Array(server[Swift.max(range.lowerBound, range.upperBound - size)..<range.upperBound])
                let origins = [LedgerOrigins.gapFill, LedgerOrigins.visibleGap(Self.room), CommitOrigin.job(JobName("bootstrap"), .random())]
                try await fixture.page(Self.room, gap: range.gap, page, closing: page.count == range.count, origin: origins[Int.random(in: 0..<3, using: &generator)])
            case 7, 8:
                guard let range = try await Self.randomGapRange(fixture, server: server, index: index, generator: &generator), range.count >= 3 else {
                    continue
                }
                let center = Int.random(in: (range.lowerBound + 1)..<(range.upperBound - 1), using: &generator)
                try await fixture.island(Self.room, Array(server[(center - 1)...(center + 1)]), focus: server[center].id)
            default:
                guard let range = try await Self.randomGapRange(fixture, server: server, index: index, generator: &generator) else {
                    continue
                }
                let target = server[Int.random(in: range.lowerBound..<range.upperBound, using: &generator)]
                if try await fixture.eventNid(target.id) == nil {
                    try await fixture.storeUnplaced(Self.room, target)
                }
            }
            violations += try await Self.eligibilityViolations(fixture, server: server, step: step)
        }

        // Assert
        #expect(violations.isEmpty, "\(violations.prefix(5))")
        #expect(tail > 20)
        await fixture.release()
    }

    /// A gap of main with the server indexes of the events it hides.
    struct GapRange {
        /// The gap.
        let gap: GapID
        /// The first hidden index.
        let lowerBound: Int
        /// One past the last hidden index.
        let upperBound: Int

        /// The number of hidden events.
        var count: Int {
            upperBound - lowerBound
        }
    }

    /// A random main gap that hides at least one event.
    static func randomGapRange(
        _ fixture: LedgerFixture, server: [TestEvent], index: [EventId: Int], generator: inout SeededGenerator
    ) async throws -> GapRange? {
        let items = try await fixture.mainItems(room)
        var nidToIndex: [Int64: Int] = [:]
        for event in server {
            if let nid = try await fixture.eventNid(event.id), let position = index[event.id] {
                nidToIndex[nid.value] = position
            }
        }
        var ranges: [GapRange] = []
        for (position, item) in items.enumerated() {
            guard let gap = item.gap else {
                continue
            }
            let previous = items[..<position].last { $0.event != nil }.flatMap { $0.event }.flatMap { nidToIndex[$0] } ?? -1
            guard let next = items[(position + 1)...].first(where: { $0.event != nil })?.event.flatMap({ nidToIndex[$0] }), next - previous > 1 else {
                continue
            }
            ranges.append(GapRange(gap: try! GapID(gap), lowerBound: previous + 1, upperBound: next))
        }
        return ranges.randomElement(using: &generator)
    }

    /// The eligibility violations after a step.
    static func eligibilityViolations(_ fixture: LedgerFixture, server: [TestEvent], step: Int) async throws -> [String] {
        let candidates = try await fixture.candidates(room)
        let main = Set(try await fixture.mainEvents(room))
        let horizon = try #require(try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.horizon(of: room, in: snapshot) })
        var violations: [String] = []
        for event in server {
            guard let nid = try await fixture.eventNid(event.id) else {
                continue
            }
            let count = candidates.filter { $0.event == nid }.count
            let key = try await fixture.itemKey(event.id)
            let eligible = main.contains(nid) && event.sender != LedgerFixture.me && key.map { !$0.lexicographicallyPrecedes(horizon.key) } == true
            if eligible && count != 1 {
                violations.append("step \(step): eligible \(event.id) has \(count) candidates")
            }
            if !eligible && count != 0 {
                violations.append("step \(step): ineligible \(event.id) has \(count) candidates")
            }
        }
        return violations
    }
}
