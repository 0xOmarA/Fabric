import FabricUI

/// Reaches the Mac's capture parts, picker, camera and System Settings from test code.
enum CapturePartsTests {
    /// The shipping app's capture parts.
    static func parts() -> CaptureParts { CaptureParts.system() }
    /// The same, as an argument.
    static func composed() { _ = compose(capture: .system()) }
    /// The verification camera.
    static func camera() { _ = SystemQRCodeCameras(access: access) }
    /// The system's picker itself.
    static func picker() { _ = SharedContentSharingPicker() }
    /// The capture prompt with a trailing closure.
    static func prompt() { _ = SystemCaptureAccess { _ in true } }
    /// System Settings.
    static func settings() { _ = WorkspaceSettingsOpener() }
}
