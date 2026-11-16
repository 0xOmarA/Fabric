internal import FabricCore
internal import FabricProtocol

/// Deadlines (ES 1.6.4): the signalling deadline, early-candidate and batch windows, invite lifetimes, the
/// ICE connection timeout and recovery, and the lifetime of this device's own negotiations.
///
/// Media counts as exchanged once the session reached `connected` (spec `m.call.hangup`): the 30 s connection
/// timeout ends with `ice_failed`, and every failure after that, 30 s without any connection whatever restarts ran
/// meanwhile, with `ice_timeout`.
extension CallSession {
    /// Applies every deadline that has passed at `now`.
    mutating func timersDue(at now: ClockReading, _ out: inout EffectList) {
        if signalling.isLate(at: now) {
            end(.signallingFailed, hangingUp: nil, &out)
            return
        }
        sendCandidates(batcher.due(at: now), &out)
        sendDescriptionIfGathered(at: now, &out)
        switch phase {
        case .inviting(let invite):
            if case .delivered(let at) = invite.delivery, at.advanced(by: invite.lifetime) <= now {
                end(.inviteTimeout, hangingUp: .inviteTimeout, &out)
            }
        case .incoming(let invite) where invite.expires <= now:
            end(.inviteExpired, hangingUp: nil, &out)
        case .answering(let invite, _, _) where invite.expires <= now:
            end(.signallingFailed, hangingUp: nil, &out)
        case .connecting(_, let since) where since.advanced(by: Self.connectTimeout) <= now:
            end(.iceFailed, hangingUp: .iceFailed, &out)
        case .connected(let party, let media):
            recover(party, media, at: now, &out)
        case .renegotiating(let party, let negotiation) where negotiation.deadline <= now:
            switch negotiation.purpose {
            case .iceRestart:
                switch negotiation.media.link {
                case .interrupted:
                    end(.iceTimeout, hangingUp: .iceTimeout, &out)
                case .stable:
                    undo(party, negotiation, because: .negotiationFailed, rollingBack: negotiation.progress == .awaitingAnswer, &out)
                }
            case .hold, .resume, .addVideo, .removeStream:
                undo(party, negotiation, because: .negotiationFailed, rollingBack: negotiation.progress == .awaitingAnswer, &out)
            }
        case .preparingInvite, .incoming, .answering, .connecting, .renegotiating, .ended:
            return
        }
    }

    /// An interrupted connection ends the call 30 s after it was lost; before that, a call that can renegotiate restarts
    /// ICE once its restart is due, however many restarts ran before. A version 0 call cannot restart and only waits.
    private mutating func recover(_ party: ConnectedParty, _ media: MediaState, at now: ClockReading, _ out: inout EffectList) {
        guard case .interrupted(_, let restartAt) = media.link else {
            return
        }
        if let limit = media.link.givesUpAt, limit <= now {
            end(.iceTimeout, hangingUp: .iceTimeout, &out)
            return
        }
        guard case .current = party.level, restartAt <= now else {
            return
        }
        restartIce(party, media, ice: .disconnected, at: now, &out)
    }
}
