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
    ///
    /// A stranded episode's pending candidates move to the current episode in one statement, so the ranking reads
    /// them with the current episode's own.
    private mutating func rankFinalSegment(in txn: inout WriteTransaction) throws(StoreFailure) {
        let stranded = try txn.query(EpisodeByIdQuery.applyingExcept, episode?.id ?? 0)
        guard var current = episode else {
            for row in stranded {
                var strandedEpisode = EpisodeContext(row: row)
                try rankPending(of: row.id, into: &strandedEpisode, in: &txn)
                strandedEpisode.applied()
                try strandedEpisode.store(in: &txn)
            }
            return
        }
        for row in stranded {
            try txn.execute(PendingCatchUpSQL.adoptEpisode, Parameters(current.id, row.id), effect: .changes([.notificationLedger: [.account]]))
            var strandedEpisode = EpisodeContext(row: row)
            strandedEpisode.applied()
            try strandedEpisode.store(in: &txn)
        }
        try rankPending(of: current.id, into: &current, in: &txn)
        current.applied()
        episode = current
    }

    /// Ranks every pending candidate of episode `episodeId` into `episode` with the final segment's rules.
    ///
    /// The whole response is ranked at once, but the ranking holds only what can still change
    /// (`FinalSegmentRanker`): the candidates are read room by room, each is evaluated and kept as its small view
    /// while its room is read, and once the room is added every candidate that cannot take an individual slot joins
    /// the room's summary at once. A catch-up of 30,000 candidates therefore holds a few views per room rather than
    /// 30,000 views and grants (BB-A22's 40 MB agent footprint), let alone 30,000 evaluated events with their content.
    /// The few candidates granted an individual present are evaluated again when it is drafted (`apply`).
    private mutating func rankPending(of episodeId: Int64, into episode: inout EpisodeContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        var ranker = FinalSegmentRanker(
            policy: configuration.policy, budget: EpisodeBudget(used: Int(episode.individualUsed), perRoom: [:], sound: episode.sound),
            census: configuration.census)
        var rooms: [RoomNid: RoomId] = [:]
        for room in try txn.query(PendingCatchUpSQL.roomsByEpisode, episodeId) {
            var views: [CatchUpCandidate] = []
            for row in try txn.query(CandidateQuery.pendingOfEpisodeRoom, Parameters(episodeId, room.value)) {
                guard let ranked = try rankable(row.key, for: .ranking, in: &txn) else {
                    continue
                }
                views.append(ranked.view)
                rooms[row.room] = ranked.roomId
            }
            memory.heldRoomViews(views.count)
            guard let roomId = rooms[room] else {
                continue
            }
            let grants = Int(try txn.query(CandidateSQL.roomGrantCount, Parameters(episode.id, room)).first ?? 0)
            for summarised in ranker.add(views, roomGrants: grants) {
                summaries.join(CandidateKey(room: summarised.room, subject: summarised.subject), roomId: roomId, highlight: summarised.highlight)
            }
        }
        let ranking = ranker.finish()
        try apply(ranking, rooms: rooms, in: &txn)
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
            var views: [CatchUpCandidate] = []
            var rooms: [RoomNid: RoomId] = [:]
            for member in members {
                guard let ranked = try rankable(member.row.key, for: .ranking, in: &txn) else {
                    continue
                }
                views.append(ranked.view)
                rooms[member.row.room] = ranked.roomId
            }
            if let episodeId, let stored = try txn.query(EpisodeByIdQuery.byId, episodeId).first {
                var pageEpisode = EpisodeContext(row: stored)
                let ranking = configuration.policy.rankGapPage(views, budget: try budget(of: pageEpisode, rooms: Set(rooms.keys), in: txn))
                try apply(ranking, rooms: rooms, in: &txn)
                pageEpisode.record(ranking.budget)
                try pageEpisode.store(in: &txn)
            } else {
                try apply(configuration.policy.rankFetched(views), rooms: rooms, in: &txn)
            }
        }
    }

    /// The pending candidate `key` evaluated for ranking, or `nil` after deciding it outside the ranking: too old,
    /// silent (an undecryptable silent envelope waits for its key), or ended by a reduction meanwhile.
    ///
    /// A decrypted message whose sender's device list waits for a query (PN 1.7.6) is ranked like any other, with its
    /// sound, so the ranking is the one it would be without the wait; if it is granted an individual present, `apply`
    /// holds that present, and the episode's sound when granted, for the list. The list is read there, for the few
    /// individual grants only, never for a candidate the ranking summarises.
    ///
    /// Each evaluation counts in the owner's memory as `purpose` says (`LedgerMemory.catchUpWork`), so tests check by
    /// count that a ranking evaluates each candidate once and evaluates again only its individual grants.
    private mutating func rankable(_ key: CandidateKey, for purpose: CatchUpEvaluation, in txn: inout WriteTransaction) throws(StoreFailure) -> RankedRow? {
        guard let current = try txn.query(CandidateQuery.bySubject, Parameters(key.room.value, key.subject)).first, current.state == .pendingCatchUp,
            case .interned(let roomId) = try txn.identifier(of: current.room), let event = current.event, let stored = try EventReads.event(event, in: txn),
            case .interned(let sender) = try txn.identifier(of: stored.sender)
        else {
            return nil
        }
        if configuration.policy.isTooOld(current.age) {
            try recordEvaluated(current, event: stored, sender: sender, roomId: roomId, in: &txn)
            try settle(current.with(state: .suppressed(.tooOld)), roomId: roomId, in: &txn)
            return nil
        }
        let facts = try facts(of: current.room, in: txn)
        memory.evaluated(for: purpose)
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
                switch (evaluation.role, evaluation.form) {
                case (.verificationRequestToUser, _): .suppressed(.representedByAlert)
                case (.ignoredServerNotice, _): .suppressed(.serverNoticeOutsideNoticeRoom)
                case (_, .undecryptable): .awaitingDecryption
                case (.message, _), (.callInvite, _), (.unsupportedCall, _): .suppressed(.silentByRules)
                }
            try settle(current.with(state: state), roomId: roomId, in: &txn)
            return nil
        }
        try recordDecision(current, evaluation: evaluation, presentation: presentation, in: &txn)
        if state.delivery == .off {
            try settle(current.with(state: .suppressed(.deviceDeliveryOff)), roomId: roomId, in: &txn)
            return nil
        }
        let view = CatchUpCandidate(
            room: current.room, subject: current.subject, order: current.order, highlight: presentation.highlight, sound: presentation.sound,
            roomSize: facts.roomSize, age: current.age)
        return RankedRow(
            row: current, roomId: roomId, event: stored, sender: sender, evaluation: evaluation, presentation: presentation, view: view, facts: facts)
    }

    /// The individual slot of a catch-up highlight that decrypted after its response's ranking (PN 1.7.6: "a
    /// highlight takes an individual slot if its episode is still open and has budget"), or `nil` when its episode
    /// ended or its budget (per room, per episode, the individual age) refuses one, so it joins the summary instead.
    /// A highlight whose sender's device list waits for a query takes its slot, and the episode's unused sound, as
    /// any other, and its present waits for the list in `awaitingContext`.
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
        let held = try awaitsSenderDevices(late.event.nid, sender: late.sender, evaluation: late.evaluation, in: txn)
        let view = CatchUpCandidate(
            room: late.row.room, subject: late.row.subject, order: late.row.order, highlight: late.presentation.highlight,
            sound: late.presentation.sound, roomSize: late.facts.roomSize, age: late.row.age)
        let ranking = configuration.policy.rankGapPage([view], budget: try budget(of: open, rooms: [late.row.room], in: txn))
        guard let grant = ranking.grants.first, grant.presentation == .individual else {
            return nil
        }
        if held {
            memory.holdGrant(late.row.key, sounds: grant.sound == .sounds)
        } else {
            try draftPresent(
                late.row, event: late.event, sender: late.sender, evaluation: late.evaluation, presentation: late.presentation, facts: late.facts,
                claim: .catchUp(grant.sound, late.presentation.sound), in: &txn)
        }
        var granted = open
        granted.record(ranking.budget)
        if isCurrent {
            episode = granted
        } else {
            try granted.store(in: &txn)
        }
        return held ? .awaitingContext : .shown(.individual)
    }

    /// The budget an episode has spent, with the per-room individual grants of `rooms`.
    private func budget(of episode: EpisodeContext, rooms: Set<RoomNid>, in txn: borrowing WriteTransaction) throws(StoreFailure) -> EpisodeBudget {
        var perRoom: [RoomNid: Int] = [:]
        for room in rooms {
            perRoom[room] = Int(try txn.query(CandidateSQL.roomGrantCount, Parameters(episode.id, room)).first ?? 0)
        }
        return EpisodeBudget(used: Int(episode.individualUsed), perRoom: perRoom, sound: episode.sound)
    }

    /// Writes a ranking's grants: individual grants are presented (a placeholder for an undecryptable event) with the
    /// episode's sound when granted; the rest join their room's summary with the highlight their view ranked by.
    ///
    /// An individual grant's candidate is evaluated again here, in the same transaction and so with the same result
    /// as when it was ranked, because the ranking keeps only views (`rankPending`). A granted message whose sender's
    /// device list waits for a query keeps its grant in `awaitingContext` (PN 1.7.6), where it counts against its
    /// room's allowance (`EpisodeRoomGrantsQuery`): it is presented when the list is settled or the context grace
    /// expires, with the episode's sound when the ranking granted it, and the other grants are presented now.
    private mutating func apply(_ ranking: CatchUpRanking, rooms: [RoomNid: RoomId], in txn: inout WriteTransaction) throws(StoreFailure) {
        for grant in ranking.grants {
            let key = CandidateKey(room: grant.candidate.room, subject: grant.candidate.subject)
            switch grant.presentation {
            case .individual, .placeholder, .ring:
                guard let ranked = try rankable(key, for: .grant, in: &txn) else {
                    continue
                }
                if try awaitsSenderDevices(ranked.event.nid, sender: ranked.sender, evaluation: ranked.evaluation, in: txn) {
                    memory.holdGrant(key, sounds: grant.sound == .sounds)
                    try settle(ranked.row.with(state: .awaitingContext), roomId: ranked.roomId, in: &txn)
                    continue
                }
                try draftPresent(
                    ranked.row, event: ranked.event, sender: ranked.sender, evaluation: ranked.evaluation, presentation: ranked.presentation,
                    facts: ranked.facts, claim: .catchUp(grant.sound, ranked.presentation.sound), in: &txn)
                let state: CandidateState = ranked.evaluation.form == .undecryptable ? .placeholderShown : .shown(.individual)
                try settle(ranked.row.with(state: state), roomId: ranked.roomId, in: &txn)
            case .summarised:
                guard let roomId = rooms[key.room] else {
                    continue
                }
                summaries.join(key, roomId: roomId, highlight: grant.candidate.highlight)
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

/// A pending candidate evaluated for ranking, with what its present needs; held only while one candidate is
/// ranked or presented, never for a whole response.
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
