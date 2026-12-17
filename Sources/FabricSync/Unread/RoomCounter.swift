internal import FabricCore
internal import FabricE2EE
internal import FabricStore

/// Counts the scopes of one room from primary data (DC 11.3, 11.4): the formula both `rebuild` and the
/// incremental path's rescans use, so a rescanned scope equals a rebuilt one by construction.
///
/// A scope is counted by walking it newest first down to its read position (`ScopeWalk`) and classifying
/// every event passed (`UnreadRules`), stopping once more than 1,000 events count (DC 11.4: the scope then
/// reports `atLeast(1000, ...)`). The certainty flags come from the same pass: gaps after the position, the
/// undecryptable events counted, and an own receipt not loaded yet while the room's bootstrap chunk is
/// pending. For the main scope of an unencrypted room in that last state the server's notification counts
/// are the floor of notify and highlight (U1); they never lower a local value and never apply to encrypted
/// rooms (Law 17, C42).
struct RoomCounter: Sendable {
    let room: RoomNid
    /// The walk, with the room's receipt and join terms.
    let walk: ScopeWalk
    /// The classification.
    let rules: UnreadRules
    /// The room's gaps in main, oldest first.
    let gaps: [GapKeyRow]
    /// Whether the room's bootstrap chunk is still pending.
    let bootstrap: RoomBootstrap
    /// The server's counts when the room is confirmed unencrypted, the only rooms they may floor.
    let floor: ServerCountHint?

    /// Counted events at which a scope stops counting and reports a lower bound (DC 11.4).
    static let cap = 1_000

    /// Reads everything counting `room` needs.
    static func prepare<Store: RelationsReading & ~Copyable>(
        room: RoomNid, roomId: RoomId, account: UserId, facts: AccountCountingFacts, plaintext: any RelationPlaintextSource,
        bootstrap: RoomBootstrap, in store: borrowing Store
    ) throws(StoreFailure) -> RoomCounter {
        let walk = try ScopeWalk.prepare(room: room, account: account, markedUnread: .honoured, in: store)
        let rules = try UnreadRules.prepare(
            room: room, roomId: roomId, account: account, own: walk.own, presence: try RoomMetaStore.presence(of: room, in: store),
            facts: facts, plaintext: plaintext, in: store)
        let gaps = try walk.main.map { sequence throws(StoreFailure) in try store.query(UnreadScopeSQL.gaps, sequence) } ?? []
        return RoomCounter(room: room, walk: walk, rules: rules, gaps: gaps, bootstrap: bootstrap, floor: try floor(of: room, in: store))
    }

    /// The server's counts of `room` when they may floor its main scope: the room is confirmed unencrypted and the
    /// server sent them (U1, Law 17).
    static func floor<Store: RelationsReading & ~Copyable>(of room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> ServerCountHint?
    {
        switch try RoomEncryptionStore.encryption(of: room, in: store) {
        case .unencrypted: try store.query(unreadServerHintQuery, room).first?.floor
        case .unknown, .encrypted: nil
        }
    }

    /// The row of `scope`, counted from primary data.
    func count<Store: RelationsReading & ~Copyable>(_ scope: TimelineScope, marked: MarkedUnread, in store: borrowing Store)
        throws(StoreFailure) -> UnreadRow
    {
        var tally = ScopeTally.zero
        var capped = CapState.underCap
        let end = try walk.walk(scope, in: store) { event throws(StoreFailure) in
            guard case .counted(let counted) = try rules.counts(event, in: store) else {
                return .continue
            }
            guard tally.unread < Self.cap else {
                capped = .overCap
                return .stop
            }
            tally.add(counted)
            return .continue
        }
        var flags = Set<CertaintyFlag>()
        let gapsAfterPosition = gapsAfter(end.position)
        if !gapsAfterPosition.isEmpty {
            flags.insert(.gap)
        }
        if tally.undecryptable > 0 {
            flags.insert(.undecryptable)
        }
        if capped == .overCap {
            flags.insert(.capped)
        }
        if bootstrap == .pending, !walk.hasReceipt(for: scope) {
            flags.insert(.ownReceiptUnknown)
            if scope == .main, let floor {
                tally = tally.floored(by: floor)
            }
        }
        return UnreadRow(scope: .timeline(scope), tally: tally, flags: flags, markedUnread: marked, firstGap: gapsAfterPosition.first)
    }

    /// `row`, a row of `scope` over the cap that a page of older history left uncounted (`HistoryPage`), with the gap
    /// facts counting it again gives: a walk over the cap stops before the position, so they are the gaps after the
    /// receipt and join terms, the page having filled or replaced the one the row kept.
    func regapped(_ row: UnreadRow, scope: TimelineScope) -> UnreadRow {
        let after = gapsAfter(walk.bound(for: scope).map(ReadPositionResult.at) ?? .beforeEverything)
        var flags = row.flags
        if after.isEmpty {
            flags.remove(.gap)
        } else {
            flags.insert(.gap)
        }
        return UnreadRow(scope: row.scope, tally: row.tally, flags: flags, markedUnread: row.markedUnread, firstGap: after.first)
    }

    /// The gaps of main after `position`, oldest first.
    func gapsAfter(_ position: ReadPositionResult) -> [GapID] {
        switch position {
        case .beforeEverything: gaps.map(\.gap)
        case .at(let position): gaps.filter { $0.key > position.key }.map(\.gap)
        }
    }
}

/// Whether a count stopped at the cap.
enum CapState: Sendable, Equatable {
    /// Every counted event was counted.
    case underCap
    /// More than the cap count; the scan stopped.
    case overCap
}

/// The total rows of a room: its main row and, of every thread, the replies that mention the user (a highlight in its
/// row), with the uncertainty of each row it takes from (U3); and the followed threads' row alone, which keeps no gap of
/// its own, since nothing adds to it but timeline rows.
///
/// The total is what the sidebar counts and its mention badge reads, as Slack counts a channel (the owner's report R18,
/// lead's decision 2026-11-19): a plain reply in a thread counts nowhere in it, followed or not; it shows as new on its
/// root's replies bar and in the thread, and reading the conversation clears the count. A reply that mentions the user
/// counts wherever it is, until its thread is read. The user follows a thread they wrote the root of or replied in (the
/// thread summary's participation, `followed`), or one with an unread reply that mentions them.
enum RoomTotal {
    /// The total of `rows`, which hold the main row and every thread row of a room: the main timeline, and the mentions
    /// of every thread.
    static func row(of rows: [UnreadRow], followed: Set<EventNid>, marked: MarkedUnread) -> UnreadRow {
        let counted: [UnreadRow] = rows.compactMap { row in
            switch row.scope {
            case .timeline(.main): row
            case .timeline(.thread): row.tally.highlight > 0 ? row.mentionsOnly : nil
            case .roomTotal, .followedThreads: nil
            }
        }
        return sum(counted, as: .roomTotal, marked: marked)
    }

    /// The followed threads' row of `rows`: the sum of the rows of the threads the user follows.
    static func followedRow(of rows: [UnreadRow], followed: Set<EventNid>) -> UnreadRow {
        sum(rows.filter { row in
            if case .timeline(.thread) = row.scope { follows(row, followed: followed) } else { false }
        }, as: .followedThreads, marked: .no)
    }

    /// Whether the user follows the thread of the thread row `row`: they took part in it (`followed`), or an unread
    /// reply in it mentions them.
    static func follows(_ row: UnreadRow, followed: Set<EventNid>) -> Bool {
        guard case .timeline(.thread(let root)) = row.scope else {
            return false
        }
        return followed.contains(root) || row.tally.highlight > 0
    }

    /// The row of `scope` summing `rows`.
    private static func sum(_ rows: [UnreadRow], as scope: UnreadScope, marked: MarkedUnread) -> UnreadRow {
        let tally = rows.reduce(ScopeTally.zero) { $0.adding($1.tally) }
        let flags = rows.reduce(into: Set<CertaintyFlag>()) { $0.formUnion($1.flags) }
        return UnreadRow(scope: scope, tally: tally, flags: flags, markedUnread: marked, firstGap: nil)
    }
}
