internal import FabricCore
internal import FabricProtocol

/// User actions, room membership, network changes and signalling progress (ES 1.6.4).
extension CallSession {
    /// Applies a user action.
    mutating func user(_ action: CallUserAction, at now: CallInstant, _ out: inout EffectList) {
        switch (action, phase) {
        case (.answer(let capture), .incoming(let invite)):
            enter(.answering(invite, .preparingMedia))
            out.append(.prepare(capture))
        case (.decline, .incoming(let invite)), (.hangUp, .incoming(let invite)):
            decline(invite, &out)
        case (.hangUp, .preparingInvite), (.decline, .preparingInvite):
            end(.localHangup, hangingUp: nil, &out)
        case (.hangUp, .inviting), (.hangUp, .answering), (.hangUp, .connecting), (.hangUp, .connected),
            (.hangUp, .renegotiating), (.decline, .inviting), (.decline, .answering), (.decline, .connecting),
            (.decline, .connected), (.decline, .renegotiating):
            end(.localHangup, hangingUp: .userHangup, &out)
        case (.setMute(let track, let state), .connecting(let party, let since)):
            enter(.connecting(party.muting(party.mute.setting(track, to: state)), since: since))
            out.append(.setMute(party.session, track, state))
        case (.setMute(let track, let state), .connected(let party, let media)):
            enter(.connected(party.muting(party.mute.setting(track, to: state)), media))
            out.append(.setMute(party.session, track, state))
        case (.setMute(let track, let state), .renegotiating(let party, let negotiation)):
            enter(.renegotiating(party.muting(party.mute.setting(track, to: state)), negotiation))
            out.append(.setMute(party.session, track, state))
        case (.answer, .preparingInvite), (.answer, .inviting), (.answer, .answering), (.answer, .connecting),
            (.answer, .connected), (.answer, .renegotiating), (.answer, .ended), (.decline, .ended), (.hangUp, .ended),
            (.setMute, .preparingInvite), (.setMute, .inviting), (.setMute, .incoming), (.setMute, .answering),
            (.setMute, .ended):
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
            case .incoming(let invite), .answering(let invite, _): invite.caller.user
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

    /// A network epoch change restarts ICE of a connected call while the restart is available.
    mutating func networkChanged(at now: CallInstant, _ out: inout EffectList) {
        guard case .connected(let party, let media) = phase, case .available = party.restart else {
            return
        }
        restartIce(party, media, at: now, &out)
    }

    /// Starts the one ICE restart: a restart offer through `m.call.negotiate`.
    mutating func restartIce(_ party: ConnectedParty, _ media: MediaState, at now: CallInstant, _ out: inout EffectList) {
        let ice: IceConnectionState =
            switch media.link {
            case .stable: .connected
            case .interrupted: .disconnected
            }
        enter(
            .renegotiating(
                party.restartSpent, Negotiation(started: now, progress: .makingOffer, ice: ice, media: media)))
        batcher.restart()
        out.append(.makeOffer(party.session, .restart))
    }

    /// Applies a signalling send's progress.
    mutating func signalling(
        _ ticket: SignalTicket, _ progress: CallSignalProgress, at now: CallInstant, _ out: inout EffectList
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
        case .failed:
            end(.signallingFailed, hangingUp: nil, &out)
        }
    }
}
