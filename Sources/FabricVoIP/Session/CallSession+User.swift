internal import FabricCore
internal import FabricProtocol

/// User actions, room membership, network changes and signalling progress (ES 1.6.4).
extension CallSession {
    /// Applies a user action.
    mutating func user(_ action: CallUserAction, at now: ClockReading, _ out: inout EffectList) {
        switch (action, phase) {
        case (.setMute(.screen, .unmuted), _):
            return
        case (.answer(let capture), .incoming(let invite)):
            enter(.answering(invite, .preparingMedia, AnswerSetup(stream: capture.stream, mute: .unmuted)))
            out.append(.prepare(capture))
        case (.decline, .incoming(let invite)), (.hangUp, .incoming(let invite)), (.decline, .answering(let invite, _, _)),
            (.hangUp, .answering(let invite, _, _)):
            // Before the answer went out (its media is still being prepared), End declines as the ring's Decline does:
            // a reject is what makes the caller stop the account's other devices ringing; a hangup is not.
            decline(invite, &out)
        case (.hangUp, .preparingInvite), (.decline, .preparingInvite):
            end(.localHangup, hangingUp: nil, &out)
        case (.hangUp, .inviting), (.hangUp, .connecting), (.hangUp, .connected), (.hangUp, .renegotiating), (.decline, .inviting),
            (.decline, .connecting), (.decline, .connected), (.decline, .renegotiating):
            end(.localHangup, hangingUp: .userHangup, &out)
        case (.setMute(let track, let state), .preparingInvite(let setup)):
            enter(.preparingInvite(setup.muting(setup.mute.setting(track, to: state))))
            if let session = setup.step.mediaSession {
                out.append(.setMute(session, track, state))
            }
        case (.setMute(let track, let state), .answering(let invite, let step, let answer)):
            enter(.answering(invite, step, answer.muting(answer.mute.setting(track, to: state))))
            if let session = step.mediaSession {
                out.append(.setMute(session, track, state))
            }
        case (.setMute(let track, let state), .inviting(let invite)):
            enter(.inviting(invite.muting(invite.mute.setting(track, to: state))))
            out.append(.setMute(invite.session, track, state))
        case (.setMute(let track, let state), .connecting(let party, _)), (.setMute(let track, let state), .connected(let party, _)),
            (.setMute(let track, let state), .renegotiating(let party, _)):
            mute(party, track, state, &out)
        case (.sendTone(let tone), .connected), (.sendTone(let tone), .renegotiating):
            if let session = phase.toneSession {
                out.append(.sendTone(session, tone))
            }
        case (.stopRinging, .incoming):
            end(.inviteExpired, hangingUp: nil, &out)
        case (.answer, .preparingInvite), (.answer, .inviting), (.answer, .answering), (.answer, .connecting),
            (.answer, .connected), (.answer, .renegotiating), (.answer, .ended), (.decline, .ended), (.hangUp, .ended),
            (.setMute, .incoming), (.setMute, .ended),
            (.sendTone, .preparingInvite), (.sendTone, .inviting), (.sendTone, .incoming), (.sendTone, .answering),
            (.sendTone, .connecting), (.sendTone, .ended),
            (.stopRinging, .preparingInvite), (.stopRinging, .inviting), (.stopRinging, .answering), (.stopRinging, .connecting),
            (.stopRinging, .connected), (.stopRinging, .renegotiating), (.stopRinging, .ended):
            return
        }
    }

    /// Mutes or unmutes a track of an established call and, when that changes what the call's stream describes,
    /// tells the peer in `m.call.sdp_stream_metadata_changed` (spec "Streams": no renegotiation is needed).
    ///
    /// The change is sent untracked: a refused metadata change leaves the mute in place and ends nothing
    /// (CR-W14-17, "Mutes have no gate").
    mutating func mute(_ party: ConnectedParty, _ track: LocalTrackKind, _ state: MuteState, _ out: inout EffectList) {
        out.append(.setMute(party.session, track, state))
        describe(party, track, state, &out)
    }

    /// Records a track's new mute state in an established call and sends the stream's new description when it
    /// changed.
    private mutating func describe(_ party: ConnectedParty, _ track: LocalTrackKind, _ state: MuteState, _ out: inout EffectList) {
        let muted = party.muting(party.mute.setting(track, to: state))
        replaceParty(muted)
        if muted.described != party.described {
            sendUntracked(.streamMetadataChanged(muted.described), for: call, &out)
        }
    }

    /// Stop Sharing in the call and stopping from the system menu end capture the same way, including on hold.
    /// The original screen track carries the microphone. Mute it without removing its stream.
    /// A second stream can be removed when connected, or muted immediately during a negotiation.
    mutating func screenShareStopped(at now: ClockReading, waiter: ChangeTicket? = nil, _ out: inout EffectList) {
        if phase.screenStream != nil {
            user(.setMute(.screen, .muted), at: now, &out)
        } else {
            switch phase {
            case .connected(let party, let media) where party.sharesDuringCall:
                stopSharing(party, media, waiter: waiter, at: now, &out)
                return
            case .connecting(let party, _) where party.sharesDuringCall, .renegotiating(let party, _) where party.sharesDuringCall:
                mute(party, .screen, .muted, &out)
            case .preparingInvite, .inviting, .incoming, .answering, .connecting, .connected, .renegotiating, .ended:
                if let waiter { out.append(.report(waiter, .unavailable)) }
                return
            }
        }
        if let waiter { out.append(.report(waiter, .changed)) }
    }

    /// Asks the engine to share `selection` in the call's screen stream (the restart from the picker). The registry
    /// only asks while the phase has one, so the effect always follows and its outcome always reaches the ticket.
    mutating func shareScreen(_ selection: ScreenShareSelection, _ ticket: ShareTicket, _ out: inout EffectList) {
        guard let session = phase.screenStream else {
            return
        }
        out.append(.shareScreen(session, selection, ticket))
    }

    /// The engine shares a picked screen again in `session` (the restart from the picker, which already sends the
    /// track): the screen is unmuted and the peer told through `m.call.sdp_stream_metadata_changed`, or, while the
    /// invite rings, again once an answer is selected (CR-W14-17 (1), (5)).
    mutating func screenShared(in session: MediaSessionID, _ out: inout EffectList) {
        guard phase.screenStream == session else {
            return
        }
        switch phase {
        case .inviting(let invite):
            enter(.inviting(invite.muting(invite.mute.setting(.screen, to: .unmuted))))
        case .connecting(let party, _), .connected(let party, _), .renegotiating(let party, _):
            describe(party, .screen, .unmuted, &out)
        case .preparingInvite, .incoming, .answering, .ended:
            return
        }
    }

    /// Declines a presented invite: `m.call.reject` from version 1, a hangup to a version 0 caller, which has
    /// no reject.
    private mutating func decline(_ invite: IncomingInvite, _ out: inout EffectList) {
        switch invite.level {
        case .current: sendUntracked(.reject, for: call, &out)
        case .legacy: sendUntracked(.hangup(.userHangup), for: call, &out)
        }
        end(.declined, hangingUp: nil, &out)
    }

    /// A member left or was banned: when it is the other party, the call ends as if hung up (spec "Behaviour
    /// on Room Leave"); nothing is sent.
    mutating func memberLeft(_ user: UserId, _ out: inout EffectList) {
        let counterpart: UserId? =
            switch phase {
            case .incoming(let invite), .answering(let invite, _, _): invite.caller.user
            case .inviting(let invite): invite.target.invitee
            case .preparingInvite(let setup): setup.target.invitee
            case .connecting(let party, _), .connected(let party, _), .renegotiating(let party, _): party.remote.user
            case .ended: nil
            }
        guard counterpart == user else {
            return
        }
        end(.remoteHangup(.leftRoom), hangingUp: nil, &out)
    }

    /// A network change (a wake, a network back, another interface; the network epoch the requests follow) restarts ICE
    /// of a connected call that can renegotiate, as often as it comes. During an ICE restart whose descriptions are
    /// applied and whose ICE has not connected, a fresh restart starts at once; one whose offer or answer is still being
    /// made or awaited is restarted again once it is applied unless ICE connected by then, because what it gathered may
    /// predate the change. Every other phase ignores it: an outage there runs into its own deadline.
    mutating func networkChanged(at now: ClockReading, _ out: inout EffectList) {
        switch phase {
        case .connected(let party, let media) where party.level == .current:
            let ice: IceConnectionState =
                switch media.link {
                case .stable: .connected
                case .interrupted: .disconnected
                }
            restartIce(party, media, ice: ice, at: now, &out)
        case .renegotiating(let party, let negotiation) where negotiation.purpose == .iceRestart:
            switch negotiation.progress {
            case .applied:
                restartIce(party, negotiation.media, ice: negotiation.ice, at: now, &out)
            case .preparingTrack, .makingOffer, .awaitingAnswer, .answeringRemote:
                enter(.renegotiating(party, negotiation.networkChanged))
            }
        case .preparingInvite, .inviting, .incoming, .answering, .connecting, .connected, .renegotiating, .ended:
            return
        }
    }

    /// Starts an ICE restart: the homeserver's current relay credentials, then a restart offer through `m.call.negotiate`,
    /// with `media` the state the call returns to (its outage, if any, keeps its start) and `ice` the connection state last
    /// reported.
    mutating func restartIce(
        _ party: ConnectedParty, _ media: MediaState, ice: IceConnectionState, at now: ClockReading, _ out: inout EffectList
    ) {
        // A room whose power levels refuse `m.call.negotiate` would refuse the restart's offer (C-8): a call whose
        // connection holds keeps it without a restart, and one whose connection is lost ends now as refused, hanging up
        // with `ice_timeout`, rather than sending an offer the server refuses and waiting out the outage.
        guard negotiationPower == .allowed else {
            switch media.link {
            case .stable:
                return
            case .interrupted:
                end(.signallingRefused, hangingUp: .iceTimeout, &out)
                return
            }
        }
        enter(
            .renegotiating(
                party, Negotiation(purpose: .iceRestart, started: now, progress: .makingOffer, ice: ice, media: media, waiter: nil)))
        batcher.restart()
        out.append(.refreshIceServers(party.session))
        out.append(.makeOffer(party.session, .restart))
    }

    /// Applies a signalling send's progress.
    mutating func signalling(
        _ ticket: SignalTicket, _ progress: CallSignalProgress, at now: ClockReading, _ out: inout EffectList
    ) {
        guard signalling.tracks(ticket) else {
            return
        }
        switch progress {
        case .transmitAttempted:
            signalling.attempted(ticket, at: now)
        case .delivered:
            let purpose = signalling.delivered(ticket)
            if case .invite = purpose, case .inviting(let invite) = phase {
                enter(.inviting(invite.delivered(at: now)))
            }
        case .failed(.refused):
            end(.signallingRefused, hangingUp: nil, &out)
        case .failed(.identityUnconfirmed):
            end(.identityUnconfirmed, hangingUp: nil, &out)
        case .failed(.notSubmitted), .failed(.cancelled), .failed(.unanswered):
            end(.signallingFailed, hangingUp: nil, &out)
        }
    }

    /// The Mac slept `duration` until `now`, since the registry last looked: an established call that slept as long as
    /// an outage may last (30 s) is over at the other side, so it ends now, saying so, and hangs up with `ice_timeout`
    /// instead of restarting into it. A call being answered or connecting whose own deadline (the invite's lifetime, the
    /// 30 s ICE has to connect) fell inside the sleep ends the same way, as slept through, with what that deadline
    /// would have sent. A shorter sleep changes nothing: the connection's own recovery and deadlines handle it.
    mutating func slept(_ duration: Duration, at now: ClockReading, _ out: inout EffectList) {
        let fellAsleep = now.advanced(by: .zero - duration)
        let sleptThrough = { (deadline: ClockReading) in fellAsleep < deadline && deadline <= now }
        switch phase {
        case .connected where duration >= Self.outageLimit, .renegotiating where duration >= Self.outageLimit:
            end(.asleep, hangingUp: .iceTimeout, &out)
        case .answering(let invite, _, _) where sleptThrough(invite.expires):
            end(.asleep, hangingUp: nil, &out)
        case .connecting(_, let since) where sleptThrough(since.advanced(by: Self.connectTimeout)):
            end(.asleep, hangingUp: .iceFailed, &out)
        case .preparingInvite, .inviting, .incoming, .answering, .connecting, .connected, .renegotiating, .ended:
            return
        }
    }
}
