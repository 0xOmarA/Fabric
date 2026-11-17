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

    /// The media session a keypad tone pressed now goes to (spec "DTMF"): a connected call whose audio carries tones,
    /// also while it negotiates a change that leaves its audio as it was (a camera or a share turned on or off), where
    /// the audio keeps flowing; none while a hold, a resume or an ICE restart has the audio stopped or interrupted, and
    /// none before the call connects or after it ends.
    package var toneSession: MediaSessionID? {
        switch self {
        case .connected(let party, let media) where media.keypad == .available:
            return party.session
        case .renegotiating(let party, let negotiation) where negotiation.media.keypad == .available:
            switch negotiation.purpose {
            case .addVideo, .removeStream: return party.session
            case .iceRestart, .hold, .resume: return nil
            }
        case .preparingInvite, .incoming, .inviting, .answering, .connecting, .connected, .renegotiating, .ended:
            return nil
        }
    }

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

    /// The negotiated controls the call window offers now (CR-W14-17 "Gating"): none before an answer is selected,
    /// to a version 0 peer, or outside an established call; disabled while connecting or renegotiating.
    package var controls: NegotiatedControls {
        switch self {
        case .connected(let party, _): party.controls(in: .connected)
        case .connecting(let party, _), .renegotiating(let party, _): party.controls(in: .settling)
        case .preparingInvite, .inviting, .incoming, .answering, .ended: .none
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
    /// The mute settings chosen while the call is prepared: applied to the capture once it exists and described in
    /// the invite.
    package let mute: MuteSettings

    /// A setup with every track sending.
    init(target: InviteTarget, media: CallMedia, stream: LocalStream, step: PreparationStep, mute: MuteSettings = .unmuted) {
        self.target = target
        self.media = media
        self.stream = stream
        self.step = step
        self.mute = mute
    }

    /// The setup at `step`.
    func at(_ step: PreparationStep) -> CallSetup {
        CallSetup(target: target, media: media, stream: stream, step: step, mute: mute)
    }

    /// The setup with `mute` replaced.
    func muting(_ mute: MuteSettings) -> CallSetup {
        CallSetup(target: target, media: media, stream: stream, step: step, mute: mute)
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

    /// The setup with `mute` replaced.
    func muting(_ mute: MuteSettings) -> AnswerSetup {
        AnswerSetup(stream: stream, mute: mute)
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

/// The other side of an established call, and what this device sends to it.
///
/// Everything a renegotiation changes lives here, so it survives the moves between `connected` and `renegotiating`:
/// the local streams (a voice call's camera, a second stream added during the call), the hold state, the peer's
/// streams and what its latest offer sends. The call's media kind is derived from those, never stored beside them:
/// the call is a video call while either side negotiated sending video, camera or screen (CR-W14-17 (3)).
package struct ConnectedParty: Sendable, Equatable {
    /// The remote user and party.
    package let remote: CallParty
    /// Whether this device placed or answered the call.
    package let role: CallRole
    /// The protocol generation of the call: `legacy` when the peer's invite or selected answer was version 0, which
    /// has no `m.call.negotiate`, so such a call never restarts ICE, holds, upgrades or shares (R148, CR-W14-17).
    package let level: CallProtocolLevel
    /// The media session.
    package let session: MediaSessionID
    /// The call's own stream, described in the invite or answer; Turn On Camera in a voice call adds the camera to
    /// it.
    package private(set) var stream: LocalStream
    /// The second stream added through `m.call.negotiate`: the camera's `m.usermedia` stream of a call placed by
    /// sharing, or the video-only `m.screenshare` stream of a share during any other call (CR-W14-17 (1)).
    package private(set) var added: LocalStream?
    /// Local mute settings.
    package private(set) var mute: MuteSettings
    /// Who holds the call.
    package private(set) var hold: HoldState
    /// The peer's streams: fixed to `notDescribed` when its initial invite or selected answer had no
    /// `sdp_stream_metadata`, otherwise replaced by each later negotiation or metadata change of the peer.
    package private(set) var remoteStreams: RemoteStreamDescription
    /// What the peer's latest description sends: its video, and the audio sections a later hold offer is judged by.
    package private(set) var remoteSends: RemoteSending
    /// The parties of `m.call.reject` events the account's other devices sent for this call while this device had
    /// answered: the caller selecting one of them means the user declined elsewhere (spec `m.call.reject`).
    private(set) var rejectedElsewhere: [CallPartyID]

    /// A party at the start of the call: nothing added, not held.
    init(
        remote: CallParty, role: CallRole, level: CallProtocolLevel, session: MediaSessionID, stream: LocalStream,
        mute: MuteSettings, remoteStreams: RemoteStreamDescription, remoteSends: RemoteSending
    ) {
        self.remote = remote
        self.role = role
        self.level = level
        self.session = session
        self.stream = stream
        added = nil
        self.mute = mute
        hold = .none
        self.remoteStreams = remoteStreams
        self.remoteSends = remoteSends
        rejectedElsewhere = []
    }

    /// Voice or video: video while this device sends a camera or screen in any of its streams or the peer's latest
    /// description sends video, so a negotiated upgrade or downgrade in either direction switches the layout.
    package var media: CallMedia {
        localVideo == .sent || remoteSends.video == .sent ? .video : .voice
    }

    /// Whether this device's streams carry a video track.
    package var localVideo: TrackPresence {
        stream.video == .sent || added?.video == .sent ? .sent : .absent
    }

    /// Whether a share started during the call is on: an added `m.screenshare` stream whose screen is not muted.
    package var sharesDuringCall: Bool {
        added?.purpose == .screenShare && mute.screen == .unmuted
    }

    /// The party with `mute` replaced.
    func muting(_ mute: MuteSettings) -> ConnectedParty {
        var party = self
        party.mute = mute
        return party
    }

    /// The party with the peer's streams replaced.
    func describing(_ remoteStreams: RemoteStreamDescription) -> ConnectedParty {
        var party = self
        party.remoteStreams = remoteStreams
        return party
    }

    /// The party with the call's own stream replaced (the camera added to or removed from a voice call's stream).
    func streaming(_ stream: LocalStream) -> ConnectedParty {
        var party = self
        party.stream = stream
        return party
    }

    /// The party with its second stream replaced.
    func adding(_ added: LocalStream?) -> ConnectedParty {
        var party = self
        party.added = added
        return party
    }

    /// The party with this device's side of the hold set or cleared.
    func holdingLocally(_ held: Bool) -> ConnectedParty {
        var party = self
        party.hold = hold.settingLocal(held)
        return party
    }

    /// The party after a remote offer: the peer's side of the hold and what it sends follow the offer's directions.
    func offered(_ offer: SignallingPayload<SessionDescription>) -> ConnectedParty {
        var party = self
        party.hold = hold.settingRemote(offer.holds(negotiatedAudio: remoteSends.audioSections))
        party.remoteSends = RemoteSending(offer)
        return party
    }

    /// The party remembering that another device of the account rejected the call as `party`.
    func rejected(elsewhereAs party: CallPartyID) -> ConnectedParty {
        var copy = self
        copy.rejectedElsewhere.append(party)
        return copy
    }

    /// The `sdp_stream_metadata` this device sends now: the call's stream, then the added one.
    var described: [DescribedStream] {
        [stream.described(mute)] + (added.map { [$0.described(mute)] } ?? [])
    }

    /// Which negotiated controls the call offers in `phase` (CR-W14-17 "Gating"): none to a version 0 peer; Hold
    /// and Resume in every other established call; Turn On Camera in a voice call, and in a call placed by sharing
    /// whose peer describes its streams; sharing during a call not placed by sharing whose peer describes its
    /// streams. A control is disabled while the call connects or renegotiates, and the camera and sharing also
    /// while either side holds.
    func controls(in stage: ControlStage) -> NegotiatedControls {
        guard case .current = level else {
            return .none
        }
        let described: Bool =
            switch remoteStreams {
            case .described: true
            case .notDescribed: false
            }
        let camera: Bool =
            switch stream.purpose {
            case .userMedia: stream.video == .absent
            case .screenShare: described && added == nil
            }
        let sharing = stream.purpose == .userMedia && described && (added == nil || added?.purpose == .screenShare)
        let negotiable: ControlAvailability =
            switch stage {
            case .connected: .enabled
            case .settling: .disabled
            }
        let unheld: ControlAvailability = hold == .none ? negotiable : .disabled
        // Stop Sharing needs no negotiation before it acts (the screen is muted at once, its removal follows), so it is
        // offered while another negotiation runs.
        let stoppable: ControlAvailability = sharesDuringCall && hold == .none ? .enabled : unheld
        return NegotiatedControls(
            hold: negotiable, camera: camera ? unheld : .absent, sharing: sharing ? stoppable : .absent)
    }
}

/// How far an established call is, as its controls read it.
enum ControlStage: Sendable, Equatable {
    /// Media flows and nothing is being negotiated.
    case connected
    /// The call is connecting or renegotiating.
    case settling
}

/// The controls that renegotiate a call (CR-W14-17 (1) to (3)), as the call window offers them.
package struct NegotiatedControls: Sendable, Equatable {
    /// Hold Call and Resume Call.
    package let hold: ControlAvailability
    /// Turn On Camera: in a voice call, and in a call placed by sharing.
    package let camera: ControlAvailability
    /// Share My Screen and Stop Sharing during a call not placed by sharing.
    package let sharing: ControlAvailability

    /// Controls from their parts.
    package init(hold: ControlAvailability, camera: ControlAvailability, sharing: ControlAvailability) {
        self.hold = hold
        self.camera = camera
        self.sharing = sharing
    }

    /// No negotiated control: before an answer is selected, with a version 0 peer, and outside a call.
    package static let none = NegotiatedControls(hold: .absent, camera: .absent, sharing: .absent)
}

/// Whether a control is offered (CR-W14-17 "Gating": a control whose fact is unknown or false is not drawn).
package enum ControlAvailability: Sendable, Equatable {
    /// Not drawn.
    case absent
    /// Drawn and disabled: the call is connecting, renegotiating or on hold.
    case disabled
    /// Drawn and enabled.
    case enabled
}

/// Who holds a call (WebRTC's hold, `m.call.negotiate`).
package enum HoldState: Sendable, Equatable {
    /// Nobody.
    case none
    /// This device held the call.
    case local
    /// The peer held the call: its last offer turned its negotiated audio sections send-only or inactive.
    case remote
    /// Both sides hold; the peer's hold wins the label (CR-W14-17 (2)).
    case both

    /// Whether this device holds.
    package var isLocal: Bool { self == .local || self == .both }

    /// Whether the peer holds.
    package var isRemote: Bool { self == .remote || self == .both }

    /// The state with this device's side set.
    func settingLocal(_ held: Bool) -> HoldState {
        Self(local: held, remote: isRemote)
    }

    /// The state with the peer's side set.
    func settingRemote(_ held: Bool) -> HoldState {
        Self(local: isLocal, remote: held)
    }

    /// The state of both sides.
    private init(local: Bool, remote: Bool) {
        switch (local, remote) {
        case (false, false): self = .none
        case (true, false): self = .local
        case (false, true): self = .remote
        case (true, true): self = .both
        }
    }
}

/// What the peer's latest description sends, read from its SDP when it arrives.
package struct RemoteSending: Sendable, Equatable {
    /// Whether it sends video.
    package let video: TrackPresence
    /// The `a=mid` of its audio sections: the already negotiated audio a later hold offer turns send-only or
    /// inactive.
    let audioSections: Set<String>

    /// What `description` sends.
    init(_ description: SignallingPayload<SessionDescription>) {
        video = description.offeredMedia == .video ? .sent : .absent
        audioSections = description.audioSections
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

    /// The tracks muted, each with its state, in a fixed order: what a capture created after the user chose them must
    /// be told.
    var mutedTracks: [LocalTrackKind] {
        [(LocalTrackKind.microphone, microphone), (.camera, camera), (.screen, screen)].filter { $0.1 == .muted }.map { $0.0 }
    }

    /// The settings with `track` set to `state`.
    func setting(_ track: LocalTrackKind, to state: MuteState) -> MuteSettings {
        switch track {
        case .microphone: MuteSettings(microphone: state, camera: camera, screen: screen)
        case .camera: MuteSettings(microphone: microphone, camera: state, screen: screen)
        case .screen: MuteSettings(microphone: microphone, camera: camera, screen: state)
        }
    }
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
    /// Whether the call's audio can carry DTMF, as the engine last reported it (spec "DTMF").
    package let keypad: KeypadAvailability
    /// How many times the audio did not carry keypad tones the call had taken (`CallMediaEvent.tonesRefused`): the call
    /// window tells the person each time it grows.
    package let toneRefusals: Int

    /// A freshly connected call.
    static let connected = MediaState(link: .stable, remote: nil, drawn: nil, quality: nil, keypad: .unavailable, toneRefusals: 0)

    /// The state with `link` replaced.
    func linking(_ link: IceLink) -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality, keypad: keypad, toneRefusals: toneRefusals)
    }

    /// The state with the remote streams replaced.
    func streaming(_ remote: RemoteStreams) -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality, keypad: keypad, toneRefusals: toneRefusals)
    }

    /// The state with the drawn remote media replaced.
    func drawing(_ drawn: RemoteMedia) -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality, keypad: keypad, toneRefusals: toneRefusals)
    }

    /// The state with the quality replaced.
    func sampling(_ quality: CallQuality) -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality, keypad: keypad, toneRefusals: toneRefusals)
    }

    /// The state with whether the audio carries DTMF replaced.
    func keying(_ keypad: KeypadAvailability) -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality, keypad: keypad, toneRefusals: toneRefusals)
    }

    /// The state after the audio did not carry keypad tones the call had taken once more.
    func refusingTones() -> MediaState {
        MediaState(link: link, remote: remote, drawn: drawn, quality: quality, keypad: keypad, toneRefusals: toneRefusals + 1)
    }
}

/// Whether ICE is connected.
package enum IceLink: Sendable, Equatable {
    /// Connected.
    case stable
    /// Disconnected or failed since `since`, the start of the outage the call's 30 s limit counts from; this device's own
    /// ICE restart is due at `restartAt` (5 s after the outage began, or after this device last answered the peer's
    /// offer, so a restart the peer already runs is not met by a second one).
    case interrupted(since: ClockReading, restartAt: ClockReading)

    /// The link of a connection lost at `now`: the restart is due after the 5 s grace.
    static func lost(at now: ClockReading) -> IceLink {
        .interrupted(since: now, restartAt: now.advanced(by: CallSession.disconnectGrace))
    }

    /// The link once this device answered the peer's offer at `now`: an outage keeps its start, and this device's own
    /// restart waits another 5 s grace.
    func answeredPeer(at now: ClockReading) -> IceLink {
        switch self {
        case .stable: .stable
        case .interrupted(let since, _): .interrupted(since: since, restartAt: now.advanced(by: CallSession.disconnectGrace))
        }
    }

    /// The instant the call ends without a connection: 30 s after the outage began; none while connected.
    var givesUpAt: ClockReading? {
        switch self {
        case .stable: nil
        case .interrupted(let since, _): since.advanced(by: CallSession.outageLimit)
        }
    }
}

/// An `m.call.negotiate` exchange in progress, started by this device or answered for the peer.
package struct Negotiation: Sendable, Equatable {
    /// Why this device renegotiates.
    package let purpose: NegotiationPurpose
    /// When it began: an ICE restart fails 15 s later without recovery, any other purpose when the 90 s lifetime of
    /// the negotiate it sent has passed (spec `m.call.negotiate` `lifetime`).
    package let started: ClockReading
    /// How far it is.
    package let progress: NegotiationProgress
    /// The latest ICE connection state the engine reported.
    package let ice: IceConnectionState
    /// The media state to return to; an interruption during a negotiation that is not a restart is kept in it, so
    /// the recovery of `connected` goes on afterwards.
    package let media: MediaState
    /// The caller of `CallSessionRegistry.change(_:in:)` waiting for the outcome, when the user asked for it.
    let waiter: ChangeTicket?
    /// Whether the network changed while an ICE restart's offer or answer was being made or awaited: the descriptions
    /// it applies may have been gathered before the change, so a fresh restart follows unless ICE connects.
    package let network: NetworkSinceRestart

    /// A negotiation from its parts.
    init(
        purpose: NegotiationPurpose, started: ClockReading, progress: NegotiationProgress, ice: IceConnectionState,
        media: MediaState, waiter: ChangeTicket?, network: NetworkSinceRestart = .unchanged
    ) {
        self.purpose = purpose
        self.started = started
        self.progress = progress
        self.ice = ice
        self.media = media
        self.waiter = waiter
        self.network = network
    }

    /// The instant it gives up. Any negotiation during an outage ends the call 30 s after the connection was lost,
    /// however many restarts ran meanwhile and whatever the negotiation waits for; a restart begun while the connection
    /// held (a network change) that has not finished 15 s later is dropped and the call goes on over the connection it
    /// has. Any other negotiation fails when the lifetime it sent has passed, or at the end of the outage if sooner.
    var deadline: ClockReading {
        switch purpose {
        case .iceRestart: media.link.givesUpAt ?? started.advanced(by: CallSession.restartPatience)
        case .hold, .resume, .addVideo, .removeStream:
            min(started.advanced(by: CallSession.inviteLifetime), media.link.givesUpAt ?? started.advanced(by: CallSession.inviteLifetime))
        }
    }

    /// The negotiation with `progress` replaced.
    func advancing(to progress: NegotiationProgress) -> Negotiation {
        Negotiation(purpose: purpose, started: started, progress: progress, ice: ice, media: media, waiter: waiter, network: network)
    }

    /// The negotiation with `ice` replaced.
    func observing(_ ice: IceConnectionState) -> Negotiation {
        Negotiation(purpose: purpose, started: started, progress: progress, ice: ice, media: media, waiter: waiter, network: network)
    }

    /// The negotiation with the media state to return to replaced.
    func returning(to media: MediaState) -> Negotiation {
        Negotiation(purpose: purpose, started: started, progress: progress, ice: ice, media: media, waiter: waiter, network: network)
    }

    /// The negotiation remembering that the network changed while it ran.
    var networkChanged: Negotiation {
        Negotiation(purpose: purpose, started: started, progress: progress, ice: ice, media: media, waiter: waiter, network: .changed)
    }
}

/// Whether the network changed while an ICE restart ran.
package enum NetworkSinceRestart: Sendable, Equatable {
    /// No change since its offer was asked for.
    case unchanged
    /// A change arrived while its offer or answer was being made or awaited.
    case changed
}

/// Why this device sends an `m.call.negotiate` offer (spec: "media pause, hold/resume, ICE restarts and voice/video
/// call up/downgrading").
package enum NegotiationPurpose: Sendable, Equatable {
    /// An ICE restart after a network change or disconnection; a call restarts as often as either happens.
    case iceRestart
    /// Hold Call: every sender's track was replaced by none when it began.
    case hold
    /// Resume Call: the tracks were restored when it began; the call stays held until the answer.
    case resume
    /// Turn On Camera or a share during the call: a video track was added.
    case addVideo(VideoAddition)
    /// Stop Sharing during a call: the screen was muted and its sender removed; this stream leaves the description.
    case removeStream(LocalStream)
}

/// Where an added video track goes.
package enum VideoAddition: Sendable, Equatable {
    /// The camera joins the call's own `m.usermedia` stream (Turn On Camera in a voice call).
    case cameraInCallStream
    /// A second stream: the camera's `m.usermedia` stream of a call placed by sharing, or an `m.screenshare` stream.
    case secondStream(LocalStream)
}

/// How far a negotiation is.
package enum NegotiationProgress: Sendable, Equatable {
    /// The engine is starting the capture of an added video track.
    case preparingTrack
    /// The engine is creating the offer.
    case makingOffer
    /// The offer was sent; waiting for the remote answer.
    case awaitingAnswer
    /// The engine is answering the remote side's offer (this device is polite).
    case answeringRemote
    /// Both descriptions are applied; an ICE restart waits for ICE to connect.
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
    /// The connection failed after media had been exchanged: no connection for 30 s, whatever restarts ran meanwhile
    /// (spec `m.call.hangup` `ice_timeout`).
    case iceTimeout
    /// No media connection could be established: ICE failed or did not connect within 30 s while connecting (spec
    /// `ice_failed`).
    case iceFailed
    /// The other side ended the call.
    case remoteHangup(RemoteEnd)
    /// Capture or the engine failed.
    case mediaFailed(CallMediaFailure)
    /// A signalling send did not succeed within 10 s of its first transmit attempt, the server never answered it, or an
    /// invite or answer was still unsent when the invite's lifetime ended.
    case signallingFailed
    /// The server refused one of the call's events (a power level, a membership or a limit of the room or account).
    case signallingRefused
    /// One of the call's events waits for the user to confirm the other person's changed identity (the trust policy
    /// holds it, as it holds a message): the call ends at once instead of ringing nobody until its lifetime ends. No
    /// hangup is sent, since the trust policy would hold it too.
    case identityUnconfirmed
    /// The Mac slept through 30 s or more of an established call: the other side has given up on it, so it ends at wake
    /// with `ice_timeout` instead of reconnecting into a call that is over.
    case asleep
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
