import FabricCore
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

    /// The alert rows: kind, generation and state codes (PN 1.7.1 `notify_alert`).
    func alerts() throws -> [AlertRow] {
        try values("SELECT kind || '|' || generation || '|' || state FROM notify_alert ORDER BY kind, generation").compactMap { line in
            let fields = line.split(separator: "|").compactMap { Int64($0) }
            return fields.count == 3 ? AlertRow(kind: fields[0], generation: fields[1], state: fields[2]) : nil
        }
    }

    /// The presented rows' states by identifier.
    func presentedStates() throws -> [String: Int64] {
        var states: [String: Int64] = [:]
        for line in try values("SELECT identifier || '|' || state FROM notify_presented") {
            let fields = line.split(separator: "|")
            if fields.count == 2, let state = Int64(fields[1]) {
                states[String(fields[0])] = state
            }
        }
        return states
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
    /// `AlertKind`: 1 verificationRequest, 2 responseNotSent, 3 quarantinedActivity.
    let kind: Int64
    /// The generation.
    let generation: Int64
    /// `AlertState`: 1 shown, 2 withdrawn, 3 dismissed.
    let state: Int64
}

/// `notify_candidate.state` codes (PN 1.7.1, `CandidateState`).
enum CandidateCode {
    /// `awaitingDecryption`.
    static let awaitingDecryption: Int64 = 1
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
