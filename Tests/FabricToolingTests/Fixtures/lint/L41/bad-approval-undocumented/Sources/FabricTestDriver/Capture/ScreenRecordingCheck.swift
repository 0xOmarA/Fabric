import CoreGraphics

/// The GUI test driver asks for the grant.
enum ScreenRecordingCheck {
    /// Asks macOS.
    static func requestListing() -> Bool { CGRequestScreenCaptureAccess() }
}
