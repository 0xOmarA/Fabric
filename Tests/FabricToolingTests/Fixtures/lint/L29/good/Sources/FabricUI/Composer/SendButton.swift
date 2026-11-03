import AppKit

/// A glass capsule whose symbol takes a role colour; the glass itself is never tinted.
final class SendButton {
    /// The glass.
    let glass = NSGlassEffectView()
    /// The symbol.
    let symbol = NSImageView()

    /// Colours the symbol, not the glass.
    func colour(_ ink: NSColor) {
        symbol.contentTintColor = ink
    }
}
