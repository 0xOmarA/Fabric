package import FabricJSON

/// The bounds of one transaction of a sync response (backbone 2.1 `SegmentBudget`, 2.2; DC 6.4).
///
/// A head segment holds at most 500 to-device events, read as one part of their array (so never more than a state
/// part's 2 MiB of them); a room segment at most 100 rooms, 250 events (timeline and state together) or 256 KiB of
/// event bytes, whichever comes first; a room whose delta exceeds the room bounds on
/// its own is applied in state parts of at most 2,000 state events or 2 MiB of their bytes (and other users'
/// receipts in groups of 2,000) followed by its final part. These bounds keep every sync transaction under the
/// 200 ms segment target by construction, whatever the server sends (attacks R1-P3, R2-PERFORMANCE-01).
///
/// Backbone 2.1 first set the room segment at 2,000 events or 2 MiB. Applied by the agent role, whose ledger,
/// search, relation and unread projections run in every room transaction, a catch-up timeline event costs about
/// 0.15 to 0.2 ms, so a unit of 2,000 of them took 270 to 340 ms (BB-A22's 1,500 rooms of 20 messages), and 500
/// of them 100 ms, up to 250 ms while the presentation reconciler worked beside the writer. At 250 events or
/// 256 KiB a unit commits in about 50 ms (DC 17's p50 target is 40 ms) with room for that contention, and holds an
/// eighth of the old unit's documents, bytes and decoded events. The head's to-device events are read one head
/// segment's part at a time, so a backlog of 3,000 room keys (about 5 MB of Olm ciphertext) is held 500 events at a
/// time instead of whole for the entire response (BB 10.5 change, recorded in BB 10.6). State
/// parts keep their bounds: a part's events are state upserts without timeline projections (45 to 85 ms per 2,000
/// members, about 4 MB, within DC 17's 8 MB).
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
        validated: 500, rooms: 100, events: 250, bytes: 256 * 1_024, partEvents: 2_000, partBytes: 2 * 1_024 * 1_024,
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

    /// The bound of one part of a response's `to_device.events` array, which is one head segment: at most
    /// `toDeviceEvents` events or `partBytes` of them (a single larger event forms a part alone). Both bounds are
    /// positive by construction, so the state-part bound never stands in.
    var toDevicePart: PartBudget {
        (try? PartBudget(maxElements: toDeviceEvents, maxBytes: partBytes)) ?? .statePart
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
