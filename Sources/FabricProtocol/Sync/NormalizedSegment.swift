package import FabricCore
package import FabricJSON

/// One transaction's worth of a normalised sync response: the boundary between DC's normaliser and the
/// prepare stage and `CryptoIngest` (backbone 2.1, 2.2; EI D2 and R6).
///
/// A response becomes head segments, room segments and, for oversized rooms, state parts; each is applied
/// by one fenced transaction in that order, and only the final segment advances the position (Law 1).
/// FabricProtocol defines the shape; FabricSync builds it within `SegmentBudget`.
///
/// ```swift
/// switch segment.part {
/// case .head(let head): ...            // to-device, key metadata, account data
/// case .rooms(let deltas): ...         // whole rooms, final parts
/// case .roomStatePart(let part): ...   // a state part of an oversized room
/// }
/// ```
package struct NormalizedSegment: Sendable, Equatable {
    /// How the request relates to the stored stream: carries `since` for incremental requests.
    package let continuity: SyncContinuity
    /// The response's `next_batch`, stored by the final segment.
    package let nextBatch: SyncToken
    /// Which request of the acknowledging stream this is (classification evidence, backbone 2.3).
    package let kind: SyncBatchKind
    /// The store's commit sequence when the request was issued (EI R6, DC 6.5 "stream wins").
    package let issuedAtCommit: CommitSeq
    /// Whether this is the response's final segment.
    package let finality: SegmentFinality
    /// The segment's content.
    package let part: SegmentPart

    /// A segment from its parts.
    package init(
        continuity: SyncContinuity, nextBatch: SyncToken, kind: SyncBatchKind, issuedAtCommit: CommitSeq, finality: SegmentFinality,
        part: SegmentPart
    ) {
        self.continuity = continuity
        self.nextBatch = nextBatch
        self.kind = kind
        self.issuedAtCommit = issuedAtCommit
        self.finality = finality
        self.part = part
    }

    /// The request's `since`, which every segment checks against the stored position (backbone 2.2).
    package var since: SyncToken? {
        switch continuity {
        case .incremental(let since): since
        case .initial: nil
        }
    }
}

/// How a sync request relates to the stream the store holds (EI D2: `.incremental`, `.initial(previous:)`).
package enum SyncContinuity: Sendable, Equatable {
    /// A request carrying `since`, the stored position.
    case incremental(since: SyncToken)
    /// A request without `since` that starts a stream; `previous` is the last committed token of an older
    /// stream when one is known, so EI can ask `/keys/changes` for the gap instead of re-querying every list.
    /// DC never knows one today: its continuity reset (DC 6.8, a filter change included) clears the token and
    /// marks every list dirty in the same transaction, so it always passes `nil` (CR-W4-7).
    case initial(previous: SyncToken?)
}

/// Whether a segment is the last of its response.
package enum SegmentFinality: Sendable, Equatable {
    /// Not the last: does not advance the position.
    case intermediate
    /// The last: advances the position to `nextBatch`.
    case final
}

/// The content of one segment.
package enum SegmentPart: Sendable, Equatable {
    /// To-device events, key metadata and global account data (backbone 2.2 steps 2 to 4).
    case head(HeadSegment)
    /// Whole rooms, or the final parts of oversized rooms, in application order.
    case rooms([RoomDelta])
    /// One state part of an oversized room, applied before the segment holding the room's final part.
    case roomStatePart(RoomStatePart)
}

/// The head sections of a response.
package struct HeadSegment: Sendable, Equatable {
    /// To-device events in server order (at most 500 per segment).
    package let toDevice: [Decoded<ToDeviceEvent>]
    /// Device lists, one-time key counts and fallback key types.
    package let keyMetadata: KeyMetadata
    /// Global account data, push rules first.
    package let accountData: [Decoded<AccountDataEvent>]

    /// A head segment from its parts.
    package init(toDevice: [Decoded<ToDeviceEvent>], keyMetadata: KeyMetadata, accountData: [Decoded<AccountDataEvent>]) {
        self.toDevice = toDevice
        self.keyMetadata = keyMetadata
        self.accountData = accountData
    }
}

/// One state part of an oversized room (backbone 2.1): state events and other users' receipts only.
package struct RoomStatePart: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// The membership section the room appeared in.
    package let membership: MembershipGroup
    /// The part's position among the room's parts, from 0; the first part marks coverage as being applied.
    package let index: Int
    /// The part's state events.
    package let events: StatePartEvents
    /// Other users' receipts carried with the part (presentation only).
    package let othersReceipts: [Decoded<ReceiptEntry>]

    /// A state part from its parts.
    package init(room: RoomId, membership: MembershipGroup, index: Int, events: StatePartEvents, othersReceipts: [Decoded<ReceiptEntry>]) {
        self.room = room
        self.membership = membership
        self.index = index
        self.events = events
        self.othersReceipts = othersReceipts
    }
}
