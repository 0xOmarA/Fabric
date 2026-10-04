internal import AppKit

/// The one window of the UI role stand-in, so `FabricTestDriver` and anyone debugging can see which process
/// came to the front.
@MainActor
enum ProbeWindow {
    /// A titled window naming the role and its pid.
    static func make(pid: Int32) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 120), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.title = "Fabric platform probe"
        let label = NSTextField(labelWithString: "UI role, pid \(pid)")
        label.frame = NSRect(x: 20, y: 50, width: 380, height: 24)
        window.contentView?.addSubview(label)
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }
}
