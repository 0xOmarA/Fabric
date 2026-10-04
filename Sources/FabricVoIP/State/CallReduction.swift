internal import FabricCore
internal import FabricProtocol
internal import FabricStore

/// The reduction of one call's stored events to its record (ES 1.6.3): pure, so `apply`, `rebuild` and the
/// audit's digest compute the same row from the same rows.
///
/// Events are read in `origin_server_ts` order with the event integer as tie-break (`CallEventRow.precedes`),
/// whatever order they reached the store in, so a batch that carries an invite and its hangup together and a
/// hangup paginated in before its invite settle the same way (V2, V3). The rules follow the spec:
///
/// - An answer counts unless it comes from the caller's own party (a user may call themselves, so parties, not
///   users, are compared; a version 0 event without a party matches by user).
/// - `select_answer` counts only from the caller's party; the first one wins.
/// - A reject counts only before any answer (spec: the caller disregards a reject seen after an answer).
/// - A hangup counts from a party to the call: the caller, a user who answered or rejected, the invitee, or the
///   own user. A third member's hangup in a group room cannot end someone else's call.
/// - The first hangup or reject in order is terminal; later events change nothing.
/// - While the call is open, the departure of the other party (the caller for an incoming call; the answering
///   user, else the named invitee, for an outgoing one) settles it as `otherPartyLeft` (spec "Behaviour on Room
///   Leave", including for historic calls).
enum CallReduction {
    /// The settlement of a call from its invite and its rows in reduction order.
    static func settle(invite: InviteFacts, events: [CallEventRow], own: UserNid?) -> CallSettlementFacts {
        let direction: CallDirection = own == invite.sender ? .outgoing : .incoming
        let tally = events.filter { $0.event != invite.event }.reduce(into: EventTally(invite: invite, own: own)) {
            tally, row in tally.absorb(row)
        }
        let chosen = tally.selected.map { party in tally.answers.first { $0.party == party } } ?? tally.answers.first
        let answer: AnswerState =
            switch (chosen, tally.selected) {
            case (.some(let row), _): .answered(row.sender == own ? .ownUser : .otherUser, party: row.party)
            case (.none, .some(let party)): .answered(.otherUser, party: party)
            case (.none, .none): .none
            }
        let open: CallRecordPhase =
            switch (answer, direction, tally.selected) {
            case (.none, _, _): .invited
            case (.answered(.otherUser, _), .incoming, .some): .otherAnswerSelected
            case (.answered, _, _): .answered
            }
        let counterpart: UserNid? =
            switch direction {
            case .incoming: invite.sender
            case .outgoing: chosen.map(\.sender).flatMap { $0 == own ? nil : $0 } ?? invite.target.user
            }
        return CallSettlementFacts(
            direction: direction, phase: tally.terminal ?? open, answer: answer, counterpart: counterpart)
    }
}

/// What the events settle, before the counterpart's membership is consulted.
struct CallSettlementFacts: Sendable, Equatable {
    /// Incoming or outgoing.
    let direction: CallDirection
    /// The phase the events alone imply.
    let phase: CallRecordPhase
    /// Who answered.
    let answer: AnswerState
    /// The user whose departure would settle the call, while it is invited or answered.
    let counterpart: UserNid?

    /// The phase once the counterpart's membership is known: `otherPartyLeft` when an open or answered call's
    /// counterpart has left or was banned.
    func phase(counterpartMembership membership: Membership?) -> CallRecordPhase {
        switch phase {
        case .invited, .answered:
            switch membership {
            case .leave, .ban: .otherPartyLeft
            case .join, .invite, .knock, .unknown, .none: phase
            }
        case .rejected, .hungUp, .otherPartyLeft, .otherAnswerSelected:
            phase
        }
    }
}

/// The parts of a call's invite the reduction and the record read.
struct InviteFacts: Sendable, Equatable {
    /// The invite event.
    let event: EventNid
    /// Its sender, the caller.
    let sender: UserNid
    /// The caller's party, absent for version 0.
    let party: CallPartyID?
    /// Its `origin_server_ts`.
    let originTimestamp: Int64
    /// The declared lifetime.
    let lifetime: Duration
    /// Who it is for.
    let target: InviteeFacts
    /// Voice or video.
    let media: CallMedia
    /// The protocol generation of its `version`.
    let level: CallProtocolLevel
    /// The server's `unsigned.age` as received, absent when omitted or unreadable.
    let reportedAge: Int64?
}

/// The invitee of an invite, resolved against the own user and the store's interned users.
enum InviteeFacts: Sendable, Equatable {
    /// No `invitee`.
    case anyMember
    /// The own user.
    case ownUser
    /// Another user, with their integer when the store has interned them.
    case anotherUser(UserNid?)

    /// The persisted scope.
    var scope: InviteeScope {
        switch self {
        case .anyMember: .anyMember
        case .ownUser: .ownUser
        case .anotherUser: .anotherUser
        }
    }

    /// The named user other than the own user, when interned.
    var user: UserNid? {
        switch self {
        case .anyMember, .ownUser: nil
        case .anotherUser(let user): user
        }
    }
}

/// The running state of a reduction over one call's rows in order.
private struct EventTally {
    /// The caller's party.
    private let caller: PartyKey
    /// Valid answers in order.
    private(set) var answers: [CallEventRow] = []
    /// The first `select_answer` from the caller.
    private(set) var selected: CallPartyID?
    /// The phase of the first terminal event.
    private(set) var terminal: CallRecordPhase?
    /// Users whose hangup counts: the caller, the own user, the invitee, and anyone who answered or rejected.
    private var parties: Set<UserNid>

    /// An empty tally for the call of `invite`, seen by `own`.
    init(invite: InviteFacts, own: UserNid?) {
        caller = PartyKey(user: invite.sender, party: invite.party)
        parties = Set([invite.sender] + [own, invite.target.user].compactMap(\.self))
    }

    /// Folds one row in.
    mutating func absorb(_ row: CallEventRow) {
        let fromCaller = caller.matches(PartyKey(user: row.sender, party: row.party))
        switch row.fact {
        case .answer where !fromCaller:
            answers.append(row)
            parties.insert(row.sender)
        case .selectAnswer(let party) where fromCaller && selected == nil:
            selected = party
        case .reject where !fromCaller && answers.isEmpty && terminal == nil:
            terminal = .rejected
            parties.insert(row.sender)
        case .hangup(let reason) where terminal == nil && parties.contains(row.sender):
            terminal = .hungUp(reason)
        case .invite, .answer, .selectAnswer, .reject, .hangup:
            return
        }
    }
}

/// A user and party compared the way the reduction compares senders.
private struct PartyKey {
    /// The user.
    let user: UserNid
    /// The party, absent for version 0.
    let party: CallPartyID?

    /// Same user and, when both name one, the same party.
    func matches(_ other: PartyKey) -> Bool {
        guard user == other.user else {
            return false
        }
        return switch (party, other.party) {
        case (.some(let mine), .some(let theirs)): mine == theirs
        case (.none, _), (_, .none): true
        }
    }
}
