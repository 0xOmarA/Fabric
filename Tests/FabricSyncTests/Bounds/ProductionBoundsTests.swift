import FabricSync
import Testing

/// The production bounds the sync tests lower to exercise them with a handful of items (CR-W13-37): each is pinned here
/// to its documented value, so a test that shrinks a bound through an initialiser never hides a change to the value the
/// app ships, and every initialiser refuses a bound that would make its work empty or endless.
struct ProductionBoundsTests {
    /// Backbone 2.1's segment budget: 100 to-device events, 100 rooms, 100 events or 128 KiB per room segment, state
    /// parts of 500 events or 512 KiB, receipts in groups of 500.
    @Test func segmentBoundsAreBackboneTwoPointOnesValues() throws {
        let documented = try SegmentBudget(
            toDeviceEvents: 100, rooms: 100, events: 100, bytes: 128 * 1_024, partEvents: 500, partBytes: 512 * 1_024, receiptGroup: 500)

        let standard = SegmentBudget.standard

        #expect(standard == documented)
    }

    /// DC 6.9's repair chunks: a rebuild chunk walks 2,000 keys, a snapshot chunk applies 2,000 keys or 2 MiB, read 25
    /// at a time.
    @Test func repairChunksAreTwoThousandKeys() throws {
        let documentedSnapshot = try SnapshotChunkLimits(events: 2_000, bytes: 2 * 1_024 * 1_024, batch: 25)

        let rebuild = RoomRebuildBudget.standard
        let snapshot = SnapshotChunkLimits.standard

        #expect(rebuild.keys == 2_000)
        #expect(snapshot == documentedSnapshot)
    }

    @Test func timelineAndPollBoundsAreTheDocumentedValues() {
        let latest = LatestEventLimits.standard
        let timing = SyncTiming.standard

        #expect(latest.scanBound == 200)
        #expect(latest.fullScanChunk == 500)
        #expect(timing.pollTimeout == .seconds(30))
    }

    /// A bound of zero is refused by every initialiser, and the smallest positive bound is accepted.
    @Test func everyBoundRefusesZeroAndTakesOne() {
        let zero = 0
        let one = 1

        let refused: [Bool] = [
            (try? RoomRebuildBudget(keys: zero)) == nil,
            (try? SnapshotChunkLimits(events: zero, bytes: one, batch: one)) == nil,
            (try? SnapshotChunkLimits(events: one, bytes: zero, batch: one)) == nil,
            (try? SnapshotChunkLimits(events: one, bytes: one, batch: zero)) == nil,
            (try? LatestEventLimits(scanBound: zero, fullScanChunk: one)) == nil,
            (try? LatestEventLimits(scanBound: one, fullScanChunk: zero)) == nil,
            (try? SyncTiming(pollTimeout: .zero)) == nil,
        ]
        let accepted: [Bool] = [
            (try? RoomRebuildBudget(keys: one))?.keys == one,
            (try? SnapshotChunkLimits(events: one, bytes: one, batch: one)) != nil,
            (try? LatestEventLimits(scanBound: one, fullScanChunk: one)) != nil,
            (try? SyncTiming(pollTimeout: .nanoseconds(1)))?.pollTimeout == .nanoseconds(1),
        ]

        #expect(refused == Array(repeating: true, count: 7))
        #expect(accepted == Array(repeating: true, count: 4))
    }
}
