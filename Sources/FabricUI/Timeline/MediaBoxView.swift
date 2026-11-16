package import AppKit
package import FabricMedia

/// The box a media row reserves and, once decoded, the image in it (ES 1.5.5, 1.8.5).
///
/// The box comes from the event's declared size alone, so the row has its final height before any byte arrives; the
/// image is set as the layer's contents, already decoded at display size by the media repository, so showing it
/// costs no main-thread decode. Without an image the box shows a neutral placeholder.
package final class MediaBoxView: NSView {
    /// The reserved box.
    private var box: DisplayBox?
    /// What a click on the box does (Quick Look, C42 and 3.26.1); nil where the message has no Open, which leaves the
    /// click to the row.
    package var onOpen: (() -> Void)?
    /// The hand where a click opens the box, and the click on release.
    package let click = RowClickTarget()

    /// An empty box.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.contentsGravity = .resizeAspect
        setAccessibilityElement(false)
        click.acts = { [weak self] in self?.onOpen != nil && self?.box != nil }
        click.attach(to: self)
    }

    /// Tracks the pointer for its shape.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        click.install(on: self)
    }

    /// A press on a box that opens takes the click; on any other box it goes to the row, as before.
    package override func mouseDown(with event: NSEvent) {
        guard click.acts() else {
            super.mouseDown(with: event)
            return
        }
        click.press(event, in: self)
    }

    /// A release over the box after a press on it opens the picture or video in Quick Look: one click, as Slack's.
    package override func mouseUp(with event: NSEvent) {
        guard click.pressed else {
            super.mouseUp(with: event)
            return
        }
        click.release(event, in: self) { onOpen?() }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The background and image live on the layer.
    package override var wantsUpdateLayer: Bool {
        true
    }

    /// Whether an image is shown (tests read it).
    package var showsImage: Bool {
        layer?.contents != nil
    }

    /// Shows `image` in `box`, or the placeholder while there is none.
    package func show(box: DisplayBox?, image: CGImage?) {
        self.box = box
        layer?.contents = image
        needsDisplay = true
    }

    /// The skeleton fill behind a missing image and the 1 pt hairline edge (DESIGN C42).
    package override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = FabricColor.color(.skeleton).cgColor
            layer?.borderColor = FabricColor.color(.hairline).cgColor
        }
    }
}
