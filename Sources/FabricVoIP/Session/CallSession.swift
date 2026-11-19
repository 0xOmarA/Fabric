internal import FabricCore
internal import FabricProtocol

/// One call's session machine on this device (ES 1.6.4): the phase, the candidate batcher and the tracked
/// signalling sends, advanced by one input at a time.
///
/// The machine is a value with no clock and no I/O: `handle(_:at:)` applies one input at an instant and
/// returns the effects the registry carries out (engine operations, sends, cancellation). Every phase has a
/// transition to `ended`, and entering `ended` always releases the media session the phase held; a media
/// session that an in-flight `prepare` creates after the end is released when its result arrives. That is
/// what lets `CallSessionRegistry` guarantee that no capture, peer connection or power activity outlives its
/// call (V4, V10).
///
/// ```swift
/// var session = CallSession.outgoing(call: key, ownUser: me, party: .random(), setup: setup)
/// let effects = session.handle(.engine(.prepared(media)), at: clock.now)
/// ```
struct CallSession: Sendable {
    /// The lifetime of the invites and negotiations this device sends (ES 1.6.4).
    static let inviteLifetime = Duration.seconds(90)
    /// How long a call may stay in `connecting`.
    static let connectTimeout = Duration.seconds(30)
    /// How long ICE may stay disconnected before this device restarts it.
    static let disconnectGrace = Duration.seconds(5)
    /// How long an established call may go without any connection before it ends with `ice_timeout`. The call restarts
    /// ICE at every network change and after every 5 s grace within it, as often as they come; only time without a
    /// connection ends it. Thirty seconds is what Slack and FaceTime hold a call for: long enough for a Wi-Fi drop, a
    /// move to tethering or a VPN coming up, short enough that nobody keeps talking into a dead line for long.
    static let outageLimit = Duration.seconds(30)
    /// How long a restart begun while the connection held (a network change) may take before it is dropped and the call
    /// goes on over the connection it has.
    static let restartPatience = Duration.seconds(15)

    /// The account's user.
    let ownUser: UserId
    /// This device's party for the session's calls.
    let party: CallPartyID
    /// The room and current call; glare can move the session to the other side's call.
    private(set) var call: CallKey
    /// The phase.
    private(set) var phase: CallSessionPhase
    /// Local candidate batching.
    var batcher = CandidateBatcher()
    /// Undelivered sends.
    var signalling = SignallingTracker()
    /// Answers to the peer's offers the engine is making that belong to no negotiation of this device's (an offer
    /// answered while connecting or connected), oldest first: the engine makes answers in the order they were asked
    /// for, so the next `answerMade` is one of these while any is owed, and only then the answer of a negotiation
    /// that is answering the peer (`answeringRemote`). An answer is never taken as another negotiation's.
    var plainAnswers = 0
    /// Offers of this device's that were sent and then given up unanswered (rolled back after their lifetime or their
    /// patience): only while one is, can an answer that arrives belong to an offer other than the one awaited.
    var givenUpOffers = 0
    /// How much older than the awaited negotiation an answer must be, by the server's reported age, before it is taken
    /// for an answer to an offer given up: more than two servers' clocks plausibly differ, which the reported age of a
    /// federated event carries.
    static let staleAnswerMargin = Duration.seconds(30)
    /// Whether the room lets this user send `m.call.negotiate`, as last read from its power levels.
    var negotiationPower = NegotiationPower.allowed
    /// The next ticket to hand out.
    private var nextTicket = SignalTicket(1)

    /// A session placing `call`, whose first effect prepares the media session.
    static func outgoing(call: CallKey, ownUser: UserId, party: CallPartyID, setup: CallSetup) -> CallSession {
        CallSession(ownUser: ownUser, party: party, call: call, phase: .preparingInvite(setup))
    }

    /// A session presenting a received invite.
    static func incoming(_ invite: ReceivedInvite, room: RoomId, ownUser: UserId, party: CallPartyID) -> CallSession {
        CallSession(
            ownUser: ownUser, party: party, call: CallKey(room: room, call: invite.call), phase: .incoming(invite.incoming))
    }

    /// The session as observers see it.
    var snapshot: CallSessionSnapshot {
        CallSessionSnapshot(call: call, party: party, phase: phase)
    }

    /// Applies one input at `now` and returns the effects to carry out, in order.
    mutating func handle(_ input: CallSessionInput, at now: ClockReading) -> [CallSessionEffect] {
        var out = EffectList()
        switch phase {
        case .ended:
            releaseLate(input, &out)
        case .preparingInvite, .inviting, .incoming, .answering, .connecting, .connected, .renegotiating:
            apply(input, at: now, &out)
        }
        return out.effects
    }

    /// The earliest instant at which `handle(.timersDue, at:)` changes something.
    var deadline: ClockReading? {
        let phaseDeadline: ClockReading? =
            switch phase {
            case .preparingInvite(let setup): setup.step.gatheringDeadline
            case .answering(let invite, let step, _): [invite.expires, step.gatheringDeadline].compactMap(\.self).min()
            case .inviting(let invite):
                switch invite.delivery {
                case .pending: nil
                case .delivered(let at): at.advanced(by: invite.lifetime)
                }
            case .incoming(let invite): invite.expires
            case .connecting(_, let since): since.advanced(by: Self.connectTimeout)
            case .connected(let party, let media):
                switch (media.link, party.level) {
                case (.stable, _): nil
                case (.interrupted(_, let restartAt), .current): [restartAt, media.link.givesUpAt].compactMap(\.self).min()
                case (.interrupted, .legacy): media.link.givesUpAt
                }
            case .renegotiating(_, let negotiation): negotiation.deadline
            case .ended: nil
            }
        return [phaseDeadline, signalling.deadline, batcher.deadline].compactMap(\.self).min()
    }

    /// Dispatches an input of a live session.
    private mutating func apply(_ input: CallSessionInput, at now: ClockReading, _ out: inout EffectList) {
        switch input {
        case .user(let action): user(action, at: now, &out)
        case .invite(let invite): glare(invite, at: now, &out)
        case .remote(let signal, let arrival): remote(signal, arrival, at: now, &out)
        case .memberLeft(let user): memberLeft(user, &out)
        case .engine(let result): engine(result, at: now, &out)
        case .media(let session, let event): media(event, from: session, at: now, &out)
        case .shareScreen(let selection, let ticket): shareScreen(selection, ticket, &out)
        case .change(let change, let ticket): self.change(change, ticket, at: now, &out)
        case .signalling(let ticket, let progress): signalling(ticket, progress, at: now, &out)
        case .networkChanged: networkChanged(at: now, &out)
        case .slept(let duration): slept(duration, at: now, &out)
        case .negotiationPower(let power): negotiationPower = power
        case .timersDue: timersDue(at: now, &out)
        }
    }

    /// After the end only a media session created late needs anything: it is released at once; a change asked for
    /// meanwhile learns that the call ended.
    private func releaseLate(_ input: CallSessionInput, _ out: inout EffectList) {
        switch input {
        case .engine(.prepared(let session)):
            out.append(.endMedia(session))
        case .change(_, let ticket):
            out.append(.report(ticket, .failed(.callEnded)))
        case .engine(.offerMade), .engine(.answerMade), .engine(.accepted), .engine(.screenShared), .engine(.videoAdded),
            .engine(.videoRefused), .engine(.failed), .user, .invite, .remote, .memberLeft, .media, .shareScreen, .signalling,
            .networkChanged, .slept, .timersDue, .negotiationPower:
            return
        }
    }

    /// Moves to `next`.
    mutating func enter(_ next: CallSessionPhase) {
        phase = next
    }

    /// Moves the session to another call of its room (glare) with fresh signalling and batching.
    mutating func adopt(_ other: CallID, phase next: CallSessionPhase) {
        call = CallKey(room: call.room, call: other)
        phase = next
        signalling = SignallingTracker()
        batcher = CandidateBatcher()
        plainAnswers = 0
        givenUpOffers = 0
    }

    /// Submits a send of the current call, tracked for the signalling deadline.
    mutating func send(
        _ kind: OutgoingSignalKind, purpose: SignalPurpose, deliverBy bound: DeliveryBound, _ out: inout EffectList
    ) -> SignalTicket {
        let ticket = nextTicket
        nextTicket = ticket.next
        signalling.track(ticket, purpose: purpose, deliverBy: bound)
        out.append(.send(ticket, OutgoingCallSignal(call: call, party: party, kind: kind)))
        return ticket
    }

    /// Submits a send that nothing waits for (a hangup or reject on the way out, the hangup of a call lost to
    /// glare).
    mutating func sendUntracked(_ kind: OutgoingSignalKind, for call: CallKey, _ out: inout EffectList) {
        let ticket = nextTicket
        nextTicket = ticket.next
        out.append(.send(ticket, OutgoingCallSignal(call: call, party: party, kind: kind)))
    }

    /// Sends candidates when there are any.
    mutating func sendCandidates(_ candidates: [SignallingPayload<IceCandidate>], _ out: inout EffectList) {
        guard !candidates.isEmpty else {
            return
        }
        _ = send(.candidates(SignallingPayload(collecting: candidates)), purpose: .other, deliverBy: .transmitOnly, &out)
    }

    /// Ends the session: cancels the call's sends still waiting from earlier steps (candidates, negotiations, metadata:
    /// nothing about a call that is over reaches the other person), then optionally hangs up, and releases the media
    /// session the phase held. The cancel runs before everything this step sends, so a reject, a `select_answer` or the
    /// hangup sent on the way out is never cancelled.
    ///
    /// A signalling failure after this device submitted its invite or its answer (the server may have delivered it
    /// though the send's answer never came) then submits a hangup that nothing waits for, which the send's own retry
    /// delivers when the network is back: so the other side stops ringing, or leaves "Connecting", instead of waiting
    /// out the invite's lifetime for a call this device already ended.
    mutating func end(_ reason: CallEndReason, hangingUp hangup: CallHangupReason?, _ out: inout EffectList) {
        let media = phase.mediaSession
        let submittedInviteOrAnswer = phase.submittedInviteOrAnswer
        if case .renegotiating(_, let negotiation) = phase, let waiter = negotiation.waiter {
            out.append(.report(waiter, .failed(.callEnded)))
        }
        out.prepend(.cancelSignalling(call))
        if let hangup {
            sendUntracked(.hangup(hangup), for: call, &out)
        }
        switch reason {
        case .signallingFailed, .signallingRefused:
            if hangup == nil, submittedInviteOrAnswer {
                sendUntracked(.hangup(.userHangup), for: call, &out)
            }
        case .localHangup, .declined, .rejected, .inviteTimeout, .inviteExpired, .answeredElsewhere, .declinedElsewhere,
            .iceTimeout, .iceFailed, .remoteHangup, .mediaFailed, .asleep:
            break
        }
        if let media {
            out.append(.endMedia(media))
        }
        phase = .ended(reason)
        signalling = SignallingTracker()
        batcher = CandidateBatcher()
        plainAnswers = 0
        givenUpOffers = 0
    }
}

extension PreparationStep {
    /// The end of the early-candidate window, while gathering.
    var gatheringDeadline: ClockReading? {
        switch self {
        case .preparingMedia, .describing: nil
        case .gathering(_, _, let until): until
        }
    }
}

extension CallSessionPhase {
    /// Whether this device has submitted the call's invite (inviting) or its answer (connecting and later), so the other
    /// side may be waiting on this call; not while the invite is prepared, presented or being answered.
    fileprivate var submittedInviteOrAnswer: Bool {
        switch self {
        case .inviting, .connecting, .connected, .renegotiating: true
        case .preparingInvite, .incoming, .answering, .ended: false
        }
    }
}
