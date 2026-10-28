internal import AVFoundation

/// The system's capture facts for the camera and the microphone, from `AVCaptureDevice` (ES 1.6.6).
///
/// Reading a status never prompts; only `requestAccess(for:)` does, and the authoriser calls it only under
/// `CaptureAccessPolicy.requestWhenNeeded`, so the automated policy never reaches this type's prompt. Screens have
/// no entry: screen-recording access is neither preflighted nor requested (CR-W14-17 (1)).
package struct SystemCaptureAccess: CaptureAccessProvider {
    /// The system's facts.
    package init() {}

    /// Whether a default microphone or camera exists.
    package func presence(of device: CaptureDevice) -> DevicePresence {
        AVCaptureDevice.default(for: Self.mediaType(device)) == nil ? .absent : .present
    }

    /// The AVFoundation status of the camera or microphone.
    package func authorization(for device: CaptureDevice) -> CaptureAuthorization {
        Self.authorization(AVCaptureDevice.authorizationStatus(for: Self.mediaType(device)))
    }

    /// Shows the system prompt.
    package func requestAccess(for device: CaptureDevice) async -> AccessAnswer {
        await AVCaptureDevice.requestAccess(for: Self.mediaType(device)) ? .granted : .denied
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
