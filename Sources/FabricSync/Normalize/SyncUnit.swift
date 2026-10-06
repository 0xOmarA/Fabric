package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// One transaction's worth of a normalised sync response (backbone 2.1 "Normalise to prepare", 2.2; DC 6.4).
///
/// The normaliser turns a response into units in application order: head units, room units and the state parts of
/// oversized rooms, each applied by one fenced transaction; only the last unit (`finality == .final`) advances the
/// position (Law 1). A unit carries FabricProtocol's segment parts (`HeadSegment`, `RoomDelta`, `RoomStatePart`)
/// plus what only DC needs: each room's received bytes for a quarantine row, the rooms whose section was too
/// defective to read, and the scope a state part is applied with. When the head and the first room segment fit
/// one budget they share one unit, so the common incremental response stays one transaction (backbone 2.1).
///
/// ```swift
/// while let unit = try cursor.next() {
///     try await applier.apply(unit, ...)        // one transaction
///     if case .final = unit.finality { ... }    // the position moved
/// }
/// ```
package struct SyncUnit: Sendable {
    /// The unit's position in its response, from 0 (`BatchSegment` index).
    package let index: Int
    /// Whether it is the response's last unit.
    package let finality: SegmentFinality
    /// What the unit applies.
    package let content: SyncUnitContent

    /// A unit from its parts.
    package init(index: Int, finality: SegmentFinality, content: SyncUnitContent) {
        self.index = index
        self.finality = finality
        self.content = content
    }

    /// The `BatchSegment` of `CommitOrigin.syncBatch` for this unit.
    package var batchSegment: BatchSegment {
        switch finality {
        case .final: .final(index: index)
        case .intermediate: .partial(index: index)
        }
    }

    /// The events and bytes the unit applies, for the per-segment log (DC 17).
    package var eventCount: Int {
        switch content {
        case .head(let head): head.segment.toDevice.count
        case .rooms(let head, let rooms): (head?.segment.toDevice.count ?? 0) + rooms.reduce(0) { $0 + $1.eventCount }
        case .statePart(let part): part.part.eventCount
        }
    }
}

/// What one unit applies.
package enum SyncUnitContent: Sendable {
    /// Head sections only: to-device events, and with the last head portion the key metadata and account data.
    case head(HeadUnit)
    /// Whole rooms or the final parts of oversized rooms, in application order, with the head merged when both fit
    /// one budget.
    case rooms(HeadUnit?, [UnitRoom])
    /// One state part of an oversized room, applied before the unit holding the room's final part.
    case statePart(StatePartUnit)
}

/// The head sections a unit applies.
package struct HeadUnit: Sendable {
    /// The sections.
    package let segment: HeadSegment
    /// Whether key metadata and account data travel with this portion.
    package let portion: HeadPortion
    /// Every to-device event of the whole response, which tells EI whether the backlog is drained (EI 1.13).
    package let responseToDeviceCount: Int

    /// A head unit from its parts.
    package init(segment: HeadSegment, portion: HeadPortion, responseToDeviceCount: Int) {
        self.segment = segment
        self.portion = portion
        self.responseToDeviceCount = responseToDeviceCount
    }
}

/// Which portion of the head a head unit is: to-device events strictly first, then key metadata and account data
/// with the last portion (backbone 2.2 steps 2 to 4).
package enum HeadPortion: Sendable, Equatable {
    /// To-device events only; more head follows.
    case toDeviceOnly
    /// The last portion: its to-device events, then the key metadata, then the account data.
    case complete
}

/// One room of a room unit.
package enum UnitRoom: Sendable {
    /// A readable room: its delta (whole, or the final part of a room applied in state parts) and its bytes.
    case delta(RoomUnit)
    /// A room whose section is structurally defective: quarantined behind a gap (DC 6.9).
    case malformed(MalformedRoom)

    /// The room.
    package var room: RoomId {
        switch self {
        case .delta(let unit): unit.delta.room
        case .malformed(let malformed): malformed.room
        }
    }

    /// The events the room applies in this unit.
    package var eventCount: Int {
        switch self {
        case .delta(let unit): unit.delta.timeline.events.count + unit.delta.state.block.events.count
        case .malformed: 0
        }
    }
}

/// A readable room of a room unit.
package struct RoomUnit: Sendable {
    /// The normalised delta.
    package let delta: RoomDelta
    /// The room's received bytes (partitioned state arrays read as `[]`), kept for a quarantine row.
    package let raw: RawJSON
    /// Whether the delta is the whole room or the final part after state parts.
    package let shape: RoomShape

    /// A room unit from its parts.
    package init(delta: RoomDelta, raw: RawJSON, shape: RoomShape) {
        self.delta = delta
        self.raw = raw
        self.shape = shape
    }
}

/// Whether a delta is a whole room or the final part of an oversized one (backbone 2.1).
package enum RoomShape: Sendable, Equatable {
    /// The room's whole delta in one transaction.
    case whole
    /// The final part, after this many state parts.
    case finalPart(afterParts: Int)
}

/// A room section that could not be read (`SyncSectionView.malformed`).
package struct MalformedRoom: Sendable {
    /// The room.
    package let room: RoomId
    /// The section it appeared in.
    package let group: MembershipGroup
    /// Its bytes.
    package let raw: RawJSON
    /// Why it could not be read.
    package let error: JSONDecodingError
    /// The request's timeline limit, for the empty delta its quarantine records.
    package let limit: TimelineLimit

    /// A malformed room from its parts.
    package init(room: RoomId, group: MembershipGroup, raw: RawJSON, error: JSONDecodingError, limit: TimelineLimit) {
        self.room = room
        self.group = group
        self.raw = raw
        self.error = error
        self.limit = limit
    }
}

/// One state part with the scope of its room's whole state block (DC 6.4 step 5a): the create event of a large
/// join travels in the first part, so only the normaliser, which reads the whole block, can apply D24.
package struct StatePartUnit: Sendable {
    /// The part.
    package let part: RoomStatePart
    /// The scope of the room's whole block.
    package let scope: SnapshotScope

    /// A state part unit from its parts.
    package init(part: RoomStatePart, scope: SnapshotScope) {
        self.part = part
        self.scope = scope
    }
}

/// The state block of a state update, whichever semantics it has.
extension RoomStateUpdate {
    /// The block.
    package var block: StateBlock {
        switch self {
        case .after(let block, _), .beforeThenTimeline(let block, _): block
        }
    }

    /// The scope.
    package var scope: SnapshotScope {
        switch self {
        case .after(_, let scope), .beforeThenTimeline(_, let scope): scope
        }
    }
}

/// The number of events of a state part.
extension RoomStatePart {
    /// The part's state events and receipts.
    package var eventCount: Int {
        let events =
            switch self.events {
            case .roomState(let events): events.count
            case .stripped(let events): events.count
            }
        return events + othersReceipts.count
    }
}
