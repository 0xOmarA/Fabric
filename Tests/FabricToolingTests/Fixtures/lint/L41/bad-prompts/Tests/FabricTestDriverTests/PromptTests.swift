import ApplicationServices

/// Starts the owner's one-time requests and the real capture from test code.
enum PromptTests {
    /// The Screen Recording prompt.
    static func screen() { _ = ScreenRecordingCheck.requestListing() }
    /// The Accessibility prompt.
    static func accessibility() { _ = AccessibilityTrustCheck.requestListing() }
    /// Accessibility asked to prompt directly.
    static func trust() { _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary) }
    /// Accessibility read without a prompt, which is allowed.
    static func trusted() { _ = AXIsProcessTrustedWithOptions([key: false] as CFDictionary) }
    /// The real system's capture.
    static func capture() { _ = WindowCapture.capture(windowNumber: 7, path: "/x.png", deadline: deadline) }
    /// A capture over a stand-in, which is allowed.
    static func standIn() { _ = WindowCapture.capture(windowNumber: 7, path: "/x.png", deadline: deadline, system: system) }
    /// ScreenCaptureKit itself.
    static func kit() { _ = ScreenCaptureKitSystem() }
    /// The window server's own image.
    static func image() { _ = CGWindowListCreateImage(.null, .optionAll, 0, []) }
}
