internal import FabricVoIP

/// The controls of the call window and of the ring mirror (ES 1.6.7).
///
/// The raw value is the control's accessibility identifier, so a test or the gui suite finds a button by it
/// whatever language its label is in.
nonisolated package enum CallControl: String, CaseIterable, Sendable {
    /// Mutes or unmutes the microphone.
    case microphone
    /// Turns the camera off or on.
    case camera
    /// Shares a screen.
    case screenShare
    /// Opens the device menu.
    case devices
    /// Ends the call.
    case hangUp
    /// Answers an incoming call.
    case answer
    /// Declines an incoming call.
    case decline

    /// The label a screen reader speaks and the tooltip shows, which names what a press does now: a mute
    /// button reads "Unmute microphone" while the microphone is muted.
    func label(reading: ToggleReading) -> String {
        switch (self, reading) {
        case (.microphone, .muted): CallStrings.unmuteMicrophone
        case (.microphone, .unmuted), (.microphone, .notAToggle): CallStrings.muteMicrophone
        case (.camera, .muted): CallStrings.turnCameraOn
        case (.camera, .unmuted), (.camera, .notAToggle): CallStrings.turnCameraOff
        case (.screenShare, _): CallStrings.shareScreen
        case (.devices, _): CallStrings.devices
        case (.hangUp, _): CallStrings.hangUp
        case (.answer, _): CallStrings.answer
        case (.decline, _): CallStrings.decline
        }
    }

    /// The name of the SF Symbol that draws the control, given what a press does now.
    func symbol(reading: ToggleReading) -> String {
        switch (self, reading) {
        case (.microphone, .muted): "mic.slash.fill"
        case (.microphone, .unmuted), (.microphone, .notAToggle): "mic.fill"
        case (.camera, .muted): "video.slash.fill"
        case (.camera, .unmuted), (.camera, .notAToggle): "video.fill"
        case (.screenShare, _): "rectangle.on.rectangle"
        case (.devices, _): "ellipsis.circle"
        case (.hangUp, _): "phone.down.fill"
        case (.answer, _): "phone.fill"
        case (.decline, _): "phone.down"
        }
    }
}

/// What a toggle control reads: whether the track it controls sends.
nonisolated package enum ToggleReading: Sendable, Equatable {
    /// The control is a plain button.
    case notAToggle
    /// The track sends.
    case unmuted
    /// The track is muted.
    case muted

    /// The reading of a track with this mute state.
    init(_ state: MuteState) {
        switch state {
        case .unmuted: self = .unmuted
        case .muted: self = .muted
        }
    }
}

/// Whether a control can be pressed, and if not why not.
nonisolated package enum ControlAvailability: Sendable, Equatable {
    /// A press does something.
    case available
    /// A press would do nothing.
    case unavailable(UnavailableReason)
}

/// Why a control cannot be pressed now.
nonisolated package enum UnavailableReason: Sendable, Equatable {
    /// The call is not connected yet, so there is no track to mute.
    case notConnected
    /// The call is a voice call, which has no camera track.
    case voiceCall
    /// Screen sharing is chosen when a call starts: the session machine has no action that adds a screen track
    /// to a call in progress (ES 1.6.6).
    case chosenBeforeTheCall
    /// The call is over.
    case callEnded
}

/// One control as the window shows it.
nonisolated package struct CallControlState: Sendable, Equatable {
    /// Which control.
    package let control: CallControl
    /// Whether it can be pressed.
    package let availability: ControlAvailability
    /// What it reads, for the controls that toggle a track.
    package let reading: ToggleReading

    /// The label of the control in its current state.
    package var label: String {
        control.label(reading: reading)
    }
}
