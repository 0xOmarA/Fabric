package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// Poll results, folded from the poll's `m.reference` relation rows when displayed (DC 8.10, MSC3381).
///
/// The fold is a repository query bounded by the number of responses; it never writes and never touches
/// timeline positions (relations mode 11). It uses the relations index's validity and redaction handling: a
/// redacted response has no relation row, so the voter's earlier response counts again (MSC3381 "the user's
/// vote is reverted to its previous state"). MSC3381's rules, which the stable spec has not taken in yet:
/// - an end event counts only from the poll's sender or from a member whose power may redact other people's
///   events (the room's `redact` level and the `m.room.redaction` event level); any other is ignored, and of
///   the valid ones the earliest by `origin_server_ts` (ties by event ID) ends the poll;
/// - only responses sent at or before the end's `origin_server_ts` count, even ones older than the start;
/// - each voter's latest such response by `origin_server_ts` (ties by event ID) counts, even when invalid;
/// - its selections are cut to `max_selections` (one when absent or below one), then an answer named twice
///   counts once; a response naming any answer the poll does not offer (answers past the twentieth included,
///   which a poll truncates) or naming none is spoiled and counts for no answer.
/// Encrypted responses that have not decrypted are reported, so results can say they may be incomplete. References
/// sent by users in `ignored_user` are left out before any of these rules (DC 9.9 "Ignored users": clients
/// de-aggregate child events of ignored users), so an ignored voter's response neither counts nor hides an earlier
/// one; the poll's own sender is never left out, so an end event keeps ending the poll. Unignoring counts them again:
/// nothing is stored.
///
/// The account's own response still in the send queue (`OutgoingKind.pollResponse`) is the vote the poll shows for
/// the account while the poll is open: the counts move to it at once, and `OwnPollVote` says whether the server has
/// it yet or whether its send failed.
///
/// Each answer names its voters, the latest counted response first and the account's queued vote ahead of them, which
/// the card's faces and Poll Details show (DESIGN C44).
///
/// ```swift
/// let read = try PollFold(ownUser: account, plaintext: payloads).tally(of: poll, in: snapshot, power: capabilities.powerReading)
/// ```
package struct PollFold: Sendable {
    /// The account's user, whose own vote is reported.
    private let ownUser: UserId
    /// The decrypted payloads of encrypted polls and responses.
    private let plaintext: any RelationPlaintextSource

    /// A fold for `ownUser` reading payloads from `plaintext`.
    package init(ownUser: UserId, plaintext: any RelationPlaintextSource) {
        self.ownUser = ownUser
        self.plaintext = plaintext
    }

    /// The results of the poll started by `poll`, with end events judged against `power`: while the room's power levels
    /// are unknown, only the poll's sender ends it.
    package func tally(of poll: EventId, in snapshot: borrowing ReadTransaction, power: RoomPowerReading = .unknown(.notYetLoaded))
        throws(StoreFailure) -> PollRead
    {
        var formulas = RelationFormulas(plaintextSource: plaintext)
        guard case .interned(let reference) = try snapshot.lookup(poll),
            let start = try formulas.event(reference.nid, in: snapshot)
        else {
            return .notStored
        }
        guard let startContent = try content(of: start, formulas: &formulas, in: snapshot) else {
            return .undecrypted
        }
        guard PollEventKind(type: startContent.type) == .start,
            let definition = try? PollStartContent(json: startContent.view).poll
        else {
            return .notAPoll
        }
        var references: [PollReference] = []
        var undecrypted = 0
        var enders: [UserNid: Bool] = [start.sender: true]
        for row in try snapshot.query(PollReferenceQuery.ofTarget, reference.nid) {
            guard let event = try formulas.event(row.relating, in: snapshot), !row.ignoredSender || event.sender == start.sender else {
                continue
            }
            guard let content = try content(of: event, formulas: &formulas, in: snapshot) else {
                undecrypted += 1
                continue
            }
            let kind = PollEventKind(type: content.type)
            if kind == .end, enders[event.sender] == nil {
                enders[event.sender] = try Self.mayEnd(event.sender, power: power, in: snapshot)
            }
            references.append(PollReference(event: event, kind: kind, content: content.view))
        }
        let own: UserNid? =
            switch try snapshot.lookup(ownUser) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        var pending: PendingPollVote?
        if let queued = try snapshot.query(OwnQueuedResponseQuery.newest, Parameters(start.room, reference.nid)).first {
            pending = try Self.pendingVote(queued, in: snapshot)
        }
        var people: [UserNid: UserId] = [:]
        for sender in Set(references.filter { $0.kind == .response }.map(\.event.sender)) {
            if case .interned(let user) = try snapshot.identifier(of: sender) {
                people[sender] = user
            }
        }
        if let own {
            people[own] = ownUser
        }
        return .tally(
            PollTally.fold(
                definition: definition, creator: start.sender, references: references, undecrypted: undecrypted,
                ownUser: own, people: people, mayEnd: { enders[$0] ?? false }, pending: pending))
    }

    /// Whether `sender`, who is not the poll's sender, may end it: their power reaches the room's `redact` level and the
    /// `m.room.redaction` event level (MSC3381: "a user with permission to redact other's messages"), read from the
    /// room's current power levels; never while those are unknown.
    private static func mayEnd(_ sender: UserNid, power: RoomPowerReading, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .known = power, case .interned(let user) = try snapshot.identifier(of: sender) else {
            return false
        }
        let capabilities = RoomCapabilities(user: user, powerReading: power, membership: .joined, encryption: .unknown)
        return capabilities.redact(.others) == .allowed
    }

    /// The account's newest queued response to the poll as its vote: the selections it sends, and whether its send
    /// failed; nil for a content that is not a response, which Fabric never queues under this kind.
    private static func pendingVote(_ row: QueuedResponseRow, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PendingPollVote? {
        let bytes = try snapshot.unseal(row.content, column: OutgoingContentSealing.column, rowKey: OutgoingContentSealing.rowKey(row.transaction))
        guard let document = try? JSONDocument.parse(bytes), let response = try? PollResponseContent(json: document.root) else {
            return nil
        }
        let state: PendingPollVote.State =
            switch row.phase {
            case .failed, .blocked: .failed
            case .sent: .sent
            case .queued, .waiting, .uploading, .sending, .withdrawn: .sending
            }
        return PendingPollVote(transaction: row.transaction, selections: response.selections, state: state)
    }

    /// The type and content an event shows: its own, or its decrypted payload's; `nil` while undecrypted.
    private func content(
        of event: RelationEvent, formulas: inout RelationFormulas, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> PollContentView? {
        guard event.isEncrypted else {
            return event.content.view.map { PollContentView(type: event.type, view: $0) }
        }
        guard case .decrypted(let payload) = try formulas.plaintext(of: event, in: snapshot),
            let document = try? payload.content.document()
        else {
            return nil
        }
        return PollContentView(type: payload.type, view: document.root)
    }
}

extension PollFold {
    /// The joined members of `room` who have not voted in `tally`, leaving out the users the account ignores, while the
    /// store holds the room's whole member list and it has at most `limit` joined members; nil otherwise, so Poll Details
    /// never says someone has not voted on a guess (its "No Votes", DESIGN C44). A member whose counted response was
    /// spoiled has not voted; an ignored member's vote is not counted, so saying they have not voted would mislead.
    package static func notVoted(
        in tally: PollTally, room: RoomId, account: UserId, limit: Int, snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> [UserId]? {
        let set = try RoomFacts(account: account).members(of: room, in: snapshot)
        guard case .complete = set.completeness else {
            return nil
        }
        let joined = set.members.filter { $0.membership == .join }.map(\.user)
        guard joined.count <= limit else {
            return nil
        }
        let voted = Set(tally.answers.flatMap(\.people))
        var absent: [UserId] = []
        for user in joined where !voted.contains(user) {
            if case .interned(let nid) = try snapshot.lookup(user), try snapshot.query(IgnoredMemberQuery.ofUser, nid).first != nil {
                continue
            }
            absent.append(user)
        }
        return absent
    }
}

/// Whether the account ignores one user (`ignored_user`, its primary key).
private enum IgnoredMemberQuery: StoreQuery {
    /// One user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// A row when ignored.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM ignored_user WHERE user_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// What the poll fold found.
package enum PollRead: Sendable, Equatable {
    /// The poll start is not stored.
    case notStored
    /// The poll start is encrypted and not decrypted.
    case undecrypted
    /// The event is not a readable poll start.
    case notAPoll
    /// The results.
    case tally(PollTally)
}

/// The results of one poll.
package struct PollTally: Sendable, Equatable {
    /// The most answers a poll offers (MSC3381: "The array is truncated to 20 maximum options").
    package static let answerLimit = 20

    /// Voters per answer, in the poll's answer order (at most `answerLimit`).
    package let answers: [PollAnswerVotes]
    /// Voters whose counted response selected at least one answer.
    package let voters: Int
    /// Voters whose counted response selected no valid answer.
    package let spoiled: Int
    /// Responses and end events that have not decrypted, so the results may be incomplete.
    package let undecrypted: Int
    /// Whether the poll has ended.
    package let state: PollState
    /// The user's vote as the poll shows it.
    package let ownVote: OwnPollVote

    /// A tally from its parts; `PollFold` builds them, tests build the tally they expect.
    package init(
        answers: [PollAnswerVotes], voters: Int, spoiled: Int, undecrypted: Int, state: PollState, ownVote: OwnPollVote
    ) {
        self.answers = answers
        self.voters = voters
        self.spoiled = spoiled
        self.undecrypted = undecrypted
        self.state = state
        self.ownVote = ownVote
    }

    /// The selections a response counts for in a poll offering `answerIDs` with `maxSelections`: cut to the limit, an
    /// answer named twice once, and none at all (spoiled) when any is not offered.
    package static func counted(_ selections: [String], answerIDs: [String], maxSelections: Int64?) -> [String] {
        let limit = max(1, Int(clamping: maxSelections ?? 1))
        let cut = selections.prefix(limit)
        guard cut.allSatisfy(answerIDs.contains) else {
            return []
        }
        return cut.reduce(into: [String]()) { kept, id in
            if !kept.contains(id) {
                kept.append(id)
            }
        }
    }

    /// Folds the readable references of a poll; `people` holds the user ID of each responder and of the account.
    fileprivate static func fold(
        definition: PollDefinition, creator: UserNid, references: [PollReference], undecrypted: Int, ownUser: UserNid?,
        people: [UserNid: UserId], mayEnd: (UserNid) -> Bool, pending: PendingPollVote?
    ) -> PollTally {
        let end = references.filter { $0.kind == .end && mayEnd($0.event.sender) }.min { $0.isEarlier(than: $1) }
        let answerIDs = definition.answers.prefix(answerLimit).map(\.id)
        let latest = Dictionary(
            grouping: references.filter { reference in
                reference.kind == .response && end.map { reference.event.originTimestamp <= $0.event.originTimestamp } ?? true
            },
            by: \.event.sender
        ).compactMapValues { responses in responses.max { $0.isEarlier(than: $1) } }
        var selections = latest.mapValues { response -> [String] in
            guard let content = try? PollResponseContent(json: response.content) else {
                return []
            }
            return counted(content.selections, answerIDs: answerIDs, maxSelections: definition.maxSelections)
        }
        let counted = ownUser.flatMap { selections[$0] }
        // The voters, the latest counted response first; the account's queued vote, newer than any, leads.
        var order = latest.sorted { $1.value.isEarlier(than: $0.value) }.map { $0.key }
        let ownVote: OwnPollVote
        switch (pending, end) {
        case (.some(let pending), .none) where pending.state != .failed:
            let chosen = Self.counted(pending.selections, answerIDs: answerIDs, maxSelections: definition.maxSelections)
            if let ownUser {
                selections[ownUser] = chosen
                order = [ownUser] + order.filter { $0 != ownUser }
            }
            ownVote = pending.state == .sent ? .voted(chosen) : .sending(chosen)
        case (.some(let pending), .none):
            ownVote = .notSent(counted: counted, attempted: pending.selections)
        case (_, .some), (.none, .none):
            ownVote = counted.map(OwnPollVote.voted) ?? .notVoted
        }
        let answers = answerIDs.map { id in
            PollAnswerVotes(
                answerID: id, voters: selections.values.filter { $0.contains(id) }.count,
                people: order.filter { selections[$0]?.contains(id) ?? false }.compactMap { people[$0] })
        }
        return PollTally(
            answers: answers, voters: selections.values.filter { !$0.isEmpty }.count,
            spoiled: selections.values.filter(\.isEmpty).count, undecrypted: undecrypted,
            state: end.map { .ended(by: $0.event.id) } ?? .open, ownVote: ownVote)
    }
}

/// The voters of one answer.
package struct PollAnswerVotes: Sendable, Equatable {
    /// The answer's ID.
    package let answerID: String
    /// How many counted responses selected it.
    package let voters: Int
    /// Who they are, the latest counted response first, the account's queued vote ahead of them; a tally a test builds
    /// by hand may leave them out.
    package let people: [UserId]

    /// The `voters` of `answerID`, who are `people`.
    package init(answerID: String, voters: Int, people: [UserId] = []) {
        self.answerID = answerID
        self.voters = voters
        self.people = people
    }
}

/// Whether a poll is still open.
package enum PollState: Sendable, Equatable {
    /// Open.
    case open
    /// Ended by this end event of the poll's sender or of a member who may redact others' events.
    case ended(by: EventId)
}

/// The user's vote as the poll shows it.
package enum OwnPollVote: Sendable, Equatable {
    /// The user has no counted response and none queued.
    case notVoted
    /// The user's counted selections (empty for a spoiled response or a withdrawn vote), or a queued response the
    /// server has accepted and the next sync places.
    case voted([String])
    /// A queued response the server does not have yet; the counts already follow it.
    case sending([String])
    /// The newest queued response failed to send: the counts and the counted choice (nil when none) stay as the
    /// server has them, and `attempted` is what the user chose.
    case notSent(counted: [String]?, attempted: [String])

    /// The answers the poll marks as the user's: the counted or queued choice.
    package var chosen: [String] {
        switch self {
        case .notVoted: []
        case .voted(let chosen), .sending(let chosen): chosen
        case .notSent(let counted, _): counted ?? []
        }
    }
}

/// The account's newest queued response to a poll.
struct PendingPollVote: Sendable, Equatable {
    /// How far its send is.
    enum State: Sendable, Equatable {
        /// Queued or in flight.
        case sending
        /// The server returned its event ID.
        case sent
        /// Failed or blocked.
        case failed
    }

    /// Its transaction.
    let transaction: TransactionId
    /// The selections it sends.
    let selections: [String]
    /// How far its send is.
    let state: State
}

/// The type and content object an event shows to the fold.
private struct PollContentView {
    /// The type.
    let type: String
    /// The content object.
    let view: JSONView
}

/// One readable reference of a poll.
private struct PollReference {
    /// The referencing event.
    let event: RelationEvent
    /// What it is.
    let kind: PollEventKind
    /// Its content (decrypted, if encrypted).
    let content: JSONView

    /// Order by `origin_server_ts`, ties by event ID.
    func isEarlier(than other: PollReference) -> Bool {
        (event.originTimestamp, event.id) < (other.event.originTimestamp, other.event.id)
    }
}

/// The poll event types in both spellings (MSC3381).
private enum PollEventKind: Equatable {
    /// `m.poll.start`.
    case start
    /// `m.poll.response`.
    case response
    /// `m.poll.end`.
    case end
    /// Any other type.
    case other

    /// The kind of an event type.
    init(type: String) {
        switch type {
        case "m.poll.start", "org.matrix.msc3381.poll.start": self = .start
        case "m.poll.response", "org.matrix.msc3381.poll.response": self = .response
        case "m.poll.end", "org.matrix.msc3381.poll.end": self = .end
        default: self = .other
        }
    }
}

/// The valid references of one event, each with whether its sender is in `ignored_user` (hot: per displayed poll; the
/// primary key of `ignored_user`).
private enum PollReferenceQuery: StoreQuery {
    /// The referencing events.
    case ofTarget

    /// The poll start.
    typealias Bindings = EventNid
    /// A referencing event.
    typealias Row = PollReferenceRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.relating_nid, EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = r.sender_nid)
        FROM event_relation AS r WHERE r.target_nid = ? AND r.rel_type = 4 AND r.validity = 1 ORDER BY r.relating_nid
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per displayed poll.
    var heat: StatementHeat { .hot }
}

/// One valid reference of a poll.
private struct PollReferenceRow: SQLRowDecodable {
    /// The referencing event.
    let relating: EventNid
    /// Whether its sender is ignored.
    let ignoredSender: Bool

    /// Decodes `relating_nid, ignored`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        relating = try RelationColumns.event(row, 0)
        ignoredSender = try row.int64(1) != 0
    }
}

/// The account's newest queued response to one poll (hot: per displayed poll; `outgoing_room` narrows to the room's few
/// queued items). Withdrawn items (phase 8) are notices of cancelled uploads and never responses.
private enum OwnQueuedResponseQuery: StoreQuery {
    /// The newest.
    case newest

    /// The room and the poll start.
    typealias Bindings = Parameters<RoomNid, EventNid>
    /// The queued response.
    typealias Row = QueuedResponseRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT txn_id, phase, content FROM outgoing
        WHERE room_nid = ? AND target_event_nid = ? AND kind = 12 AND phase <> 8
        ORDER BY lane_seq DESC LIMIT 1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per displayed poll.
    var heat: StatementHeat { .hot }
}

/// One queued response.
private struct QueuedResponseRow: SQLRowDecodable {
    /// Its transaction.
    let transaction: TransactionId
    /// Its phase.
    let phase: OutgoingPhaseCode
    /// Its sealed content.
    let content: SealedBlob

    /// Decodes `txn_id, phase, content`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let transaction = try RelationColumns.optionalTransaction(row, 0) else {
            throw row.failure(0, .missingColumn)
        }
        self.transaction = transaction
        phase = try row.code(OutgoingPhaseCode.self, 1)
        content = SealedBlob(bytes: try row.blob(2))
    }
}
