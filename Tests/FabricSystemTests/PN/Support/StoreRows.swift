import FabricCore
import FabricNotify
import FabricTestHarness
import Foundation

/// The unsealed rows of an account store that PN's scenarios inspect, read by the system's `sqlite3` opened
/// read-only (a counterpart that shares no code with Fabric, as the backbone tests read intents): the ledger's
/// candidates, episodes, gap work, alerts and summaries (PN 1.7.1) and DC's counts and receipts. A read takes no lock
/// a host waits on, so a running owner is undisturbed.
struct StoreRows: Sendable {
    /// The account store file.
    let file: URL

    /// The store of `account` in `scenario`'s root.
    init(_ account: SystemAccount, in scenario: SystemScenario) {
        file = scenario.root.appending(path: "accounts/\(account.key.rawValue)/store.sqlite", directoryHint: .notDirectory)
    }

    /// The one-column rows of `query`, as text.
    func values(_ query: String) throws -> [String] {
        try DatabaseWriteLock.values(of: query, in: file)
    }

    /// The single integer `query` selects.
    func integer(_ query: String) throws -> Int64 {
        guard let text = try values(query).last, let value = Int64(text) else {
            throw HarnessFailure.malformed(what: "an integer from the store", reason: query)
        }
        return value
    }

    /// The candidate state codes (`notify_candidate.state`) of `event`, empty when it has no candidate.
    func candidateStates(of event: EventId) throws -> [Int64] {
        try values(
            "SELECT c.state FROM notify_candidate AS c JOIN event_ref AS e ON e.event_nid = c.subject_nid WHERE e.event_id = '\(event.rawValue)'"
        ).compactMap { Int64($0) }
    }

    /// How many candidate rows `events` have in total.
    func candidateCount(of events: [EventId]) throws -> Int64 {
        let list = events.map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try integer(
            "SELECT COUNT(*) FROM notify_candidate AS c JOIN event_ref AS e ON e.event_nid = c.subject_nid WHERE e.event_id IN (\(list))")
    }

    /// How many of `events` hold a timeline slot (main sequence or island): evicted events hold none (DC 16).
    func placedCount(of events: [EventId]) throws -> Int64 {
        let list = events.map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try integer(
            "SELECT COUNT(*) FROM timeline_item AS i JOIN event_ref AS e ON e.event_nid = i.event_nid WHERE e.event_id IN (\(list))")
    }

    /// The candidates of `events` that are shown individually, as placeholders or rings, or summarised (states 4, 5
    /// and 6, and the withdrawn ones that were shown).
    func notifiedCount(of events: [EventId]) throws -> Int64 {
        let list = events.map { "'\($0.rawValue)'" }.joined(separator: ",")
        return try integer(
            """
            SELECT COUNT(*) FROM notify_candidate AS c JOIN event_ref AS e ON e.event_nid = c.subject_nid
            WHERE e.event_id IN (\(list)) AND (c.state IN (4, 5, 6) OR c.state = 7)
            """)
    }

    /// The rows of `notify_episode`.
    func episodeCount() throws -> Int64 {
        try integer("SELECT COUNT(*) FROM notify_episode")
    }

    /// The rows of `notify_gap_work`.
    func gapWorkCount() throws -> Int64 {
        try integer("SELECT COUNT(*) FROM notify_gap_work")
    }

    /// The gap-work rows of `room`, with their priority and pages done.
    func gapWork(in room: RoomId) throws -> [GapWorkRow] {
        try values(
            """
            SELECT g.priority || '|' || g.pages_done FROM notify_gap_work AS g JOIN room_ref AS r ON r.room_nid = g.room_nid
            WHERE r.room_id = '\(room.rawValue)'
            """
        ).compactMap { line in
            let fields = line.split(separator: "|").compactMap { Int64($0) }
            return fields.count == 2 ? GapWorkRow(priority: fields[0], pagesDone: fields[1]) : nil
        }
    }

    /// The rooms that have gap work, as room IDs.
    func roomsWithGapWork() throws -> Set<String> {
        Set(try values("SELECT DISTINCT r.room_id FROM notify_gap_work AS g JOIN room_ref AS r ON r.room_nid = g.room_nid"))
    }

    /// The room nid of `room`.
    func roomNid(_ room: RoomId) throws -> Int64 {
        try integer("SELECT room_nid FROM room_ref WHERE room_id = '\(room.rawValue)'")
    }

    /// The room-total unread counts of `room` (`room_unread` with scope 1), `nil` before the room has any.
    func counts(of room: RoomId) throws -> RoomCounts? {
        try values(
            """
            SELECT u.unread || '|' || u.notify || '|' || u.highlight || '|' || u.certainty || '|' || u.marked_unread
            FROM room_unread AS u JOIN room_ref AS r ON r.room_nid = u.room_nid WHERE r.room_id = '\(room.rawValue)' AND u.thread = 1
            """
        ).first.flatMap { line in
            let fields = line.split(separator: "|").compactMap { Int64($0) }
            guard fields.count == 5 else {
                return nil
            }
            return RoomCounts(unread: fields[0], notify: fields[1], highlight: fields[2], certainty: fields[3], markedUnread: fields[4] == 2)
        }
    }

    /// The rooms whose room total has a notification or highlight count above zero: the rooms the Dock badge counts
    /// besides invites (PN 1.11.2).
    func roomsWithNotifications() throws -> Set<String> {
        Set(
            try values(
                "SELECT r.room_id FROM room_unread AS u JOIN room_ref AS r ON r.room_nid = u.room_nid WHERE u.thread = 1 AND (u.notify > 0 OR u.highlight > 0)"
            ))
    }

    /// The alert rows: kind, generation and state (PN 1.7.1 `notify_alert`), each code decoded by FabricNotify's own
    /// enum, so a row this build does not know fails the read instead of comparing as a number.
    func alerts() throws -> [AlertRow] {
        try values("SELECT kind || '|' || generation || '|' || state FROM notify_alert ORDER BY kind, generation").map { line in
            let fields = line.split(separator: "|").compactMap { Int64($0) }
            guard fields.count == 3 else {
                throw HarnessFailure.malformed(what: "a notify_alert row", reason: line)
            }
            return AlertRow(
                kind: try Self.code(AlertKind.self, fields[0], column: "notify_alert.kind"), generation: fields[1],
                state: try Self.code(AlertState.self, fields[2], column: "notify_alert.state"))
        }
    }

    /// The presented rows' states by identifier, decoded by FabricNotify's `PresentedState` (an unknown code fails the
    /// read).
    func presentedStates() throws -> [String: PresentedState] {
        var states: [String: PresentedState] = [:]
        for line in try values("SELECT identifier || '|' || state FROM notify_presented") {
            let fields = line.split(separator: "|")
            guard fields.count == 2, let raw = Int64(fields[1]) else {
                throw HarnessFailure.malformed(what: "a notify_presented row", reason: line)
            }
            states[String(fields[0])] = try Self.code(PresentedState.self, raw, column: "notify_presented.state")
        }
        return states
    }

    /// The revision each presented row reached (`notify_presented.revision`, raised by every present or update
    /// decision, PN 1.8.2), by identifier: what PN-S4's oracle needs to tell PN 1.8.3 step 5's quiet re-add of an
    /// unrecorded later revision from a second post of revision 1. Read it after the adds it judges: revisions only
    /// grow, so a later read never shows a revision below the one an add carried.
    func presentedRevisions() throws -> PresentedRevisions {
        var revisions: [String: Int64] = [:]
        for line in try values("SELECT identifier || '|' || revision FROM notify_presented") {
            let fields = line.split(separator: "|")
            guard fields.count == 2, let revision = Int64(fields[1]) else {
                throw HarnessFailure.malformed(what: "a notify_presented row", reason: line)
            }
            revisions[String(fields[0])] = revision
        }
        return PresentedRevisions(byIdentifier: revisions)
    }

    /// The identifiers of the presented rows still `pending`: decided by the ledger, not yet given to the presenter.
    /// A decision commits its candidate state and its `pending` row together; the reconciler adds later, on its own
    /// executor (coalesced to 50 ms, PN 1.8.3), and records `delivered` (or `rejected`) only after the presenter's add
    /// returned, so an empty list means every decided add is in the center's journal.
    func pendingPresented() throws -> [String] {
        try values("SELECT identifier FROM notify_presented WHERE state = \(PresentedState.pending.rawValue) ORDER BY identifier")
    }

    /// Waits until no presented row is `pending` (`pendingPresented()`): the sync point between the ledger's decisions
    /// and the center's journal. A scenario that waited for its candidates to be decided calls it before it reads the
    /// center, so a decided add the reconciler has not made yet cannot read as missing and an add beyond a limit
    /// cannot escape an upper bound by not being made yet.
    func waitUntilPresented(timeout: Duration = .seconds(60)) async throws {
        try await eventually("the reconciler gives the presenter every decided row", timeout: timeout, interval: .milliseconds(100)) {
            try pendingPresented().isEmpty
        }
    }

    /// The persisted code `raw` of `column` as `Code`; a code `Code` does not name fails the read, as the store's own
    /// decoder treats it (backbone 5.2).
    private static func code<Code: RawRepresentable>(_: Code.Type, _ raw: Int64, column: String) throws -> Code where Code.RawValue == Int64 {
        guard let code = Code(rawValue: raw) else {
            throw HarnessFailure.malformed(what: column, reason: "unknown code \(raw)")
        }
        return code
    }
}

/// A `notify_gap_work` row's progress.
struct GapWorkRow: Sendable, Equatable {
    /// `GapPriority` code: 1 twoMemberRoom, 2 highlightInBatch, 3 other, 4 deep.
    let priority: Int64
    /// The pages placed so far.
    let pagesDone: Int64
}

/// A room's total counts (DC 11.3).
struct RoomCounts: Sendable, Equatable {
    /// Unread messages.
    let unread: Int64
    /// Notifying messages.
    let notify: Int64
    /// Highlights.
    let highlight: Int64
    /// `UnreadUncertaintyCause` bits; 0 is exact.
    let certainty: Int64
    /// Whether the room is marked unread.
    let markedUnread: Bool
}

/// A `notify_alert` row.
struct AlertRow: Sendable, Equatable {
    /// What the alert is about.
    let kind: AlertKind
    /// The generation.
    let generation: Int64
    /// Where the generation stands.
    let state: AlertState
}

/// `notify_candidate.state` codes (PN 1.7.1, `CandidateState`).
enum CandidateCode {
    /// `awaitingDecryption`.
    static let awaitingDecryption: Int64 = 1
    /// `awaitingContext`.
    static let awaitingContext: Int64 = 2
    /// `pendingCatchUp`.
    static let pendingCatchUp: Int64 = 3
    /// `placeholderShown`.
    static let placeholderShown: Int64 = 4
    /// `shown`.
    static let shown: Int64 = 5
    /// `summarised`.
    static let summarised: Int64 = 6
    /// `withdrawn`.
    static let withdrawn: Int64 = 7
    /// `suppressed`.
    static let suppressed: Int64 = 8
}
