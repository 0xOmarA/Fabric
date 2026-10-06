internal import AVFoundation
package import FabricVoIP
internal import ScreenCaptureKit

/// The system's capture facts: `AVCaptureDevice` for the camera and microphone, the screen-recording preflight
/// of Core Graphics for screens (ES 1.6.6).
///
/// Reading a status never prompts; only `requestAccess(for:)` does, and the authoriser calls it only under
/// `CaptureAccessPolicy.requestWhenNeeded`, so the automated policy never reaches this type's prompt.
package struct SystemCaptureAccess: CaptureAccessProvider {
    /// The system's facts.
    package init() {}

    /// A default microphone or camera exists; screens always do.
    package func presence(of kind: CaptureKind) -> DevicePresence {
        switch kind {
        case .microphone: AVCaptureDevice.default(for: .audio) == nil ? .absent : .present
        case .camera: AVCaptureDevice.default(for: .video) == nil ? .absent : .present
        case .screen: .present
        }
    }

    /// The AVFoundation status of the camera or microphone, or the screen-recording preflight.
    package func authorization(for kind: CaptureKind) -> CaptureAuthorization {
        switch kind {
        case .microphone: Self.authorization(AVCaptureDevice.authorizationStatus(for: .audio))
        case .camera: Self.authorization(AVCaptureDevice.authorizationStatus(for: .video))
        case .screen: CGPreflightScreenCaptureAccess() ? .authorized : .notDetermined
        }
    }

    /// Shows the system prompt (screen recording opens the system's own request, which may need a relaunch to
    /// take effect; until then the answer reads as denied).
    package func requestAccess(for kind: CaptureKind) async -> AccessAnswer {
        let granted: Bool =
            switch kind {
            case .microphone: await AVCaptureDevice.requestAccess(for: .audio)
            case .camera: await AVCaptureDevice.requestAccess(for: .video)
            case .screen: CGRequestScreenCaptureAccess()
            }
        return granted ? .granted : .denied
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
