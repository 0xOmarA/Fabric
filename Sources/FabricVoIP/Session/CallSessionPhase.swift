package import FabricCore
package import FabricProtocol

/// One call's lifecycle on this device (ES 1.6.4). Every phase has a transition to `ended`.
///
/// The phase carries everything its transitions read, so a state the table does not allow cannot be built: an
/// outgoing invite always has a media session, a connected call always knows its remote party, and only
/// `ended` lacks both. Instants are `ClockReading`s of the registry's clock (ES 1.6.4 sketched
/// `ContinuousClock.Instant`; the call clock lets tests drive every deadline). `answering` carries the
/// preparation step as a second value, as `preparingInvite`'s setup does, because the answer is prepared in the
/// same three steps as the offer.
package enum CallSessionPhase: Sendable, Equatable {
    /// Local media and the offer are being prepared. An incoming invite for the room now wins (glare rule 1).
    case preparingInvite(CallSetup)
    /// Invite sent; waiting for an answer until its lifetime ends.
    case inviting(OutgoingInvite)
    /// An incoming invite is presented; the user decides.
    case incoming(IncomingInvite)
    /// The user accepted; local media and the answer are being prepared.
    case answering(IncomingInvite, PreparationStep, AnswerSetup)
    /// Offer and answer exchanged; ICE and DTLS in progress.
    case connecting(ConnectedParty, since: ClockReading)
    /// Media flowing.
    case connected(ConnectedParty, MediaState)
    /// `m.call.negotiate` in progress; this device is polite iff it is the callee (spec politeness).
    case renegotiating(ConnectedParty, Negotiation)
    /// Terminal; capture, power assertion and peer connection are released on entry.
    case ended(CallEndReason)

    /// The media session the phase holds, released when the session ends.
    package var mediaSession: MediaSessionID? {
        switch self {
        case .preparingInvite(let setup): setup.step.mediaSession
        case .answering(_, let step, _): step.mediaSession
        case .inviting(let invite): invite.session
        case .connecting(let party, _), .connected(let party, _), .renegotiating(let party, _): party.session
        case .incoming, .ended: nil
        }
    }

    /// The media session whose screen a restart from the picker shares again: a call placed by sharing, from the
    /// moment its invite is out (the share circle is enabled from the outgoing window on, CR-W14-17 (1)) until it
    /// ends. Every other phase, and every call whose stream is `m.usermedia`, has none.
    package var screenStream: MediaSessionID? {
        switch self {
        case .inviting(let invite): return invite.stream.purpose == .screenShare ? invite.session : nil
        case .connecting(let party, _), .connected(let party, _), .renegotiating(let party, _):
            return party.stream.purpose == .screenShare ? party.session : nil
        case .preparingInvite, .incoming, .answering, .ended: return nil
        }
    }

    /// Whether the phase holds this device's attention: everything but a presented invite and the end.
    ///
    /// The registry keeps at most one active session, so at most one session is ever connecting, connected or
    /// renegotiating (V6); presented invites in other rooms wait beside it as "call waiting".
    package var activity: SessionActivity {
        switch self {
        case .preparingInvite, .inviting, .answering, .connecting, .connected, .renegotiating: .active
        case .incoming: .waiting
        case .ended: .finished
        }
    }
}

/// How a session stands towards the one-active-call rule.
package enum SessionActivity: Sendable, Equatable {
    /// Calling, answering or in the call.
    case active
    /// An incoming invite awaiting the user.
    case waiting
    /// Ended.
    case finished
}

/// An outgoing call being prepared.
package struct CallSetup: Sendable, Equatable {
    /// Who the invite is for.
    package let target: InviteTarget
    /// Voice or video.
    package let media: CallMedia
    /// The stream the capture plan sends, described in the invite.
    package let stream: LocalStream
    /// How far the offer is.
    package let step: PreparationStep

    /// The setup at `step`.
    func at(_ step: PreparationStep) -> CallSetup {
        CallSetup(target: target, media: media, stream: stream, step: step)
    }
}

/// What an answer being prepared sends: its stream and the mute settings it describes. A session that answers
/// an incoming invite in glare keeps the mute settings of its own invite, so a muted track is never described as
/// sending.
package struct AnswerSetup: Sendable, Equatable {
    /// The stream the capture plan sends.
    package let stream: LocalStream
    /// The mute settings.
    package let mute: MuteSettings

    /// A setup.
    init(stream: LocalStream, mute: MuteSettings) {
        self.stream = stream
        self.mute = mute
    }
}

/// The three steps of preparing an offer or an answer.
package enum PreparationStep: Sendable, Equatable {
    /// The engine is creating the peer connection and capture.
    case preparingMedia
    /// The engine is creating the offer or answer.
    case describing(MediaSessionID)
    /// The description is ready; local candidates gathered until `until` (about 200 ms) are embedded in it.
    case gathering(MediaSessionID, SignallingPayload<SessionDescription>, until: ClockReading)

    /// The media session, once prepared.
    var mediaSession: MediaSessionID? {
        switch self {
        case .preparingMedia: nil
        case .describing(let session), .gathering(let session, _, _): session
        }
    }
}

/// An invite this device sent.
package struct OutgoingInvite: Sendable, Equatable {
    /// Who the invite is for.
    package let target: InviteTarget
    /// Voice or video.
    package let media: CallMedia
    /// The media session holding the offer.
    package let session: MediaSessionID
    /// The invite's declared lifetime.
    package let lifetime: Duration
    /// Whether the invite has reached the homeserver; its lifetime counts from then.
    package let delivery: InviteDelivery
    /// The stream the invite sends.
    package let stream: LocalStream
    /// The mute settings now; the user may mute while the call rings for the peer.
    package let mute: MuteSettings
    /// The mute settings the invite's `sdp_stream_metadata` described; when `mute` differs once an answer is
    /// selected, the change is sent again (CR-W14-17 (5)).
    package let announced: MuteSettings
    /// Remote candidates received before their party answered (spec: buffered until the answer or
    /// `select_answer` names the party).
    let buffered: [PartyCandidates]

    /// The invite with `delivery` replaced.
    func delivered(at instant: ClockReading) -> OutgoingInvite {
        OutgoingInvite(
            target: target, media: media, session: session, lifetime: lifetime, delivery: .delivered(at: instant),
            stream: stream, mute: mute, announced: announced, buffered: buffered)
    }

    /// The invite with `candidates` from `party` added to the buffer.
    func buffering(_ candidates: [SignallingPayload<IceCandidate>], from party: CallParty) -> OutgoingInvite {
        OutgoingInvite(
            target: target, media: media, session: session, lifetime: lifetime, delivery: delivery, stream: stream, mute: mute,
            announced: announced, buffered: buffered + [PartyCandidates(party: party, candidates: candidates)])
    }

    /// The invite with `mute` replaced.
    func muting(_ mute: MuteSettings) -> OutgoingInvite {
        OutgoingInvite(
            target: target, media: media, session: session, lifetime: lifetime, delivery: delivery, stream: stream, mute: mute,
            announced: announced, buffered: buffered)
    }
}

/// Whether an outgoing invite has been delivered.
package enum InviteDelivery: Sendable, Equatable {
    /// Submitted at this instant and not yet sent.
    case pending(since: ClockReading)
    /// Sent at this instant.
    case delivered(at: ClockReading)
}

/// Candidates of one remote party.
struct PartyCandidates: Sendable, Equatable {
    /// The sending party.
    let party: CallParty
    /// Its candidates in order.
    let candidates: [SignallingPayload<IceCandidate>]
}

/// An invite this device received and presents.
package struct IncomingInvite: Sendable, Equatable {
    /// The caller and the caller's party.
    package let caller: CallParty
    /// Voice or video.
    package let media: CallMedia
    /// The caller's offer.
    package let offer: SignallingPayload<SessionDescription>
    /// The protocol generation of the invite (version 0 callers are declined with a hangup).
    package let level: CallProtocolLevel
    /// When the invite's lifetime ends on the call clock (its lifetime less its age at receipt).
    package let expires: ClockReading
    /// The caller's streams; an invite without `sdp_stream_metadata` fixes the single-stream rule for the call.
    package let streams: RemoteStreamDescription
    /// The caller's candidates received before the offer was applied, in order.
    let buffered: [SignallingPayload<IceCandidate>]

    /// The invite with `candidates` added to the buffer.
    func buffering(_ candidates: [SignallingPayload<IceCandidate>]) -> IncomingInvite {
        IncomingInvite(
            caller: caller, media: media, offer: offer, level: level, expires: expires, streams: streams,
            buffered: buffered + candidates)
    }
}

/// The other side of an established call.
package struct ConnectedParty: Sendable, Equatable {
    /// The remote user and party.
    package let remote: CallParty
    /// Whether this device placed or answered the call.
    package let role: CallRole
    /// Voice or video.
    package let media: CallMedia
    /// The media session.
    package let session: MediaSessionID
    /// The stream this device sends.
    package let stream: LocalStream
    /// Local mute settings.
    package let mute: MuteSettings
    /// Whether the one ICE restart is still available.
    package let restart: RestartBudget
    /// The peer's streams: fixed to `notDescribed` when its initial invite or selected answer had no
    /// `sdp_stream_metadata`, otherwise replaced by each later negotiation or metadata change of the peer.
    package let remoteStreams: RemoteStreamDescription

    /// The party with `mute` replaced.
    func muting(_ mute: MuteSettings) -> ConnectedParty {
        ConnectedParty(
            remote: remote, role: role, media: media, session: session, stream: stream, mute: mute, restart: restart,
            remoteStreams: remoteStreams)
    }

    /// The party with its restart spent.
    var restartSpent: ConnectedParty {
        ConnectedParty(
            remote: remote, role: role, media: media, session: session, stream: stream, mute: mute, restart: .spent,
            remoteStreams: remoteStreams)
    }

    /// The party with the peer's streams replaced.
    func describing(_ remoteStreams: RemoteStreamDescription) -> ConnectedParty {
        ConnectedParty(
            remote: remote, role: role, media: media, session: session, stream: stream, mute: mute, restart: restart,
            remoteStreams: remoteStreams)
    }

    /// The `sdp_stream_metadata` this device sends now.
    var described: [DescribedStream] {
        [stream.described(mute)]
    }
}

/// Whether this device placed or answered the call.
package enum CallRole: Sendable, Equatable {
    /// This device sent the invite: impolite in a negotiation collision.
    case caller
    /// This device answered: polite, it yields to the other side's offer.
    case callee
}

/// Local mute settings of a call.
package struct MuteSettings: Sendable, Equatable {
    /// The microphone.
    package let microphone: MuteState
    /// The camera.
    package let camera: MuteState
    /// The shared screen of a call placed by sharing.
    package let screen: MuteState

    /// Every track sending.
    package static let unmuted = MuteSettings(microphone: .unmuted, camera: .unmuted, screen: .unmuted)

    /// The settings with `track` set to `state`.
    func setting(_ track: LocalTrackKind, to state: MuteState) -> MuteSettings {
        switch track {
        case .microphone: MuteSettings(microphone: state, camera: camera, screen: screen)
        case .camera: MuteSettings(microphone: microphone, camera: state, screen: screen)
        case .screen: MuteSettings(microphone: microphone, camera: camera, screen: state)
        }
    }
}

/// Whether a connected call may still restart ICE (ES 1.6.4: once per call).
package enum RestartBudget: Sendable, Equatable {
    /// The restart is available.
    case available
    /// The restart was used.
    case spent
}

/// What a connected call's media is doing.
package struct MediaState: Sendable, Equatable {
    /// Whether ICE is connected.
    package let link: IceLink
    /// The remote tracks, once the engine reported them.
    package let remote: RemoteStreams?
    /// What of the remote streams is drawn and played, once the engine reported it: the call window's remote camera,
    /// camera-off and remote share states read it.
    package let drawn: RemoteMedia?
    /// The latest quality sample.
    package let quality: CallQuality?

    /// A freshly connected call.
    static let connected = MediaState(link: .stable, remote: nil, drawn: nil, quality: nil)

    /// The state with `link` replaced.
    func linking(_ link: IceLink) -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality)
    }

    /// The state with the remote streams replaced.
    func streaming(_ remote: RemoteStreams) -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality)
    }

    /// The state with the drawn remote media replaced.
    func drawing(_ drawn: RemoteMedia) -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality)
    }

    /// The state with the quality replaced.
    func sampling(_ quality: CallQuality) -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality)
    }
}

/// Whether ICE is connected.
package enum IceLink: Sendable, Equatable {
    /// Connected.
    case stable
    /// Disconnected or failed since this instant.
    case interrupted(since: ClockReading)
}

/// An `m.call.negotiate` exchange in progress.
package struct Negotiation: Sendable, Equatable {
    /// When it began; it fails 15 s later without recovery.
    package let started: ClockReading
    /// How far it is.
    package let progress: NegotiationProgress
    /// The latest ICE connection state the engine reported.
    package let ice: IceConnectionState
    /// The media state to return to.
    package let media: MediaState

    /// The negotiation with `progress` replaced.
    func advancing(to progress: NegotiationProgress) -> Negotiation {
        Negotiation(started: started, progress: progress, ice: ice, media: media)
    }

    /// The negotiation with `ice` replaced.
    func observing(_ ice: IceConnectionState) -> Negotiation {
        Negotiation(started: started, progress: progress, ice: ice, media: media)
    }
}

/// How far a negotiation is.
package enum NegotiationProgress: Sendable, Equatable {
    /// The engine is creating the restart offer.
    case makingOffer
    /// The offer was sent; waiting for the remote answer.
    case awaitingAnswer
    /// The engine is answering the remote side's offer (this device is polite).
    case answeringRemote
    /// Both descriptions are applied; waiting for ICE to connect.
    case applied
}

/// Why a session ended.
package enum CallEndReason: Sendable, Equatable {
    /// The user hung up (or answered another call, which hangs this one up).
    case localHangup
    /// The user declined the incoming invite.
    case declined
    /// The callee rejected the invite.
    case rejected
    /// Nobody answered within the invite's lifetime.
    case inviteTimeout
    /// The incoming invite's lifetime ended before the user answered.
    case inviteExpired
    /// Another device of this user answered, or the caller selected another answer.
    case answeredElsewhere
    /// Another device of this user declined.
    case declinedElsewhere
    /// ICE did not connect within 30 s.
    case iceTimeout
    /// ICE did not recover.
    case iceFailed
    /// The other side ended the call.
    case remoteHangup(RemoteEnd)
    /// Capture or the engine failed.
    case mediaFailed(CallMediaFailure)
    /// A signalling send did not succeed within 10 s of its first transmit attempt, failed, or an invite or
    /// answer was still unsent when the invite's lifetime ended.
    case signallingFailed
}

/// How the other side ended a call.
package enum RemoteEnd: Sendable, Equatable {
    /// An `m.call.hangup` with its reason, kept raw (V11).
    case hangup(CallHangupReason)
    /// The other party left the room (spec: treated as a hangup).
    case leftRoom
}

/// One session as observers see it.
package struct CallSessionSnapshot: Sendable, Equatable {
    /// The room and the current call (glare can replace the call of a room's session).
    package let call: CallKey
    /// This device's party for the call.
    package let party: CallPartyID
    /// The phase.
    package let phase: CallSessionPhase
}
