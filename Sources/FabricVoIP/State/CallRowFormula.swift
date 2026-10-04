internal import FabricCore
internal import FabricProtocol
internal import FabricStore

/// Computes one call's `call` row from primary data: its `call_event` rows, its invite event and the
/// counterpart's membership (ES 1.6.3). Shared by `apply`, `rebuild` and the audit's digest.
struct CallRowFormula: Sendable {
    /// The account's user, which decides direction and invitee scope.
    let ownUser: UserId
    /// The stored-event decoder.
    let events: StoredCallEvents

    /// The row of `slot` from its `call_event` rows in reduction order, or `nil` when no decodable invite is
    /// stored (a call known only from settlements, or whose invite was redacted).
    func row<Store: CallStoreReading & ~Copyable>(
        for slot: CallSlot, index: [CallEventRow], ages: AgeEvidence, in store: borrowing Store
    ) throws(StoreFailure) -> CallRow? {
        guard let inviteRow = index.first(where: { $0.fact == .invite }),
            let stored = try events.signal(of: inviteRow.event, in: store),
            case .invite(let invite) = stored.signal.kind
        else {
            return nil
        }
        let own: UserNid? =
            switch try store.lookup(ownUser) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        let facts = InviteFacts(
            event: inviteRow.event, sender: inviteRow.sender, party: inviteRow.party,
            originTimestamp: inviteRow.originTimestamp, lifetime: invite.lifetime,
            target: try target(of: invite.target, in: store), media: invite.media, level: stored.signal.level,
            reportedAge: stored.reportedAge)
        let settlement = CallReduction.settle(invite: facts, events: index, own: own)
        let membership = try settlement.counterpart.flatMap { user throws(StoreFailure) in
            try store.query(MemberMembershipQuery.row, Parameters(slot.room, user)).first?.membership
        }
        return CallRow(
            slot: slot, direction: settlement.direction, caller: facts.sender, callerParty: facts.party,
            invite: facts.event, invitee: facts.target.scope, media: facts.media,
            lifetimeMilliseconds: facts.lifetime.wholeMillisecondsSaturating, originTimestamp: facts.originTimestamp,
            ageMilliseconds: ages.age(of: facts.event, reported: facts.reportedAge), level: facts.level,
            phase: settlement.phase(counterpartMembership: membership), answer: settlement.answer)
    }

    /// The invitee resolved against the own user and the store's interned users.
    private func target<Store: CallStoreReading & ~Copyable>(of target: InviteTarget, in store: borrowing Store)
        throws(StoreFailure) -> InviteeFacts
    {
        switch target {
        case .anyMember:
            return .anyMember
        case .user(let user) where user == ownUser:
            return .ownUser
        case .user(let user):
            return switch try store.lookup(user) {
            case .interned(let nid): .anotherUser(nid)
            case .notInterned: .anotherUser(nil)
            }
        }
    }
}

/// How a record's age at receipt is decided (backbone 3.7).
///
/// The age is evidence about one receipt, so it is recorded once, like `event.first_arrival`: the transaction
/// that first records an invite clamps the server's `unsigned.age` below at zero and, when it applies an
/// incremental sync response with a continuous observation window, above at the window's span; every later
/// recomputation of the same invite (a settlement, a rebuild, the audit) keeps that value.
struct AgeEvidence: Sendable {
    /// Ages already recorded, by invite event.
    let recorded: [EventNid: RecordedAge]
    /// The observation window of the transaction recording a new invite.
    let window: ObservationWindow

    /// Evidence from the stored rows of the calls being recomputed and the transaction's origin.
    init(stored rows: [CallRow], origin: CommitOrigin?) {
        recorded = Dictionary(
            rows.map { ($0.invite, RecordedAge(milliseconds: $0.ageMilliseconds)) }, uniquingKeysWith: { first, _ in first })
        window =
            switch origin {
            case .syncBatch(_, .incremental(let window), _, _): window
            case .syncBatch(_, .skeleton, _, _), .pagination, .commandImport, .intent, .job, .ownership, .otherProcess,
                .none:
                .unobserved
            }
    }

    /// The age to record for `invite` whose reported age is `reported`.
    func age(of invite: EventNid, reported: Int64?) -> Int64? {
        if let kept = recorded[invite] {
            return kept.milliseconds
        }
        return switch EventAge.atReceipt(reportedMilliseconds: reported, window: window) {
        case .known(let age): age.duration.wholeMillisecondsSaturating
        case .confirmedAbsent, .unknown, .unavailable: nil
        }
    }
}

/// An age already recorded in a `call` row, absent when the server omitted it.
struct RecordedAge: Sendable, Equatable {
    /// The recorded milliseconds.
    let milliseconds: Int64?
}
