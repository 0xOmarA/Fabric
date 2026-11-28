package import FabricVoIP

/// Decides what a capture plan may use before any device is opened (ES 1.6.6, `CaptureAuthorizer`).
///
/// Under `CaptureAccessPolicy.neverRequest` the plan is narrowed without asking the system anything: the
/// microphone becomes receive-only audio, a camera or a screen becomes no video, synthetic video stays. Under
/// `.syntheticMicrophone` it is narrowed the same way except that the microphone stays, without asking either: the
/// engine's silent audio device records a tone instead of reading a microphone (`CallAudioDevices.silent`). Under
/// `.requestWhenNeeded` the microphone or camera the plan names must exist (`noDevice`) and be authorised; a status
/// that is not determined is requested once, and a denial throws `permissionDenied` for that device, so a
/// microphone denial never reads as a camera or network problem (V8). The UI then offers to continue listen-only
/// or without video, which is a new plan, never a silent downgrade here (V7). A screen is neither preflighted nor
/// requested (CR-W14-17 (1)): the user chose it in the system's `SCContentSharingPicker`, and ScreenCaptureKit
/// reports a refusal when capture starts (`ScreenCaptureRefusal`).
///
/// ```swift
/// let plan = try await CaptureAuthorizer(policy: .requestWhenNeeded, access: SystemCaptureAccess()).resolve(request.capture)
/// ```
package struct CaptureAuthorizer: Sendable {
    /// Whether the user may be asked.
    package let policy: CaptureAccessPolicy
    /// The system's statuses, prompts and devices.
    package let access: any CaptureAccessProvider

    /// An authoriser applying `policy` over `access`.
    package init(policy: CaptureAccessPolicy, access: any CaptureAccessProvider) {
        self.policy = policy
        self.access = access
    }

    /// The plan the engine may capture with: `plan` itself, or its narrowing under `neverRequest` or
    /// `syntheticMicrophone`.
    package func resolve(_ plan: CapturePlan) async throws(CallMediaFailure) -> CapturePlan {
        switch policy {
        case .neverRequest:
            return CapturePlan(audio: .receiveOnly, video: Self.deviceFree(plan.video))
        case .syntheticMicrophone:
            return CapturePlan(audio: plan.audio, video: Self.deviceFree(plan.video))
        case .standInFeed:
            return CapturePlan(audio: plan.audio, video: Self.standIn(plan.video))
        case .requestWhenNeeded:
            switch plan.audio {
            case .microphone: try await authorize(.microphone)
            case .receiveOnly: break
            }
            switch plan.video {
            case .camera: try await authorize(.camera)
            case .screen, .synthetic, .none: break
            }
            return plan
        }
    }

    /// The stand-in feed's video: a camera becomes the frame counter's frames, a screen the drawn bright window.
    private static func standIn(_ video: VideoCapture) -> VideoCapture {
        switch video {
        case .camera: .synthetic(.frameCounter)
        case .screen: .synthetic(.sharedScreen)
        case .synthetic(let pattern): .synthetic(pattern)
        case .none: .none
        }
    }

    /// The video source that touches no device: synthetic frames stay, everything else becomes none.
    private static func deviceFree(_ video: VideoCapture) -> VideoCapture {
        switch video {
        case .synthetic(let pattern): .synthetic(pattern)
        case .camera, .screen, .none: .none
        }
    }

    /// Checks that `device` exists and is authorised, requesting access once when the user has not decided.
    private func authorize(_ device: CaptureDevice) async throws(CallMediaFailure) {
        guard access.presence(of: device) == .present else {
            throw .noDevice(device.kind)
        }
        switch access.authorization(for: device) {
        case .authorized:
            return
        case .denied:
            throw .permissionDenied(device.kind)
        case .notDetermined:
            switch await access.requestAccess(for: device) {
            case .granted: return
            case .denied: throw .permissionDenied(device.kind)
            }
        }
    }
}

/// A capture device whose access the system grants: the microphone or the camera. Screens are not among them,
/// so no screen-recording preflight or request can be written (CR-W14-17 (1)).
package enum CaptureDevice: Sendable, Hashable {
    /// The microphone.
    case microphone
    /// The camera.
    case camera

    /// The capture source a failure about this device names.
    package var kind: CaptureKind {
        switch self {
        case .microphone: .microphone
        case .camera: .camera
        }
    }
}

/// The system facts the authoriser reads: device presence, authorisation status and the access prompt.
///
/// `SystemCaptureAccess` reads AVFoundation; unit tests substitute a table so every branch of the policy runs
/// without a device or a prompt.
package protocol CaptureAccessProvider: Sendable {
    /// Whether a device of `device`'s kind exists now.
    func presence(of device: CaptureDevice) -> DevicePresence
    /// The current authorisation status of `device`; reading it never prompts.
    func authorization(for device: CaptureDevice) -> CaptureAuthorization
    /// Asks the user for access to `device` and returns the answer.
    func requestAccess(for device: CaptureDevice) async -> AccessAnswer
}

/// Whether a capture device exists.
package enum DevicePresence: Sendable, Hashable {
    /// At least one device of the kind is connected.
    case present
    /// No device of the kind is connected.
    case absent
}

/// The system's authorisation status for one kind of capture.
package enum CaptureAuthorization: Sendable, Hashable {
    /// Access was granted.
    case authorized
    /// Access was denied, or a policy restricts it.
    case denied
    /// The user has not been asked yet.
    case notDetermined
}

/// The user's answer to an access prompt.
package enum AccessAnswer: Sendable, Hashable {
    /// Access granted.
    case granted
    /// Access refused.
    case denied
}
