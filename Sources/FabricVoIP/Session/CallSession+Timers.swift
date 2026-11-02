internal import FabricCore
internal import FabricProtocol

/// Deadlines (ES 1.6.4): the signalling deadline, early-candidate and batch windows, invite lifetimes, the
/// ICE connection timeout and recovery, and the lifetime of this device's own negotiations.
///
/// Media counts as exchanged once the session reached `connected` (spec `m.call.hangup`): the 30 s connection
/// timeout ends with `ice_failed`, and every failure after that, the 15 s renegotiation and the recovery after a
/// spent restart, with `ice_timeout`.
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
                end(.iceTimeout, hangingUp: .iceTimeout, &out)
            case .hold, .resume, .addVideo, .removeStream:
                undo(party, negotiation, because: .negotiationFailed, rollingBack: negotiation.progress == .awaitingAnswer, &out)
            }
        case .preparingInvite, .incoming, .answering, .connecting, .renegotiating, .ended:
            return
        }
    }

    /// An interrupted connection restarts ICE after 5 s while the restart is available, and fails 15 s after
    /// the interruption once it was spent.
    private mutating func recover(_ party: ConnectedParty, _ media: MediaState, at now: ClockReading, _ out: inout EffectList) {
        guard case .interrupted(let since) = media.link else {
            return
        }
        switch party.restart {
        case .available where since.advanced(by: Self.disconnectGrace) <= now:
            restartIce(party, media, at: now, &out)
        case .spent where since.advanced(by: Self.recoveryTimeout) <= now:
            end(.iceTimeout, hangingUp: .iceTimeout, &out)
        case .available, .spent:
            return
        }
    }
}
