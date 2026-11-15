internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import FabricSync
internal import FabricVoIP
internal import FabricWork
internal import os

/// The background part's hang-up of calls no window owns (ES 1.6.4): calls live only in the app's window, so when the
/// agent takes an account over, any call this Mac placed or answered that nothing settled yet (no hang-up, no reject)
/// is one whose window is gone: the app crashed or was killed during it, or quit before its hang-up was recorded. The
/// other person would otherwise ring on until the invite's lifetime or sit in a call nobody is on. Once per lease, after
/// the lease's first import pass (so a hang-up the quitting app left in the inbox is an outgoing send by then), each such
/// call gets an `m.call.hangup` with this Mac's party, on the call's own lane, through the account's inbox.
///
/// This Mac's calls are told by `event_txn`: the server echoes a transaction ID only to the device that sent the event,
/// so an invite or answer whose event has a transaction here was sent from here. Skipped: a call whose room still has a
/// call signal waiting to be sent (the app's own hang-up, which the lease sends), and an unanswered invite whose lifetime
/// ended more than `expiryMargin` ago by this Mac's clock (the other side stopped ringing by itself).
nonisolated struct OrphanCallHangUps: Sendable {
    /// How long after an unanswered invite's lifetime a hang-up is still sent, for a Mac clock behind the server's, in
    /// milliseconds (5 minutes).
    static let expiryMargin: Int64 = 300_000

    /// The account's readers.
    let readers: ReaderPool
    /// The account's inbox.
    let submitter: InboxCommandSubmitter
    /// The importer's pass ends; the pass runs after the first.
    let importPasses: WakeSignal
    /// The Mac's wall clock.
    let mac: MacClock

    /// Waits for the lease's first import pass, then hangs up every call no window owns; how many it hung up.
    @discardableResult
    func run() async -> Int {
        while importPasses.generation < 1 {
            let generation = importPasses.generation
            await importPasses.wait(since: generation)
            guard !Task.isCancelled else {
                return 0
            }
        }
        let now = mac.now()
        let orphans: [OrphanCall]
        do {
            orphans = try await readers.read { snapshot throws(StoreFailure) in try Self.orphans(in: snapshot, now: now) }.value
        } catch {
            Log.voip.error("the calls no window owns could not be read: \(cases: error)")
            return 0
        }
        var hungUp = 0
        for orphan in orphans {
            guard let command = orphan.hangUp() else {
                continue
            }
            do {
                _ = try await submitter.submit(command)
                hungUp += 1
            } catch {
                Log.voip.error("the hang-up of a call no window owns could not be recorded: \(cases: error)")
            }
        }
        if hungUp > 0 {
            Log.voip.notice("hung up \(hungUp, privacy: .public) calls no window owns")
        }
        return hungUp
    }

    /// The calls of `snapshot` this Mac placed or answered that nothing settled and no pending send will end.
    static func orphans(in snapshot: borrowing ReadTransaction, now: ServerInstant) throws(StoreFailure) -> [OrphanCall] {
        var found: [OrphanCall] = []
        for row in try snapshot.query(UnsettledCallQuery.all, NoBindings()) {
            guard try snapshot.query(PendingCallSignalQuery.inRoom, row.room).isEmpty, let roomNid = try? RoomNid(row.room),
                case .interned(let room) = try snapshot.identifier(of: roomNid)
            else {
                continue
            }
            let party: String?
            if row.outgoing, try !snapshot.query(OwnEventQuery.byEvent, row.invite).isEmpty {
                guard row.answered || now.milliseconds <= row.origin + row.lifetime + Self.expiryMargin else {
                    continue
                }
                party = row.callerParty
            } else if row.answeredByOwnUser,
                let answer = try snapshot.query(AnswerEventQuery.byCall, Parameters(row.room, row.call, row.answerParty)).first,
                try !snapshot.query(OwnEventQuery.byEvent, answer.value).isEmpty
            {
                party = row.answerParty
            } else {
                continue
            }
            guard let call = try? CallID(row.call) else {
                continue
            }
            found.append(OrphanCall(room: room, call: call, party: party, legacy: row.legacy))
        }
        return found
    }
}

/// A call no window owns, as the hang-up names it.
nonisolated struct OrphanCall: Sendable, Equatable {
    /// The room.
    let room: RoomId
    /// The call.
    let call: CallID
    /// This Mac's party, absent for a version 0 call.
    let party: String?
    /// Whether the call is version 0.
    let legacy: Bool

    /// The `m.call.hangup` that ends it, on the call's own lane.
    func hangUp() -> Command? {
        guard let type = try? EventType("m.call.hangup") else {
            return nil
        }
        var members = [JSONObject.Member(key: "call_id", value: .string(call.rawValue))]
        if legacy {
            members.append(JSONObject.Member(key: "version", value: 0))
        } else {
            members.append(JSONObject.Member(key: "version", value: "1"))
            if let party {
                members.append(JSONObject.Member(key: "party_id", value: .string(party)))
            }
            members.append(JSONObject.Member(key: "reason", value: "user_hangup"))
        }
        let send = SendRoomEventCommand(
            room: room, transaction: .generate(), lane: .call(call), eventType: type, content: JSONObject(members: members), kind: .callSignal)
        return try? Command(send, lane: send.queue, origin: .agent)
    }
}

/// The calls nothing settled: invited or answered.
nonisolated private enum UnsettledCallQuery: StoreQuery {
    /// Every one.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One call.
    typealias Row = UnsettledCallRow

    /// The SQL (phase 1 invited, 2 answered; direction 2 outgoing; answer origin 2 own user; level 1 version 0).
    var sql: StaticString {
        """
        SELECT room_nid, call_id, direction, caller_party, invite_event_nid, level, phase, answer_origin, answer_party, origin_ts, lifetime_ms
        FROM call WHERE phase IN (1, 2)
        """
    }
    /// `voip`.
    var module: SchemaModuleID { .voip }
}

/// One unsettled call.
nonisolated private struct UnsettledCallRow: SQLRowDecodable, Sendable {
    /// `room_nid`.
    let room: Int64
    /// `call_id`.
    let call: String
    /// Whether the own user sent the invite.
    let outgoing: Bool
    /// `caller_party`.
    let callerParty: String?
    /// `invite_event_nid`.
    let invite: Int64
    /// Whether the call is version 0.
    let legacy: Bool
    /// Whether an answer was accepted.
    let answered: Bool
    /// Whether the own user answered.
    let answeredByOwnUser: Bool
    /// `answer_party`.
    let answerParty: String?
    /// `origin_ts`.
    let origin: Int64
    /// `lifetime_ms`.
    let lifetime: Int64

    /// Decodes the row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.int64(0)
        call = try row.text(1)
        outgoing = try row.int64(2) == 2
        callerParty = try row.optionalText(3)
        invite = try row.int64(4)
        legacy = try row.int64(5) == 1
        answered = try row.int64(6) == 2
        answeredByOwnUser = try row.int64(7) == 2
        answerParty = try row.optionalText(8)
        origin = try row.int64(9)
        lifetime = try row.int64(10)
    }
}

/// Whether an event was sent from this device (the server echoed its transaction here).
nonisolated private enum OwnEventQuery: StoreQuery {
    /// By event.
    case byEvent

    /// The event's number.
    typealias Bindings = Int64
    /// A marker.
    typealias Row = OrphanNumberRow

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM event_txn WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The own user's accepted answer of a call.
nonisolated private enum AnswerEventQuery: StoreQuery {
    /// By room, call and party.
    case byCall

    /// Room, call and the answer's party.
    typealias Bindings = Parameters<Int64, String, String?>
    /// The answer's event number.
    typealias Row = OrphanNumberRow

    /// The SQL (kind 2: answer).
    var sql: StaticString { "SELECT event_nid FROM call_event WHERE room_nid = ?1 AND call_id = ?2 AND kind = 2 AND party IS ?3" }
    /// `voip`.
    var module: SchemaModuleID { .voip }
}

/// A call signal of a room still to be sent (queued, waiting, uploading, sending or blocked).
nonisolated private enum PendingCallSignalQuery: StoreQuery {
    /// In one room.
    case inRoom

    /// The room's number.
    typealias Bindings = Int64
    /// A marker.
    typealias Row = OrphanNumberRow

    /// The SQL (kind 9: call signal; phases 5 sent, 7 failed and 8 withdrawn send nothing more).
    var sql: StaticString { "SELECT room_nid FROM outgoing WHERE room_nid = ?1 AND kind = 9 AND phase NOT IN (5, 7, 8) LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One number.
nonisolated private struct OrphanNumberRow: SQLRowDecodable, Sendable {
    /// The number.
    let value: Int64

    /// Column 0.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        value = try row.int64(0)
    }
}
