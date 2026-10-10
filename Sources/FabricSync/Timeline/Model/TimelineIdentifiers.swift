package import FabricStore

/// A gap row's identity, `timeline_gap.gap_id` (DC 3.3, 7.2).
///
/// Stable for the gap's whole life: coalescing keeps the surviving row's ID (DC 7.3, attack R3-INTEGRITY-04),
/// so presentation anchors and PN's `notify_gap_work` can hold it across merges.
package struct GapID: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The rowid; positive.
    package let value: Int64

    /// Validates a rowid read from storage.
    package init(_ value: Int64) throws(TimelineRowIDError) {
        guard value > 0 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// Orders by rowid.
    package static func < (lhs: GapID, rhs: GapID) -> Bool { lhs.value < rhs.value }

    /// `gap#<n>`; row numbers reveal nothing and log `.public`.
    package var description: String { "gap#\(value)" }
}

/// A timeline sequence's identity, `timeline_sequence.sequence_id`: the room's main sequence or an island
/// (DC 3.3, 7.2).
package struct SequenceID: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// The rowid; positive.
    package let value: Int64

    /// Validates a rowid read from storage.
    package init(_ value: Int64) throws(TimelineRowIDError) {
        guard value > 0 else {
            throw .notPositive(value)
        }
        self.value = value
    }

    /// Orders by rowid.
    package static func < (lhs: SequenceID, rhs: SequenceID) -> Bool { lhs.value < rhs.value }

    /// `sequence#<n>`; row numbers reveal nothing and log `.public`.
    package var description: String { "sequence#\(value)" }
}

/// The direction of a `/messages` request (`dir=b` or `dir=f`) and of the gap fill it serves (DC 7.3, 7.4).
package enum PaginationDirection: Sendable, Hashable {
    /// `dir=b`: from the gap's newer side toward older events, using its `backward_token`.
    case backward
    /// `dir=f`: from the gap's older side toward newer events, using its `forward_token`.
    case forward
}

/// Gap IDs bind as their rowid.
extension GapID: SQLBindable {
    /// Binds the rowid.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(value)
    }
}

/// Sequence IDs bind as their rowid.
extension SequenceID: SQLBindable {
    /// Binds the rowid.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(value)
    }
}

/// Timeline row IDs and event integers read from rows, refusing non-positive values where they are found.
extension RowCursor {
    /// The gap ID at `index`; a non-positive value is `corruptRow(.outOfRange)`.
    package func gapID(_ index: Int32) throws(StoreFailure) -> GapID {
        let raw = try int64(index)
        do {
            return try GapID(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// The thread gap ID at `index` (DC 8.5 `thread_gap`); a non-positive value is `corruptRow(.outOfRange)`.
    package func threadGapID(_ index: Int32) throws(StoreFailure) -> ThreadGapID {
        let raw = try int64(index)
        do {
            return try ThreadGapID(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// The sequence ID at `index`; a non-positive value is `corruptRow(.outOfRange)`.
    package func sequenceID(_ index: Int32) throws(StoreFailure) -> SequenceID {
        let raw = try int64(index)
        do {
            return try SequenceID(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }

    /// The event nid at `index`; a non-positive value is `corruptRow(.outOfRange)`.
    package func eventNid(_ index: Int32) throws(StoreFailure) -> EventNid {
        let raw = try int64(index)
        do {
            return try EventNid(raw)
        } catch {
            throw failure(index, .outOfRange)
        }
    }
}

/// Why a stored integer is not a timeline row ID.
package enum TimelineRowIDError: Error, Sendable, Equatable {
    /// Rowids are positive.
    case notPositive(Int64)
}
