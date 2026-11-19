package import FabricCore
package import FabricJSON
package import FabricRichText
package import FabricStore
internal import os

/// The summary projection (DC 10.1, backbone 2.3): one `room_summary` row per known room (name, avatar, kind,
/// directness, encryption, latest item and preview, activity key, send-queue state, tags, upgrade links,
/// health) and the room's disambiguated member names in `member_display`.
///
/// It runs at the `perRoom` stage on `roomState`, `membership`, `timeline`, `decryption`, `relations`,
/// `redactions`, `outgoing` and `accountData`, and marks `summary`, which the room-list order, the space graph,
/// PN's ledger and search read at later stages. For every room named by a dirty scope it recomputes the row:
/// the state-derived parts in full (a handful of point reads), the latest item through the maintained pointer
/// (`LatestEventPointer`), the activity key from what this commit placed (DC 10.4), and member names only for
/// names a changed member touches (`MemberDisplay`). The pointer and the activity key read the commit's changed
/// events through one `ChangedCandidates`, which decides each event's candidacy at most once and stops at the
/// first candidate, so a room pays for one preview however many messages a catch-up segment placed in it. A row
/// is written only when it differs.
///
/// A room whose computation meets damaged rows (`corruptRow`) gets a row with `health = degraded` and fallback
/// values instead of failing the batch, so one bad room never empties the list (C88).
///
/// A repair rebuilds a room in chunks (`ChunkedRoomRebuild`, DC 6.9): the member names a batch of members at a
/// time in user order, then the summary row with the last chunk, so a room of 20,000 members is never
/// recomputed in one transaction.
///
/// Input contract with the writers of primary data (DC 4.3, 4.2): a changed event marks its input at
/// `.event(room, event)` (placement, decryption, relations, redactions), which is what moves the latest item;
/// account data that changes a room's directness, tags or ignored inviter marks `accountData` at `.room(id)`
/// (the writer's diff names the rooms, so an `.account` mark alone recomputes nothing here).
///
/// ```swift
/// let registry = try ProjectionRegistry([
///     RelationsIndex(ownUser: me, plaintext: payloads),
///     RoomSummary(ownUser: me, plaintext: payloads, previewWords: words),
/// ])
/// ```
package struct RoomSummary: Projection {
    /// `RoomSummary`.
    package static let name = ProjectionName("RoomSummary")
    /// Per-room aggregates.
    package static let stage = ProjectionStage.perRoom
    /// The inputs of DC 4.2.
    package static let inputs: Set<InputKind> = [
        .roomState, .membership, .timeline, .decryption, .relations, .redactions, .outgoing, .accountData, .health,
    ]
    /// Room summaries.
    package static let output = InputKind.summary

    /// The account's user.
    private let ownUser: UserId
    /// The latest-event pointer with its candidacy reads.
    private let pointer: LatestEventPointer

    /// The projection for `ownUser`'s store, reading decrypted payloads from `plaintext` and inserting
    /// `previewWords` (localised by the caller from FabricStrings) into previews, scanning for the latest item within
    /// `limits` (`standard` in production; `LatestEventScanJob` must be given the same).
    package init(
        ownUser: UserId, plaintext: any RelationPlaintextSource, previewWords: ProjectionVocabulary, limits: LatestEventLimits = .standard
    ) {
        self.ownUser = ownUser
        pointer = LatestEventPointer(reading: LatestEventReading(ownUser: ownUser, plaintext: plaintext, words: previewWords), limits: limits)
    }

    /// Recomputes the rooms named by the dirty scopes (DC 4.1, O(changed rows)).
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let commit = try PendingCommit.read(in: txn)
        let marks = SummaryScopes(dirty)
        for room in marks.rooms {
            try summarise(room, marks: marks, commit: commit, in: &txn)
        }
    }

    /// Rewrites the scope's room from primary data (repair and the audit); the activity key, which records
    /// when the room was last bumped and cannot be derived from current rows, is kept.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let roomId) = scope.room, let room = try summaryRoom(roomId, in: txn) else {
            return
        }
        let scopes: Set<DirtyScope> = [.room(roomId)]
        try MemberDisplay.rebuild(room: room.nid, scopes: scopes, in: &txn)
        let old = try Self.stored(room.nid, in: txn)
        let value = try computedValue(room, names: .stored, activity: old?.activity ?? .neverBumped, in: txn)
        try RoomSummaryWrite.put(value, scopes: scopes, in: &txn)
    }

    /// The digest of what `rebuild` would write for the scope's room.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .inside(let roomId) = scope.room, let room = try summaryRoom(roomId, in: snapshot) else {
            return SummaryDigest.of(nil, names: [:])
        }
        let names = try MemberDisplay.computed(room: room.nid, in: snapshot)
        let stored = try Self.stored(room.nid, in: snapshot)
        let value = try computedValue(room, names: .computed(names), activity: stored?.activity ?? .neverBumped, in: snapshot)
        return SummaryDigest.of(value, names: names)
    }

    /// The digest of the rows stored for the scope's room.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .inside(let roomId) = scope.room, case .interned(let nid) = try snapshot.lookup(roomId) else {
            return SummaryDigest.of(nil, names: [:])
        }
        let value = try snapshot.query(StoredRoomSummaryQuery.ofRoom, nid).first?.value(in: snapshot)
        return SummaryDigest.of(value, names: try MemberDisplay.stored(room: nid, in: snapshot))
    }

    /// Recomputes one room's row incrementally and writes it when it changed.
    private func summarise(_ roomId: RoomId, marks: SummaryScopes, commit: CommitSeq, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard let room = try summaryRoom(roomId, in: txn) else {
            return
        }
        let scopes: Set<DirtyScope> = [.room(roomId)]
        let old = try Self.stored(room.nid, in: txn)
        let value = try incrementalValue(room, old: old, marks: marks, commit: commit, scopes: scopes, in: &txn)
        guard value != old else {
            return
        }
        try RoomSummaryWrite.put(value, scopes: scopes, in: &txn)
    }

    /// The room's row after this commit, or its degraded row when its inputs are damaged (C88); brings its
    /// member names up to date and leaves a scan mark when the pointer's bounded scan ran out.
    private func incrementalValue(
        _ room: SummaryRoom, old: SummaryRowValue?, marks: SummaryScopes, commit: CommitSeq, scopes: Set<DirtyScope>,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> SummaryRowValue {
        do {
            if marks.touchesState(room.id) {
                try MemberDisplay.update(room: room.nid, commit: commit, scopes: scopes, in: &txn)
            }
            let changed = try marks.changedEvents(of: room.id, store: txn)
            var changes = try ChangedCandidates.read(changed, of: room.nid, reading: pointer.reading, in: txn)
            let latest = try pointer.next(old: try pointerStart(room.nid, old: old, in: txn), room: room.nid, changes: &changes, in: txn)
            let activity = try ActivityBump.next(old: old?.activity ?? .neverBumped, room: room, changes: &changes, commit: commit, in: txn)
            if case .continueBelow(let key) = latest.scan {
                try LatestEventScanJob.mark(room: room.nid, below: key, in: &txn)
            }
            return try SummaryValueFormula.value(room, names: .stored, latest: latest, activity: activity, in: txn)
        } catch .corruptRow(let location) {
            Log.sync.error(
                "summary of \(room.id.rawValue, privacy: .private(mask: .hash)) degraded: \(location.column, privacy: .public)")
            return SummaryValueFormula.degraded(room, keeping: old)
        }
    }

    /// Where the latest-event pointer starts from: the stored pointer, or none when this transaction wrote the room's
    /// `m.tag`, which decides whether its server notices are candidates (DC 9.9, 10.3), or the account's
    /// `m.ignored_user_list`, which decides whether a sender's messages are: a notice or an unignored user's message
    /// newer than the stored pointer may have become a candidate, and the pointed message may have stopped being one, so
    /// the pointer is found again by the bounded scan from the newest item. The ignore list's write marks every room
    /// whose preview a changed user can decide (`IgnoredUserList.replace`), and only marked rooms are summarised. The
    /// account's or the room's `app.fabric.activity_lines` likewise decides whether an invitation or an unsupported line
    /// is (`PreviewActivityLines`; a global write that changes it marks every summarised room).
    private func pointerStart(_ room: RoomNid, old: SummaryRowValue?, in txn: borrowing WriteTransaction) throws(StoreFailure) -> LatestItem {
        guard let old, try !ServerNoticeRoom.tagWritten(room: room, in: txn), try !IgnoredUserList.written(in: txn),
            try !PreviewActivityLines.written(room: room, in: txn)
        else {
            return .none
        }
        return old.latest
    }

    /// The full value of `room` from primary data, carrying `activity`.
    private func computedValue<Store: SummaryReading & ~Copyable>(
        _ room: SummaryRoom, names: MemberNameSource, activity: ActivityKey, in store: borrowing Store
    ) throws(StoreFailure) -> SummaryRowValue {
        do {
            let latest = try pointer.select(room: room.nid, in: store)
            return try SummaryValueFormula.value(room, names: names, latest: latest, activity: activity, in: store)
        } catch .corruptRow {
            let stored = try Self.stored(room.nid, in: store)
            return SummaryValueFormula.degraded(room, keeping: stored)
        }
    }

    /// The room with its metadata, or nil for a room the store has no `room_meta` row for.
    private func summaryRoom<Store: SummaryReading & ~Copyable>(_ roomId: RoomId, in store: borrowing Store) throws(StoreFailure)
        -> SummaryRoom?
    {
        guard case .interned(let nid) = try store.lookup(roomId), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: store)
        else {
            return nil
        }
        let accountNid: UserNid? =
            switch try store.lookup(ownUser) {
            case .interned(let user): user
            case .notInterned: nil
            }
        return SummaryRoom(nid: nid, id: roomId, account: ownUser, accountNid: accountNid, meta: meta)
    }

    /// The room's stored row; a row that no longer reads is treated as absent so the recomputed row replaces
    /// it, and every other failure propagates.
    private static func stored<Store: SummaryReading & ~Copyable>(_ room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> SummaryRowValue?
    {
        do {
            return try store.query(StoredRoomSummaryQuery.ofRoom, room).first?.value(in: store)
        } catch .corruptRow {
            return nil
        }
    }
}

extension RoomSummary: ChunkedRoomRebuild {
    /// The last member whose name a chunk wrote.
    package typealias RebuildCursor = SummaryRebuildCursor

    /// Rewrites the names of the members after `position` until `budget` is spent; the chunk that writes the
    /// last name also writes the summary row, keeping the activity key as `rebuild` does.
    package func rebuildChunk(
        of roomId: RoomId, from position: RoomRebuildPosition<SummaryRebuildCursor>, within budget: RoomRebuildBudget,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomRebuildChunk<SummaryRebuildCursor> {
        guard let room = try summaryRoom(roomId, in: txn) else {
            return .finished
        }
        let scopes: Set<DirtyScope> = [.room(roomId)]
        let after: UserNid? =
            switch position {
            case .start: nil
            case .resume(let cursor): cursor.lastMember
            }
        switch try MemberDisplay.rebuildChunk(room: room.nid, after: after, within: budget, scopes: scopes, in: &txn) {
        case .more(let last):
            return .more(SummaryRebuildCursor(lastMember: last))
        case .finished:
            let old = try Self.stored(room.nid, in: txn)
            let value = try computedValue(room, names: .stored, activity: old?.activity ?? .neverBumped, in: txn)
            try RoomSummaryWrite.put(value, scopes: scopes, in: &txn)
            return .finished
        }
    }
}

/// Where a chunked rebuild of a room's summary stands: the last member whose name is written, persisted in
/// the repair's payload as the member's integer.
package struct SummaryRebuildCursor: Sendable, Hashable, JSONCodable {
    /// The member.
    let lastMember: UserNid

    /// A cursor after `lastMember`.
    init(lastMember: UserNid) {
        self.lastMember = lastMember
    }

    /// Decodes the integer; one that is not a valid user integer is a violation.
    package init(json: JSONView) throws(JSONDecodingError) {
        do {
            lastMember = try UserNid(try json.int64())
        } catch {
            throw TaggedJSON.violation("summaryRebuildCursor")
        }
    }

    /// Encodes the integer.
    package func jsonValue() -> JSONValue {
        lastMember.value.jsonValue()
    }
}
