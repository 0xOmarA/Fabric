import ApplicationServices

/// Starts the owner's one-time request and the real capture from test code.
enum PromptTests {
    /// The Accessibility prompt.
    static func accessibility() { _ = AccessibilityTrustCheck.requestListing() }
    /// Accessibility asked to prompt directly.
    static func trust() { _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary) }
    /// Accessibility read without a prompt, which is allowed.
    static func trusted() { _ = AXIsProcessTrustedWithOptions([key: false] as CFDictionary) }
    /// The window server's own image.
    static func image() { _ = CGWindowListCreateImage(.null, .optionAll, 0, []) }
}
