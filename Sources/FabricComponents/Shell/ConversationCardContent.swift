package import AppKit

/// A clear conversation card whose header and body use top-down layout.
package final class ConversationCardContent: NSView {
    /// Places the header at the visual top.
    override package var isFlipped: Bool { true }
}
