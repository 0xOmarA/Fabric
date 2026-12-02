package import FabricCore
internal import FabricProtocol
package import FabricVoIP
package import Foundation

/// Everything the call window draws for one call, computed from `CallFacts` as a pure function (DESIGN.md 3.25.4 to
/// 3.25.10).
///
/// The window never decides what to show: it applies the content it is given, so the table of "which control is drawn
/// and works in which state" lives here and is tested without a window. The order of `controls` is the control row's
/// order from leading to trailing: microphone, camera, screen share, more, End (3.25.5's fixed order), each drawn only
/// where its facts hold.
///
/// ```swift
/// let content = CallWindowContent(facts, connectedFor: .seconds(724))
/// for state in content.controls { row.apply(state) }
/// ```
nonisolated package struct CallWindowContent: Sendable, Equatable {
    /// The facts the content was computed from.
    package let facts: CallFacts
    /// Which of the window's layouts shows: the video window, the audio window, or the ended window.
    package let layout: CallLayout
    /// The status line: under the name in the audio and ended windows, under the avatar while no video has arrived.
    package let statusLine: CallStatusLine
    /// What fills the video window's stage.
    package let stage: CallStageArea
    /// The held label over the stage, while either side holds the call.
    package let held: CallHeld?
    /// What the name capsule reads.
    package let nameCapsule: NameCapsuleText
    /// The tiles: the share preview and the camera stacked upward from the bottom leading corner, the peer's camera
    /// at the top trailing corner during a remote share.
    package let tiles: [CallTile]
    /// The control row, in order; empty once the call has ended.
    package let controls: [CallControlState]
    /// The more menu's hold item, where the call can renegotiate.
    package let holdItem: HoldItem?
    /// Whether the call is where a keypad may be offered: connected, and nobody holds it.
    package let keypadAllowed: Bool
    /// Whether the call's audio carries telephone tones, as its media last reported (spec "DTMF").
    package let keypadReported: KeypadAvailability
    /// How many times the call's audio did not carry keypad tones the call had taken: the window tells the person each
    /// time it grows.
    package let toneRefusals: Int
    /// Whether the more menu offers Show Keypad by the last report: the call allows a keypad and its audio carries
    /// telephone tones because the peer negotiated them. A peer that cannot receive tones is never offered a keypad.
    package var offersKeypad: Bool {
        keypadAllowed && keypadReported == .available
    }
    /// The ended window's actions: Close, then Call Back where a call can be placed.
    package let endedActions: [CallControlState]

    /// The content of a call with these facts, `connectedFor` since it connected, offering Call Back once ended when
    /// `callBack` holds (the placing fact, 3.25.5's first row), disabled while `anotherCall` (another call of the
    /// account rings, connects or is under way, where 3.25.1's table disables every placing item).
    package init(_ facts: CallFacts, connectedFor: Duration? = nil, callBack: Bool = false, anotherCall: Bool = false) {
        self.facts = facts
        let streams = facts.streams
        layout = Self.layout(of: facts)
        held = Self.held(of: streams)
        statusLine = Self.statusLine(of: facts.stage, held: held, connectedFor: connectedFor)
        stage = Self.stage(of: facts)
        nameCapsule = streams.remoteScreen ? .peerSharing : .name
        tiles = Self.tiles(of: facts)
        controls = Self.controls(of: facts)
        holdItem = Self.holdItem(of: facts)
        keypadAllowed =
            switch facts.stage {
            case .connected: streams.hold == .none
            case .preparing, .calling, .incoming, .answering, .connecting, .reconnecting, .ended: false
            }
        keypadReported = streams.keypad
        toneRefusals = streams.toneRefusals
        switch facts.stage {
        case .ended:
            endedActions =
                [CallControlState(control: .close, availability: .available, reading: .notAToggle)]
                + (callBack && statusLine != .ended(.identityUnconfirmed)
                    ? [CallControlState(control: .callBack, availability: anotherCall ? .unavailable(.anotherCall) : .available, reading: .notAToggle)]
                    : [])
        case .preparing, .calling, .incoming, .answering, .connecting, .connected, .reconnecting:
            endedActions = []
        }
    }

    /// The state of `control`, when the row has it.
    package func state(of control: CallControl) -> CallControlState? {
        (controls + endedActions).first { $0.control == control }
    }

    /// Whether the call carries video, which decides the window's layout.
    package var picture: CallPicture {
        switch layout {
        case .video: .video
        case .audio, .ended: .audioOnly
        }
    }

    /// The window's layout: ended once the call is over; the video window while the call negotiated video in either
    /// direction, a camera's or a screen's (3.25.9); the audio window otherwise.
    static func layout(of facts: CallFacts) -> CallLayout {
        if case .ended = facts.stage {
            return .ended
        }
        let streams = facts.streams
        return facts.media == .video || streams.sharing || streams.remoteScreen ? .video : .audio
    }

    /// Who holds the call as the held label states it: the peer's hold wins; this side's own hold or resume reads as
    /// under way until the other side answers it, so "On hold" is never shown for a hold that may still fail (3.25.8).
    static func held(of streams: CallMediaFacts) -> CallHeld? {
        if streams.hold.isRemote {
            return .remote
        }
        switch streams.holdChange {
        case .holding: return .holding
        case .resuming: return .resuming
        case nil: return streams.hold.isLocal ? .local : nil
        }
    }

    /// Why the media controls are disabled by a hold: the peer's hold or this side's settled one reads "The call is on
    /// hold", a hold or resume under way reads as under way; nil when nobody holds the call.
    static func holdReason(of streams: CallMediaFacts) -> UnavailableReason? {
        switch held(of: streams) {
        case .local, .remote: .held
        case .holding: .holdChanging(.holding)
        case .resuming: .holdChanging(.resuming)
        case nil: nil
        }
    }

    /// The status line of a stage.
    static func statusLine(of stage: CallStage, held: CallHeld?, connectedFor: Duration?) -> CallStatusLine {
        switch stage {
        case .preparing, .calling: .calling
        case .incoming, .answering, .connecting: .connecting
        case .reconnecting: .reconnecting
        case .connected:
            switch held {
            case .local: .onHold
            case .remote: .peerHeld
            case .holding: .holding
            case .resuming: .resuming
            case nil: .duration(connectedFor ?? .zero)
            }
        case .ended(let reason): .ended(reason)
        }
    }

    /// What fills the stage of the video window: the peer's avatar with the status until the call connects, then the
    /// shared screen, the peer's camera, or the avatar alone while its camera is off (3.25.10).
    static func stage(of facts: CallFacts) -> CallStageArea {
        switch facts.stage {
        case .connected, .reconnecting:
            if facts.streams.remoteScreen {
                return .screen
            }
            return facts.streams.remoteCamera ? .camera : .cameraOff
        case .preparing, .calling, .incoming, .answering, .connecting:
            return facts.streams.remoteCamera ? .camera : .waiting
        case .ended:
            return .waiting
        }
    }

    /// The tiles: the share preview at the bottom leading corner while this side shares, the camera above it (or in
    /// its place) while the camera sends, and the peer's camera at the top trailing corner while the peer shares.
    static func tiles(of facts: CallFacts) -> [CallTile] {
        if case .ended = facts.stage {
            return []
        }
        let streams = facts.streams
        var tiles: [CallTile] = []
        if streams.sharing {
            tiles.append(.sharePreview)
        }
        if streams.cameraTrack && !streams.cameraUnavailable && facts.camera == .unmuted {
            tiles.append(.selfCamera)
        }
        if streams.remoteScreen && streams.remoteCamera {
            tiles.append(.peerCamera)
        }
        return tiles
    }

    /// The control row (3.25.4, 3.25.5): the microphone; the camera's mute while a camera track exists, or Turn On
    /// Camera where the call can renegotiate; the screen share control for a call placed by sharing, or where the call
    /// can renegotiate; more; End. A control whose fact is unknown or false is not drawn; a drawn control is disabled
    /// only while the call connects or renegotiates, or while either side holds it.
    static func controls(of facts: CallFacts) -> [CallControlState] {
        if case .ended = facts.stage {
            return []
        }
        let streams = facts.streams
        let held = holdReason(of: streams)
        let free: ControlAvailability = held.map { .unavailable($0) } ?? .available
        var row = [CallControlState(control: .microphone, availability: free, reading: ToggleReading(facts.microphone))]
        if streams.cameraUnavailable {
            if streams.cameraTrack || streams.negotiated.camera != .absent {
                row.append(CallControlState(control: .camera, availability: .unavailable(.cameraUnavailable), reading: .off))
            }
        } else if streams.cameraTrack {
            row.append(CallControlState(control: .camera, availability: free, reading: ToggleReading(facts.camera)))
        } else if let availability = negotiated(streams.negotiated.camera, held: held) {
            row.append(CallControlState(control: .camera, availability: availability, reading: .off))
        }
        let sharing: ToggleReading = streams.sharing ? .on : .off
        if streams.placedBySharing {
            row.append(CallControlState(control: .screenShare, availability: free, reading: sharing))
        } else if let availability = negotiated(streams.negotiated.sharing, held: held) {
            row.append(CallControlState(control: .screenShare, availability: availability, reading: sharing))
        }
        row.append(CallControlState(control: .more, availability: .available, reading: .notAToggle))
        row.append(CallControlState(control: .hangUp, availability: .available, reading: .notAToggle))
        return row
    }

    /// The availability of a negotiated control, or nil where it is not drawn.
    private static func negotiated(_ offer: FabricVoIP.ControlAvailability, held: UnavailableReason?) -> ControlAvailability? {
        switch offer {
        case .absent: nil
        case .disabled: .unavailable(held ?? .notConnected)
        case .enabled: held.map { .unavailable($0) } ?? .available
        }
    }

    /// The more menu's hold item: Resume Call while this side holds, Hold Call otherwise, where the call can
    /// renegotiate (3.25.8).
    static func holdItem(of facts: CallFacts) -> HoldItem? {
        let streams = facts.streams
        let enabled: Bool
        switch streams.negotiated.hold {
        case .absent: return nil
        case .disabled: enabled = false
        case .enabled: enabled = true
        }
        return HoldItem(resumes: streams.hold.isLocal, enabled: enabled)
    }
}

/// The call window's layouts (3.25.4).
nonisolated package enum CallLayout: Sendable, Equatable {
    /// The video window: 960 x 600 pt the first time, resizable, video full bleed.
    case video
    /// The audio window: 360 x 300 pt, the avatar, the name and the status above the row.
    case audio
    /// The ended window: the avatar, the name, the end reason, Close and Call Back.
    case ended
}

/// What a call's picture areas show; the video layout shows them.
nonisolated package enum CallPicture: Sendable, Equatable {
    /// A voice call or an ended one: no picture areas.
    case audioOnly
    /// A video call: the remote picture and the tiles.
    case video
}

/// The status line's words (3.25.4).
nonisolated package enum CallStatusLine: Sendable, Equatable {
    /// "Calling…".
    case calling
    /// "Connecting…".
    case connecting
    /// "Reconnecting…".
    case reconnecting
    /// The time since the call connected, "12:04".
    case duration(Duration)
    /// "On hold": this side holds the call, and the other side answered the hold.
    case onHold
    /// "Putting the call on hold…": Hold Call was chosen and the other side has not answered yet.
    case holding
    /// "Resuming the call…": Resume Call was chosen and the other side has not answered yet.
    case resuming
    /// "Ava Chen put the call on hold".
    case peerHeld
    /// How the call ended.
    case ended(CallEndReason)

    /// The line, naming the peer `name` where it does.
    package func text(name: UserText) -> String {
        switch self {
        case .calling: CallStrings.statusCalling
        case .connecting: CallStrings.statusConnecting
        case .reconnecting: CallStrings.statusReconnecting
        case .duration(let duration): CallDurationText.text(duration)
        case .onHold: CallStrings.onHold
        case .holding: CallStrings.holding
        case .resuming: CallStrings.resuming
        case .peerHeld: CallStrings.peerHeld(name)
        case .ended(let reason): Self.ended(reason, name: name)
        }
    }

    /// How a call with `name` ended, in words.
    private static func ended(_ reason: CallEndReason, name: UserText) -> String {
        switch reason {
        case .localHangup: CallStrings.endedLocalHangup
        case .declined: CallStrings.endedDeclined
        case .rejected: CallStrings.endedRejected
        case .inviteTimeout: CallStrings.endedNoAnswer
        case .inviteExpired: CallStrings.endedMissed
        case .answeredElsewhere, .declinedElsewhere: CallStrings.endedElsewhere
        case .iceTimeout, .iceFailed, .remoteHangup(.hangup(.iceTimeout)), .remoteHangup(.hangup(.iceFailed)):
            CallStrings.endedConnectionFailed
        case .remoteHangup(.hangup(.userMediaFailed)): CallStrings.endedRemoteMedia
        case .remoteHangup: CallStrings.endedRemote
        case .mediaFailed: CallStrings.endedMediaFailed
        case .signallingFailed: CallStrings.endedSignalling
        case .signallingRefused: CallStrings.endedRefused
        case .identityUnconfirmed: CallStrings.endedIdentityChanged(name)
        case .asleep: CallStrings.endedAsleep
        }
    }
}

/// What fills the video window's stage (3.25.4, 3.25.10).
nonisolated package enum CallStageArea: Sendable, Equatable {
    /// Before the call connects and while no video has arrived: the peer's 96 pt avatar with the status line.
    case waiting
    /// The peer's camera, full bleed, aspect fill.
    case camera
    /// The peer's camera is off: its avatar alone on `callStage`.
    case cameraOff
    /// The peer's shared screen, aspect fit.
    case screen
}

/// Who holds the call, as the held label states it (3.25.8): the peer's hold wins the label.
nonisolated package enum CallHeld: Sendable, Equatable {
    /// This side alone holds, and the other side answered the hold: "On hold".
    case local
    /// This side chose Hold Call and the other side has not answered: "Putting the call on hold…".
    case holding
    /// This side chose Resume Call and the other side has not answered: "Resuming the call…".
    case resuming
    /// The peer holds: "Ava Chen put the call on hold".
    case remote

    /// The label, naming the peer `name` where it does.
    package func text(name: UserText) -> String {
        switch self {
        case .local: CallStrings.onHold
        case .holding: CallStrings.holding
        case .resuming: CallStrings.resuming
        case .remote: CallStrings.peerHeld(name)
        }
    }
}

/// What the name capsule reads (3.25.4, 3.25.10).
nonisolated package enum NameCapsuleText: Sendable, Equatable {
    /// The peer's name.
    case name
    /// "Ava Chen is sharing their screen".
    case peerSharing

    /// The words, naming the peer `name`.
    package func text(name: UserText) -> String {
        switch self {
        case .name: name.revealForDisplay()
        case .peerSharing: CallStrings.peerSharing(name)
        }
    }
}

/// A [Call tile] (3.25.4, 3.25.6, 3.25.10).
nonisolated package enum CallTile: Sendable, Equatable {
    /// This side's shared content, with the "Sharing Screen" capsule.
    case sharePreview
    /// This side's camera.
    case selfCamera
    /// The peer's camera beside its shared screen.
    case peerCamera
}

/// The more menu's hold item (3.25.8).
nonisolated package struct HoldItem: Sendable, Equatable {
    /// Whether the item resumes the call (this side holds it) rather than holding it.
    package let resumes: Bool
    /// Whether the item can be chosen now.
    package let enabled: Bool

    /// An item that resumes (`resumes`) or holds the call, `enabled` or not.
    package init(resumes: Bool, enabled: Bool) {
        self.resumes = resumes
        self.enabled = enabled
    }

    /// The item's title.
    package var title: String {
        resumes ? CallStrings.resumeCall : CallStrings.holdCall
    }
}

/// The call's duration as the status line and the in-call item read it (3.25.2): minutes and seconds under an hour,
/// "0:42" and "12:04", then hours, minutes and seconds, "1:02:09".
nonisolated package enum CallDurationText {
    /// The text of `duration`, rounded down to the second.
    package static func text(_ duration: Duration) -> String {
        ClockText.text(wholeSeconds: duration.components.seconds)
    }

    /// `duration` in words for VoiceOver, rounded down to the second: "12 minutes, 4 seconds", "1 hour, 2 minutes, 9
    /// seconds", "42 seconds"; zero units are left out.
    package static func spoken(_ duration: Duration, locale: Locale) -> String {
        let total = max(0, duration.components.seconds)
        let whole = Duration.seconds(total)
        return whole.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, zeroValueUnits: .hide).locale(locale))
    }
}

/// What the ring mirror shows for an incoming call (3.25.3).
nonisolated package struct RingMirrorContent: Sendable, Equatable {
    /// The facts of the ringing session.
    package let facts: CallFacts
    /// What kind of call rings, which the kind line names.
    package let kind: RingKind
    /// The display name of the called account, with two or more signed-in accounts.
    package let account: UserText?
    /// The buttons, Decline then Accept, as `RingResponse` offers them: Accept is absent where the room refuses the user
    /// `m.call.answer` and disabled offline, and neither is there for an account that cannot send.
    package let controls: [CallControlState]
    /// The reason Join is unavailable while the caller is still ringing.
    package let answerStatus: String?

    /// The content of a ringing call of `kind` (by default the invite's: "Screen Sharing" for a call placed by sharing,
    /// else its media); `account` names the called account while two or more are signed in, and `answerable` says
    /// whether the answering fact holds, for an account that can send and is online.
    package init(_ facts: CallFacts, kind: RingKind? = nil, account: UserText? = nil, answerable: Bool = true) {
        self.init(facts, kind: kind, account: account, response: RingResponse(answering: answerable, standing: .ready))
    }

    /// The content of a ringing call of `kind` whose buttons are `response`'s.
    package init(_ facts: CallFacts, kind: RingKind? = nil, account: UserText? = nil, response: RingResponse) {
        self.facts = facts
        self.kind = kind ?? (facts.streams.ringsBySharing ? .screenSharing : facts.media == .video ? .video : .voice)
        self.account = account
        answerStatus = switch response.answer {
        case .pending: "Checking permission to join…"
        case .absent: "You don’t have permission to join."
        case .disabled: "You’re offline."
        case .enabled: nil
        }
        controls = [CallControl.decline, .answer].compactMap { control in
            switch response.button(for: control) {
            case .absent, .pending: nil
            case .enabled: CallControlState(control: control, availability: .available, reading: .notAToggle)
            case .disabled(let reason): CallControlState(control: control, availability: .unavailable(reason), reading: .notAToggle)
            }
        }
    }
}

/// The kind of a ringing call (3.25.3, 3.25.7).
nonisolated package enum RingKind: Sendable, Equatable {
    /// A video call.
    case video
    /// A voice call.
    case voice
    /// A call placed by sharing a screen; accepting sends no camera.
    case screenSharing

    /// The kind line.
    package var line: String {
        switch self {
        case .video: CallStrings.ringVideoCall
        case .voice: CallStrings.ringVoiceCall
        case .screenSharing: CallStrings.ringScreenSharing
        }
    }

    /// Accept's glyph: Slack's headphones on its white Join, whatever the kind; the sentence names the kind.
    package var acceptSymbol: SymbolName {
        .headphones
    }

    /// The mirror's sentence, as Slack's invitation reads it: "Ava Chen is inviting you to a video call".
    package func sentence(_ name: UserText) -> String {
        switch self {
        case .video: CallStrings.ringInvitingVideo(name)
        case .voice: CallStrings.ringInvitingVoice(name)
        case .screenSharing: CallStrings.ringInvitingScreen(name)
        }
    }

    /// The announcement and group label, "Video call from Ava Chen".
    package func announcement(_ name: UserText) -> String {
        switch self {
        case .video: CallStrings.ringVideoCallFrom(name)
        case .voice: CallStrings.ringVoiceCallFrom(name)
        case .screenSharing: CallStrings.ringScreenSharingFrom(name)
        }
    }
}
