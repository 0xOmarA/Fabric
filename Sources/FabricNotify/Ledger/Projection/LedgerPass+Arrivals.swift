internal import FabricCore
internal import FabricPush
internal import FabricStore
internal import FabricSync

/// Agent access's arrival journal as the ledger writes it (agent access 8.2, CR-W12-53 (1), (5)): the ledger's own
/// eligibility decides, never the writer, so an event becomes an arrival exactly once, in the transaction that first
/// places it in its room's main sequence at or above the horizon (PN 1.7.3, proven placement-once by PN-T14 and
/// PN-T16), whether a sync batch, PN's or the journal's own gap fill, or a history fill placed it. A repair, an island
/// merge or a rebuild (origins other than a sync batch or a page) and a re-placement of an event the journal already
/// holds are never arrivals. Every call is a no-op while the account has no grant (`ArrivalJournal.recording`).
extension LedgerPass {
    /// Records the events of `placed` (each first placed in this transaction at or above the horizon), own events
    /// included: an own membership change as `own_membership`, everything else as `room_event`, each with whether it
    /// mentions the user as intake's evaluation decided, or pending while that evaluation waits for context.
    mutating func recordArrivals(_ placed: [PlacedEvent], room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = configuration.arrivals.recording.current, origin.writesArrivals else {
            return
        }
        for event in placed where try !configuration.arrivals.holdsRow(of: event.event.nid, in: txn) {
            let mine = event.event.sender == own
            let reading = arrivalReadings[event.event.nid.value]
            var flags = ArrivalFlags()
            if mine {
                flags.insert(.fromMe)
            }
            if reading?.undecryptable == true {
                flags.insert(.decryptionPending)
            }
            let ownMembership = event.event.type == "m.room.member" && event.event.stateKey == configuration.account.rawValue
            let mention = mine ? .decided(false) : reading?.mention ?? .decided(false)
            if case .pending = mention {
                journalHoldsPending = true
            }
            try configuration.arrivals.recordPlaced(
                ArrivalPlacement(
                    room: room, event: event.event.nid, type: event.event.type, sender: event.event.sender, stateKey: event.event.stateKey,
                    ownMembership: ownMembership, flags: flags, mention: mention, serverTimestamp: nil),
                in: &txn)
        }
    }

    /// Appends the settle row of each event of `decrypted` whose journal row still waits for its decryption, with
    /// whether the decrypted event mentions the user (pending again when its evaluation waits for context).
    mutating func settleArrivals(decrypted: Set<EventId>, room: RoomNid, roomId: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = configuration.arrivals.recording.current else {
            return
        }
        for id in decrypted.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard case .interned(let reference) = try txn.lookup(id), try configuration.arrivals.awaitsSettle(reference.nid, in: txn),
                let stored = try EventReads.event(reference.nid, in: txn), case .interned(let sender) = try txn.identifier(of: stored.sender)
            else {
                continue
            }
            let mention: ArrivalMention
            if stored.sender == own {
                mention = .decided(false)
            } else if let evaluation = try LedgerEvaluation.evaluate(
                stored, roomId: roomId, sender: sender, account: account, roomFacts: try facts(of: room, in: txn), plaintext: configuration.plaintext,
                ownUser: configuration.account, in: txn)
            {
                mention = ArrivalReading(evaluation).mention
            } else {
                mention = .decided(false)
            }
            if case .pending = mention {
                journalHoldsPending = true
            }
            try configuration.arrivals.recordSettle(of: reference.nid, mention: mention, in: &txn)
        }
    }

    /// The ledger decided the highlight of `event` late (its context arrived) or its context grace ended: the journal's
    /// rows of the event that wait for it are settled in place.
    func settleArrivalMention(of event: EventNid, evaluation: LedgerEvaluation, in txn: inout WriteTransaction) throws(StoreFailure) {
        try configuration.arrivals.settleMention(of: event, mentionsMe: evaluation.provisionalPresentation?.highlight == .highlight, in: &txn)
    }

    /// A candidate that stopped waiting for context by any other path (read, withdrawn, its membership ended, ranked):
    /// a journal row of its event still waiting is settled as not mentioning the user, so no row holds the watermark
    /// past the ledger's decision. A row the evaluation settled first is not waiting any more and stays as it is. While
    /// no row waits (read once per pass), nothing is written.
    mutating func settleArrivalMention(of event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = configuration.arrivals.recording.current else {
            return
        }
        if journalHoldsPending == nil {
            journalHoldsPending = try configuration.arrivals.holdsPendingMention(in: txn)
        }
        guard journalHoldsPending == true else {
            return
        }
        try configuration.arrivals.settleMention(of: event, mentionsMe: false, in: &txn)
    }

    /// Records an own invitation, the moment its candidate is made: `direct` when the invitation says so, and
    /// `firstContact` when it does from a person the user has no direct chat with (joined or invited).
    func recordInvitation(room: RoomNid, roomId: RoomId, inviter: UserNid?, stripped: InviteStripped, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .recording = configuration.arrivals.recording.current else {
            return
        }
        var flags = ArrivalFlags()
        if stripped.isDirect {
            flags.insert(.direct)
            if let person = stripped.inviter,
                case .none = try DirectRooms.existing(with: person, account: configuration.account, presence: .joinedOrInvited, in: txn).excluding(roomId)
            {
                flags.insert(.firstContact)
            }
        }
        try configuration.arrivals.recordPlaced(
            ArrivalPlacement(
                room: room, event: nil, type: "m.room.member", sender: inviter, stateKey: configuration.account.rawValue, ownMembership: true,
                flags: flags, mention: .decided(false), serverTimestamp: nil),
            in: &txn)
    }

    /// Records a gap placed in this transaction at or above the horizon, so a waiter learns messages may be missing.
    func recordArrivalGap(room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard origin.writesArrivals else {
            return
        }
        try configuration.arrivals.recordGap(room: room, in: &txn)
    }

    /// Whether the journal wants its own gap work for a gap PN would not fill (the room cannot notify): while the
    /// account has a grant, so its messages are placed and arrive (agent access 8.2 "Gaps after the horizon").
    var journalFillsGaps: Bool {
        guard case .recording = configuration.arrivals.recording.current else {
            return false
        }
        return origin.writesArrivals
    }
}

/// What intake's evaluation of an event says for the journal.
struct ArrivalReading: Sendable, Equatable {
    /// Whether it mentions the user, or pending while the evaluation waits for context.
    let mention: ArrivalMention
    /// Whether it is undecryptable now.
    let undecryptable: Bool

    /// The reading of `evaluation`: a mention is the evaluation's highlight (the one unread uses, PN 1.6.3).
    init(_ evaluation: LedgerEvaluation) {
        mention = evaluation.isUndetermined ? .pending : .decided(evaluation.provisionalPresentation?.highlight == .highlight)
        undecryptable = evaluation.form == .undecryptable
    }
}

extension LedgerOrigin {
    /// Whether a placement of this origin can be an arrival: a sync batch or a page, never a repair, an island merge, a
    /// rebuild or an initial login's skeleton (which sets the horizon above everything it places).
    var writesArrivals: Bool {
        switch self {
        case .stream, .gapFillPage, .visibleGap, .otherPagination, .unignoreRefetch: true
        case .initialSkeleton, .job, .other: false
        }
    }
}

/// A direct-chat lookup read for an invitation into a room the lookup itself may find (agent access 8.2 `first_contact`).
extension DirectRoomLookup {
    /// The lookup with `room` itself not counted as an existing chat.
    func excluding(_ room: RoomId) -> DirectRoomLookup {
        if case .existing(let found) = self, found == room {
            return .none
        }
        return self
    }
}
