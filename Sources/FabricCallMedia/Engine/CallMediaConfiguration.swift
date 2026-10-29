/// How a `WebRTCCallEngine` treats capture devices and permission prompts (ES 1.6.6).
///
/// The app role's composition root builds the engine with `.app`, which asks for camera and microphone access
/// the first time a call needs it (a screen is chosen in the system picker and never preflighted or requested). Every automated test and the test host build it with
/// `.automated`, whose policy never asks: a plan that names the microphone, a camera or a screen is narrowed to
/// receive-only audio and no video before any device is touched, so no automated run can raise a TCC prompt
/// (ES E5). Synthetic video is kept under both policies, because it touches no device.
///
/// ```swift
/// let engine = WebRTCCallEngine(configuration: .automated, time: time.timeSource)
/// ```
package struct CallMediaConfiguration: Sendable, Equatable {
    /// Whether the engine may ask the user for capture access.
    package let captureAccess: CaptureAccessPolicy
    /// The `ProcessInfo` activity reason shown by `pmset -g assertions` while a call holds the system awake.
    package let powerActivityReason: String

    /// A configuration with this access policy and activity reason.
    package init(captureAccess: CaptureAccessPolicy, powerActivityReason: String = CallMediaConfiguration.callActivityReason) {
        self.captureAccess = captureAccess
        self.powerActivityReason = powerActivityReason
    }

    /// The activity reason of a call, the same in the app and in tests so the power check finds it.
    package static let callActivityReason = "Fabric call"

    /// The app role: capture access is requested when a call first needs it.
    package static let app = CallMediaConfiguration(captureAccess: .requestWhenNeeded)

    /// Tests and the test host: no prompt, no device; only synthetic video and receive-only audio.
    package static let automated = CallMediaConfiguration(captureAccess: .neverRequest)
}

/// Whether capture access may be requested from the user.
package enum CaptureAccessPolicy: Sendable, Hashable {
    /// Ask through `AVCaptureDevice.requestAccess` when the camera's or microphone's status is not determined; a
    /// denial fails the session with `CallMediaFailure.permissionDenied`, and the UI offers to answer listen-only
    /// or without video (V7).
    case requestWhenNeeded
    /// Never ask and never open a device: microphone becomes receive-only audio, camera and screen become no
    /// video. The test host's policy (ES 1.6.6, E5).
    case neverRequest
}
