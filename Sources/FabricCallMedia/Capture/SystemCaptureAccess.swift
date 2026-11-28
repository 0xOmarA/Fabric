internal import AVFoundation
internal import FabricCore
internal import os

/// The system's capture facts for the camera and the microphone, from `AVCaptureDevice` (ES 1.6.6).
///
/// Reading a status never prompts; only `requestAccess(for:)` does, and the authoriser calls it only under
/// `CaptureAccessPolicy.requestWhenNeeded`, so the automated policy never reaches this type's prompt. The prompt stands
/// behind the process's device gate (`SystemDeviceGate`, E5): outside the shipping app (a test process, a suite bundle,
/// an unbundled `swift run Fabric`) it answers `denied` without asking and logs the refusal, so no test can raise the
/// camera's or the microphone's permission prompt. Screens have no entry: screen-recording access is neither preflighted
/// nor requested (CR-W14-17 (1)).
package struct SystemCaptureAccess: CaptureAccessProvider {
    /// Whether this process may ask the user for access, read once from the process's main bundle.
    package let devices: SystemDeviceGate
    /// Shows the system's prompt for a media type and returns whether access was granted.
    private let prompt: @Sendable (AVMediaType) async -> Bool

    /// The system's facts, with AVFoundation's prompt in the shipping app.
    package init() {
        self.init { type in await AVCaptureDevice.requestAccess(for: type) }
    }

    /// Facts whose prompt goes to `prompt` once the gate allows it; a test hands a recording prompt to watch the gate.
    init(prompt: @escaping @Sendable (AVMediaType) async -> Bool) {
        devices = SystemDeviceGate.standing(of: .main)
        self.prompt = prompt
    }

    /// Whether a default microphone or camera exists.
    package func presence(of device: CaptureDevice) -> DevicePresence {
        AVCaptureDevice.default(for: Self.mediaType(device)) == nil ? .absent : .present
    }

    /// The AVFoundation status of the camera or microphone.
    package func authorization(for device: CaptureDevice) -> CaptureAuthorization {
        Self.authorization(AVCaptureDevice.authorizationStatus(for: Self.mediaType(device)))
    }

    /// Shows the system prompt in the shipping app; anywhere else answers `denied` without asking.
    package func requestAccess(for device: CaptureDevice) async -> AccessAnswer {
        guard devices == .allowed else {
            Log.voip.fault("a capture access prompt was refused: \(SystemDeviceGate.refusal, privacy: .public)")
            return .denied
        }
        return await prompt(Self.mediaType(device)) ? .granted : .denied
    }

    /// The AVFoundation media type of a device.
    private static func mediaType(_ device: CaptureDevice) -> AVMediaType {
        switch device {
        case .microphone: .audio
        case .camera: .video
        }
    }

    /// Folds AVFoundation's four statuses into three: a restriction by policy reads as a denial.
    private static func authorization(_ status: AVAuthorizationStatus) -> CaptureAuthorization {
        switch status {
        case .authorized: .authorized
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }
}

/// Capture facts that name no device and ask nothing: no camera or microphone is present, none is authorised, and a
/// request is denied without a prompt. A test engine's and a suite bundle's access, whose policies never ask anyway; the
/// stand-in a composition gets when it gives no facts of its own, so no default reads the Mac.
package struct NoCaptureAccess: CaptureAccessProvider {
    /// Facts of a Mac without capture devices.
    package init() {}

    /// No device of any kind.
    package func presence(of device: CaptureDevice) -> DevicePresence {
        .absent
    }

    /// Never authorised.
    package func authorization(for device: CaptureDevice) -> CaptureAuthorization {
        .denied
    }

    /// Denied without asking.
    package func requestAccess(for device: CaptureDevice) async -> AccessAnswer {
        .denied
    }
}

/// The stand-in feed's devices (`CaptureAccessPolicy.standInFeed`): a camera and a microphone present and allowed, so the
/// windows offer a call's camera and sharing; the engine draws their frames and the silent device's tone, and nothing
/// is ever asked of the system.
package struct StandInCaptureAccess: CaptureAccessProvider {
    /// The stand-in's facts.
    package init() {}

    /// Every device is there.
    package func presence(of device: CaptureDevice) -> DevicePresence {
        .present
    }

    /// Every device is allowed.
    package func authorization(for device: CaptureDevice) -> CaptureAuthorization {
        .authorized
    }

    /// Allowed without asking.
    package func requestAccess(for device: CaptureDevice) async -> AccessAnswer {
        .granted
    }
}
