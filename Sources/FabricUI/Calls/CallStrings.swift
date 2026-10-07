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
    /// The screen share button.
    static var shareScreen: String { L10n.callShareScreen() }
    /// The button that ends the call.
    static var hangUp: String { L10n.callHangUp() }
    /// The button that opens the device menu.
    static var devices: String { L10n.callDevices() }
    /// The button that answers an incoming call.
    static var answer: String { L10n.callAnswer() }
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
}
