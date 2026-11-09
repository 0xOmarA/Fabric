import AVFoundation
import FabricCallMedia
import ScreenCaptureKit
import UserNotifications

/// Captures from real devices and posts real notifications.
@MainActor
enum Capture {
    /// The default camera.
    static func camera() -> Any? { AVCaptureDevice.default(for: .video) }
    /// A screen stream.
    static func stream(_ filter: SCContentFilter) -> AnyObject { SCStream(filter: filter, configuration: SCStreamConfiguration(), delegate: nil) }
    /// The access adapter, which asks for access.
    static func access() -> any CaptureAccessProvider { SystemCaptureAccess() }
    /// The system's picker.
    static func picker() { SCContentSharingPicker.shared.present() }
    /// The notification center.
    static func center() -> AnyObject { UNUserNotificationCenter.current() }
}
