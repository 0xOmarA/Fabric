internal import FabricVoIP

/// The controls of the call window, the ring mirror and the ended window (DESIGN.md 3.25.3, 3.25.4).
///
/// The raw value is the control's accessibility identifier, so a test or the gui suite finds a button by it
/// whatever language its label is in.
nonisolated package enum CallControl: String, CaseIterable, Sendable {
    /// Mutes or unmutes the microphone.
    case microphone
    /// Turns the camera off or on, or adds it to a voice call (Turn On Camera).
    case camera
    /// Shares the screen or stops sharing it.
    case screenShare
    /// Opens the more menu: Hold Call or Resume Call, then the device menu.
    case more
    /// Ends the call: the red End capsule at the row's trailing end.
    case hangUp
    /// Answers an incoming call: the ring mirror's Accept.
    case answer
    /// Declines an incoming call.
    case decline
    /// Closes an ended call's window.
    case close
    /// Calls the person of an ended call again.
    case callBack

    /// The label a screen reader speaks and the tooltip shows, which names what a press does now: the microphone
    /// reads "Unmute" while it is muted, the screen share control "Stop Sharing" while a share runs.
    func label(reading: ToggleReading) -> String {
        switch (self, reading) {
        case (.microphone, .off): CallStrings.unmuteMicrophone
        case (.microphone, .on), (.microphone, .notAToggle): CallStrings.muteMicrophone
        case (.camera, .off): CallStrings.turnCameraOn
        case (.camera, .on), (.camera, .notAToggle): CallStrings.turnCameraOff
        case (.screenShare, .on): CallStrings.stopSharing
        case (.screenShare, .off), (.screenShare, .notAToggle): CallStrings.shareScreen
        case (.more, _): CallStrings.more
        case (.hangUp, _): CallStrings.hangUp
        case (.answer, _): CallStrings.accept
        case (.decline, _): CallStrings.decline
        case (.close, _): CallStrings.close
        case (.callBack, _): CallStrings.callBack
        }
    }

    /// The name of the glyph that draws the control, given what it reads (3.25.4's [Call control]): the slash carries
    /// the off state together with the missing disc, so the state never rests on colour alone. Answering and calling
    /// back draw Slack's outlined headphones (`.headphones`, which every call surface draws as `SlackGlyph.headphones`),
    /// never SF's phone.
    func symbol(reading: ToggleReading) -> SymbolName {
        switch (self, reading) {
        case (.microphone, .off): .micSlashFill
        case (.microphone, .on), (.microphone, .notAToggle): .micFill
        case (.camera, .off): .videoSlashFill
        case (.camera, .on), (.camera, .notAToggle): .videoFill
        case (.screenShare, _): .display
        case (.more, _): .ellipsis
        case (.hangUp, _), (.decline, _): .phoneDownFill
        case (.answer, _), (.callBack, _): .headphones
        case (.close, _): .xmark
        }
    }
}

/// What a toggle control reads: whether the track or share it controls is on.
nonisolated package enum ToggleReading: Sendable, Equatable {
    /// The control is a plain button.
    case notAToggle
    /// On: the microphone is live, the camera sends, a share runs. Drawn with the `callControlOn` disc.
    case on
    /// Off: muted, the camera off, no share. Drawn as bare glass with the slashed glyph.
    case off

    /// The reading of a track with this mute state.
    init(_ state: MuteState) {
        switch state {
        case .unmuted: self = .on
        case .muted: self = .off
        }
    }
}

/// Whether a control can be pressed, and if not why not.
nonisolated package enum ControlAvailability: Sendable, Equatable {
    /// A press does something.
    case available
    /// A press would do nothing now.
    case unavailable(UnavailableReason)
}

/// Why a control cannot be pressed now (3.25.5's temporary states); the reason is the help text and the accessibility
/// help.
nonisolated package enum UnavailableReason: Sendable, Equatable {
    /// The answer is selected but the call has not connected, or a renegotiation is in flight.
    case notConnected
    /// The local camera is absent or cannot be used.
    case cameraUnavailable
    /// Either side holds the call.
    case held
    /// This side's hold or resume is waiting for the other side's answer.
    case holdChanging(HoldProgress)
    /// Another call of the account rings, connects or is under way: the ended window's Call Back would place nothing.
    case anotherCall
    /// The ended window already has a Call Back attempt in flight.
    case placingCallBack
    /// The share the control started is being added to the call (3.25.6).
    case startingShare
    /// The share the control stopped is being removed from the call (3.25.6).
    case stoppingShare
    /// The account is offline: a ringing call's Join answers nothing then (3.25.3).
    case offline

    /// The help text.
    package var help: String {
        switch self {
        case .notConnected: CallStrings.availableOnConnect
        case .cameraUnavailable: CallStrings.cameraUnavailable
        case .held: CallStrings.heldReason
        case .holdChanging(.holding): CallStrings.holding
        case .holdChanging(.resuming): CallStrings.resuming
        case .anotherCall: CallStrings.anotherCallReason
        case .placingCallBack: CallStrings.statusCalling
        case .startingShare: CallStrings.shareStarting
        case .stoppingShare: CallStrings.shareStopping
        case .offline: CallStrings.offlineReason
        }
    }
}

/// One control as the window shows it.
nonisolated package struct CallControlState: Sendable, Equatable {
    /// Which control.
    package let control: CallControl
    /// Whether it can be pressed.
    package let availability: ControlAvailability
    /// What it reads, for the controls that toggle a track or a share.
    package let reading: ToggleReading

    /// A control from its parts.
    package init(control: CallControl, availability: ControlAvailability, reading: ToggleReading) {
        self.control = control
        self.availability = availability
        self.reading = reading
    }

    /// The label of the control in its current state.
    package var label: String {
        if availability == .unavailable(.placingCallBack) {
            return CallStrings.statusCalling
        }
        return control.label(reading: reading)
    }

    /// Whether the control draws the `callControlOn` disc.
    package var isOn: Bool {
        reading == .on
    }

    /// Whether a press does something.
    package var isEnabled: Bool {
        availability == .available
    }

    /// The help text of a disabled control.
    package var help: String? {
        switch availability {
        case .available: nil
        case .unavailable(let reason): reason.help
        }
    }
}
