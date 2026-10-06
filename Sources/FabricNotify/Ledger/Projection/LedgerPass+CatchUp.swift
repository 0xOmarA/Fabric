internal import FabricCore
internal import FabricPush
internal import FabricStore

/// The catch-up decisions of PN 1.7.5: the final segment's ranking over the whole response, and the page rules of
/// gap-fill pages and other fetched placements.
extension LedgerPass {
    /// Ranks what this transaction decides: a final segment's pending candidates (its own episode's and any
    /// stranded episode's), and a fetched placement's catch-up candidates.
    mutating func finishCatchUp(in txn: inout WriteTransaction) throws(StoreFailure) {
        if liveSoundIsDrafted {
            episode?.spendSound()
        }
        if origin.isFinalSegment {
            try rankFinalSegment(in: &txn)
        }
        if !fetchedCatchUp.isEmpty {
            try rankFetchedPlacements(in: &txn)
        }
    }

    /// Whether a live present of this transaction will sound: it spends the episode's sound before the ranking, so
    /// no catch-up present of the same response sounds beside it (PN 1.7.5 "Sound").
    private var liveSoundIsDrafted: Bool {
        drafts.contains { draft in
            guard case .live(_, let sound) = draft.claim else {
                return false
            }
            return sound != .none
        }
    }

    /// The final segment (PN 1.7.5): every `pendingCatchUp` candidate of the response's episode, plus those of any
    /// other `applying` episode a continuity loss replaced, ranked at once; the stranded episodes are marked applied
    /// (and deleted once they have no gap work), so no pending candidate is stranded and no row leaks.
    private mutating func rankFinalSegment(in txn: inout WriteTransaction) throws(StoreFailure) {
        let stranded = try txn.query(EpisodeByIdQuery.applyingExcept, episode?.id ?? 0)
        guard var current = episode else {
            for row in stranded {
                var strandedEpisode = EpisodeContext(row: row)
                let pending = try txn.query(CandidateQuery.ofEpisodeInState, Parameters(row.id, CandidateState.pendingCatchUp.code))
                try rank(pending, episode: &strandedEpisode, in: &txn)
                strandedEpisode.applied()
                try strandedEpisode.store(in: &txn)
            }
            return
        }
        var pending = try txn.query(CandidateQuery.ofEpisodeInState, Parameters(current.id, CandidateState.pendingCatchUp.code))
        for row in stranded {
            for moved in try txn.query(CandidateQuery.ofEpisodeInState, Parameters(row.id, CandidateState.pendingCatchUp.code)) {
                try txn.execute(CandidateEpisodeWrite.update, Parameters(current.id, moved.room, moved.subject), effect: .changes([.notificationLedger: [.account]]))
                pending.append(moved)
            }
            var strandedEpisode = EpisodeContext(row: row)
            strandedEpisode.applied()
            try strandedEpisode.store(in: &txn)
        }
        try rank(pending, episode: &current, in: &txn)
        current.applied()
        episode = current
    }

    /// Ranks `rows` into `episode` with the final segment's rules.
    private mutating func rank(_ rows: [CandidateRow], episode: inout EpisodeContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        var views: [CatchUpCandidate] = []
        var byKey: [CandidateKey: RankedRow] = [:]
        for row in rows {
            guard let ranked = try rankable(row, in: &txn) else {
                continue
            }
            views.append(ranked.view)
            byKey[CandidateKey(room: row.room, subject: row.subject)] = ranked
        }
        let budget = try budget(of: episode, rooms: Set(views.map(\.room)), in: txn)
        let ranking = configuration.policy.rankFinalSegment(views, budget: budget)
        try apply(ranking, rows: byKey, in: &txn)
        episode.record(ranking.budget)
    }

    /// Ranks a fetched placement's catch-up candidates (PN 1.7.5): a gap-fill page of an episode grants individual
    /// slots only to highlights from the episode's budget; any other fetched placement grants them to highlights and
    /// two-member rooms, at most 3 per room, never with a sound.
    private mutating func rankFetchedPlacements(in txn: inout WriteTransaction) throws(StoreFailure) {
        let collected = fetchedCatchUp
        fetchedCatchUp = []
        let grouped = Dictionary(grouping: collected) { pageEpisodes[$0.row.room] }
        for (episodeId, members) in grouped.sorted(by: { ($0.key ?? 0) < ($1.key ?? 0) }) {
            var byKey: [CandidateKey: RankedRow] = [:]
            for member in members {
                guard let ranked = try rankable(member.row, in: &txn) else {
                    continue
                }
                byKey[CandidateKey(room: member.row.room, subject: member.row.subject)] = ranked
            }
            let views = members.compactMap { byKey[CandidateKey(room: $0.row.room, subject: $0.row.subject)]?.view }
            if let episodeId, let stored = try txn.query(EpisodeByIdQuery.byId, episodeId).first {
                var pageEpisode = EpisodeContext(row: stored)
                let ranking = configuration.policy.rankGapPage(views, budget: try budget(of: pageEpisode, rooms: Set(views.map(\.room)), in: txn))
                try apply(ranking, rows: byKey, in: &txn)
                pageEpisode.record(ranking.budget)
                try pageEpisode.store(in: &txn)
            } else {
                try apply(configuration.policy.rankFetched(views), rows: byKey, in: &txn)
            }
        }
    }

    /// The ranking view of a pending candidate, or `nil` after deciding it outside the ranking: too old, silent
    /// (an undecryptable silent envelope waits for its key), or ended by a reduction meanwhile.
    private mutating func rankable(_ row: CandidateRow, in txn: inout WriteTransaction) throws(StoreFailure) -> RankedRow? {
        guard let current = try txn.query(CandidateQuery.bySubject, Parameters(row.room.value, row.subject)).first, current.state == .pendingCatchUp,
            case .interned(let roomId) = try txn.identifier(of: row.room), let event = row.event, let stored = try EventReads.event(event, in: txn),
            case .interned(let sender) = try txn.identifier(of: stored.sender)
        else {
            return nil
        }
        if configuration.policy.isTooOld(current.age) {
            try settle(current.with(state: .suppressed(.tooOld)), roomId: roomId, in: &txn)
            return nil
        }
        let facts = try facts(of: row.room, in: txn)
        guard
            let evaluation = try LedgerEvaluation.evaluate(
                stored, roomId: roomId, sender: sender, account: account, roomFacts: facts, plaintext: configuration.plaintext,
                ownUser: configuration.account, in: txn)
        else {
            try settle(current.with(state: .suppressed(.silentByRules)), roomId: roomId, in: &txn)
            return nil
        }
        guard let presentation = evaluation.provisionalPresentation, evaluation.role != .verificationRequestToUser else {
            let state: CandidateState =
                evaluation.role == .verificationRequestToUser
                ? .suppressed(.representedByAlert) : evaluation.form == .undecryptable ? .awaitingDecryption : .suppressed(.silentByRules)
            try settle(current.with(state: state), roomId: roomId, in: &txn)
            return nil
        }
        if state.delivery == .off {
            try settle(current.with(state: .suppressed(.deviceDeliveryOff)), roomId: roomId, in: &txn)
            return nil
        }
        let view = CatchUpCandidate(
            room: row.room, subject: row.subject, order: row.order, highlight: presentation.highlight, sound: presentation.sound,
            roomSize: facts.roomSize, age: current.age)
        return RankedRow(row: current, roomId: roomId, event: stored, sender: sender, evaluation: evaluation, presentation: presentation, view: view, facts: facts)
    }

    /// The individual slot of a catch-up highlight that decrypted after its response's ranking (PN 1.7.6: "a
    /// highlight takes an individual slot if its episode is still open and has budget"), or `nil` when its episode
    /// ended or its budget (per room, per episode, the individual age) refuses one, so it joins the summary instead.
    ///
    /// The slot is granted by the gap-page rule, which grants individual slots only to highlights from the same
    /// budget and gives the episode's unused sound only to a highlight; the grant is recorded in the episode (the
    /// transaction's own episode in memory, any other in its row) so later rankings see it.
    mutating func lateHighlightSlot(_ late: LateCatchUp, in txn: inout WriteTransaction) throws(StoreFailure) -> CandidateState? {
        guard let episodeId = late.row.episode else {
            return nil
        }
        let isCurrent = episodeId == episode?.id
        let open: EpisodeContext
        if isCurrent, let current = episode {
            open = current
        } else if let stored = try txn.query(EpisodeByIdQuery.byId, episodeId).first {
            open = EpisodeContext(row: stored)
        } else {
            return nil
        }
        let view = CatchUpCandidate(
            room: late.row.room, subject: late.row.subject, order: late.row.order, highlight: late.presentation.highlight,
            sound: late.presentation.sound, roomSize: late.facts.roomSize, age: late.row.age)
        let ranking = configuration.policy.rankGapPage([view], budget: try budget(of: open, rooms: [late.row.room], in: txn))
        guard let grant = ranking.grants.first, grant.presentation == .individual else {
            return nil
        }
        try draftPresent(
            late.row, event: late.event, sender: late.sender, evaluation: late.evaluation, presentation: late.presentation, facts: late.facts,
            claim: .catchUp(grant.sound, late.presentation.sound), in: &txn)
        var granted = open
        granted.record(ranking.budget)
        if isCurrent {
            episode = granted
        } else {
            try granted.store(in: &txn)
        }
        return .shown(.individual)
    }

    /// The budget an episode has spent, with the per-room individual grants of `rooms`.
    private func budget(of episode: EpisodeContext, rooms: Set<RoomNid>, in txn: borrowing WriteTransaction) throws(StoreFailure) -> EpisodeBudget {
        var perRoom: [RoomNid: Int] = [:]
        for room in rooms {
            perRoom[room] = Int(try txn.query(EpisodeRoomGrantsQuery.count, Parameters(episode.id, room)).first ?? 0)
        }
        return EpisodeBudget(used: Int(episode.individualUsed), perRoom: perRoom, sound: episode.sound)
    }

    /// Writes a ranking's grants: individual grants are presented (a placeholder for an undecryptable event) with the
    /// episode's sound when granted; the rest join their room's summary.
    private mutating func apply(_ ranking: CatchUpRanking, rows: [CandidateKey: RankedRow], in txn: inout WriteTransaction) throws(StoreFailure) {
        for grant in ranking.grants {
            guard let ranked = rows[CandidateKey(room: grant.candidate.room, subject: grant.candidate.subject)] else {
                continue
            }
            switch grant.presentation {
            case .individual, .placeholder, .ring:
                try draftPresent(
                    ranked.row, event: ranked.event, sender: ranked.sender, evaluation: ranked.evaluation, presentation: ranked.presentation,
                    facts: ranked.facts, claim: .catchUp(grant.sound, ranked.presentation.sound), in: &txn)
                let state: CandidateState = ranked.evaluation.form == .undecryptable ? .placeholderShown : .shown(.individual)
                try settle(ranked.row.with(state: state), roomId: ranked.roomId, in: &txn)
            case .summarised:
                summaries.join(ranked.row, roomId: ranked.roomId, highlight: ranked.presentation.highlight)
            }
        }
    }
}

/// A catch-up candidate whose clear event notifies after its response was ranked, with what its present needs.
struct LateCatchUp {
    /// The candidate.
    let row: CandidateRow
    /// Its event.
    let event: StoredEvent
    /// The sender.
    let sender: UserId
    /// The evaluation of the clear event.
    let evaluation: LedgerEvaluation
    /// The notifying decision.
    let presentation: NotifyPresentation
    /// The room's push facts.
    let facts: RoomPushFacts
}

/// A pending candidate ready to rank, with what its present needs.
private struct RankedRow {
    /// The candidate.
    let row: CandidateRow
    /// The room.
    let roomId: RoomId
    /// Its event.
    let event: StoredEvent
    /// The sender.
    let sender: UserId
    /// The evaluation.
    let evaluation: LedgerEvaluation
    /// The decision used.
    let presentation: NotifyPresentation
    /// The ranking view.
    let view: CatchUpCandidate
    /// The room's push facts.
    let facts: RoomPushFacts
}
