import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PN-T14: eligibility is first placement in main at or above the horizon, whatever the writer (PN 1.7.3, C1,
/// R1-IC-01, R2-INTEGRITY-01), extended with PN-S46's writers: a quarantined delta (DC 6.9) whose events come back
/// through the quarantine gap's pages, its repair, and live-end gaps of later limited batches that coalesce with it
/// (R3-INTEGRITY-01, R3-INTEGRITY-03, R3-INTEGRITY-04). The interleavings are drawn from a seed rather than raced
/// against a server, so every one is chosen and reproducible.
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
    /// bootstrap pages, `/context` islands, events fetched by ID without placement, held-sync permalinks (an island
    /// of events newer than the live end, then the sync response overlapping it), quarantined deltas (some carrying
    /// the user's read receipt on one of their events), limited batches whose live-end gap coalesces with a
    /// quarantine gap, and repairs. After every step that wrote, read in one snapshot: every event of a sync batch is in main;
    /// every event placed in main at or above the horizon, not sent by the user, has exactly one candidate; events
    /// below the horizon, events only in islands and unplaced events have none; no event has more than one
    /// presented row; every gap-work row names a gap of main, at most one row per gap, so a closed gap's work is gone;
    /// and exactly one quarantine alert is live while the room is quarantined, none once its repair verified.
    @Test(arguments: Array(UInt64(1)...UInt64(40)))
    func horizonEligibilityIsPlacementOnce(seed: UInt64) async throws {
        // Arrange
        var generator = SplitMix64(seed: seed)
        let server = Self.serverTimeline(seed: seed)
        let ids = server.map(\.id)
        let index = Dictionary(uniqueKeysWithValues: server.enumerated().map { ($0.element.id, $0.offset) })
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice], origin: LedgerOrigins.initialSkeleton(.partial(index: 0)))
        try await fixture.sync(Self.room, Array(server[15..<20]), limited: true, origin: LedgerOrigins.initialSkeleton())
        var view = try await fixture.inspect(Self.room, events: ids, presented: .rowsOnly)
        var tail = 20
        var quarantined = false
        var quarantines = 0
        var violations: [String] = []

        // Act
        for step in 0..<30 {
            var synced: [TestEvent] = []
            var wrote = true
            switch Int.random(in: 0..<12, using: &generator) {
            case 0...3 where tail < server.count:
                let count = Swift.min(Int.random(in: 1...5, using: &generator), server.count - tail)
                synced = try await Self.syncSegment(fixture, server: server, tail: tail, count: count, step: step, forceLimited: false, generator: &generator)
                tail += count
            case 4...6:
                guard let range = Self.randomGapRange(view, index: index, generator: &generator) else {
                    wrote = false
                    break
                }
                let size = Int.random(in: 1...4, using: &generator)
                let page = Array(server[Swift.max(range.lowerBound, range.upperBound - size)..<range.upperBound])
                let origins = [LedgerOrigins.gapFill, LedgerOrigins.visibleGap(Self.room), CommitOrigin.job(JobName("bootstrap"), .random())]
                try await fixture.page(Self.room, gap: range.gap, page, closing: page.count == range.count, origin: origins[Int.random(in: 0..<3, using: &generator)])
            case 7:
                guard let range = Self.randomGapRange(view, index: index, generator: &generator), range.count >= 3 else {
                    wrote = false
                    break
                }
                let center = Int.random(in: (range.lowerBound + 1)..<(range.upperBound - 1), using: &generator)
                try await fixture.island(Self.room, Array(server[(center - 1)...(center + 1)]), focus: server[center].id)
            case 8:
                guard let range = Self.randomGapRange(view, index: index, generator: &generator) else {
                    wrote = false
                    break
                }
                let target = server[Int.random(in: range.lowerBound..<range.upperBound, using: &generator)]
                if view.nids[target.id] == nil {
                    try await fixture.storeUnplaced(Self.room, target)
                } else {
                    wrote = false
                }
            case 9 where tail < server.count:
                let count = Swift.min(Int.random(in: 1...4, using: &generator), server.count - tail)
                let delta = Array(server[tail..<(tail + count)])
                let read = Bool.random(using: &generator) ? delta.randomElement(using: &generator)?.id : nil
                quarantines += 1
                try await fixture.quarantineDelta(
                    Self.room, since: "t\(step)", nextBatch: "q\(seed)_\(quarantines)", readUpTo: read,
                    origin: LedgerOrigins.stream(.continuous(span: .seconds(5)), since: "t\(step)"))
                quarantined = true
                tail += count
            case 10 where quarantined:
                try await fixture.repair(Self.room)
                quarantined = false
            case 11 where tail < server.count:
                let count = Swift.min(Int.random(in: 1...5, using: &generator), server.count - tail)
                synced = try await Self.syncSegment(fixture, server: server, tail: tail, count: count, step: step, forceLimited: true, generator: &generator)
                tail += count
            default:
                wrote = false
            }
            guard wrote else {
                continue
            }
            view = try await fixture.inspect(Self.room, events: ids, presented: .rowsOnly)
            violations += Self.violations(view, server: server, synced: synced, quarantined: quarantined, step: step)
        }

        // Assert
        #expect(violations.isEmpty, "\(violations.prefix(5))")
        #expect(tail > 20)
        await fixture.release()
    }

    /// Applies the server's events `tail..<tail + count` as a stream segment, limited when `forceLimited` or at random
    /// (a limited segment delivers only its last two events), sometimes after an island of one of them fetched by
    /// `/context` (a held-sync permalink); returns the events it delivered.
    static func syncSegment(
        _ fixture: LedgerFixture, server: [TestEvent], tail: Int, count: Int, step: Int, forceLimited: Bool, generator: inout SplitMix64
    ) async throws -> [TestEvent] {
        let batch = Array(server[tail..<(tail + count)])
        let limited = forceLimited || Int.random(in: 0..<10, using: &generator) < 3
        let delivered = limited ? Array(batch.suffix(Swift.min(2, batch.count))) : batch
        if delivered.count >= 3, Int.random(in: 0..<5, using: &generator) == 0 {
            try await fixture.island(room, [delivered[1]], focus: delivered[1].id)
        }
        try await fixture.sync(room, delivered, limited: limited, origin: LedgerOrigins.stream(.continuous(span: .seconds(5)), since: "t\(step)"))
        return delivered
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

    /// A random main gap of `view` that hides at least one event.
    static func randomGapRange(_ view: LedgerView, index: [EventId: Int], generator: inout SplitMix64) -> GapRange? {
        let items = view.mainItems[room] ?? []
        var nidToIndex: [Int64: Int] = [:]
        for (event, nid) in view.nids {
            if let position = index[event] {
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

    /// The violations `view` shows after a step that synced `synced` with the room `quarantined` or not.
    static func violations(_ view: LedgerView, server: [TestEvent], synced: [TestEvent], quarantined: Bool, step: Int) -> [String] {
        var violations: [String] = []
        let main = Set(view.mainEvents[room] ?? [])
        for event in synced where !(view.nids[event.id].map(main.contains) ?? false) {
            violations.append("step \(step): batch event \(event.id) not in main")
        }
        guard let horizon = view.horizons[room] else {
            return violations + ["step \(step): no horizon"]
        }
        let candidates = view.candidateCounts(of: room)
        let presented = view.presentedCounts()
        for event in server {
            guard let nid = view.nids[event.id] else {
                continue
            }
            let count = candidates[nid] ?? 0
            let eligible = main.contains(nid) && event.sender != LedgerFixture.me && view.keys[event.id].map { !$0.lexicographicallyPrecedes(horizon.key) } == true
            if eligible && count != 1 {
                violations.append("step \(step): eligible \(event.id) has \(count) candidates")
            }
            if !eligible && count != 0 {
                violations.append("step \(step): ineligible \(event.id) has \(count) candidates")
            }
            if let rows = presented[nid], rows > 1 {
                violations.append("step \(step): \(event.id) has \(rows) presented rows")
            }
        }
        let gaps = Set(view.gaps[room] ?? [])
        let work = view.gapWork(of: room)
        if let stale = work.first(where: { !gaps.contains($0.gap) }) {
            violations.append("step \(step): gap work of \(stale.gap), which is not a gap of main")
        }
        if Set(work.map(\.gap)).count != work.count {
            violations.append("step \(step): \(work.count) work rows for \(Set(work.map(\.gap)).count) gaps")
        }
        let alerts = view.liveAlerts.count
        if alerts != (quarantined ? 1 : 0) {
            violations.append("step \(step): \(alerts) live quarantine alerts while \(quarantined ? "quarantined" : "repaired")")
        }
        return violations
    }
}
