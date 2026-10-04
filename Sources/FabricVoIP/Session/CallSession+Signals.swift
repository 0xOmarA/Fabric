internal import FabricCore
internal import FabricProtocol

/// The room's call events: glare, answers, selection, rejection, hangups, candidates and negotiation
/// (ES 1.6.4, spec `voip_events.md`).
extension CallSession {
    /// An invite for the room while this session exists: glare when this device is calling the same room,
    /// ignored otherwise (one session per room; call waiting spans rooms).
    mutating func glare(_ invite: ReceivedInvite, at now: CallInstant, _ out: inout EffectList) {
        guard invite.call != call.call else {
            return
        }
        switch phase {
        case .preparingInvite(let setup):
            guard case .answerIncoming = GlareResolver.resolve(own: call.call, incoming: invite.call, stage: .ownOfferUnsent)
            else {
                return
            }
            switch setup.step {
            case .preparingMedia:
                adopt(invite.call, phase: .answering(invite.incoming, .preparingMedia))
            case .describing(let session), .gathering(let session, _, _):
                adopt(invite.call, phase: .answering(invite.incoming, .describing(session)))
                out.append(.answer(session, invite.invite.offer))
            }
        case .inviting(let own):
            guard case .answerIncoming = GlareResolver.resolve(own: call.call, incoming: invite.call, stage: .ownInviteSent)
            else {
                return
            }
            sendUntracked(.hangup(.userHangup), for: call, &out)
            adopt(invite.call, phase: .answering(invite.incoming, .describing(own.session)))
            out.append(.answer(own.session, invite.invite.offer))
        case .incoming, .answering, .connecting, .connected, .renegotiating, .ended:
            return
        }
    }

    /// Any other call event of the room. Events of other calls and this device's own echoes are ignored.
    mutating func remote(_ signal: CallSignal, at now: CallInstant, _ out: inout EffectList) {
        guard signal.call == call.call, !isOwnEcho(signal.sender) else {
            return
        }
        switch phase {
        case .inviting(let invite): inviting(invite, signal, at: now, &out)
        case .incoming(let invite): presented(invite, signal, &out)
        case .answering(let invite, let step): answering(invite, step, signal, &out)
        case .connecting(let party, _), .connected(let party, _), .renegotiating(let party, _):
            established(party, signal, &out)
        case .preparingInvite, .ended:
            return
        }
    }

    /// Whether an event was sent by this device (it comes back through sync).
    private func isOwnEcho(_ sender: CallParty) -> Bool {
        sender.user == ownUser && sender.party == party
    }

    /// The caller's view while the invite is out: the first answer is selected, others ignored.
    private mutating func inviting(_ invite: OutgoingInvite, _ signal: CallSignal, at now: CallInstant, _ out: inout EffectList) {
        switch signal.kind {
        case .answer(let answer):
            if let selected = signal.sender.party {
                _ = send(.selectAnswer(selected), purpose: .other, deliverBy: .transmitOnly, &out)
            }
            out.append(.accept(invite.session, answer))
            let early = invite.buffered.filter { $0.party.isSameParty(as: signal.sender) }.flatMap(\.candidates)
            if !early.isEmpty {
                out.append(.addRemote(invite.session, SignallingPayload(collecting: early)))
            }
            let party = ConnectedParty(
                remote: signal.sender, role: .caller, media: invite.media, session: invite.session, mute: .unmuted,
                restart: .available)
            enter(.connecting(party, since: now))
        case .reject:
            end(.rejected, hangingUp: nil, &out)
        case .hangup(let reason):
            end(.remoteHangup(.hangup(reason)), hangingUp: nil, &out)
        case .candidates(let candidates):
            enter(.inviting(invite.buffering(candidates.elements, from: signal.sender)))
        case .invite, .selectAnswer, .negotiate, .streamMetadataChanged:
            return
        }
    }

    /// The callee's view while the invite is presented.
    private mutating func presented(_ invite: IncomingInvite, _ signal: CallSignal, _ out: inout EffectList) {
        if let ending = settledElsewhere(invite, signal) {
            end(ending, hangingUp: nil, &out)
            return
        }
        guard case .candidates(let candidates) = signal.kind, signal.sender.isSameParty(as: invite.caller) else {
            return
        }
        enter(.incoming(invite.buffering(candidates.elements)))
    }

    /// The callee's view while the answer is prepared.
    private mutating func answering(
        _ invite: IncomingInvite, _ step: PreparationStep, _ signal: CallSignal, _ out: inout EffectList
    ) {
        if let ending = settledElsewhere(invite, signal) {
            end(ending, hangingUp: nil, &out)
            return
        }
        guard case .candidates(let candidates) = signal.kind, signal.sender.isSameParty(as: invite.caller) else {
            return
        }
        enter(.answering(invite.buffering(candidates.elements), step))
    }

    /// How an event ends a presented or answering invite: the caller's hangup, another device of this user
    /// answering or declining, or the caller selecting another party's answer.
    private func settledElsewhere(_ invite: IncomingInvite, _ signal: CallSignal) -> CallEndReason? {
        let fromCaller = signal.sender.isSameParty(as: invite.caller)
        switch signal.kind {
        case .hangup(let reason) where fromCaller:
            return .remoteHangup(.hangup(reason))
        case .answer where signal.sender.user == ownUser:
            return .answeredElsewhere
        case .reject where signal.sender.user == ownUser:
            return .declinedElsewhere
        case .selectAnswer(let selected) where fromCaller && selected != party:
            return .answeredElsewhere
        case .invite, .answer, .candidates, .selectAnswer, .reject, .hangup, .negotiate, .streamMetadataChanged:
            return nil
        }
    }

    /// Events of the established call's remote party.
    private mutating func established(_ party: ConnectedParty, _ signal: CallSignal, _ out: inout EffectList) {
        let fromRemote = signal.sender.isSameParty(as: party.remote)
        switch signal.kind {
        case .selectAnswer(let selected) where fromRemote && party.role == .callee && selected != self.party:
            end(.answeredElsewhere, hangingUp: nil, &out)
        case .hangup(let reason) where fromRemote:
            end(.remoteHangup(.hangup(reason)), hangingUp: nil, &out)
        case .candidates(let candidates) where fromRemote:
            out.append(.addRemote(party.session, candidates))
        case .negotiate(let negotiate) where fromRemote:
            negotiation(party, negotiate.description, &out)
        case .invite, .answer, .candidates, .selectAnswer, .reject, .hangup, .negotiate, .streamMetadataChanged:
            return
        }
    }

    /// A remote `m.call.negotiate`: an offer is answered (in a collision only by the polite callee); an answer
    /// completes this device's restart.
    private mutating func negotiation(
        _ party: ConnectedParty, _ description: SignallingPayload<SessionDescription>, _ out: inout EffectList
    ) {
        switch (description.descriptionType, phase) {
        case (.offer, .connecting), (.offer, .connected):
            out.append(.answer(party.session, description))
        case (.offer, .renegotiating(let party, let negotiation)):
            guard case .callee = party.role else {
                return
            }
            enter(.renegotiating(party, negotiation.advancing(to: .answeringRemote)))
            out.append(.answer(party.session, description))
        case (.answer, .renegotiating(let party, let negotiation)):
            guard case .awaitingAnswer = negotiation.progress else {
                return
            }
            out.append(.accept(party.session, description))
        case (.answer, _), (.unknown, _), (.offer, _):
            return
        }
    }
}
