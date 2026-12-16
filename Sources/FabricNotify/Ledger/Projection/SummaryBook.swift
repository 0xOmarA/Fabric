internal import FabricCore
internal import FabricPush
internal import FabricStore

/// The summary changes of one transaction, written at its end (PN 1.7.5 "Summary"): one summary per room and
/// generation, identifier `s.<room>.<generation>`, silent and passive.
///
/// A summarised candidate joins the room's current generation while its state is `shown`, recording the presented
/// row's new revision in `summary_rev`; when the generation is `withdrawn` or `dismissed` (or the room never had
/// one) it starts generation + 1 with its count reset, so a dismissed summary is never updated and never swallows
/// a later episode. The counter lives in the never-pruned `notify_summary` row. Coverage, redaction or a silent
/// decryption of a summarised candidate recounts its generation: at zero the summary is withdrawn, otherwise it is
/// updated silently, only while it is shown.
struct SummaryBook {
    /// Candidates joining a summary, by room, with whether they highlight.
    private var joins: [RoomNid: [SummaryJoin]] = [:]
    /// Rooms whose current generation lost candidates.
    private var recounts: [RoomNid: RoomId] = [:]
    /// Rooms whose summary should say "More messages" (an unfilled gap, PN 1.7.7 rule 6).
    private var more: [RoomNid: RoomId] = [:]

    /// Adds candidate `key` to its room's summary; only its subject and highlight are kept until the flush, so a
    /// final segment that summarises a whole catch-up holds a few bytes per candidate.
    mutating func join(_ key: CandidateKey, roomId: RoomId, highlight: HighlightTweak) {
        joins[key.room, default: []].append(SummaryJoin(subject: key.subject, roomId: roomId, highlight: highlight))
    }

    /// Notes that a generation of `room` lost a candidate.
    mutating func recount(room: RoomNid, roomId: RoomId, generation: Int64) {
        recounts[room] = roomId
    }

    /// Notes that the room's gap work ended with a gap that may still hold eligible events.
    mutating func moreMessages(room: RoomNid, roomId: RoomId) {
        more[room] = roomId
    }

    /// Writes every change: candidates' summary membership, summary rows and their presented rows.
    func flush(pass: inout LedgerPass, in txn: inout WriteTransaction) throws(StoreFailure) {
        let rooms = Set(joins.keys).union(recounts.keys).union(more.keys).sorted()
        for room in rooms {
            guard let roomId = joins[room]?.first?.roomId ?? recounts[room] ?? more[room] else {
                continue
            }
            try flush(room: room, roomId: roomId, pass: &pass, in: &txn)
        }
    }

    /// Writes one room's changes.
    private func flush(room: RoomNid, roomId: RoomId, pass: inout LedgerPass, in txn: inout WriteTransaction) throws(StoreFailure) {
        let stored = try txn.query(EpisodeSQL.roomSummary, room).first
        let moreState: MoreMessages = more[room] != nil ? .unfilledGap : stored?.more ?? .none
        let label = try EventReads.roomLabel(room: room, roomId: roomId, in: txn)
        let joining = joins[room] ?? []
        if !joining.isEmpty {
            try present(joining, stored: stored, more: moreState, label: label, room: room, roomId: roomId, pass: &pass, in: &txn)
            return
        }
        guard let stored, stored.state == .shown else {
            return
        }
        let members = try txn.query(CandidateQuery.ofSummaryGeneration, Parameters(room.value, stored.generation))
        let identifier = try pass.builder.identifier(.summary(room: room, generation: stored.generation))
        guard !members.isEmpty else {
            try pass.decisions.withdraw(identifier, in: &txn)
            try write(SummaryRow(room: room, generation: stored.generation, counted: 0, highlights: 0, more: moreState, state: .withdrawn), roomId: roomId, in: &txn)
            return
        }
        let highlights = try highlightCount(members, roomId: roomId, pass: &pass, in: &txn)
        let count = SummaryCount(messages: members.count, mentions: highlights, more: moreState)
        try pass.decisions.update(try pass.builder.summary(room: label, roomNid: room, generation: stored.generation, count: count), in: &txn)
        try write(
            SummaryRow(room: room, generation: stored.generation, counted: Int64(members.count), highlights: Int64(highlights), more: moreState, state: .shown),
            roomId: roomId, in: &txn)
    }

    /// Presents or updates the summary that `joining` joins, and records their membership.
    private func present(
        _ joining: [SummaryJoin], stored: SummaryRow?, more: MoreMessages, label: RoomLabel, room: RoomNid, roomId: RoomId, pass: inout LedgerPass,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        var revision: Int64?
        var generation = (stored?.generation ?? 0) &+ 1
        var counted = joining.count
        var highlights = joining.filter { $0.highlight == .highlight }.count
        if let stored, stored.state == .shown {
            let members = try txn.query(CandidateQuery.ofSummaryGeneration, Parameters(room.value, stored.generation))
            let existing = try highlightCount(members, roomId: roomId, pass: &pass, in: &txn)
            let count = SummaryCount(messages: members.count + counted, mentions: existing + highlights, more: more)
            revision = try pass.decisions.update(try pass.builder.summary(room: label, roomNid: room, generation: stored.generation, count: count), in: &txn)
            if revision != nil {
                generation = stored.generation
                counted += members.count
                highlights += existing
            }
        }
        if revision == nil {
            let count = SummaryCount(messages: counted, mentions: highlights, more: more)
            revision = try pass.decisions.present(try pass.builder.summary(room: label, roomNid: room, generation: generation, count: count), lane: .messages, in: &txn)
        }
        guard let revision else {
            return
        }
        for join in joining {
            try CandidateStore.summarise(
                CandidateKey(room: room, subject: join.subject), membership: SummaryMembership(generation: generation, revision: revision), roomId: roomId,
                in: &txn)
        }
        try write(
            SummaryRow(room: room, generation: generation, counted: Int64(counted), highlights: Int64(highlights), more: more, state: .shown),
            roomId: roomId, in: &txn)
    }

    /// How many of a generation's members highlight under the current rules.
    private func highlightCount(_ members: [CandidateRow], roomId: RoomId, pass: inout LedgerPass, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        var count = 0
        for member in members {
            guard case .interned(let sender) = try txn.identifier(of: try pass.senderNid(of: member, in: txn)),
                let view = try pass.rankingView(member, sender: sender, roomId: roomId, in: &txn), view.highlight == .highlight
            else {
                continue
            }
            count += 1
        }
        return count
    }

    /// Writes a summary row.
    private func write(_ row: SummaryRow, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            EpisodeSQL.upsertSummary, Parameters(row.room, row.generation, row.counted, row.highlights, row.more, row.state),
            effect: CandidateStore.effect(roomId))
    }
}

/// A candidate joining a summary.
private struct SummaryJoin {
    /// The candidate's subject in the room it joins.
    let subject: Int64
    /// The room.
    let roomId: RoomId
    /// Whether it highlights.
    let highlight: HighlightTweak
}
