/// How a `WebRTCCallEngine` treats capture devices, permission prompts and the Mac's speakers (ES 1.6.6).
///
/// The app role's composition root builds the engine with `.app`, which plays and records through the Mac's default
/// audio devices and asks for camera and microphone access the first time a call needs it (a screen is chosen in the
/// system picker and never preflighted or requested). Every automated test and the test host build it with
/// `.automated`, and a bundle assembled for a test suite with `.suiteBundle`: both play and record through
/// `SilentAudioDevice`, which renders received audio to nothing and records a synthetic tone, and neither asks for
/// anything, so no test makes a sound, opens a device or raises a TCC prompt (ES E5), on a server without speakers as
/// on the Mac. `.automated` narrows a plan that names the microphone to receive-only audio; `.suiteBundle` keeps it,
/// because there the microphone is the silent device's tone, which the suite's peer hears. Synthetic video is kept
/// under every policy, because it touches no device. An engine whose configuration names the Mac's devices refuses
/// every call in a process that is not the shipping app (`SystemDeviceGate`).
///
/// ```swift
/// let engine = WebRTCCallEngine(configuration: .automated, time: time.timeSource)
/// ```
package struct CallMediaConfiguration: Sendable, Equatable {
    /// Whether the engine may ask the user for capture access.
    package let captureAccess: CaptureAccessPolicy
    /// The audio devices the engine plays and records through.
    package let audio: CallAudioDevices
    /// The `ProcessInfo` activity reason shown by `pmset -g assertions` while a call holds the system awake.
    package let powerActivityReason: String
    /// How quickly WebRTC calls a connection lost: its own timings everywhere but a test that cuts a route.
    package let iceTiming: IceTiming

    /// A configuration with this access policy, these audio devices, activity reason and ICE timing.
    package init(
        captureAccess: CaptureAccessPolicy, audio: CallAudioDevices, powerActivityReason: String = CallMediaConfiguration.callActivityReason,
        iceTiming: IceTiming = .webRTCDefaults
    ) {
        self.captureAccess = captureAccess
        self.audio = audio
        self.powerActivityReason = powerActivityReason
        self.iceTiming = iceTiming
    }

    /// The activity reason of a call, the same in the app and in tests so the power check finds it.
    package static let callActivityReason = "Fabric call"

    /// The app role: the Mac's speakers and microphone, and capture access requested when a call first needs it.
    package static let app = CallMediaConfiguration(captureAccess: .requestWhenNeeded, audio: .system)

    /// Tests and the test host: no prompt, no device, no sound; only synthetic video and receive-only audio.
    package static let automated = CallMediaConfiguration(captureAccess: .neverRequest, audio: .silent)

    /// A bundle assembled for a test suite: no prompt, no device, no sound; the microphone is the silent device's tone.
    package static let suiteBundle = CallMediaConfiguration(captureAccess: .syntheticMicrophone, audio: .silent)

    /// A suite bundle launched with the stand-in feed (`FABRIC_SUITE_FEED=stand-in`): as `suiteBundle`, and its camera and
    /// screen send drawn frames instead of no video, so a look can see a call with video and a shared screen on one Mac
    /// without a camera, a microphone, screen recording or a prompt.
    package static let standInFeed = CallMediaConfiguration(captureAccess: .standInFeed, audio: .silent)

    /// Whether the engine would open the Mac's own devices: its speakers and microphone, or a camera or screen it asks
    /// access for.
    var opensSystemDevices: Bool {
        switch (audio, captureAccess) {
        case (.system, _), (_, .requestWhenNeeded): true
        case (.silent, .neverRequest), (.silent, .syntheticMicrophone), (.silent, .standInFeed): false
        }
    }
}

/// How quickly WebRTC calls a connection lost and pings a working one.
package enum IceTiming: Sendable, Hashable {
    /// WebRTC's own timings: the app, and every test but one that cuts a route.
    case webRTCDefaults
    /// A connection counts as lost after 1 s (and three checks) without an answer, where WebRTC waits 5 s, and a working
    /// one is pinged every 250 ms, so a test that cuts the route between two stacks on the loopback interface sees the
    /// loss within its time.
    case prompt
}

/// Whether capture access may be requested from the user.
package enum CaptureAccessPolicy: Sendable, Hashable {
    /// Ask through `AVCaptureDevice.requestAccess` when the camera's or microphone's status is not determined; a
    /// denial fails the session with `CallMediaFailure.permissionDenied`, and the UI offers to answer listen-only
    /// or without video (V7).
    case requestWhenNeeded
    /// Never ask and never open a device: microphone becomes receive-only audio, camera and screen become no
    /// video. The automated tests' and the test host's policy (ES 1.6.6, E5).
    case neverRequest
    /// Never ask and never open a device, but keep the microphone: the engine's audio is `CallAudioDevices.silent`, whose
    /// recording is a synthetic tone, so a sending audio track reads no microphone. Camera and screen become no video. A
    /// suite bundle's policy, whose calls must be heard by the suite's peer.
    case syntheticMicrophone
    /// As `syntheticMicrophone`, and a camera becomes the frame counter's frames and a screen a drawn bright window
    /// (`SyntheticPattern.sharedScreen`): a suite bundle with the stand-in feed, which never opens a camera, a microphone
    /// or the screen and never asks.
    case standInFeed
}

/// The audio devices a `WebRTCCallEngine`'s factory plays and records through (ES 1.6.6).
package enum CallAudioDevices: Sendable, Hashable {
    /// WebRTC's default audio device module: the Mac's default output and input. The shipping app only.
    case system
    /// `SilentAudioDevice`: received audio is decoded, its level measured and the samples dropped; a sending track
    /// records a synthetic tone. Nothing reaches a speaker and no microphone is read.
    case silent
}
