internal import FabricVoIP

/// Everything the call window draws for one call, computed from `CallFacts` as a pure function.
///
/// The window never decides what to show: it applies the content it is given, so the table of "which control
/// works in which stage" lives here and is tested without a window. The order of `controls` is the order of
/// the control bar from left to right.
///
/// ```swift
/// let content = CallWindowContent(facts)
/// for state in content.controls { bar.apply(state) }
/// ```
nonisolated package struct CallWindowContent: Sendable, Equatable {
    /// The facts the content was computed from.
    package let facts: CallFacts
    /// The status line under the title.
    package let status: String
    /// The controls of the bar, in order.
    package let controls: [CallControlState]
    /// Whether the call carries video, which decides whether the window shows picture areas.
    package let picture: CallPicture

    /// The content of a call with these facts.
    package init(_ facts: CallFacts) {
        self.facts = facts
        status = Self.status(of: facts.stage)
        controls = Self.controls(of: facts)
        picture =
            switch facts.media {
            case .voice: .audioOnly
            case .video: .video
            }
    }

    /// The state of `control`, when the window has it.
    package func state(of control: CallControl) -> CallControlState? {
        controls.first { $0.control == control }
    }

    /// The status line of a stage.
    static func status(of stage: CallStage) -> String {
        switch stage {
        case .preparing: CallStrings.statusPreparing
        case .calling: CallStrings.statusCalling
        case .incoming: CallStrings.statusIncoming
        case .answering: CallStrings.statusAnswering
        case .connecting: CallStrings.statusConnecting
        case .connected(let quality): connected(quality)
        case .reconnecting: CallStrings.statusReconnecting
        case .ended(let reason): ended(reason)
        }
    }

    /// The status of a connected call: the quality indicator of ES 1.6.6 in words.
    private static func connected(_ quality: CallQuality?) -> String {
        switch quality {
        case .good, .none: CallStrings.statusConnected
        case .degraded: CallStrings.statusDegraded
        case .poor: CallStrings.statusPoor
        }
    }

    /// How a call ended, in words.
    private static func ended(_ reason: CallEndReason) -> String {
        switch reason {
        case .localHangup: CallStrings.endedLocalHangup
        case .declined: CallStrings.endedDeclined
        case .rejected: CallStrings.endedRejected
        case .inviteTimeout: CallStrings.endedNoAnswer
        case .inviteExpired: CallStrings.endedMissed
        case .answeredElsewhere, .declinedElsewhere: CallStrings.endedElsewhere
        case .iceTimeout, .iceFailed: CallStrings.endedConnectionFailed
        case .remoteHangup: CallStrings.endedRemote
        case .mediaFailed: CallStrings.endedMediaFailed
        case .signallingFailed: CallStrings.endedSignalling
        }
    }

    /// The control bar of a call: mute, camera, screen share, devices and hang up, each available only when its
    /// press does something in the stage.
    private static func controls(of facts: CallFacts) -> [CallControlState] {
        let track = trackAvailability(of: facts.stage)
        let camera: ControlAvailability =
            switch (track, facts.media) {
            case (.available, .video): .available
            case (.available, .voice): .unavailable(.voiceCall)
            case (.unavailable(let reason), _): .unavailable(reason)
            }
        return [
            CallControlState(control: .microphone, availability: track, reading: ToggleReading(facts.microphone)),
            CallControlState(control: .camera, availability: camera, reading: ToggleReading(facts.camera)),
            CallControlState(control: .screenShare, availability: screenShare(of: facts.stage), reading: .notAToggle),
            CallControlState(control: .devices, availability: .available, reading: .notAToggle),
            CallControlState(control: .hangUp, availability: hangUp(of: facts.stage), reading: .notAToggle),
        ]
    }

    /// Whether the call has tracks to mute: from the moment the connection is made until the end.
    private static func trackAvailability(of stage: CallStage) -> ControlAvailability {
        switch stage {
        case .connecting, .connected, .reconnecting: .available
        case .preparing, .calling, .incoming, .answering: .unavailable(.notConnected)
        case .ended: .unavailable(.callEnded)
        }
    }

    /// Screen sharing is chosen when the call starts (ES 1.6.6), so no stage offers it as a press.
    private static func screenShare(of stage: CallStage) -> ControlAvailability {
        switch stage {
        case .ended: .unavailable(.callEnded)
        case .preparing, .calling, .incoming, .answering, .connecting, .connected, .reconnecting: .unavailable(.chosenBeforeTheCall)
        }
    }

    /// Hanging up works in every stage that holds a session.
    private static func hangUp(of stage: CallStage) -> ControlAvailability {
        switch stage {
        case .ended: .unavailable(.callEnded)
        case .preparing, .calling, .incoming, .answering, .connecting, .connected, .reconnecting: .available
        }
    }
}

/// What a call's picture areas show.
nonisolated package enum CallPicture: Sendable, Equatable {
    /// A voice call: no picture areas.
    case audioOnly
    /// A video call: the remote picture and the local preview.
    case video
}

/// What the ring mirror shows for an incoming call.
nonisolated package struct RingMirrorContent: Sendable, Equatable {
    /// The facts of the ringing session.
    package let facts: CallFacts
    /// Whether the user is on another call, which makes the ring a call waiting.
    package let setting: RingSetting
    /// The two buttons, decline first.
    package let controls: [CallControlState]

    /// The content of a ringing call.
    package init(_ facts: CallFacts, setting: RingSetting) {
        self.facts = facts
        self.setting = setting
        controls = [
            CallControlState(control: .decline, availability: .available, reading: .notAToggle),
            CallControlState(control: .answer, availability: .available, reading: .notAToggle),
        ]
    }
}

/// What else the user is doing when a call rings.
nonisolated package enum RingSetting: Sendable, Equatable {
    /// Nothing: an ordinary incoming call.
    case alone
    /// Another call is active: this one waits (ES 1.6.4, V6).
    case whileInCall
}
