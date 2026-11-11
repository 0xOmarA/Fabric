package import Foundation

/// Whether this process may open the Mac's own call devices: the speakers and microphone of `CallAudioDevices.system`
/// and the camera, microphone and screen access `CaptureAccessPolicy.requestWhenNeeded` asks for (ES 1.6.6, E5).
///
/// Only the shipping app may: an application bundle that `scripts/bundle.sh` did not assemble for a test suite (its
/// `Info.plist` has no `FabricTestSuite`). A test runner, the test host and an unbundled `swift run Fabric` run from no
/// application bundle, and a suite bundle carries the key, so an engine configured for the Mac's devices there refuses
/// every call with `CallMediaFailure.outsideTheBundledApp` before it asks for access or creates a factory
/// (`WebRTCCallEngine.prepare`), and the test that built it fails at its first call instead of making a sound, reading
/// a microphone, showing a camera or capturing a screen. The other adapters over the Mac's devices stand behind it as
/// well: the capture access prompt (`SystemCaptureAccess.requestAccess`), the system's screen picker
/// (`SystemContentSharingPicker`), the verification sheet's camera (`SystemQRCodeCamera`), the alert sounds and the
/// media viewer's player. Each logs `refusal` when it refuses. The gate is the process's, read from `Bundle.main`; no
/// caller can hand an adapter another bundle.
///
/// ```swift
/// guard SystemDeviceGate.standing(of: .main) == .allowed else { throw .outsideTheBundledApp }
/// ```
package enum SystemDeviceGate: Sendable, Equatable {
    /// The shipping app: the Mac's devices may open.
    case allowed
    /// A test process or a suite bundle: they never open.
    case refused

    /// The `Info.plist` key of a bundle assembled for a test suite, the one `AppLaunchOptions.suiteKey` reads.
    package static let suiteKey = "FabricTestSuite"

    /// What every refusal logs, so an unbundled `swift run Fabric` reads as what it is and never as a device fault.
    package static let refusal = "devices are available only in the bundled app: this process is not the shipping Fabric.app"

    /// The standing of a process whose main bundle is `bundle`.
    package static func standing(of bundle: Bundle) -> SystemDeviceGate {
        guard bundle.bundleURL.pathExtension == "app", bundle.bundleIdentifier != nil,
            bundle.object(forInfoDictionaryKey: suiteKey) == nil
        else {
            return .refused
        }
        return .allowed
    }
}
