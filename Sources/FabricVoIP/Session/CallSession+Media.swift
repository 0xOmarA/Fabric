internal import FabricCore
internal import FabricProtocol

/// Engine results, media events, and the offer and answer they produce (ES 1.6.4, 1.6.5).
extension CallSession {
    /// Applies an engine result. Results that belong to an earlier step are ignored; an engine failure ends the
    /// call with `user_media_failed`, except while the invite is still being prepared: nothing of that call has
    /// been sent, so nothing is hung up.
    mutating func engine(_ result: EngineResult, at now: ClockReading, _ out: inout EffectList) {
        switch (result, phase) {
        case (.prepared(let session), .preparingInvite(let setup)) where setup.step == .preparingMedia:
            enter(.preparingInvite(setup.at(.describing(session))))
            for track in setup.mute.mutedTracks {
                out.append(.setMute(session, track, .muted))
            }
            out.append(.makeOffer(session, .none))
        case (.prepared(let session), .answering(let invite, .preparingMedia, let answer)):
            enter(.answering(invite, .describing(session), answer))
            for track in answer.mute.mutedTracks {
                out.append(.setMute(session, track, .muted))
            }
            out.append(.describeRemote(session, invite.streams))
            out.append(.answer(session, invite.offer))
        case (.prepared(let session), _):
            out.append(.endMedia(session))
        case (.offerMade(let session, let offer), .preparingInvite(let setup)) where setup.step == .describing(session):
            enter(.preparingInvite(setup.at(.gathering(session, offer, until: now.advanced(by: CandidateBatcher.earlyWindow)))))
            sendDescriptionIfGathered(at: now, &out)
        case (.answerMade(let session, let description), .answering(let invite, .describing(let current), let answer))
        where session == current:
            if !invite.buffered.isEmpty {
                out.append(.addRemote(session, SignallingPayload(collecting: invite.buffered)))
            }
            enter(
                .answering(
                    invite.withoutBuffer,
                    .gathering(session, description, until: now.advanced(by: CandidateBatcher.earlyWindow)), answer))
            sendDescriptionIfGathered(at: now, &out)
        case (.videoAdded(let session, _), .renegotiating(let party, let negotiation))
        where session == party.session && negotiation.progress == .preparingTrack:
            enter(.renegotiating(party, negotiation.advancing(to: .makingOffer)))
            out.append(.makeOffer(session, .none))
        case (.videoRefused(let session, let failure), .renegotiating(let party, let negotiation))
        where session == party.session && negotiation.progress == .preparingTrack:
            undo(party, negotiation, because: .capture(failure), rollingBack: false, &out)
        case (.videoAdded(let session, let stream), _) where session == phase.mediaSession:
            out.append(.removeVideo(session, stream))
        case (.videoAdded, _), (.videoRefused, _):
            return
        case (.offerMade(let session, let offer), .renegotiating(let party, let negotiation))
        where session == party.session && negotiation.progress == .makingOffer:
            enter(.renegotiating(party, negotiation.advancing(to: .awaitingAnswer)))
            sendNegotiation(offer, describing: party.described, at: now, &out)
        case (.offerMade(let session, _), .connected(let party, _)) where session == party.session:
            out.append(.rollback(session))
            batcher.discard()
        case (.answerMade(let session, let answer), .connecting(let party, _)) where session == party.session && plainAnswers > 0,
            (.answerMade(let session, let answer), .connected(let party, _)) where session == party.session && plainAnswers > 0,
            (.answerMade(let session, let answer), .renegotiating(let party, _)) where session == party.session && plainAnswers > 0:
            plainAnswers -= 1
            sendNegotiation(answer, describing: party.described, at: now, &out)
        case (.answerMade(let session, let answer), .renegotiating(let party, let negotiation))
        where session == party.session && negotiation.progress == .answeringRemote:
            enter(.renegotiating(party, negotiation.advancing(to: .applied)))
            sendNegotiation(answer, describing: party.described, at: now, &out)
            completeNegotiationIfDone(at: now, &out)
        case (.accepted(let session), .renegotiating(let party, let negotiation))
        where session == party.session && negotiation.progress == .awaitingAnswer:
            enter(.renegotiating(party, negotiation.advancing(to: .applied)))
            completeNegotiationIfDone(at: now, &out)
        case (.screenShared(let session), _):
            screenShared(in: session, &out)
        case (.failed(let failure), .preparingInvite):
            end(.mediaFailed(failure), hangingUp: nil, &out)
        case (.failed, .renegotiating(let party, let negotiation)) where negotiation.purpose != .iceRestart && negotiation.progress != .answeringRemote:
            undo(party, negotiation, because: .negotiationFailed, rollingBack: negotiation.progress == .awaitingAnswer, &out)
        case (.failed(let failure), _):
            end(.mediaFailed(failure), hangingUp: .userMediaFailed, &out)
        case (.offerMade, _), (.answerMade, _), (.accepted, _):
            return
        }
    }

    /// Applies an engine event of the phase's media session; events of any other session are stale.
    mutating func media(_ event: CallMediaEvent, from session: MediaSessionID, at now: ClockReading, _ out: inout EffectList) {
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
            updateMedia { $0.streaming(streams) }
        case .remoteMedia(let drawn):
            updateMedia { $0.drawing(drawn) }
        case .stats(let quality):
            updateMedia { $0.sampling(quality) }
        case .keypad(let availability):
            updateMedia { $0.keying(availability) }
        case .tonesRefused:
            updateMedia { $0.refusingTones() }
        case .captureFailed(let failure):
            end(.mediaFailed(failure), hangingUp: .userMediaFailed, &out)
        case .screenShareStopped:
            screenShareStopped(at: now, &out)
        }
    }

    /// Applies a change of the remote streams, the drawn media or the quality to a connected call, or to the media
    /// state a renegotiation returns to, so a hold or an upgrade keeps what the engine reports meanwhile.
    private mutating func updateMedia(_ change: (MediaState) -> MediaState) {
        switch phase {
        case .connected(let party, let media):
            enter(.connected(party, change(media)))
        case .renegotiating(let party, let negotiation):
            enter(.renegotiating(party, negotiation.returning(to: change(negotiation.media))))
        case .preparingInvite, .inviting, .incoming, .answering, .connecting, .ended:
            return
        }
    }

    /// Sends the prepared offer or answer once its early-candidate window has ended or gathering completed.
    mutating func sendDescriptionIfGathered(at now: ClockReading, _ out: inout EffectList) {
        let step: PreparationStep? =
            switch phase {
            case .preparingInvite(let setup): setup.step
            case .answering(_, let step, _): step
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
            let announced = setup.mute
            _ = send(
                .invite(
                    offer: embedded.description, lifetime: Self.inviteLifetime, target: setup.target,
                    streams: [setup.stream.described(announced)]),
                purpose: .invite, deliverBy: .by(now.advanced(by: Self.inviteLifetime)), &out)
            sendCandidates(
                batcher.descriptionSent(unplaced: embedded.unplaced, window: CandidateBatcher.inviteWindow, at: now), &out)
            enter(
                .inviting(
                    OutgoingInvite(
                        target: setup.target, media: setup.media, session: session, lifetime: Self.inviteLifetime,
                        delivery: .pending(since: now), stream: setup.stream, mute: announced, announced: announced, buffered: [])))
        case .answering(let invite, _, let answer):
            _ = send(
                .answer(embedded.description, streams: [answer.stream.described(answer.mute)]), purpose: .answer,
                deliverBy: .by(invite.expires), &out)
            sendCandidates(
                batcher.descriptionSent(unplaced: embedded.unplaced, window: CandidateBatcher.answerWindow, at: now), &out)
            let party = ConnectedParty(
                remote: invite.caller, role: .callee, level: invite.level, session: session, stream: answer.stream,
                mute: answer.mute, remoteStreams: invite.streams, remoteSends: RemoteSending(invite.offer))
            enter(.connecting(party, since: now))
        case .inviting, .incoming, .connecting, .connected, .renegotiating, .ended:
            return
        }
    }

    /// Sends a negotiation description describing `streams`, with the candidates gathered so far, and opens a new
    /// batch window.
    private mutating func sendNegotiation(
        _ description: SignallingPayload<SessionDescription>, describing streams: [DescribedStream], at now: ClockReading,
        _ out: inout EffectList
    ) {
        let embedded = description.embedding(batcher.early)
        _ = send(
            .negotiate(embedded.description, lifetime: Self.inviteLifetime, streams: streams), purpose: .other,
            deliverBy: .transmitOnly, &out)
        sendCandidates(batcher.descriptionSent(unplaced: embedded.unplaced, window: CandidateBatcher.answerWindow, at: now), &out)
    }

    /// Returns a renegotiation whose descriptions are applied to `connected`: an ICE restart once ICE connected again,
    /// any other negotiation at once, with the change it made kept and its waiter told. An ICE restart that the network
    /// changed under and whose ICE has not connected restarts again at once.
    mutating func completeNegotiationIfDone(at now: ClockReading, _ out: inout EffectList) {
        guard case .renegotiating(let party, let negotiation) = phase, negotiation.progress == .applied else {
            return
        }
        switch negotiation.purpose {
        case .iceRestart:
            guard negotiation.ice == .connected else {
                if case .changed = negotiation.network {
                    restartIce(party, negotiation.media, ice: negotiation.ice, at: now, &out)
                }
                return
            }
            enter(.connected(party, negotiation.media.linking(.stable)))
        case .hold, .addVideo:
            enter(.connected(party, negotiation.media))
        case .resume:
            enter(.connected(party.holdingLocally(false), negotiation.media))
        case .removeStream:
            enter(.connected(party.muting(party.mute.setting(.screen, to: .unmuted)), negotiation.media))
        }
        if let waiter = negotiation.waiter {
            out.append(.report(waiter, .changed))
        }
    }

    /// Applies an ICE connection state change.
    ///
    /// Media is taken as exchanged once the session reached `connected` (spec `m.call.hangup`): ICE failing before
    /// that ends the call at once with `ice_failed`; after it, ICE failing restarts ICE at once (a version 0 call, which
    /// cannot restart, ends with `ice_timeout`). During any negotiation, an ICE restart included, an interruption is kept
    /// in the media state the call returns to, so the outage's start survives every restart.
    private mutating func connection(_ state: IceConnectionState, at now: ClockReading, _ out: inout EffectList) {
        switch (phase, state) {
        case (.connecting(let party, _), .connected):
            enter(.connected(party, .connected))
        case (.connecting, .failed):
            end(.iceFailed, hangingUp: .iceFailed, &out)
        case (.connected(let party, let media), .connected):
            enter(.connected(party, media.linking(.stable)))
        case (.connected(let party, let media), .disconnected):
            if case .stable = media.link {
                enter(.connected(party, media.linking(.lost(at: now))))
            }
        case (.connected(let party, let media), .failed):
            switch party.level {
            case .current:
                let lost = media.link == .stable ? media.linking(.lost(at: now)) : media
                restartIce(party, lost, ice: .failed, at: now, &out)
            case .legacy:
                end(.iceTimeout, hangingUp: .iceTimeout, &out)
            }
        case (.renegotiating(let party, let negotiation), _):
            let observed = negotiation.observing(state)
            switch (state, negotiation.media.link) {
            case (.connected, _):
                enter(.renegotiating(party, observed.returning(to: negotiation.media.linking(.stable))))
            case (.disconnected, .stable), (.failed, .stable):
                enter(.renegotiating(party, observed.returning(to: negotiation.media.linking(.lost(at: now)))))
            case (.checking, _), (.closed, _), (.disconnected, .interrupted), (.failed, .interrupted):
                enter(.renegotiating(party, observed))
            }
            completeNegotiationIfDone(at: now, &out)
        case (.connecting, _), (.connected, .checking), (.connected, .closed), (.preparingInvite, _), (.inviting, _),
            (.incoming, _), (.answering, _), (.ended, _):
            return
        }
    }
}

extension IncomingInvite {
    /// The invite with its buffered candidates removed, once they were handed to the engine.
    var withoutBuffer: IncomingInvite {
        IncomingInvite(caller: caller, media: media, offer: offer, level: level, expires: expires, streams: streams, buffered: [])
    }
}
