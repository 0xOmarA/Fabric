package import FabricJSON

/// The bounds of one transaction of a sync response (backbone 2.1 `SegmentBudget`, 2.2; DC 6.4).
///
/// A head segment holds at most 100 to-device events, read as one part of their array (so never more than a state
/// part's 512 KiB of them); a room segment at most 100 rooms, 100 events (timeline and state together) or 128 KiB
/// of event bytes, whichever comes first; a room whose delta exceeds the room bounds on its own is applied in state
/// parts of at most 500 state events or 512 KiB of their bytes (and other users' receipts in groups of 500)
/// followed by its final part. These bounds keep every sync transaction under the 200 ms segment target by
/// construction, whatever the server sends (attacks R1-P3, R2-PERFORMANCE-01).
///
/// Why these values. A unit's work grows with what it applies, and a busy machine stretches that work several
/// times over. Measured in the agent role (whose ledger, search, relation and unread projections run in every room
/// transaction) during BB-A22: a room unit of 250 catch-up events did about 40 ms of work and up to 580 ms under
/// contention; a head unit of 500 Olm-encrypted room keys about 75 ms and up to 240 ms; a state part of 2,000
/// members 60 to 160 ms and up to 310 ms. At 100 events, 100 room keys and 500 members a unit does about 15 ms of
/// work (a state part measured 12 ms under the same contention), well under a fifth of the target, and holds a
/// fraction of the old units' documents, bytes and decoded events. Backbone 2.1 first set 500 to-device events,
/// 2,000 events or 2 MiB per room segment (an earlier change lowered it to 250 events or 256 KiB) and 2,000 events
/// or 2 MiB per state part (BB 10.5 changes, recorded in BB 10.6). The bounds stay fixed values; a large response costs more commits (a 40,000-member join is 80 state parts
/// instead of 20), each a few milliseconds of fixed cost. What no bound can remove is the commit's own flush,
/// which another process's disk traffic can stretch.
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
    /// The most bytes one room section of a response may hold outside its partitioned state arrays (hostile-input audit
    /// A11): 32 MiB. Such a section is parsed whole, at about ten times its size in memory, so a server cannot make one
    /// room's timeline cost gigabytes; a real section is a timeline of at most the filter's limit (100 events of at most
    /// 64 KiB is 6.4 MiB) with its receipts and account data. A larger one is quarantined unread, as a defective section
    /// is: its timeline is not delivered and the room's gap is filled from `/messages`, whose pages have their own bound
    /// (FabricNet's `ResponseBounds`).
    package let sectionBytes: Int

    /// The fixed production budget of backbone 2.1.
    package static let standard = SegmentBudget(
        validated: 100, rooms: 100, events: 100, bytes: 128 * 1_024, partEvents: 500, partBytes: 512 * 1_024, receiptGroup: 500,
        sectionBytes: 32 << 20)

    /// A budget with every bound positive.
    package init(
        toDeviceEvents: Int, rooms: Int, events: Int, bytes: Int, partEvents: Int, partBytes: Int, receiptGroup: Int,
        sectionBytes: Int = 32 << 20
    ) throws(SegmentBudgetError) {
        guard [toDeviceEvents, rooms, events, bytes, partEvents, partBytes, receiptGroup, sectionBytes].allSatisfy({ $0 > 0 }) else {
            throw .notPositive
        }
        self.init(
            validated: toDeviceEvents, rooms: rooms, events: events, bytes: bytes, partEvents: partEvents, partBytes: partBytes,
            receiptGroup: receiptGroup, sectionBytes: sectionBytes)
    }

    /// A budget whose bounds are known to be positive.
    private init(
        validated toDeviceEvents: Int, rooms: Int, events: Int, bytes: Int, partEvents: Int, partBytes: Int, receiptGroup: Int, sectionBytes: Int
    ) {
        self.sectionBytes = sectionBytes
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
    /// larger than one part is never materialised whole (backbone 2.1). Built from the bounds every time rather than
    /// taken from `JSONStreamLayout.syncResponse`, whose parts are FabricJSON's own 2,000 events or 2 MiB.
    package var streamLayout: JSONStreamLayout {
        guard let budget = try? PartBudget(maxElements: partEvents, maxBytes: partBytes) else {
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
