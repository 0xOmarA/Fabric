internal import FabricCore
internal import FabricProtocol

/// Changes of a connected call that renegotiate it through `m.call.negotiate` (ES 1.6.4; CR-W14-17 (1) to (3)):
/// hold and resume, Turn On Camera, and sharing during the call.
///
/// Each change is offered only while `CallSessionPhase.controls` enables it, so a version 0 peer never receives a
/// negotiation and a peer without `sdp_stream_metadata` never receives a second stream. A change takes effect locally
/// when it is chosen (a hold replaces every track by none at once), is sent as an offer, and is kept when the answer is
/// applied. A failed or expired negotiation undoes it: a failed hold restores the tracks, a failed resume leaves the
/// call held, a failed camera or share stops the added track, and a failed removal leaves the stream muted and is no
/// error, since sharing stopped. Each outcome reaches the change's waiter once, also when the call ends first. Stop
/// Sharing while another negotiation runs mutes the screen at once (the engine stops the track and its capture, and
/// `video_muted` true is sent) and leaves the muted stream in the call: no screen frame waits for the other
/// negotiation's answer.
extension CallSession {
    /// Starts `change` when the call offers it now, or tells its waiter it is unavailable.
    mutating func change(_ change: CallMediaChange, _ ticket: ChangeTicket, at now: ClockReading, _ out: inout EffectList) {
        if case .stopSharing = change, phase.screenStream != nil {
            user(.setMute(.screen, .muted), at: now, &out)
            out.append(.report(ticket, .changed))
            return
        }
        if case .stopSharing = change, case .renegotiating(let party, _) = phase, party.sharesDuringCall, party.hold == .none {
            mute(party, .screen, .muted, &out)
            out.append(.report(ticket, .changed))
            return
        }
        guard case .connected(let party, let media) = phase else {
            out.append(.report(ticket, .unavailable))
            return
        }
        let controls = party.controls(in: .connected)
        switch change {
        case .hold where controls.hold == .enabled && !party.hold.isLocal:
            begin(.hold, party.holdingLocally(true), media, waiter: ticket, at: now, &out)
            out.append(.setHold(party.session, .hold))
            out.append(.makeOffer(party.session, .none))
        case .resume where controls.hold == .enabled && party.hold.isLocal:
            begin(.resume, party, media, waiter: ticket, at: now, &out)
            out.append(.setHold(party.session, .resume))
            out.append(.makeOffer(party.session, .none))
        case .turnOnCamera(let source) where controls.camera == .enabled:
            turnOnCamera(source, party, media, waiter: ticket, at: now, &out)
        case .startSharing(let selection) where controls.sharing == .enabled && !party.sharesDuringCall:
            let screen = LocalStream(id: LocalStream.screenShareID, purpose: .screenShare, audio: .absent, video: .sent)
            let sharing = party.adding(screen).muting(party.mute.setting(.screen, to: .unmuted))
            begin(.addVideo(.secondStream(screen)), sharing, media, progress: .preparingTrack, waiter: ticket, at: now, &out)
            out.append(.addVideo(party.session, AddedVideo(stream: screen.id, source: .screen(selection))))
        case .stopSharing where controls.sharing == .enabled && party.sharesDuringCall:
            stopSharing(party, media, waiter: ticket, at: now, &out)
        case .hold, .resume, .turnOnCamera, .startSharing, .stopSharing:
            out.append(.report(ticket, .unavailable))
        }
    }

    /// Turn On Camera: a voice call's stream gains the camera; a call placed by sharing gains an `m.usermedia`
    /// stream holding only the camera, its microphone staying in the `m.screenshare` stream (CR-W14-17 (1)).
    private mutating func turnOnCamera(
        _ source: CameraSource, _ party: ConnectedParty, _ media: MediaState, waiter: ChangeTicket, at now: ClockReading,
        _ out: inout EffectList
    ) {
        let camera = party.mute.setting(.camera, to: .unmuted)
        switch party.stream.purpose {
        case .userMedia:
            let stream = LocalStream(id: party.stream.id, purpose: .userMedia, audio: party.stream.audio, video: .sent)
            begin(
                .addVideo(.cameraInCallStream), party.streaming(stream).muting(camera), media, progress: .preparingTrack,
                waiter: waiter, at: now, &out)
            out.append(.addVideo(party.session, AddedVideo(stream: stream.id, source: .camera(source))))
        case .screenShare:
            let stream = LocalStream(id: LocalStream.userMediaID, purpose: .userMedia, audio: .absent, video: .sent)
            begin(
                .addVideo(.secondStream(stream)), party.adding(stream).muting(camera), media, progress: .preparingTrack,
                waiter: waiter, at: now, &out)
            out.append(.addVideo(party.session, AddedVideo(stream: stream.id, source: .camera(source))))
        }
    }

    /// Stop Sharing during a call: the screen track and its capture stop and `video_muted` true is sent at once, and
    /// only then is the stream removed through `m.call.negotiate` (CR-W14-17 (1)).
    mutating func stopSharing(
        _ party: ConnectedParty, _ media: MediaState, waiter: ChangeTicket?, at now: ClockReading, _ out: inout EffectList
    ) {
        guard let screen = party.added, screen.purpose == .screenShare else {
            return
        }
        let muted = party.muting(party.mute.setting(.screen, to: .muted))
        out.append(.setMute(party.session, .screen, .muted))
        sendUntracked(.streamMetadataChanged(muted.described), for: call, &out)
        begin(.removeStream(screen), muted.adding(nil), media, waiter: waiter, at: now, &out)
        out.append(.removeVideo(party.session, screen.id))
        out.append(.makeOffer(party.session, .none))
    }

    /// Enters the negotiation of `purpose` with the change already made to `party`.
    private mutating func begin(
        _ purpose: NegotiationPurpose, _ party: ConnectedParty, _ media: MediaState, progress: NegotiationProgress = .makingOffer,
        waiter: ChangeTicket?, at now: ClockReading, _ out: inout EffectList
    ) {
        let ice: IceConnectionState =
            switch media.link {
            case .stable: .connected
            case .interrupted: .disconnected
            }
        enter(
            .renegotiating(
                party, Negotiation(purpose: purpose, started: now, progress: progress, ice: ice, media: media, waiter: waiter)))
    }

    /// Undoes a failed or expired negotiation and returns to `connected`, telling its waiter why; an unanswered offer is
    /// rolled back when `rollingBack`.
    mutating func undo(
        _ party: ConnectedParty, _ negotiation: Negotiation, because failure: MediaChangeFailure, rollingBack: Bool,
        _ out: inout EffectList
    ) {
        if rollingBack {
            out.append(.rollback(party.session))
            batcher.discard()
            givenUpOffers += 1
        }
        let added = negotiation.progress != .preparingTrack
        let restored: ConnectedParty
        switch negotiation.purpose {
        case .iceRestart:
            restored = party
        case .hold:
            out.append(.setHold(party.session, .resume))
            restored = party.holdingLocally(false)
        case .resume:
            out.append(.setHold(party.session, .hold))
            restored = party
        case .addVideo(.cameraInCallStream):
            if added {
                out.append(.removeVideo(party.session, party.stream.id))
            }
            restored = party.streaming(
                LocalStream(id: party.stream.id, purpose: party.stream.purpose, audio: party.stream.audio, video: .absent))
        case .addVideo(.secondStream(let stream)):
            if added {
                out.append(.removeVideo(party.session, stream.id))
            }
            restored = party.adding(nil)
        case .removeStream(let stream):
            restored = party.adding(stream)
        }
        enter(.connected(restored, negotiation.media))
        guard let waiter = negotiation.waiter else {
            return
        }
        switch negotiation.purpose {
        case .removeStream:
            out.append(.report(waiter, .changed))
        case .iceRestart, .hold, .resume, .addVideo:
            out.append(.report(waiter, .failed(failure)))
        }
    }

    /// Gives up this device's own change in a collision, as the polite callee: the change is undone and the peer's
    /// offer answered next (the engine's answer rolls the local offer back).
    mutating func abandon(_ party: ConnectedParty, _ negotiation: Negotiation, rollingBack: Bool, _ out: inout EffectList) {
        undo(party, negotiation, because: .negotiationFailed, rollingBack: rollingBack, &out)
    }
}
