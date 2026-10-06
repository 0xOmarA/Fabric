package import FabricJSON

/// The bounds of one transaction of a sync response (backbone 2.1 `SegmentBudget`, 2.2; DC 6.4).
///
/// A head segment holds at most 500 to-device events; a room segment at most 100 rooms, 2,000 events (timeline
/// and state together) or 2 MiB of event bytes, whichever comes first; a room whose delta exceeds the room bounds
/// on its own is applied in state parts of at most 2,000 state events or 2 MiB of their bytes (and other users'
/// receipts in groups of 2,000) followed by its final part. These bounds keep every sync transaction under the
/// 200 ms segment target by construction, whatever the server sends (attacks R1-P3, R2-PERFORMANCE-01).
///
/// Production always uses `standard`. The memberwise initialiser exists so unit tests can exercise segmentation
/// and state parts with a handful of events; it validates every bound, so no budget can be empty.
///
/// ```swift
/// let budget = SegmentBudget.standard
/// let layout = budget.streamLayout   // what JSONStreamReader partitions with
/// ```
package struct SegmentBudget: Sendable, Equatable {
    /// The most to-device events in one head segment.
    package let toDeviceEvents: Int
    /// The most rooms in one room segment.
    package let rooms: Int
    /// The most events (timeline and state) in one room segment.
    package let events: Int
    /// The most event bytes in one room segment.
    package let bytes: Int
    /// The most state events in one state part.
    package let partEvents: Int
    /// The most state event bytes in one state part.
    package let partBytes: Int
    /// The most other users' receipts carried by one state part.
    package let receiptGroup: Int

    /// The fixed production budget of backbone 2.1.
    package static let standard = SegmentBudget(
        validated: 500, rooms: 100, events: 2_000, bytes: 2 * 1_024 * 1_024, partEvents: 2_000, partBytes: 2 * 1_024 * 1_024,
        receiptGroup: 2_000)

    /// A budget with every bound positive.
    package init(
        toDeviceEvents: Int, rooms: Int, events: Int, bytes: Int, partEvents: Int, partBytes: Int, receiptGroup: Int
    ) throws(SegmentBudgetError) {
        guard [toDeviceEvents, rooms, events, bytes, partEvents, partBytes, receiptGroup].allSatisfy({ $0 > 0 }) else {
            throw .notPositive
        }
        self.init(
            validated: toDeviceEvents, rooms: rooms, events: events, bytes: bytes, partEvents: partEvents, partBytes: partBytes,
            receiptGroup: receiptGroup)
    }

    /// A budget whose bounds are known to be positive.
    private init(validated toDeviceEvents: Int, rooms: Int, events: Int, bytes: Int, partEvents: Int, partBytes: Int, receiptGroup: Int) {
        self.toDeviceEvents = toDeviceEvents
        self.rooms = rooms
        self.events = events
        self.bytes = bytes
        self.partEvents = partEvents
        self.partBytes = partBytes
        self.receiptGroup = receiptGroup
    }

    /// The stream layout whose state arrays are partitioned at this budget's part bounds, so a room's state array
    /// larger than one part is never materialised whole (backbone 2.1).
    package var streamLayout: JSONStreamLayout {
        guard partEvents != Self.standard.partEvents || partBytes != Self.standard.partBytes,
            let budget = try? PartBudget(maxElements: partEvents, maxBytes: partBytes)
        else {
            return .syncResponse
        }
        return JSONStreamLayout(fanOutKey: "rooms", partitionPaths: JSONStreamLayout.syncResponse.partitionPaths, partBudget: budget)
    }
}

/// Why a segment budget was refused.
package enum SegmentBudgetError: Error, Sendable, Equatable {
    /// A bound was zero or negative.
    case notPositive
}
