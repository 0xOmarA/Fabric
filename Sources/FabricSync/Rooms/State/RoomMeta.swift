package import FabricCore
package import FabricStore

/// What `room_meta` says about one room: the user's own membership, the epochs, the live end and both
/// coverages (DC 3.2, 6.7, 6.8, 9.1).
///
/// Read inside the transaction that applies the room's delta, so the membership machine decides against the
/// value the same commit replaces.
///
/// ```swift
/// switch try RoomMetaStore.presence(of: nid, in: txn) {
/// case .unseen: ...
/// case .known(let meta): meta.ownMembership ...
/// }
/// ```
package struct RoomMeta: Sendable, Equatable {
    /// The user's own membership.
    package let ownMembership: OwnMembership
    /// Transitions into an active membership so far.
    package let membershipEpoch: MembershipEpoch
    /// The room's work generation.
    package let roomEpoch: RoomEpoch
    /// Whether the live end follows the stream.
    package let live: LiveEnd
    /// How much of the current state is held.
    package let stateCoverage: RoomStateCoverage
    /// Whether the member list is complete.
    package let memberCoverage: Completeness

    /// Metadata from its parts.
    package init(
        ownMembership: OwnMembership, membershipEpoch: MembershipEpoch, roomEpoch: RoomEpoch, live: LiveEnd,
        stateCoverage: RoomStateCoverage, memberCoverage: Completeness
    ) {
        self.ownMembership = ownMembership
        self.membershipEpoch = membershipEpoch
        self.roomEpoch = roomEpoch
        self.live = live
        self.stateCoverage = stateCoverage
        self.memberCoverage = memberCoverage
    }
}

/// Whether a room's live end is continuous with the stream (`live_state`, `live_epoch`; DC 6.8).
package enum LiveEnd: Sendable, Hashable {
    /// Closed by a gap: the next batch is appended after one.
    case sealed
    /// Continuous within this continuity epoch (`sync_position.continuity_epoch`).
    case continuous(continuityEpoch: Int64)

    /// Decodes the two columns; a state whose epoch column disagrees is `corruptRow(.outOfRange)`.
    static func decode(_ row: borrowing RowCursor, state: Int32, epoch: Int32) throws(StoreFailure) -> LiveEnd {
        switch (try row.code(LiveState.self, state), try row.optionalInt64(epoch)) {
        case (.sealed, .none): return .sealed
        case (.continuous, .some(let value)): return .continuous(continuityEpoch: value)
        case (.sealed, .some), (.continuous, .none): throw row.failure(epoch, .outOfRange)
        }
    }
}

/// Whether the store has seen a room.
package enum RoomPresence: Sendable, Equatable {
    /// No `room_meta` row: the room was never applied.
    case unseen
    /// The room's metadata.
    case known(RoomMeta)
}

/// Reading and writing the membership machine's columns of `room_meta`.
package enum RoomMetaStore {
    /// The room's metadata in this transaction or snapshot.
    package static func presence<T: RoomStateQuerying & ~Copyable>(of room: RoomNid, in txn: borrowing T) throws(StoreFailure)
        -> RoomPresence
    {
        try txn.query(RoomMetaSQL.byRoom, Parameters(room)).first.map { RoomPresence.known($0.meta) } ?? .unseen
    }

    /// The room's metadata, creating the row of a room seen for the first time: no active membership yet,
    /// epochs at zero, a sealed live end, state stale and members not loaded, so the first transition and the
    /// first snapshot write their values over it.
    static func ensureRow(_ presence: RoomPresence, room: RoomId, nid: RoomNid, commit: CommitSeq, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomMeta
    {
        switch presence {
        case .known(let meta):
            return meta
        case .unseen:
            let meta = RoomMeta(
                ownMembership: .left, membershipEpoch: .initial, roomEpoch: .initial, live: .sealed,
                stateCoverage: .stale(.epochChanged, since: commit), memberCoverage: .partial(.notYetLoaded))
            try insert(meta, room: room, nid: nid, commit: commit, in: &txn)
            return meta
        }
    }

    /// Creates the row of a public room the account reads without joining (`OwnMembership.outsider`): epochs at zero, a
    /// sealed live end (no stream ever reaches it), state stale until its snapshot is written, members not loaded.
    static func insertOutsider(room: RoomId, nid: RoomNid, commit: CommitSeq, in txn: inout WriteTransaction) throws(StoreFailure) {
        let meta = RoomMeta(
            ownMembership: .outsider, membershipEpoch: .initial, roomEpoch: .initial, live: .sealed,
            stateCoverage: .stale(.epochChanged, since: commit), memberCoverage: .partial(.notYetLoaded))
        try insert(meta, room: room, nid: nid, commit: commit, in: &txn)
    }

    /// Creates the row of a room seen for the first time; the live end starts sealed.
    private static func insert(_ meta: RoomMeta, room: RoomId, nid: RoomNid, commit: CommitSeq, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(
            RoomMetaSQL.insert,
            Parameters(
                nid, meta.ownMembership, meta.membershipEpoch.value, meta.roomEpoch.value, meta.stateCoverage.code,
                meta.stateCoverage.staleReason, meta.stateCoverage.commit, MemberCompleteness.code(of: meta.memberCoverage),
                MemberCompleteness.commit(of: meta.memberCoverage, otherwise: commit),
                MemberCompleteness.reasonCode(of: meta.memberCoverage), commit),
            effect: .changes([.membership: [.room(room)]]))
    }

    /// Writes the own membership and both epochs.
    static func updateMembership(
        _ membership: OwnMembership, membershipEpoch: MembershipEpoch, roomEpoch: RoomEpoch, room: RoomId, nid: RoomNid,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            RoomMetaSQL.updateMembership, Parameters(membership, membershipEpoch.value, roomEpoch.value, nid),
            effect: .changes([.membership: [.room(room)]]))
    }

    /// Seals the live end.
    static func seal(room: RoomId, nid: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RoomMetaSQL.updateSeal, Parameters(nid), effect: .changes([.timeline: [.room(room)]]))
    }

    /// Writes the state coverage.
    static func updateStateCoverage(_ coverage: RoomStateCoverage, room: RoomId, nid: RoomNid, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(
            RoomMetaSQL.updateStateCoverage, Parameters(coverage.code, coverage.staleReason, coverage.commit, nid),
            effect: .changes([.roomState: [.room(room)]]))
    }

    /// Writes the member coverage; `commit` is the commit establishing a partial value.
    static func updateMemberCoverage(
        _ coverage: Completeness, commit: CommitSeq, room: RoomId, nid: RoomNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            RoomMetaSQL.updateMemberCoverage,
            Parameters(
                MemberCompleteness.code(of: coverage), MemberCompleteness.commit(of: coverage, otherwise: commit),
                MemberCompleteness.reasonCode(of: coverage), nid),
            effect: .changes([.membership: [.room(room)]]))
    }

    /// Records that the stream touched the room in this commit.
    static func touch(nid: RoomNid, commit: CommitSeq, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RoomMetaSQL.touchStream, Parameters(commit, nid), effect: .bookkeeping)
    }
}

/// Decoding the state coverage columns.
extension RoomStateCoverage {
    /// Decodes the three coverage columns; a reason present iff stale, else `corruptRow(.outOfRange)`.
    static func decode(_ row: borrowing RowCursor, code: Int32, reason: Int32, commit: Int32) throws(StoreFailure)
        -> RoomStateCoverage
    {
        let coverage = try row.code(StateCoverage.self, code)
        let rawReason = try row.optionalInt64(reason)
        let established = try StoredCommit.decode(row, commit)
        switch (coverage, rawReason) {
        case (.summaryTypes, .none):
            return .summaryTypes(asOf: established)
        case (.full, .none):
            return .full(asOf: established)
        case (.stale, .some(let raw)):
            guard let stale = StaleReason(rawValue: raw) else {
                throw row.failure(reason, .unknownCode(raw))
            }
            return .stale(stale, since: established)
        case (.summaryTypes, .some), (.full, .some), (.stale, .none):
            throw row.failure(reason, .outOfRange)
        }
    }
}

/// The member coverage columns as backbone 5.5's `Completeness`.
enum MemberCompleteness {
    /// Decodes the three columns; a reason present iff partial, else `corruptRow(.outOfRange)`.
    static func decode(_ row: borrowing RowCursor, code: Int32, commit: Int32, reason: Int32) throws(StoreFailure)
        -> Completeness
    {
        let coverage = try row.code(MemberCoverage.self, code)
        let established = try StoredCommit.decode(row, commit)
        switch (coverage, try row.optionalInt64(reason)) {
        case (.complete, .none):
            return .complete(asOf: established)
        case (.partial, .some(let raw)):
            guard let unknown = UnknownReasonCode.reason(of: raw) else {
                throw row.failure(reason, .unknownCode(raw))
            }
            return .partial(unknown)
        case (.complete, .some), (.partial, .none):
            throw row.failure(reason, .outOfRange)
        }
    }

    /// The coverage code.
    static func code(of completeness: Completeness) -> MemberCoverage {
        switch completeness {
        case .complete: .complete
        case .partial: .partial
        }
    }

    /// The establishing commit: the completeness's own, or `fallback` for a partial value, which carries none.
    static func commit(of completeness: Completeness, otherwise fallback: CommitSeq) -> CommitSeq {
        switch completeness {
        case .complete(let commit): commit
        case .partial: fallback
        }
    }

    /// The reason code: present iff partial.
    static func reasonCode(of completeness: Completeness) -> Int64? {
        switch completeness {
        case .complete: nil
        case .partial(let reason): UnknownReasonCode.code(of: reason)
        }
    }
}
