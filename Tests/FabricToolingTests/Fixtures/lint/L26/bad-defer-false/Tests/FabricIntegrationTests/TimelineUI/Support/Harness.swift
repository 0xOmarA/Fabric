import AppKit

/// A harness window built with its device at once.
@MainActor
struct Harness {
    /// The window.
    let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
}
