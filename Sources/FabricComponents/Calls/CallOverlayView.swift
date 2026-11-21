package import AppKit

/// A layer of the stage that spans all of it and holds controls (the control row, the ended window's buttons): a click
/// reaches one of its controls, or else what lies under it, never the layer itself. As a plain view it took every click
/// on the stage outside its controls, the size button's and the title's included.
package final class CallOverlayView: NSView {
    /// The layer animation that replaces the call caption's current contents.
    package static let captionFadeKey = "call.caption.fade"

    /// Fades a caption in, out or over its previous text without changing the call stage.
    package func crossfadeCaption(duration: TimeInterval) {
        let transition = CATransition()
        transition.type = .fade
        transition.duration = duration
        transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(transition, forKey: Self.captionFadeKey)
    }

    /// The control under `point`, or nothing, so the click goes to what lies under the layer.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
