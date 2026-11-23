package import FabricCore
package import FabricVoIP

/// What the call surfaces need to know about one session, read from its snapshot in one place.
///
/// The session machine's phases carry the state of the protocol (offers, candidates, deadlines); a window
/// needs a fraction of it, so `CallFacts` keeps that fraction as plain values. Both surfaces, the call window
/// and the ring mirror, are built from facts and nothing else, which is also what lets their tests describe a
/// call without running the protocol. A session that ended keeps the facts it had, with the stage replaced, so
/// the window can say how the call ended next to the person it was with.
///
/// ```swift
/// let facts = CallFacts(snapshot, after: shownBefore)
/// let content = CallWindowContent(facts)
/// ```
nonisolated package struct CallFacts: Sendable, Equatable {
    /// The room of the call.
    package let room: RoomId
    /// The call.
    package let call: CallID
    /// How far the call is.
    package let stage: CallStage
    /// Voice or video.
    package let media: FabricVoIP.CallMedia
    /// Whom the call is with.
    package let counterpart: CallCounterpart
    /// Whether the microphone sends.
    package let microphone: MuteState
    /// Whether the camera sends.
    package let camera: MuteState
    /// The media session, while the call holds one.
    package let session: MediaSessionID?
    /// What the call's streams do: hold, the negotiated controls, sharing and the peer's pictures.
    package let streams: CallMediaFacts

    /// Facts from their parts.
    package init(
        room: RoomId, call: CallID, stage: CallStage, media: FabricVoIP.CallMedia, counterpart: CallCounterpart,
        microphone: MuteState, camera: MuteState, session: MediaSessionID?, streams: CallMediaFacts = .none
    ) {
        self.room = room
        self.call = call
        self.stage = stage
        self.media = media
        self.counterpart = counterpart
        self.microphone = microphone
        self.camera = camera
        self.session = session
        self.streams = streams
    }

    /// The facts of `snapshot`. An ended session keeps what `previous` knew about the call, because the phase
    /// `ended` no longer carries it; without earlier facts an ended call is shown as a voice call with an unknown
    /// counterpart.
    package init(_ snapshot: CallSessionSnapshot, after previous: CallFacts?, cameraUnavailable: Bool = false) {
        let room = snapshot.call.room
        let call = snapshot.call.call
        var streams = CallMediaFacts(snapshot.phase)
        streams.cameraUnavailable = cameraUnavailable
        switch snapshot.phase {
        case .preparingInvite(let setup):
            self.init(
                room: room, call: call, stage: .preparing, media: setup.media, counterpart: CallCounterpart(setup.target),
                microphone: setup.mute.microphone, camera: setup.mute.camera, session: snapshot.phase.mediaSession, streams: streams)
        case .inviting(let invite):
            self.init(
                room: room, call: call, stage: .calling, media: invite.media, counterpart: CallCounterpart(invite.target),
                microphone: invite.mute.microphone, camera: invite.mute.camera, session: snapshot.phase.mediaSession, streams: streams)
        case .incoming(let invite):
            self.init(
                room: room, call: call, stage: .incoming, media: invite.media, counterpart: .user(invite.caller.user),
                microphone: .unmuted, camera: .unmuted, session: nil, streams: streams)
        case .answering(let invite, _, let answer):
            self.init(
                room: room, call: call, stage: .answering, media: invite.media, counterpart: .user(invite.caller.user),
                microphone: answer.mute.microphone, camera: answer.mute.camera, session: snapshot.phase.mediaSession, streams: streams)
        case .connecting(let party, _):
            self.init(
                room: room, call: call, stage: .connecting, media: party.media, counterpart: .user(party.remote.user),
                microphone: party.mute.microphone, camera: party.mute.camera, session: party.session, streams: streams)
        case .connected(let party, let state):
            let stage: CallStage =
                switch state.link {
                case .stable: .connected(state.quality)
                case .interrupted: .reconnecting(state.quality)
                }
            self.init(
                room: room, call: call, stage: stage, media: party.media,
                counterpart: .user(party.remote.user), microphone: party.mute.microphone, camera: party.mute.camera, session: party.session, streams: streams)
        case .renegotiating(let party, let negotiation):
            let stage: CallStage =
                switch (negotiation.purpose, negotiation.media.link) {
                case (.iceRestart, _), (_, .interrupted): .reconnecting(negotiation.media.quality)
                case (.hold, .stable), (.resume, .stable), (.addVideo, .stable), (.removeStream, .stable): .connected(negotiation.media.quality)
                }
            self.init(
                room: room, call: call, stage: stage, media: party.media,
                counterpart: .user(party.remote.user), microphone: party.mute.microphone, camera: party.mute.camera, session: party.session, streams: streams)
        case .ended(let reason):
            self.init(
                room: room, call: call, stage: .ended(reason), media: previous?.media ?? .voice,
                counterpart: previous?.counterpart ?? .anyMember, microphone: previous?.microphone ?? .unmuted, camera: previous?.camera ?? .unmuted, session: nil,
                streams: CallMediaFacts(placedBySharing: previous?.streams.placedBySharing ?? false))
        }
    }

    /// Whether the session is a presented invite that the user has not answered.
    package var isRinging: Bool {
        if case .incoming = stage { true } else { false }
    }

    /// Whether the session holds this device's attention: calling, answering or in the call.
    package var isInCall: Bool {
        switch stage {
        case .preparing, .calling, .answering, .connecting, .connected, .reconnecting: true
        case .incoming, .ended: false
        }
    }
}

/// How far a call is, reduced from the session machine's phases (ES 1.6.4).
nonisolated package enum CallStage: Sendable, Equatable {
    /// Local media and the offer are being prepared.
    case preparing
    /// The invite was sent and nobody answered yet.
    case calling
    /// An invite waits for the user.
    case incoming
    /// The user answered and the answer is being prepared.
    case answering
    /// Offer and answer were exchanged; ICE is connecting.
    case connecting
    /// Media flows, with the latest quality sample when there is one.
    case connected(CallQuality?)
    /// The connection is lost or being restarted, with the quality the call had: from the moment ICE reports it
    /// disconnected, through every restart, until it connects again. A hold, resume, camera or share being negotiated
    /// over a connection that holds is still `connected`.
    case reconnecting(CallQuality?)
    /// The call is over.
    case ended(CallEndReason)
}

/// Whom a call is with.
nonisolated package enum CallCounterpart: Sendable, Equatable {
    /// This user.
    case user(UserId)
    /// Any member of the room: the invite named nobody.
    case anyMember

    /// The counterpart an invite target names.
    init(_ target: InviteTarget) {
        switch target {
        case .user(let user): self = .user(user)
        case .anyMember: self = .anyMember
        }
    }
}
