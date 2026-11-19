internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricPush
internal import FabricStore
internal import FabricSync
internal import os

/// Steps 2 to 8 of PN 1.7.4 for new placements, and the re-evaluations of open candidates whose event decrypted or
/// whose missing context arrived (PN 1.7.6).
extension LedgerPass {
    /// Records the candidate of one event first placed in main at or above the horizon, and decides it.
    mutating func intake(_ placed: PlacedEvent, room: RoomNid, roomId: RoomId, reduction: inout RoomReduction, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let subject = placed.event.nid.value
        guard try txn.query(CandidateQuery.bySubject, Parameters(room.value, subject)).isEmpty,
            case .interned(let sender) = try txn.identifier(of: placed.event.sender)
        else {
            return
        }
        let evidence = evidence(for: placed.event)
        let thread = try EventReads.threadRoot(of: placed.event.nid, in: txn)
        let episodeId: Int64? = evidence.arrival == .catchUp ? catchUpEpisode(room: room, in: txn) : nil
        let row = CandidateRow(
            room: room, subject: subject, source: .timeline, placement: origin.placement, threadRoot: thread, order: placed.placement.key,
            arrivalCommit: commit, arrival: evidence.arrival, episode: episodeId, ageMilliseconds: StoredAge.milliseconds(evidence.age),
            state: .suppressed(.notApplicable), summary: nil)
        let state = try newState(row, event: placed.event, sender: sender, roomId: roomId, reduction: &reduction, in: &txn)
        let decided = row.with(state: state)
        try CandidateStore.insert(decided, roomId: roomId, in: &txn)
        rememberArrival(of: decided)
        if case .pendingCatchUp = state {
            try collectFetched(decided, roomId: roomId, in: &txn)
        }
    }

    /// Remembers the arrival of a new live candidate that waits (for its key or its push context), so its grace
    /// expiry or late decision may sound (PN 1.7.6). Only a first placement remembers: a re-evaluated candidate keeps
    /// the arrival its owner saw, or none when it was inherited from a previous owner, so a key that comes before the
    /// new owner's first deadline never gives an inherited candidate a fresh arrival and its sound (CR-W7-12).
    private func rememberArrival(of row: CandidateRow) {
        guard row.arrival == .live, row.state == .awaitingDecryption || row.state == .awaitingContext else {
            return
        }
        memory.arrived(CandidateKey(room: row.room, subject: row.subject), at: receivedAt)
    }

    /// The state of a new candidate, with its present drafted when it is shown.
    private mutating func newState(
        _ row: CandidateRow, event: StoredEvent, sender: UserId, roomId: RoomId, reduction: inout RoomReduction, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CandidateState {
        if event.redaction == .redacted {
            return .suppressed(.redactedBeforeShown)
        }
        if account.ignoredNids.contains(event.sender) || reduction.membership != .joined {
            return .suppressed(.notApplicable)
        }
        let seen: SuppressionReason?
        if try reduction.coverage(order: row.order, thread: row.threadRoot, in: txn) != nil {
            seen = .readBeforeShown
        } else if case .visibleGap(let shownRoom) = origin, shownRoom == roomId, isShowing(roomId) {
            seen = .viewedInTimeline
        } else if case .unignoreRefetch = origin {
            seen = .missedWhileIgnored
        } else if try UnignoredSenders.withheld(sender: event.sender, sentAt: event.originTimestamp, in: txn) {
            seen = .missedWhileIgnored
        } else {
            seen = nil
        }
        let facts = try facts(of: row.room, in: txn)
        guard
            let evaluation = try LedgerEvaluation.evaluate(
                event, roomId: roomId, sender: sender, account: account, roomFacts: facts, plaintext: configuration.plaintext,
                ownUser: configuration.account, in: txn)
        else {
            Log.notifications.error("a placed event's stored bytes did not parse; it is not evaluated")
            return seen.map(CandidateState.suppressed) ?? .suppressed(.silentByRules)
        }
        arrivalReadings[event.nid.value] = ArrivalReading(evaluation)
        if let seen {
            if let presentation = evaluation.provisionalPresentation {
                try recordDecision(row, evaluation: evaluation, presentation: presentation, in: &txn)
            }
            return .suppressed(seen)
        }
        return try decide(row, event: event, sender: sender, evaluation: evaluation, roomId: roomId, facts: facts, in: &txn)
    }

    /// Decides a candidate from its evaluation (new placements and re-evaluations share it).
    mutating func decide(
        _ row: CandidateRow, event: StoredEvent, sender: UserId, evaluation: LedgerEvaluation, roomId: RoomId, facts: RoomPushFacts,
        provisional: ProvisionalUse = .afterGraceOnly, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CandidateState {
        switch evaluation.role {
        case .verificationRequestToUser:
            return .suppressed(.representedByAlert)
        case .ignoredServerNotice:
            return .suppressed(.serverNoticeOutsideNoticeRoom)
        case .callInvite where evaluation.form != .undecryptable:
            if let state = try callInvite(row, event: event, sender: sender, evaluation: evaluation, roomId: roomId, in: &txn) {
                return state
            }
        case .callInvite, .message, .unsupportedCall:
            break
        }
        if evaluation.form == .undecryptable, row.arrival == .live {
            try holdForDecryption(row, roomId: roomId, in: &txn)
            return .awaitingDecryption
        }
        if case .undetermined(let missing, _) = evaluation.push, provisional == .afterGraceOnly, row.arrival == .live || !isDecidingCatchUpNow {
            // A live message in the conversation the person is looking at is being read (PN 1.7.9): it never notifies,
            // so it does not wait for its room's push context, which would decide it later against a later attention.
            if row.arrival == .live, try isFocused(on: row, roomId: roomId, in: txn) {
                return .suppressed(.focused)
            }
            try requestContext(row, missing: missing, in: &txn)
            return row.arrival == .live ? .awaitingContext : .pendingCatchUp
        }
        guard let presentation = evaluation.provisionalPresentation else {
            return evaluation.form == .undecryptable ? .awaitingDecryption : .suppressed(.silentByRules)
        }
        try recordDecision(row, evaluation: evaluation, presentation: presentation, in: &txn)
        if state.delivery == .off {
            return .suppressed(.deviceDeliveryOff)
        }
        guard row.arrival == .live else {
            return configuration.policy.isTooOld(row.age) ? .suppressed(.tooOld) : .pendingCatchUp
        }
        if try isFocused(on: row, roomId: roomId, in: txn) {
            return .suppressed(.focused)
        }
        if provisional == .afterGraceOnly, try awaitsSenderDevices(event.nid, sender: sender, evaluation: evaluation, in: txn) {
            return .awaitingContext
        }
        try draftPresent(row, event: event, sender: sender, evaluation: evaluation, presentation: presentation, facts: facts, claim: .live(presentation.highlight, presentation.sound), in: &txn)
        return evaluation.form == .undecryptable ? .placeholderShown : .shown(.individual)
    }

    /// Whether a decrypted message reads as `notCrossSigned` only because its sender's device list still waits for a
    /// query (PN 1.7.6): its notification, live or catch-up, and a placeholder's update wait for the list, bounded by the
    /// context grace, rather than carrying the 1.7.10 sentence for good.
    func awaitsSenderDevices(_ event: EventNid, sender: UserId, evaluation: LedgerEvaluation, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        guard evaluation.form == .decrypted, evaluation.role == .message else {
            return false
        }
        return try configuration.authenticity.awaitsSenderDevices(of: event, sentBy: sender, in: txn)
    }

    /// Drafts the present of a shown candidate: its own notification, a placeholder for an undecryptable event, or
    /// an `unsupportedCall` notification for a MatrixRTC event. A placeholder keeps the candidate's remembered arrival
    /// (`settle`), which a call invite's late key needs for its ring's remaining lifetime (PN 1.9).
    mutating func draftPresent(
        _ row: CandidateRow, event: StoredEvent, sender: UserId, evaluation: LedgerEvaluation, presentation: NotifyPresentation,
        facts: RoomPushFacts, claim: SoundClaim, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard
            let request = try messageRequest(
                row, event: event, sender: sender, evaluation: evaluation, highlight: presentation.highlight, facts: facts, authenticity: .fresh, in: txn)
        else {
            return
        }
        draft(request, lane: .messages, claim: claim)
        if evaluation.form != .undecryptable {
            memory.forget(CandidateKey(room: row.room, subject: row.subject))
        }
    }

    /// The request of a message-like candidate as its content stands now (the effective content after edits), with the
    /// authenticity of the event whose content it shows (PN 1.7.10, CR-W7-22): computed afresh for a new present, or
    /// for an update the authenticity its posted text carries, made stricter only by an encrypted edit's own.
    func messageRequest(
        _ row: CandidateRow, event: StoredEvent, sender: UserId, evaluation: LedgerEvaluation, highlight: HighlightTweak, facts: RoomPushFacts,
        authenticity basis: AuthenticityBasis, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> PresentationRequest? {
        guard case .interned(let roomId) = try txn.identifier(of: row.room), let eventNid = row.event else {
            return nil
        }
        let subject = MessageSubject(
            room: try EventReads.roomLabel(room: row.room, roomId: roomId, in: txn), roomNid: row.room, event: eventNid, threadRoot: row.threadRoot,
            sender: sender, highlight: highlight, roomSize: facts.roomSize)
        let label = try EventReads.senderLabel(room: row.room, sender: event.sender, senderId: sender, in: txn)
        switch (evaluation.form, evaluation.role) {
        case (.undecryptable, _):
            return try builder.placeholder(subject, sender: label)
        case (_, .unsupportedCall):
            return try builder.unsupportedCall(subject, sender: label)
        case (.clear, _), (.decrypted, _):
            let effective = try effectiveContent(of: eventNid, evaluation: evaluation, serverNotices: facts.serverNotices, in: txn)
            let edit = try editAuthenticity(of: eventNid, sender: sender, room: row.room, in: txn)
            let authenticity: NotificationAuthenticity
            switch basis {
            case .fresh:
                let original =
                    evaluation.form == .decrypted
                    ? try notificationAuthenticity(of: eventNid, sender: sender, room: row.room, in: txn)
                    : try clearAuthenticity(of: eventNid, room: row.room, in: txn)
                authenticity = original.combined(with: edit)
            case .posted(let posted):
                authenticity = posted.combined(with: edit)
            }
            let replyType = (try? EventType(evaluation.form == .decrypted ? "m.room.encrypted" : "m.room.message"))
            let replies: ReplyOffer =
                if let replyType { ReplyOffer.of(account: facts.account, levels: facts.levels, creators: facts.creators, sending: replyType) } else { .offered }
            // The pills of the body read the names the conversation's rows give their people, from what this Mac holds
            // (owner report R14); a person it holds nothing of reads as their user ID, never the sender's link text.
            var mentioned: [String: UserText] = [:]
            for person in NotificationContentBuilder.mentionedPeople(type: evaluation.type, content: effective?.root).prefix(16) {
                if case .interned(let personNid) = try txn.lookup(person),
                    case .named(let name) = try RoomSummaryRead.memberName(of: person, nid: personNid, in: row.room, store: txn), name != UserText(person.rawValue)
                {
                    mentioned[person.rawValue] = name
                }
            }
            return try builder.message(
                subject, sender: label, type: evaluation.type, content: effective?.root, authenticity: authenticity, mentioned: mentioned, replies: replies)
        }
    }

    /// The notification authenticity of the decrypted `event` sent by `sender` in `room`: another user's session names
    /// its owner with DC's label for them in the room (the user ID while none is known).
    func notificationAuthenticity(of event: EventNid, sender: UserId, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> NotificationAuthenticity
    {
        switch try configuration.authenticity.authenticity(of: event, sentBy: sender, in: txn) {
        case .otherUsersDevice(let owner)?:
            var label = SenderLabel.userId(owner)
            if case .interned(let ownerNid) = try txn.lookup(owner),
                case .known(let known) = try EventReads.senderLabel(room: room, sender: ownerNid, senderId: owner, in: txn)
            {
                label = known
            }
            return .otherUsersDevice(SessionOwner(label: label, user: owner))
        case .notCrossSigned?:
            return .notCrossSigned
        case .verified?, .crossSignedUnverifiedUser?, .identitylessDevice?, .unauthenticatedSource?, .sharedByInviter?, .deletedDevice?,
            .senderIdentityChanged?, nil:
            return .standard
        }
    }

    /// The authenticity of the clear `event` of `room`: `sentInClear` when it arrived in clear where this Mac knows the
    /// room to be encrypted (`ClearArrival`), as its row and the room list's preview say.
    private func clearAuthenticity(of event: EventNid, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> NotificationAuthenticity
    {
        guard let stored = try EventReads.event(event, in: txn) else {
            return .standard
        }
        let relation = (try? JSONDocument.parse(stored.raw))?.root["content"]?["m.relates_to"]
        let target: EventId?
        if (try? relation?.decode(String.self, at: "rel_type")) == "m.replace" {
            target = try? relation?.decode(EventId.self, at: "event_id")
        } else {
            target = try? relation?["m.in_reply_to"]?.decode(EventId.self, at: "event_id")
        }
        let related = try ClearArrival.relation(to: target, in: txn)
        let stateKey: ClearArrivalStateKey = stored.stateKey == nil ? .absent : .present
        let marked = try ClearArrival.room(room, in: txn).marks(event, type: stored.type, stateKey: stateKey, relation: related, in: txn)
        return marked ? .sentInClear : .standard
    }

    /// The authenticity of `event`'s latest edit when that edit is encrypted and decrypted: its content is what the
    /// notification shows, so a bridged or unverified edit carries its own exception.
    private func editAuthenticity(of event: EventNid, sender: UserId, room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> NotificationAuthenticity
    {
        guard let edit = try EventReads.latestEdit(of: event, in: txn), let stored = try EventReads.event(edit, in: txn),
            stored.type == "m.room.encrypted"
        else {
            return .standard
        }
        return try notificationAuthenticity(of: edit, sender: sender, room: room, in: txn)
    }

    /// Whether the person is looking at the candidate's conversation (or thread) at its live edge in this transaction's
    /// attention facts (PN 1.7.9).
    func isFocused(on row: CandidateRow, roomId: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .app = attention else {
            return false
        }
        return attention.isFocused(account: configuration.accountKey, room: roomId, thread: try threadSelection(row, in: txn), at: now)
    }

    /// The thread selection of a candidate for the focus predicate.
    func threadSelection(_ row: CandidateRow, in txn: borrowing WriteTransaction) throws(StoreFailure) -> ThreadSelection {
        guard let root = row.threadRoot, case .interned(let rootId) = try txn.identifier(of: root) else {
            return .main
        }
        return .thread(root: rootId)
    }

    /// Whether the app shows `roomId` in any timeline the window shows (any account's view of it counts only when it is
    /// this account's).
    func isShowing(_ roomId: RoomId) -> Bool {
        guard case .app(let app) = attention else {
            return false
        }
        return app.shownTimelines.contains { timeline in timeline.account == configuration.accountKey && timeline.room == roomId }
    }

    /// Whether this transaction decides catch-up candidates itself (a final segment or a fetched page), rather
    /// than leaving them pending for a later final segment.
    var isDecidingCatchUpNow: Bool {
        switch origin {
        case .stream(_, .final, _, _), .gapFillPage, .visibleGap, .otherPagination, .unignoreRefetch, .job, .other: true
        case .stream(_, .partial, _, _), .initialSkeleton: false
        }
    }

    /// The episode a catch-up candidate of this transaction belongs to: the response's episode, or for a gap-fill
    /// page the episode its work row carries.
    func catchUpEpisode(room: RoomNid, in txn: borrowing WriteTransaction) -> Int64? {
        switch origin {
        case .stream: episode?.id
        case .gapFillPage: pageEpisodes[room]
        case .visibleGap, .otherPagination, .unignoreRefetch, .job, .other, .initialSkeleton: nil
        }
    }

    /// Queues a fetched placement's catch-up candidate for the page rules, or leaves a stream candidate pending for
    /// the final segment's ranking.
    private mutating func collectFetched(_ row: CandidateRow, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        if case .stream = origin {
            return
        }
        guard case .interned(let sender) = try txn.identifier(of: try senderNid(of: row, in: txn)),
            let candidate = try rankingView(row, sender: sender, roomId: roomId, in: &txn)
        else {
            return
        }
        fetchedCatchUp.append(FetchedCatchUp(row: row, roomId: roomId, candidate: candidate))
    }

    /// The sender integer of a timeline candidate's event.
    func senderNid(of row: CandidateRow, in txn: borrowing WriteTransaction) throws(StoreFailure) -> UserNid {
        guard let event = row.event, let stored = try EventReads.event(event, in: txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a candidate's event is not stored"))
        }
        return stored.sender
    }

    /// The ranking view of a catch-up candidate, from a fresh evaluation; `nil` when it no longer notifies.
    mutating func rankingView(_ row: CandidateRow, sender: UserId, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure)
        -> CatchUpCandidate?
    {
        guard let event = row.event, let stored = try EventReads.event(event, in: txn) else {
            return nil
        }
        let facts = try facts(of: row.room, in: txn)
        guard
            let evaluation = try LedgerEvaluation.evaluate(
                stored, roomId: roomId, sender: sender, account: account, roomFacts: facts, plaintext: configuration.plaintext,
                ownUser: configuration.account, in: txn), let presentation = evaluation.provisionalPresentation
        else {
            return nil
        }
        return CatchUpCandidate(
            room: row.room, subject: row.subject, order: row.order, highlight: presentation.highlight, sound: presentation.sound,
            roomSize: facts.roomSize, age: row.age)
    }

    /// Holds an undecryptable live candidate for its key: at most 50 per room wait; older ones become
    /// `expiredUndecrypted` (they still count as unread, PN 1.7.6). Its arrival is remembered by `intake` only, for a
    /// first placement.
    private mutating func holdForDecryption(_ row: CandidateRow, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let waiting = try txn.query(AwaitingDecryptionQuery.liveOfRoom, row.room)
        for subject in waiting.dropFirst(Self.decryptionWaitCap - 1) {
            guard let waitingRow = try txn.query(CandidateQuery.bySubject, Parameters(row.room.value, subject)).first else {
                continue
            }
            try CandidateStore.update(waitingRow.with(state: .suppressed(.expiredUndecrypted)), roomId: roomId, in: &txn)
            memory.forget(CandidateKey(room: row.room, subject: subject))
        }
    }

    /// Queues DC's state fetch for an undetermined evaluation (PN 1.7.6) through `NotifyWorkJob`. A re-evaluation
    /// that lands here (a key that came, its context still missing) keeps the candidate's remembered arrival as it
    /// was: an inherited candidate stays without one, so its later present is silent (CR-W7-12).
    private mutating func requestContext(_ row: CandidateRow, missing: Set<ContextNeed>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try NotifyWorkJob.markStateFetch(room: row.room, in: &txn)
        Log.notifications.notice("push context missing for \(missing.count, privacy: .public) conditions; state fetch queued")
    }

    /// The most live candidates that wait for decryption per room.
    static let decryptionWaitCap = 50
}

/// Which authenticity a message request carries (PN 1.7.10, CR-W7-22).
enum AuthenticityBasis: Sendable, Equatable {
    /// The event's authenticity now: a new present, or a placeholder's update after its late decryption.
    case fresh
    /// The authenticity of the posted notification: an update keeps it, so a later trust change never adds content a
    /// notification withheld, nor removes a warning it carried.
    case posted(NotificationAuthenticity)
}

/// When an undetermined evaluation may use its provisional decision (PN 1.7.6).
enum ProvisionalUse: Sendable, Equatable {
    /// Only after the context grace, or at a final segment's ranking.
    case afterGraceOnly
    /// Now: the grace expired.
    case whenUndetermined
}
