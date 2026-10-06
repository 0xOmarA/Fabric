internal import FabricStrings

/// The base texts of the call surfaces (ES 1.6.7), rendered through `L10nFormatter` like every other string.
///
/// The keys these texts belong to (`callMuteMicrophone` and the rest, listed in the package requests of
/// W11.5) are not in `Localization/en.strings` yet, so until they are added the base English template is
/// built here from the same grammar; each entry names its future key. Texts with no argument render through
/// the formatter with an empty argument list, so moving an entry to a generated `L10n` function changes one
/// line.
nonisolated enum CallStrings {
    /// Key `callMuteMicrophone`: the microphone button while the microphone sends.
    static var muteMicrophone: String { text("Mute microphone") }
    /// Key `callUnmuteMicrophone`: the microphone button while the microphone is muted.
    static var unmuteMicrophone: String { text("Unmute microphone") }
    /// Key `callCameraOff`: the camera button while the camera sends.
    static var turnCameraOff: String { text("Turn camera off") }
    /// Key `callCameraOn`: the camera button while the camera is off.
    static var turnCameraOn: String { text("Turn camera on") }
    /// Key `callShareScreen`: the screen share button.
    static var shareScreen: String { text("Share screen") }
    /// Key `callHangUp`: the button that ends the call.
    static var hangUp: String { text("Hang up") }
    /// Key `callDevices`: the button that opens the device menu.
    static var devices: String { text("Call devices") }
    /// Key `callAnswer`: the button that answers an incoming call.
    static var answer: String { text("Answer") }
    /// Key `callDecline`: the button that declines an incoming call.
    static var decline: String { text("Decline") }
    /// Key `callDefaultCamera`: the device menu entry that follows the system camera.
    static var defaultCamera: String { text("System default camera") }
    /// Key `callCameraSection`: the heading of the camera entries in the device menu.
    static var cameraSection: String { text("Camera") }
    /// Key `callNoCameras`: the device menu entry shown when no camera is connected.
    static var noCameras: String { text("No cameras found") }
    /// Key `callWindowTitle`: the title of a call window whose room has no name.
    static var windowTitle: String { text("Call") }
    /// Key `callStatusPreparing`: the status while local media and the offer are prepared.
    static var statusPreparing: String { text("Starting the call") }
    /// Key `callStatusCalling`: the status of an outgoing call that has not been answered.
    static var statusCalling: String { text("Calling") }
    /// Key `callStatusIncoming`: the status of an incoming call that has not been answered.
    static var statusIncoming: String { text("Incoming call") }
    /// Key `callStatusAnswering`: the status while the answer is prepared.
    static var statusAnswering: String { text("Answering") }
    /// Key `callStatusConnecting`: the status while the connection is being established.
    static var statusConnecting: String { text("Connecting") }
    /// Key `callStatusConnected`: the status of a call with media flowing.
    static var statusConnected: String { text("Connected") }
    /// Key `callStatusDegraded`: the status of a connected call with noticeable loss.
    static var statusDegraded: String { text("Connected, poor connection") }
    /// Key `callStatusPoor`: the status of a connected call that barely carries media.
    static var statusPoor: String { text("Connected, media is barely flowing") }
    /// Key `callStatusReconnecting`: the status while the call restarts its connection.
    static var statusReconnecting: String { text("Reconnecting") }
    /// Key `callEndedLocal`: the status after the user ended the call.
    static var endedLocalHangup: String { text("Call ended") }
    /// Key `callEndedDeclined`: the status after the user declined the call.
    static var endedDeclined: String { text("Call declined") }
    /// Key `callEndedRejected`: the status after the other side rejected the call.
    static var endedRejected: String { text("The call was declined") }
    /// Key `callEndedNoAnswer`: the status of an outgoing call nobody answered.
    static var endedNoAnswer: String { text("No answer") }
    /// Key `callEndedMissed`: the status of an incoming call that expired before it was answered.
    static var endedMissed: String { text("Missed call") }
    /// Key `callEndedElsewhere`: the status of a call that another device of the account answered or declined.
    static var endedElsewhere: String { text("Answered on another device") }
    /// Key `callEndedConnectionFailed`: the status of a call whose connection could not be made or kept.
    static var endedConnectionFailed: String { text("The connection failed") }
    /// Key `callEndedRemote`: the status after the other side ended the call.
    static var endedRemote: String { text("The other person ended the call") }
    /// Key `callEndedMedia`: the status of a call that ended because a microphone or camera failed.
    static var endedMediaFailed: String { text("The microphone or camera stopped working") }
    /// Key `callEndedSignalling`: the status of a call that ended because its messages could not be sent.
    static var endedSignalling: String { text("Fabric could not reach the server") }
    /// Key `callWaitingTitle`: the heading of the call waiting row of the call window.
    static var waitingTitle: String { text("Another call") }

    /// The base text `literal` through the formatter, which copies a template without placeholders as is.
    private static func text(_ literal: String) -> String {
        L10nFormatter.format(L10nTemplate(segments: [.literal(literal)]), arguments: [])
    }
}
