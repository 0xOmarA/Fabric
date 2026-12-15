internal import FabricCore
internal import FabricJSON
internal import FabricPush
internal import FabricStore
internal import FabricSync

/// Re-evaluation of open candidates (PN 1.7.6), the reductions and the withdrawal and update rules (PN 1.7.8).
extension LedgerPass {
    /// Re-evaluates the room's open candidates whose events decrypted, and those waiting for context when the
    /// room's state changed, and records the decisions of closed candidates whose events decrypted (PN 1.7.1); a room
    /// marked for anything else (a receipt, a read marker) reads no candidate here.
    mutating func reevaluate(room: RoomNid, roomId: RoomId, decrypted: Set<EventId>, context: Bool, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard !decrypted.isEmpty || context else {
            return
        }
        var subjects = Set<Int64>()
        for event in decrypted {
            if case .interned(let reference) = try txn.lookup(event) {
                subjects.insert(reference.nid.value)
            }
        }
        let open = try txn.query(OpenCandidatesQuery.ofRoom, room)
        memory.read(candidates: open.count)
        var closed = subjects
        for row in open {
            closed.remove(row.subject)
            guard row.source == .timeline, row.arrivalCommit != commit else {
                continue
            }
            let afterDecryption = subjects.contains(row.subject)
            let waitsForContext = context && row.state == .awaitingContext
            guard afterDecryption || waitsForContext else {
                continue
            }
            try reevaluate(row, roomId: roomId, in: &txn)
        }
        try recordClosedAfterDecryption(subjects: closed, room: room, roomId: roomId, in: &txn)
    }

    /// Re-evaluates the candidates held for their senders' device lists (PN 1.7.6) whose senders' trust inputs this
    /// transaction changed: a list applied, a device stored, a recorded sender upgraded. They are the live messages and
    /// the catch-up grants waiting in `awaitingContext`, and the shown placeholders whose update this owner holds. A
    /// candidate whose sender's list still waits for a query stays held, and one that waits for its room's push context
    /// is left to the room's state, so neither asks for anything twice.
    mutating func reevaluateAfterTrust(_ trust: TrustMarks, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !trust.isEmpty else {
            return
        }
        try releaseHeldUpdates(trust, in: &txn)
        for row in try txn.query(InspectWaitingQuery.all, NoBindings()) where row.state == .awaitingContext {
            guard row.arrivalCommit != commit, let event = row.event, let stored = try EventReads.event(event, in: txn),
                case .interned(let sender) = try txn.identifier(of: stored.sender), trust.names(sender),
                case .interned(let roomId) = try txn.identifier(of: row.room),
                !(try configuration.authenticity.awaitsSenderDevices(of: event, sentBy: sender, in: txn))
            else {
                continue
            }
            let facts = try facts(of: row.room, in: txn)
            guard
                let evaluation = try LedgerEvaluation.evaluate(
                    stored, roomId: roomId, sender: sender, account: account, roomFacts: facts, plaintext: configuration.plaintext,
                    ownUser: configuration.account, in: txn), evaluation.form == .decrypted, !evaluation.isUndetermined
            else {
                continue
            }
            try reevaluate(row, roomId: roomId, in: &txn)
        }
    }

    /// Posts the held updates of shown placeholders (PN 1.7.6) whose senders' trust inputs this transaction changed and
    /// whose senders' lists are settled now.
    private mutating func releaseHeldUpdates(_ trust: TrustMarks, in txn: inout WriteTransaction) throws(StoreFailure) {
        for key in memory.heldUpdates {
            guard let row = try txn.query(CandidateQuery.bySubject, Parameters(key.room.value, key.subject)).first, row.state == .placeholderShown,
                row.arrivalCommit != commit, let event = row.event, let stored = try EventReads.event(event, in: txn),
                case .interned(let sender) = try txn.identifier(of: stored.sender), trust.names(sender),
                case .interned(let roomId) = try txn.identifier(of: row.room)
            else {
                continue
            }
            try reevaluate(row, roomId: roomId, in: &txn)
        }
    }

    /// Re-evaluates one candidate after its event decrypted, its context arrived or its sender's device list did.
    /// `senderDevices` says whether a placeholder's update may still wait for its sender's device list (PN 1.7.6): it
    /// may, except when the wait's context grace expired.
    mutating func reevaluate(
        _ row: CandidateRow, roomId: RoomId, senderDevices: SenderDeviceWait = .mayWait, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard let event = row.event, let stored = try EventReads.event(event, in: txn), case .interned(let sender) = try txn.identifier(of: stored.sender)
        else {
            return
        }
        let facts = try facts(of: row.room, in: txn)
        guard
            let evaluation = try LedgerEvaluation.evaluate(
                stored, roomId: roomId, sender: sender, account: account, roomFacts: facts, plaintext: configuration.plaintext,
                ownUser: configuration.account, in: txn)
        else {
            return
        }
        if !evaluation.isUndetermined {
            try settleArrivalMention(of: event, evaluation: evaluation, in: &txn)
        }
        switch row.state {
        case .awaitingDecryption, .awaitingContext:
            guard evaluation.form != .undecryptable || row.state == .awaitingContext else {
                return
            }
            if evaluation.role == .ignoredServerNotice {
                try settle(row.with(state: .suppressed(.serverNoticeOutsideNoticeRoom)), roomId: roomId, in: &txn)
                return
            }
            if evaluation.form != .undecryptable, evaluation.provisionalPresentation == nil, evaluation.role != .verificationRequestToUser,
                !evaluation.isUndetermined
            {
                try settle(row.with(state: .suppressed(.silentAfterDecryption)), roomId: roomId, in: &txn)
                return
            }
            let state = try decideLate(row, event: stored, sender: sender, evaluation: evaluation, roomId: roomId, facts: facts, in: &txn)
            try settle(row.with(state: state), roomId: roomId, in: &txn)
        case .placeholderShown:
            guard evaluation.form != .undecryptable else {
                return
            }
            let identifier = try builder.identifier(.event(room: row.room, event: event))
            if evaluation.role == .callInvite {
                try decisions.withdraw(identifier, in: &txn)
                let state = try callInvite(row, event: stored, sender: sender, evaluation: evaluation, roomId: roomId, in: &txn)
                try settle(row.with(state: state ?? .withdrawn(.silentAfterDecryption)), roomId: roomId, in: &txn)
                return
            }
            guard let presentation = evaluation.provisionalPresentation else {
                try decisions.withdraw(identifier, in: &txn)
                try settle(row.with(state: .withdrawn(.silentAfterDecryption)), roomId: roomId, in: &txn)
                return
            }
            if senderDevices == .mayWait, try awaitsSenderDevices(event, sender: sender, evaluation: evaluation, in: txn) {
                memory.holdUpdate(row.key)
                return
            }
            try recordDecision(row, evaluation: evaluation, presentation: presentation, in: &txn)
            if let request = try messageRequest(
                row, event: stored, sender: sender, evaluation: evaluation, highlight: presentation.highlight, facts: facts, authenticity: .fresh, in: txn)
            {
                try decisions.update(request, in: &txn)
            }
            try settle(row.with(state: .shown(.individual)), roomId: roomId, in: &txn)
        case .summarised:
            guard evaluation.form != .undecryptable else {
                return
            }
            if let presentation = evaluation.provisionalPresentation {
                try recordDecision(row, evaluation: evaluation, presentation: presentation, in: &txn)
                return
            }
            guard let summary = row.summary else {
                return
            }
            try settle(row.with(state: .withdrawn(.silentAfterDecryption)), roomId: roomId, in: &txn)
            summaries.recount(room: row.room, roomId: roomId, generation: summary.generation)
        case .pendingCatchUp, .shown, .withdrawn, .suppressed:
            return
        }
    }

    /// A late decision (PN 1.7.6): a live candidate is presented individually, sounding only while its owner
    /// remembers an arrival less than 30 minutes ago (read before `settle` forgets it); a catch-up candidate joins the pending ranking while its
    /// response is still applying, else a highlight takes an individual slot while its episode is open and has
    /// budget, and everything else joins its room's summary. A catch-up candidate in `awaitingContext` holds the
    /// individual present its ranking granted for its sender's device list, and takes it once the list is settled.
    private mutating func decideLate(
        _ row: CandidateRow, event: StoredEvent, sender: UserId, evaluation: LedgerEvaluation, roomId: RoomId, facts: RoomPushFacts,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CandidateState {
        if row.arrival == .catchUp, row.state == .awaitingContext, let presentation = evaluation.provisionalPresentation {
            if try awaitsSenderDevices(event.nid, sender: sender, evaluation: evaluation, in: txn) {
                return .awaitingContext
            }
            return try presentHeldGrant(row, event: event, sender: sender, evaluation: evaluation, presentation: presentation, facts: facts, in: &txn)
        }
        if row.arrival == .catchUp, evaluation.role == .message || evaluation.role == .unsupportedCall, let presentation = evaluation.provisionalPresentation {
            try recordDecision(row, evaluation: evaluation, presentation: presentation, in: &txn)
            if let episodeId = row.episode, episodeId == episode?.id, !origin.isFinalSegment, episode?.response == .applying {
                return .pendingCatchUp
            }
            guard state.delivery == .on, !configuration.policy.isTooOld(row.age) else {
                return state.delivery == .on ? .suppressed(.tooOld) : .suppressed(.deviceDeliveryOff)
            }
            let late = LateCatchUp(row: row, event: event, sender: sender, evaluation: evaluation, presentation: presentation, facts: facts)
            if presentation.highlight == .highlight, let granted = try lateHighlightSlot(late, in: &txn) {
                return granted
            }
            summaries.join(row.key, roomId: roomId, highlight: presentation.highlight)
            return row.state
        }
        let remembered = memory.arrival(of: CandidateKey(room: row.room, subject: row.subject))
        let decided = try decide(row, event: event, sender: sender, evaluation: evaluation, roomId: roomId, facts: facts, in: &txn)
        guard case .shown(.individual) = decided, let index = drafts.indices.last,
            case .live(let highlight, let sound) = drafts[index].claim
        else {
            return decided
        }
        let recent = remembered.map { now - $0 < Self.lateSoundWindow } ?? false
        drafts[index] = PresentDraft(request: drafts[index].request, lane: drafts[index].lane, claim: recent ? .live(highlight, sound) : .silent)
        return decided
    }

    /// Presents a catch-up candidate's held individual grant (PN 1.7.6), with the episode's sound when its ranking gave
    /// it that sound and this owner made the ranking (a previous owner's held grant is posted silently, CR-W7-12), so
    /// waiting for the list delays the catch-up's one sound but never loses it. With delivery off it is suppressed
    /// instead.
    mutating func presentHeldGrant(
        _ row: CandidateRow, event: StoredEvent, sender: UserId, evaluation: LedgerEvaluation, presentation: NotifyPresentation, facts: RoomPushFacts,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> CandidateState {
        guard state.delivery == .on else {
            return .suppressed(.deviceDeliveryOff)
        }
        try recordDecision(row, evaluation: evaluation, presentation: presentation, in: &txn)
        let claim: SoundClaim = memory.grantSounds(row.key) ? .heldGrant(presentation.sound) : .silent
        try draftPresent(row, event: event, sender: sender, evaluation: evaluation, presentation: presentation, facts: facts, claim: claim, in: &txn)
        return .shown(.individual)
    }

    /// Applies the reductions to the room's open candidates (PN 1.7.4 step 5, 1.7.8): membership ended, redaction,
    /// an ignored sender, and coverage by a read position or the read marker. The candidates and their events'
    /// sender and redaction come from one statement (`ReducibleCandidatesQuery`), since every marked room is reduced.
    mutating func reduce(
        room: RoomNid, roomId: RoomId, reduction: inout RoomReduction, mainThrough: [UInt8]? = nil, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let reducible: [ReducibleCandidateRow]
        if let mainThrough {
            reducible = try txn.query(CoveredCandidatesQuery.ofRoom, Parameters(room, mainThrough))
        } else {
            reducible = try txn.query(ReducibleCandidatesQuery.ofRoom, room)
        }
        memory.read(candidates: reducible.count)
        for open in reducible {
            let row = open.candidate
            guard row.arrivalCommit != commit || row.state == .pendingCatchUp else {
                continue
            }
            if case .shown(.ring) = row.state {
                continue
            }
            if row.source == .invite {
                if reduction.membership != .invited {
                    try end(row, roomId: roomId, withdrawal: .membershipEnded, suppression: .notApplicable, in: &txn)
                }
                continue
            }
            guard let event = open.event else {
                continue
            }
            if reduction.membership != .joined {
                try end(row, roomId: roomId, withdrawal: .membershipEnded, suppression: .notApplicable, in: &txn)
            } else if event.redaction == .redacted {
                try end(row, roomId: roomId, withdrawal: .redacted, suppression: .redactedBeforeShown, in: &txn)
            } else if account.ignoredNids.contains(event.sender) {
                try end(row, roomId: roomId, withdrawal: .senderIgnored, suppression: .notApplicable, in: &txn)
            } else if let coverage = try reduction.coverage(order: row.order, thread: row.threadRoot, in: txn) {
                try end(row, roomId: roomId, withdrawal: coverage.withdrawal, suppression: .readBeforeShown, in: &txn)
            }
        }
    }

    /// Ends an open candidate: a shown one is withdrawn (its notification, or its place in the summary), one not
    /// shown yet is suppressed.
    mutating func end(_ row: CandidateRow, roomId: RoomId, withdrawal: WithdrawalReason, suppression: SuppressionReason, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        switch row.state {
        case .placeholderShown, .shown(.individual), .shown(.placeholder):
            let subject: NotificationSubject =
                row.source == .invite
                ? .invite(room: row.room, membershipEpoch: row.subject) : .event(room: row.room, event: try eventNid(row))
            try decisions.withdraw(try builder.identifier(subject), in: &txn)
            try settle(row.with(state: .withdrawn(withdrawal)), roomId: roomId, in: &txn)
        case .summarised:
            try settle(row.with(state: .withdrawn(withdrawal)), roomId: roomId, in: &txn)
            if let summary = row.summary {
                summaries.recount(room: row.room, roomId: roomId, generation: summary.generation)
            }
        case .shown(.ring), .shown(.summarised):
            try settle(row.with(state: .withdrawn(withdrawal)), roomId: roomId, in: &txn)
        case .awaitingDecryption, .awaitingContext, .pendingCatchUp:
            try settle(row.with(state: .suppressed(suppression)), roomId: roomId, in: &txn)
        case .withdrawn, .suppressed:
            return
        }
    }

    /// Writes a candidate's new state and forgets its arrival once it left the waiting states and its placeholder: a
    /// shown placeholder keeps the arrival, since its key may still turn it into a ring whose remaining lifetime
    /// counts from the invite's receipt, not from the key's response (PN 1.9 "Start" and "Encrypted DM").
    mutating func settle(_ row: CandidateRow, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try CandidateStore.update(row, roomId: roomId, in: &txn)
        if row.state != .awaitingContext, let event = row.event {
            try settleArrivalMention(of: event, in: &txn)
        }
        switch row.state {
        case .awaitingDecryption, .awaitingContext, .placeholderShown: break
        case .pendingCatchUp, .shown, .summarised, .withdrawn, .suppressed: memory.forget(CandidateKey(room: row.room, subject: row.subject))
        }
    }

    /// Updates the notifications of edited events (PN 1.7.8): a valid `m.replace` placed in this transaction updates
    /// its target's notification in place, silently and only while its presented row is `pending` or `delivered`;
    /// a dismissed, withdrawn or pruned row is never brought back by an edit.
    mutating func updateEdits(placed: [PlacedEvent], room: RoomNid, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        for edit in placed {
            guard let target = try EventReads.replacedEvent(by: edit.event.nid, in: txn),
                let row = try txn.query(CandidateQuery.bySubject, Parameters(room.value, target.value)).first, row.state == .shown(.individual)
            else {
                continue
            }
            try refresh(row, roomId: roomId, in: &txn)
        }
    }

    /// Rebuilds the requests of the room's shown candidates after its membership changed and issues a silent update
    /// where the text changed: a pending sender lookup resolved (PN 1.7.10; PN-T21). With privacy `hidden` no
    /// sender appears, so nothing changes.
    mutating func updateSenderLabels(room: RoomNid, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard state.privacy != .hidden else {
            return
        }
        let open = try txn.query(OpenCandidatesQuery.ofRoom, room)
        memory.read(candidates: open.count)
        for row in open where row.source == .timeline && row.arrivalCommit != commit {
            switch row.state {
            case .shown(.individual), .placeholderShown: try refresh(row, roomId: roomId, in: &txn)
            case .awaitingDecryption, .awaitingContext, .pendingCatchUp, .shown, .summarised, .withdrawn, .suppressed: continue
            }
        }
    }

    /// Updates a shown candidate's live notification when its rebuilt request's text differs. A placeholder whose event
    /// decrypted waits for its own update (held for its sender's device list, PN 1.7.6), which carries the label as it
    /// stands then; refreshing it here would post its content without that wait.
    private mutating func refresh(_ row: CandidateRow, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let identifier = try builder.identifier(.event(room: row.room, event: try eventNid(row)))
        guard let presented = try txn.query(PresentedQuery.byIdentifier, identifier.rawValue).first,
            presented.state == .pending || presented.state == .delivered, let current = try PresentedPayload.request(of: presented, in: txn),
            let event = row.event, let stored = try EventReads.event(event, in: txn), case .interned(let sender) = try txn.identifier(of: stored.sender)
        else {
            return
        }
        let facts = try facts(of: row.room, in: txn)
        guard
            let evaluation = try LedgerEvaluation.evaluate(
                stored, roomId: roomId, sender: sender, account: account, roomFacts: facts, plaintext: configuration.plaintext,
                ownUser: configuration.account, in: txn), row.state != .placeholderShown || evaluation.form == .undecryptable,
            let rebuilt = try messageRequest(
                row, event: stored, sender: sender, evaluation: evaluation, highlight: evaluation.provisionalPresentation?.highlight ?? .plain,
                facts: facts, authenticity: current.text.postedAuthenticity, in: txn), rebuilt.text != current.text
        else {
            return
        }
        try decisions.update(rebuilt, in: &txn)
    }

    /// The effective content of an event: the latest valid edit's `m.new_content`, else its own content. An edit
    /// into an `m.server_notice` outside the server-notices room is ignored (DC 9.9), so the original stands.
    func effectiveContent(
        of event: EventNid, evaluation: LedgerEvaluation, serverNotices: ServerNoticeRoom, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> JSONDocument? {
        guard let edit = try EventReads.latestEdit(of: event, in: txn), let stored = try EventReads.event(edit, in: txn) else {
            return evaluation.content
        }
        let content: JSONView?
        if stored.type == "m.room.encrypted" {
            switch try configuration.plaintext.plaintext(of: edit, in: txn) {
            case .decrypted(let payload): content = try? payload.content.document().root
            case .notDecrypted: content = nil
            }
        } else {
            content = stored.envelope?.root["content"]
        }
        guard let replacement = content?["m.new_content"], replacement.kind == .object,
            !serverNotices.ignores(type: evaluation.type, content: replacement)
        else {
            return evaluation.content
        }
        return (try? JSONDocument.parse(replacement.raw.bytes)) ?? evaluation.content
    }

    /// Withdraws the open candidates of senders the user now ignores, in every room (PN 1.7.8).
    mutating func withdrawIgnoredSenders(in txn: inout WriteTransaction) throws(StoreFailure) {
        for sender in account.ignoredNids.sorted() {
            for found in try txn.query(OpenCandidatesBySenderQuery.ofSender, sender) {
                guard let row = try txn.query(CandidateQuery.bySubject, Parameters(found.room.value, found.subject)).first,
                    case .interned(let roomId) = try txn.identifier(of: found.room)
                else {
                    continue
                }
                try end(row, roomId: roomId, withdrawal: .senderIgnored, suppression: .notApplicable, in: &txn)
            }
        }
    }

    /// Withdraws the open invite candidates whose invite DC 9.2's `InviteVisibility` now hides, in every room: the
    /// account's ignore list or `m.invite_permission_config` changed (PN 1.7.8).
    mutating func withdrawHiddenInvites(in txn: inout WriteTransaction) throws(StoreFailure) {
        for found in try txn.query(OpenInviteCandidatesQuery.all, NoBindings()) {
            guard let invite = try txn.query(InviteRowQuery.ofRoom, found.room).first,
                case .hidden = try InviteVisibility.of(inviter: invite.inviter, in: txn),
                let row = try txn.query(CandidateQuery.bySubject, Parameters(found.room.value, found.subject)).first,
                case .interned(let roomId) = try txn.identifier(of: found.room)
            else {
                continue
            }
            try end(row, roomId: roomId, withdrawal: .inviteHidden, suppression: .notApplicable, in: &txn)
        }
    }

    /// The candidate of the user's own transition into `invite` (PN 1.7.3 "Other sources"): committed by a sync
    /// segment, the invite shown by DC 9.2's `InviteVisibility` (inviter not ignored, invitations not blocked by
    /// `m.invite_permission_config`), evaluated from stripped state (`.m.rule.invite_for_me`) with no server fetch the
    /// invitee cannot make (N10); always individual and never against a cap. The subject is the room's membership
    /// epoch, which every transition into `invite` moves.
    mutating func inviteCandidate(room: RoomNid, roomId: RoomId, meta: LedgerRoomMeta, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .stream = origin, meta.membership == .invited,
            try txn.query(CandidateQuery.bySubject, Parameters(room.value, meta.membershipEpoch)).isEmpty,
            let invite = try txn.query(InviteRowQuery.ofRoom, room).first
        else {
            return
        }
        let stripped = InviteStripped(bytes: invite.stripped, ownUser: configuration.account)
        let row = CandidateRow(
            room: room, subject: meta.membershipEpoch, source: .invite, placement: origin.placement, threadRoot: nil, order: [], arrivalCommit: commit,
            arrival: .live, episode: nil, ageMilliseconds: nil, state: .suppressed(.notApplicable), summary: nil)
        let state = try inviteState(stripped, inviterNid: invite.inviter, room: room, roomId: roomId, epoch: meta.membershipEpoch, in: txn)
        try CandidateStore.insert(row.with(state: state), roomId: roomId, in: &txn)
        try recordInvitation(room: room, roomId: roomId, inviter: invite.inviter, stripped: stripped, in: &txn)
    }

    /// The state of an invite candidate, with its present drafted when it notifies.
    private mutating func inviteState(
        _ stripped: InviteStripped, inviterNid: UserNid?, room: RoomNid, roomId: RoomId, epoch: Int64, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> CandidateState {
        if case .hidden = try InviteVisibility.of(inviter: inviterNid, in: txn) {
            return .suppressed(.notApplicable)
        }
        guard let own = stripped.ownMember, let pushable = try? PushableEvent(clear: own.root, room: roomId) else {
            return .suppressed(.silentByRules)
        }
        let decision = PushEvaluator().evaluate(pushable, rules: account.rules, context: stripped.context(account: configuration.account))
        let presentation: NotifyPresentation
        switch decision {
        case .notify(let notified), .undetermined(_, .notify(let notified)): presentation = notified
        case .silent, .undetermined(_, .silent): return .suppressed(.silentByRules)
        }
        guard state.delivery == .on else {
            return .suppressed(.deviceDeliveryOff)
        }
        let inviter = stripped.inviter
        // The inviter's name is theirs to choose and can copy anyone's, so the banner gives their user ID beside it, as
        // the invitation's row and bar do; a direct-chat invitation is titled by its inviter, whatever name the room
        // carries (hostile-input A6).
        let named: SenderLabel? = stripped.inviterName.map { name in
            inviter.map { .name(UserText("\(name.revealForDisplay()) (\($0.rawValue))")) } ?? .name(name)
        }
        let inviterLabel: SenderLabel = named ?? inviter.map(SenderLabel.userId) ?? .userId(configuration.account)
        // A direct-chat invitation's banner is titled by its inviter alone, so a name that reads as Fabric's own carries
        // the inviter's user ID there too (hostile-input B19).
        let byInviter = RoomDisplayName.invitedBy(stripped.titlingInviterName ?? UserText(inviter?.rawValue ?? roomId.rawValue))
        let roomLabel = RoomLabel(stripped.isDirect ? byInviter : stripped.roomName.map(RoomDisplayName.named) ?? byInviter)
        draft(
            try builder.invite(room: roomLabel, roomNid: room, membershipEpoch: epoch, inviter: inviterLabel), lane: .messages,
            claim: .live(presentation.highlight, presentation.sound))
        return .shown(.individual)
    }

    /// The event nid of a timeline candidate.
    func eventNid(_ row: CandidateRow) throws(StoreFailure) -> EventNid {
        guard let event = row.event else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "an invite candidate where an event was expected"))
        }
        return event
    }

    /// How long after arrival a late-decrypted live candidate may still sound (PN 1.7.6).
    static let lateSoundWindow: Duration = .seconds(30 * 60)
}

/// One open candidate of a sender.
struct SenderCandidate: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The subject.
    let subject: Int64

    /// Decodes `room_nid, subject_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        subject = try row.int64(1)
    }
}

/// Reads the open invite candidates of every room.
enum OpenInviteCandidatesQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One candidate.
    typealias Row = SenderCandidate

    /// The SQL; walks the open candidates (`notify_candidate_open`), of which a user has at most one invite per
    /// invited room.
    var sql: StaticString { "SELECT room_nid, subject_nid FROM notify_candidate WHERE state IN (1, 2, 3, 4, 5, 6) AND source = 2" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// Reads the open timeline candidates of one sender.
enum OpenCandidatesBySenderQuery: StoreQuery {
    /// By sender.
    case ofSender

    /// The sender.
    typealias Bindings = UserNid
    /// One candidate.
    typealias Row = SenderCandidate

    /// The SQL; walks the open candidates (`notify_candidate_open`) and each one's event by primary key.
    var sql: StaticString {
        """
        SELECT c.room_nid, c.subject_nid FROM notify_candidate AS c JOIN event AS e ON e.event_nid = c.subject_nid
        WHERE c.state IN (1, 2, 3, 4, 5, 6) AND c.source = 1 AND e.sender_nid = ?1
        """
    }
    /// `notify`, reading DC's `event`.
    var module: SchemaModuleID { .notify }
}

/// Whether a placeholder's update may wait for its sender's device list (PN 1.7.6).
enum SenderDeviceWait: Sendable, Equatable {
    /// It may: the list waits for a query, so the update waits too.
    case mayWait
    /// It may not: the wait's context grace expired, so the update carries the authenticity it has now.
    case expired
}
