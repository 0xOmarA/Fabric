package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// Poll results, folded from the poll's `m.reference` relation rows when displayed (DC 8.10, MSC3381).
///
/// The fold is a repository query bounded by the number of responses; it never writes and never touches
/// timeline positions (relations mode 11). It uses the relations index's validity and redaction handling: a
/// redacted response has no relation row, so it no longer counts. Rules: each voter's latest response by
/// `origin_server_ts` (ties by event ID) counts; responses after the earliest end event by the poll's
/// sender are ignored; selections keep only the poll's answer IDs, once each, up to `max_selections`
/// (one when absent); a response with no valid selection is spoiled and counts for no answer. Encrypted
/// responses that have not decrypted are reported, so results can say they may be incomplete. References sent by users
/// in `ignored_user` are left out before any of these rules (DC 9.9 "Ignored users": clients de-aggregate child events
/// of ignored users), so an ignored voter's response neither counts nor hides an earlier one; the poll's own sender is
/// never left out, so an end event keeps ending the poll. Unignoring counts them again: nothing is stored.
///
/// ```swift
/// let read = try PollFold(ownUser: account, plaintext: payloads).tally(of: poll, in: snapshot)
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

    /// The results of the poll started by `poll`.
    package func tally(of poll: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PollRead {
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
        for row in try snapshot.query(PollReferenceQuery.ofTarget, reference.nid) {
            guard let event = try formulas.event(row.relating, in: snapshot), !row.ignoredSender || event.sender == start.sender else {
                continue
            }
            guard let content = try content(of: event, formulas: &formulas, in: snapshot) else {
                undecrypted += 1
                continue
            }
            references.append(PollReference(event: event, kind: PollEventKind(type: content.type), content: content.view))
        }
        let own: UserNid? =
            switch try snapshot.lookup(ownUser) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        return .tally(
            PollTally.fold(
                definition: definition, creator: start.sender, references: references, undecrypted: undecrypted,
                ownUser: own))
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
    /// Voters per answer, in the poll's answer order.
    package let answers: [PollAnswerVotes]
    /// Voters whose counted response selected at least one answer.
    package let voters: Int
    /// Voters whose counted response selected no valid answer.
    package let spoiled: Int
    /// Responses and end events that have not decrypted, so the results may be incomplete.
    package let undecrypted: Int
    /// Whether the poll has ended.
    package let state: PollState
    /// The user's counted vote.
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

    /// Folds the readable references of a poll.
    fileprivate static func fold(
        definition: PollDefinition, creator: UserNid, references: [PollReference], undecrypted: Int, ownUser: UserNid?
    ) -> PollTally {
        let end = references.filter { $0.kind == .end && $0.event.sender == creator }.min { $0.isEarlier(than: $1) }
        let answerIDs = definition.answers.map(\.id)
        let limit = max(1, Int(clamping: definition.maxSelections ?? 1))
        let latest = Dictionary(
            grouping: references.filter { reference in
                reference.kind == .response && end.map { !$0.isEarlier(than: reference) } ?? true
            },
            by: \.event.sender
        ).compactMapValues { responses in responses.max { $0.isEarlier(than: $1) } }
        let selections = latest.mapValues { response -> [String] in
            guard let content = try? PollResponseContent(json: response.content) else {
                return []
            }
            let unique = content.selections.filter(answerIDs.contains).reduce(into: [String]()) { kept, id in
                if !kept.contains(id) {
                    kept.append(id)
                }
            }
            return Array(unique.prefix(limit))
        }
        let answers = answerIDs.map { id in
            PollAnswerVotes(answerID: id, voters: selections.values.filter { $0.contains(id) }.count)
        }
        let ownVote: OwnPollVote =
            switch ownUser.flatMap({ selections[$0] }) {
            case .some(let chosen): .voted(chosen)
            case .none: .notVoted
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

    /// The voters of `answerID`.
    package init(answerID: String, voters: Int) {
        self.answerID = answerID
        self.voters = voters
    }
}

/// Whether a poll is still open.
package enum PollState: Sendable, Equatable {
    /// Open.
    case open
    /// Ended by this end event of the poll's sender.
    case ended(by: EventId)
}

/// The user's counted vote.
package enum OwnPollVote: Sendable, Equatable {
    /// The user has no counted response.
    case notVoted
    /// The user's counted selections (empty for a spoiled response).
    case voted([String])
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
