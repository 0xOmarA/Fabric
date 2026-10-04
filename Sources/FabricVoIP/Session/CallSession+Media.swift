internal import FabricCore
internal import FabricProtocol

/// Engine results, media events, and the offer and answer they produce (ES 1.6.4, 1.6.5).
extension CallSession {
    /// Applies an engine result. Results that belong to an earlier step are ignored; an engine failure ends the
    /// call with `user_media_failed`.
    mutating func engine(_ result: EngineResult, at now: CallInstant, _ out: inout EffectList) {
        switch (result, phase) {
        case (.prepared(let session), .preparingInvite(let setup)) where setup.step == .preparingMedia:
            enter(.preparingInvite(CallSetup(target: setup.target, media: setup.media, step: .describing(session))))
            out.append(.makeOffer(session, .none))
        case (.prepared(let session), .answering(let invite, .preparingMedia)):
            enter(.answering(invite, .describing(session)))
            out.append(.answer(session, invite.offer))
        case (.prepared(let session), _):
            out.append(.endMedia(session))
        case (.offerMade(let session, let offer), .preparingInvite(let setup)) where setup.step == .describing(session):
            enter(
                .preparingInvite(
                    CallSetup(
                        target: setup.target, media: setup.media,
                        step: .gathering(session, offer, until: now.advanced(by: CandidateBatcher.earlyWindow)))))
            sendDescriptionIfGathered(at: now, &out)
        case (.answerMade(let session, let answer), .answering(let invite, .describing(let current))) where session == current:
            if !invite.buffered.isEmpty {
                out.append(.addRemote(session, SignallingPayload(collecting: invite.buffered)))
            }
            enter(
                .answering(
                    invite.withoutBuffer,
                    .gathering(session, answer, until: now.advanced(by: CandidateBatcher.earlyWindow))))
            sendDescriptionIfGathered(at: now, &out)
        case (.offerMade(let session, let offer), .renegotiating(let party, let negotiation))
        where session == party.session && negotiation.progress == .makingOffer:
            enter(.renegotiating(party, negotiation.advancing(to: .awaitingAnswer)))
            sendNegotiation(offer, at: now, &out)
        case (.answerMade(let session, let answer), .renegotiating(let party, let negotiation)) where session == party.session:
            enter(.renegotiating(party, negotiation.advancing(to: .applied)))
            sendNegotiation(answer, at: now, &out)
            completeNegotiationIfConnected(&out)
        case (.answerMade(let session, let answer), .connecting(let party, _)) where session == party.session,
            (.answerMade(let session, let answer), .connected(let party, _)) where session == party.session:
            sendNegotiation(answer, at: now, &out)
        case (.accepted(let session), .renegotiating(let party, let negotiation))
        where session == party.session && negotiation.progress == .awaitingAnswer:
            enter(.renegotiating(party, negotiation.advancing(to: .applied)))
            completeNegotiationIfConnected(&out)
        case (.failed(let failure), _):
            end(.mediaFailed(failure), hangingUp: .userMediaFailed, &out)
        case (.offerMade, _), (.answerMade, _), (.accepted, _):
            return
        }
    }

    /// Applies an engine event of the phase's media session; events of any other session are stale.
    mutating func media(_ event: CallMediaEvent, from session: MediaSessionID, at now: CallInstant, _ out: inout EffectList) {
        guard phase.mediaSession == session else {
            return
        }
        switch event {
        case .localCandidate(let candidate):
            batcher.add(candidate)
        case .gatheringComplete:
            sendCandidates(batcher.gatheringComplete(), &out)
            sendDescriptionIfGathered(at: now, &out)
        case .connection(let state):
            connection(state, at: now, &out)
        case .remoteStreams(let streams):
            if case .connected(let party, let media) = phase {
                enter(.connected(party, media.streaming(streams)))
            }
        case .stats(let quality):
            if case .connected(let party, let media) = phase {
                enter(.connected(party, media.sampling(quality)))
            }
        case .captureFailed(let failure):
            end(.mediaFailed(failure), hangingUp: .userMediaFailed, &out)
        }
    }

    /// Sends the prepared offer or answer once its early-candidate window has ended or gathering completed.
    mutating func sendDescriptionIfGathered(at now: CallInstant, _ out: inout EffectList) {
        let step: PreparationStep? =
            switch phase {
            case .preparingInvite(let setup): setup.step
            case .answering(_, let step): step
            case .inviting, .incoming, .connecting, .connected, .renegotiating, .ended: nil
            }
        guard case .gathering(let session, let description, let until) = step,
            batcher.earlyGathering == .complete || until <= now
        else {
            return
        }
        let embedded = description.embedding(batcher.early)
        switch phase {
        case .preparingInvite(let setup):
            _ = send(
                .invite(offer: embedded.description, lifetime: Self.inviteLifetime, target: setup.target),
                purpose: .invite, deliverBy: .by(now.advanced(by: Self.inviteLifetime)), &out)
            sendCandidates(
                batcher.descriptionSent(unplaced: embedded.unplaced, window: CandidateBatcher.inviteWindow, at: now), &out)
            enter(
                .inviting(
                    OutgoingInvite(
                        target: setup.target, media: setup.media, session: session, lifetime: Self.inviteLifetime,
                        delivery: .pending(since: now), buffered: [])))
        case .answering(let invite, _):
            _ = send(.answer(embedded.description), purpose: .answer, deliverBy: .by(invite.expires), &out)
            sendCandidates(
                batcher.descriptionSent(unplaced: embedded.unplaced, window: CandidateBatcher.answerWindow, at: now), &out)
            let party = ConnectedParty(
                remote: invite.caller, role: .callee, media: invite.media, session: session, mute: .unmuted,
                restart: .available)
            enter(.connecting(party, since: now))
        case .inviting, .incoming, .connecting, .connected, .renegotiating, .ended:
            return
        }
    }

    /// Sends a negotiation description with the candidates gathered so far, and opens a new batch window.
    private mutating func sendNegotiation(_ description: SignallingPayload<SessionDescription>, at now: CallInstant, _ out: inout EffectList) {
        let embedded = description.embedding(batcher.early)
        _ = send(.negotiate(embedded.description, lifetime: Self.inviteLifetime), purpose: .other, deliverBy: .transmitOnly, &out)
        sendCandidates(batcher.descriptionSent(unplaced: embedded.unplaced, window: CandidateBatcher.answerWindow, at: now), &out)
    }

    /// Returns a renegotiation whose descriptions are applied to `connected` when ICE is already connected.
    private mutating func completeNegotiationIfConnected(_ out: inout EffectList) {
        guard case .renegotiating(let party, let negotiation) = phase, negotiation.progress == .applied,
            negotiation.ice == .connected
        else {
            return
        }
        enter(.connected(party, negotiation.media.linking(.stable)))
    }

    /// Applies an ICE connection state change.
    private mutating func connection(_ state: IceConnectionState, at now: CallInstant, _ out: inout EffectList) {
        switch (phase, state) {
        case (.connecting(let party, _), .connected):
            enter(.connected(party, .connected))
        case (.connected(let party, let media), .connected):
            enter(.connected(party, media.linking(.stable)))
        case (.connected(let party, let media), .disconnected):
            if case .stable = media.link {
                enter(.connected(party, media.linking(.interrupted(since: now))))
            }
        case (.connected(let party, let media), .failed):
            switch party.restart {
            case .available: restartIce(party, media, at: now, &out)
            case .spent: end(.iceFailed, hangingUp: .iceFailed, &out)
            }
        case (.renegotiating(let party, let negotiation), _):
            enter(.renegotiating(party, negotiation.observing(state)))
            completeNegotiationIfConnected(&out)
        case (.connecting, _), (.connected, .checking), (.connected, .closed), (.preparingInvite, _), (.inviting, _),
            (.incoming, _), (.answering, _), (.ended, _):
            return
        }
    }
}

extension IncomingInvite {
    /// The invite with its buffered candidates removed, once they were handed to the engine.
    var withoutBuffer: IncomingInvite {
        IncomingInvite(caller: caller, media: media, offer: offer, level: level, expires: expires, buffered: [])
    }
}
