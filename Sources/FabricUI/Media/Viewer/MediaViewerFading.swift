package import AppKit

/// What fades a view of the media viewer (C71): the viewer coming in over the window's content and going, a page
/// crossfading, the original replacing the preview. The viewer decides when; this decides how.
@MainActor
package protocol MediaViewerFading: AnyObject {
    /// Fades what `view` draws next.
    func fade(_ view: NSView)
}

/// The viewer's fade: a `quick` crossfade of the view's layer, eased out, with no zoom; nothing on a view without a
/// layer.
package final class LayerFading: MediaViewerFading {
    /// The key of the fade on a layer.
    package static let key = "fabric.media-viewer.fade"

    /// A fader.
    package init() {}

    /// Adds a `quick` fade transition to `view`'s layer.
    package func fade(_ view: NSView) {
        let fade = CATransition()
        fade.type = .fade
        fade.duration = MotionToken.quick.seconds
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        view.layer?.add(fade, forKey: Self.key)
    }
}
