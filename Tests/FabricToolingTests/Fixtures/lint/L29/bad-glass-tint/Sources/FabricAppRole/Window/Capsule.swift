import AppKit

/// A capsule that tints its glass.
final class Capsule {
    /// The glass.
    let glass = NSGlassEffectView()

    /// Tints it.
    func tint() {
        glass.tintColor = nil
    }
}
