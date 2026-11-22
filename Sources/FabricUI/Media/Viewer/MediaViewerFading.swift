package import AppKit
internal import FabricComponents

/// What fades a view of the media viewer (C71): the viewer coming in over the window's content and going, a page
/// crossfading, the original replacing the preview. The viewer decides when; this decides how.
@MainActor
package protocol MediaViewerFading: AnyObject {
    /// Fades what `view` draws next.
    func fade(_ view: NSView)

    /// Reveals only the view that is taking over, without taking a snapshot of the old content.
    func reveal(_ view: NSView)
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

    /// Reveals only the current surface from transparent to opaque over the quick ease-out.
    package func reveal(_ view: NSView) {
        let reveal = CABasicAnimation(keyPath: "opacity")
        reveal.fromValue = MediaViewerMetrics.invisibleOpacity
        reveal.toValue = MediaViewerMetrics.visibleOpacity
        reveal.duration = MotionToken.quick.seconds
        reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
        view.layer?.add(reveal, forKey: Self.key)
    }
}
