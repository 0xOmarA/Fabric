package import FabricVoIP

/// What a call's streams do, as the call window draws them (DESIGN.md 3.25.4 to 3.25.10): who holds the call, which
/// negotiated controls the call offers, whether this side shares its screen or sends its camera, and what the peer's
/// streams show.
///
/// The session machine keeps these facts on its phases (`ConnectedParty`, `MediaState`); the window needs them as
/// plain values so `CallWindowContent` stays a pure function of `CallFacts`.
///
/// ```swift
/// let media = CallMediaFacts(snapshot.phase)
/// if media.remoteScreen { … }
/// ```
nonisolated package struct CallMediaFacts: Sendable, Equatable {
    /// Who holds the call. A hold this side chose reads `.local` from the moment it is chosen, since every track stops
    /// at once; `holdChange` says whether the other side has answered it yet.
    package var hold: HoldState
    /// A hold or resume this side chose that the other side has not answered yet; nil when none is under way. While it
    /// runs the outcome is unknown: the window says "Putting the call on hold…" or "Resuming the call…", never "On hold".
    package var holdChange: HoldProgress?
    /// The renegotiating controls the call offers now: Hold Call, Turn On Camera and the screen share control.
    package var negotiated: NegotiatedControls
    /// Whether this side placed the call by sharing its screen: one `m.screenshare` stream with the microphone.
    package var placedBySharing: Bool
    /// Whether this side's screen share runs: the stream of a call placed by sharing, or a share added during the call,
    /// with the screen not muted.
    package var sharing: Bool
    /// Whether this side's streams carry a camera track, muted or not.
    package var cameraTrack: Bool
    /// Local device facts say the camera cannot send, regardless of the negotiated track or the preview.
    package var cameraUnavailable: Bool
    /// Whether the peer's camera is drawn.
    package var remoteCamera: Bool
    /// Whether the peer's shared screen is drawn.
    package var remoteScreen: Bool
    /// Whether the invite ringing for the user was placed by sharing the peer's screen (its streams' placement,
    /// 3.25.7): the ring mirror reads "Screen Sharing".
    package var ringsBySharing: Bool
    /// Whether a keypad tone can be sent now (spec "DTMF"): the call is connected, neither side holds it, and the engine
    /// reports that its audio carries tones because the peer negotiated a `telephone-event` codec.
    package var keypad: KeypadAvailability
    /// How many times the call's audio did not carry keypad tones the call had taken (`MediaState.toneRefusals`): the
    /// window says "Couldn't send the keypad tone" each time it grows.
    package var toneRefusals: Int

    /// Facts from their parts.
    package init(
        hold: HoldState = .none, holdChange: HoldProgress? = nil, negotiated: NegotiatedControls = .none, placedBySharing: Bool = false, sharing: Bool = false,
        cameraTrack: Bool = false, remoteCamera: Bool = false, remoteScreen: Bool = false, ringsBySharing: Bool = false,
        keypad: KeypadAvailability = .unavailable, toneRefusals: Int = 0, cameraUnavailable: Bool = false
    ) {
        self.hold = hold
        self.holdChange = holdChange
        self.negotiated = negotiated
        self.placedBySharing = placedBySharing
        self.sharing = sharing
        self.cameraTrack = cameraTrack
        self.cameraUnavailable = cameraUnavailable
        self.remoteCamera = remoteCamera
        self.remoteScreen = remoteScreen
        self.ringsBySharing = ringsBySharing
        self.keypad = keypad
        self.toneRefusals = toneRefusals
    }

    /// No hold, no negotiated control, no share, no camera and nothing from the peer.
    package static let none = CallMediaFacts()

    /// The facts `phase` carries. Before a party is connected only this side's own stream is known, and of a ringing
    /// invite only how it was placed; the peer's media is known from the engine's report of what it draws
    /// (`MediaState.drawn`).
    package init(_ phase: CallSessionPhase) {
        switch phase {
        case .preparingInvite(let setup):
            self.init(local: setup.stream, screen: .unmuted)
        case .inviting(let invite):
            self.init(local: invite.stream, screen: invite.mute.screen)
        case .answering(_, _, let setup):
            self.init(local: setup.stream, screen: setup.mute.screen)
        case .connecting(let party, _):
            self.init(party: party, drawn: nil, negotiated: phase.controls, keypad: .unavailable, toneRefusals: 0)
        case .connected(let party, let media):
            self.init(
                party: party, drawn: media.drawn, negotiated: phase.controls, keypad: party.hold == .none ? media.keypad : .unavailable,
                toneRefusals: media.toneRefusals)
        case .renegotiating(let party, let negotiation):
            self.init(
                party: party, drawn: negotiation.media.drawn, negotiated: phase.controls, keypad: .unavailable,
                toneRefusals: negotiation.media.toneRefusals)
            holdChange =
                switch negotiation.purpose {
                case .hold: .holding
                case .resume: .resuming
                case .iceRestart, .addVideo, .removeStream: nil
                }
        case .incoming(let invite):
            self.init(ringsBySharing: invite.streams.placement == .bySharing)
        case .ended:
            self.init()
        }
    }

    /// The facts of an outgoing or answering call: this side's stream alone.
    private init(local stream: LocalStream, screen: MuteState) {
        let bySharing = stream.purpose == .screenShare
        self.init(
            placedBySharing: bySharing, sharing: bySharing && screen == .unmuted,
            cameraTrack: stream.purpose == .userMedia && stream.video == .sent)
    }

    /// The facts of a connected party, with what the engine draws of the peer's streams.
    private init(party: ConnectedParty, drawn: RemoteMedia?, negotiated: NegotiatedControls, keypad: KeypadAvailability, toneRefusals: Int) {
        let bySharing = party.stream.purpose == .screenShare
        let camera =
            (party.stream.purpose == .userMedia && party.stream.video == .sent) || (party.added?.purpose == .userMedia && party.added?.video == .sent)
        self.init(
            hold: party.hold, negotiated: negotiated, placedBySharing: bySharing,
            sharing: (bySharing && party.mute.screen == .unmuted) || party.sharesDuringCall, cameraTrack: camera,
            remoteCamera: Self.drawsVideo(drawn?.userMedia), remoteScreen: Self.drawsVideo(drawn?.screenShare), keypad: keypad,
            toneRefusals: toneRefusals)
    }

    /// Whether a remote stream's video is drawn.
    private static func drawsVideo(_ media: RemoteStreamMedia?) -> Bool {
        if case .present(_, .drawn) = media { true } else { false }
    }
}

/// A hold or resume this side chose and the other side has not answered yet (DESIGN.md 3.25.8).
nonisolated package enum HoldProgress: Sendable, Equatable {
    /// Hold Call was chosen: the tracks stopped at once, the offer waits for its answer.
    case holding
    /// Resume Call was chosen: the resume's offer waits for its answer.
    case resuming
}
