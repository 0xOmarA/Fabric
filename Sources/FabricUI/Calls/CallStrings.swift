internal import FabricCore
internal import FabricStrings

/// The texts of the call surfaces (ES 1.6.7), read through the generated `L10n` functions.
nonisolated enum CallStrings {
    /// The microphone button while the microphone sends.
    static var muteMicrophone: String { L10n.callMuteMicrophone() }
    /// The microphone button while the microphone is muted.
    static var unmuteMicrophone: String { L10n.callUnmuteMicrophone() }
    /// The camera button while the camera sends.
    static var turnCameraOff: String { L10n.callCameraOff() }
    /// The camera button while the camera is off.
    static var turnCameraOn: String { L10n.callCameraOn() }
    /// Why the local camera cannot be turned on.
    static var cameraUnavailable: String { L10n.callCameraUnavailable() }
    /// The screen share control while no share runs.
    static var shareScreen: String { L10n.callShareScreen() }
    /// The screen share control while a share runs.
    static var stopSharing: String { L10n.callStopSharing() }
    /// The tooltip and label of the control that ends the call.
    static var hangUp: String { L10n.callHangUp() }
    /// The word on the End capsule.
    static var end: String { L10n.callEnd() }
    /// "Leave", the word on Slack's red Leave.
    static var leave: String { L10n.callLeave() }
    /// "Show Small Window".
    static var showSmallWindow: String { L10n.callShowSmallWindow() }
    /// "Show Large Window".
    static var showLargeWindow: String { L10n.callShowLargeWindow() }
    /// "You", the own tile's name when it is not known.
    static var you: String { L10n.callYou() }
    /// "Choose Camera", the camera chevron's label.
    static var chooseCamera: String { L10n.callChooseCamera() }
    /// "Choose Microphone", the microphone chevron's label.
    static var chooseMicrophone: String { L10n.callChooseMicrophone() }
    /// The heading of the microphone menu.
    static var microphoneSection: String { L10n.callMicrophoneSection() }
    /// The microphone menu's entry: calls use the Mac's default microphone.
    static var defaultMicrophone: String { L10n.callDefaultMicrophone() }
    /// The heading for the call's audio output.
    static var speakerSection: String { L10n.callSpeakerSection() }
    /// Calls use the Mac's default speaker.
    static var defaultSpeaker: String { L10n.callDefaultSpeaker() }
    /// Where the Mac's audio defaults can be changed.
    static var audioSettings: String { L10n.callAudioSettings() }
    /// The next call will use the system camera while the saved camera is unplugged.
    static var savedCameraDisconnected: String { L10n.callSavedCameraDisconnected() }
    /// "Ava Chen is inviting you to a video call".
    static func ringInvitingVideo(_ person: UserText) -> String { L10n.ringInvitingVideo(person: person) }
    /// "Ava Chen is inviting you to a voice call".
    static func ringInvitingVoice(_ person: UserText) -> String { L10n.ringInvitingVoice(person: person) }
    /// "Ava Chen is inviting you to see their screen".
    static func ringInvitingScreen(_ person: UserText) -> String { L10n.ringInvitingScreen(person: person) }
    /// The more control.
    static var more: String { L10n.callDevices() }
    /// The stable display name for one of several cameras with the same system name.
    static func numberedCamera(_ name: String, number: Int) -> String { L10n.callNumberedCamera(name: UserText(name), number: number) }
    /// The ring mirror's Accept.
    static var accept: String { L10n.ringAccept() }
    /// The button that declines an incoming call.
    static var decline: String { L10n.callDecline() }
    /// The device menu entry that follows the system camera.
    static var defaultCamera: String { L10n.callDefaultCamera() }
    /// The heading of the camera entries in the device menu.
    static var cameraSection: String { L10n.callCameraSection() }
    /// The device menu entry shown when no camera is connected.
    static var noCameras: String { L10n.callNoCameras() }
    /// The title of a call window whose room has no name.
    static var windowTitle: String { L10n.callWindowTitle() }
    /// The status while local media and the offer are prepared.
    static var statusPreparing: String { L10n.callStatusPreparing() }
    /// The status of an outgoing call that has not been answered.
    static var statusCalling: String { L10n.callStatusCalling() }
    /// The status of an incoming call that has not been answered.
    static var statusIncoming: String { L10n.callStatusIncoming() }
    /// The status while the answer is prepared.
    static var statusAnswering: String { L10n.callStatusAnswering() }
    /// The status while the connection is being established.
    static var statusConnecting: String { L10n.callStatusConnecting() }
    /// The status of a call with media flowing.
    static var statusConnected: String { L10n.callStatusConnected() }
    /// The status of a connected call with noticeable loss.
    static var statusDegraded: String { L10n.callStatusDegraded() }
    /// The status of a connected call that barely carries media.
    static var statusPoor: String { L10n.callStatusPoor() }
    /// The status while the call restarts its connection.
    static var statusReconnecting: String { L10n.callStatusReconnecting() }
    /// The status after the user ended the call.
    static var endedLocalHangup: String { L10n.callEndedLocal() }
    /// The status after the user declined the call.
    static var endedDeclined: String { L10n.callEndedDeclined() }
    /// The status after the other side rejected the call.
    static var endedRejected: String { L10n.callEndedRejected() }
    /// The status of an outgoing call nobody answered.
    static var endedNoAnswer: String { L10n.callEndedNoAnswer() }
    /// The status of an incoming call that expired before it was answered.
    static var endedMissed: String { L10n.callEndedMissed() }
    /// The status of a call that another device of the account answered or declined.
    static var endedElsewhere: String { L10n.callEndedElsewhere() }
    /// The status of a call whose connection could not be made or kept.
    static var endedConnectionFailed: String { L10n.callEndedConnectionFailed() }
    /// The status after the other side ended the call.
    static var endedRemote: String { L10n.callEndedRemote() }
    /// The status of a call that ended because a microphone or camera failed.
    static var endedMediaFailed: String { L10n.callEndedMedia() }
    /// The status of a call that ended because its messages could not be sent.
    static var endedSignalling: String { L10n.callEndedSignalling() }
    /// The status of a call that ended because the server refused one of its messages.
    static var endedRefused: String { L10n.callEndedRefused() }
    /// The status after the other side's microphone or camera failed.
    static var endedRemoteMedia: String { L10n.callEndedRemoteMedia() }
    /// The status of a call that ended while the Mac was asleep.
    static var endedAsleep: String { L10n.callEndedAsleep() }
    /// The failure text of a Turn On Camera that did not work.
    static func cameraFailed(audioContinues: Bool) -> String {
        audioContinues ? L10n.callCameraFailedAudioContinues() : L10n.callCameraFailed()
    }
    /// The failure text of a Turn On Camera the system's camera privacy setting refused.
    static func cameraRefused(audioContinues: Bool) -> String {
        audioContinues ? L10n.callCameraRefusedAudioContinues() : L10n.callCameraRefused()
    }
    /// The more menu's hold item.
    static var holdCall: String { L10n.callHoldCall() }
    /// The more menu's keypad item.
    static var showKeypad: String { L10n.callShowKeypad() }
    /// The keypad's accessibility label.
    static var keypad: String { L10n.callKeypad() }
    /// The name of the keypad's * key.
    static var keypadStar: String { L10n.callKeypadStar() }
    /// The name of the keypad's # key.
    static var keypadPound: String { L10n.callKeypadPound() }
    /// The more menu's resume item.
    static var resumeCall: String { L10n.callResumeCall() }
    /// This side holds the call.
    static var onHold: String { L10n.callOnHold() }
    /// A hold chosen and not yet answered.
    static var holding: String { L10n.callHolding() }
    /// A resume chosen and not yet answered.
    static var resuming: String { L10n.callResuming() }
    /// The failure text of a hold that did not work.
    static var holdFailed: String { L10n.callHoldFailed() }
    /// The failure text of a resume that did not work.
    static var resumeFailed: String { L10n.callResumeFailed() }
    /// The capsule on the share preview.
    static var sharingScreen: String { L10n.callSharingScreen() }
    /// The self view showing the camera.
    static var yourCamera: String { L10n.callYourCamera() }
    /// The help text of a control disabled by hold.
    static var heldReason: String { L10n.callHeldReason() }
    /// The help text of a control disabled until the call connects.
    static var availableOnConnect: String { L10n.callAvailableOnConnect() }
    /// The help text of a ringing call's Join while the account is offline.
    static var offlineReason: String { L10n.callOfflineReason() }
    /// The help text of Call Back while another call of the account rings or is under way.
    static var anotherCallReason: String { L10n.callAnotherCallReason() }
    /// Help text of the screen share control while a share starts.
    static var shareStarting: String { L10n.callShareStarting() }
    /// Help text of the screen share control while a share stops.
    static var shareStopping: String { L10n.callShareStopping() }
    /// The failure text of a share that could not start.
    static var shareFailed: String { L10n.callShareFailed() }
    /// The failure text of a keypad tone the call could not take.
    static var toneNotSent: String { L10n.callToneNotSent() }
    /// The screen recording alert's title.
    static var screenAccessTitle: String { L10n.callScreenAccessTitle() }
    /// The screen recording alert's informative text.
    static var screenAccessDetail: String { L10n.callScreenAccessDetail() }
    /// The screen recording alert's default button.
    static var openSystemSettings: String { L10n.callOpenSystemSettings() }
    /// The screen recording alert's other button.
    static var screenAccessCancel: String { L10n.callScreenAccessCancel() }
    /// The name capsule's tooltip.
    static var showConversation: String { L10n.callShowConversation() }
    /// The tooltip of what brings the call window back.
    static var showCallWindow: String { L10n.callShowCallWindow() }
    /// The ended window's Close.
    static var close: String { L10n.callClose() }
    /// The ended window's Call Back.
    static var callBack: String { L10n.callCallBack() }
    /// The window's title.
    static func windowTitle(with person: UserText) -> String { L10n.callWindowTitleWith(person: person) }
    /// The other side holds the call.
    static func peerHeld(_ person: UserText) -> String { L10n.callPeerHeld(person: person) }
    /// The status of a call that ended because the other side's identity changed and the user has not confirmed it.
    static func endedIdentityChanged(_ person: UserText) -> String { L10n.callEndedIdentityChanged(person: person) }
    /// The other side shares its screen.
    static func peerSharing(_ person: UserText) -> String { L10n.callPeerSharing(person: person) }
    /// The remote picture while the other side's camera is off.
    static func peerCameraOff(_ person: UserText) -> String { L10n.callPeerCameraOff(person: person) }
    /// The remote picture while the other side shares its screen.
    static func peerScreen(_ person: UserText) -> String { L10n.callPeerScreen(person: person) }
    /// The remote picture while the other side's camera is on.
    static func peerCamera(_ person: UserText) -> String { L10n.callPeerCamera(person: person) }
    /// The ring mirror's kind line for a video call.
    static var ringVideoCall: String { L10n.ringVideoCall() }
    /// The ring mirror's kind line for a voice call.
    static var ringVoiceCall: String { L10n.ringVoiceCall() }
    /// The ring mirror's kind line for a call placed by sharing.
    static var ringScreenSharing: String { L10n.ringScreenSharing() }
    /// The ring mirror's announcement for a video call.
    static func ringVideoCallFrom(_ person: UserText) -> String { L10n.ringVideoCallFrom(person: person) }
    /// The ring mirror's announcement for a voice call.
    static func ringVoiceCallFrom(_ person: UserText) -> String { L10n.ringVoiceCallFrom(person: person) }
    /// The ring mirror's announcement for a call placed by sharing.
    static func ringScreenSharingFrom(_ person: UserText) -> String { L10n.ringScreenSharingFrom(person: person) }
    /// The in-call item while the call rings for the user.
    static var inCallJoin: String { L10n.inCallJoin() }
    /// The in-call item while the call rings for the peer.
    static var inCallCalling: String { L10n.inCallCalling() }
    /// The in-call item from the answer until the call connects.
    static var inCallConnecting: String { L10n.inCallConnecting() }
    /// The in-call item while either side holds the call.
    static var inCallOnHold: String { L10n.inCallOnHold() }
    /// The docked call bar's Show Call Window label, before the call's duration.
    static func inCallLabel(_ person: UserText) -> String { L10n.inCallLabel(person: person) }
}
