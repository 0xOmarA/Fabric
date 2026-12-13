package import AppKit

/// The media viewer's picture (DESIGN.md C71): the image at its fitted size or zoomed, centred in its area, panned by a
/// drag, by scrolling and by the arrow keys while it overfills the area.
///
/// Zoom is the scroll view's magnification, kept to `MediaViewerZoom`'s limits: its minimum and maximum magnification
/// are the model's, so a pinch stops at either, and every scale the view takes is read back into the model. The
/// document is the picture at its actual size in points (one image pixel per point), so magnification 1 is Actual Size.
@MainActor
package final class MediaViewerPictureView: NSScrollView {
    /// The picture, at actual size.
    package let imageView = MediaViewerImageView()
    /// The zoom; nil until a picture's size is known.
    package private(set) var zoom: MediaViewerZoom?
    /// Hears every change of scale (the controls' enabled states and VoiceOver's value follow it).
    package var onZoom: (MediaViewerZoom) -> Void = { _ in }
    /// Duration of a keyboard or double-click zoom. Zero changes the geometry immediately.
    package var zoomDuration: TimeInterval = 0
    /// Hears a press on the area around the picture, which is the backdrop's.
    var onBackgroundPress: (NSEvent) -> Void = { _ in }
    /// Hears release from the blank portion of the picture viewport.
    var onBackgroundRelease: (NSEvent) -> Void = { _ in }

    /// An empty picture area.
    package init() {
        super.init(frame: .zero)
        let clip = MediaViewerClipView()
        contentView = clip
        clip.onPress = { [weak self] in self?.onBackgroundPress($0) }
        clip.onRelease = { [weak self] in self?.onBackgroundRelease($0) }
        drawsBackground = false
        hasVerticalScroller = false
        hasHorizontalScroller = false
        scrollerStyle = .overlay
        allowsMagnification = true
        borderType = .noBorder
        documentView = imageView
        imageView.onDoubleClick = { [weak self] point in self?.toggle(about: point) }
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `image` as a picture of `size` points at actual size; `size` is the original's declared size while a smaller
    /// preview stands in for it, so the picture keeps its place when the original arrives. A new picture opens fitted;
    /// the same picture keeps its scale.
    package func show(_ image: NSImage?, size: CGSize, keepingScale: Bool) {
        imageView.image = image
        imageView.frame = CGRect(origin: .zero, size: size)
        let area = bounds.size
        let picture = size
        if keepingScale, let zoom, zoom.picture == picture {
            apply(zoom.resized(to: area))
        } else {
            apply(MediaViewerZoom(picture: picture, area: area))
        }
    }

    /// Fits the zoom to a new area when the view's size changes.
    override package func setFrameSize(_ newSize: NSSize) {
        guard newSize != frame.size else {
            super.setFrameSize(newSize)
            return
        }
        let previous = contentView.bounds
        super.setFrameSize(newSize)
        guard let zoom else { return }
        apply(zoom.resized(to: newSize))
        if !zoom.isFitted {
            let size = contentView.bounds.size
            let origin = CGPoint(x: previous.midX - size.width / 2, y: previous.midY - size.height / 2)
            contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: origin, size: size)).origin)
            reflectScrolledClipView(contentView)
        }
    }

    /// ⌘+.
    package func zoomIn() {
        change { $0.zoomIn() }
    }

    /// ⌘−.
    package func zoomOut() {
        change { $0.zoomOut() }
    }

    /// The zoom slider's `scale`, about the area's centre.
    package func setScale(_ scale: CGFloat) {
        change { $0.set(scale) }
    }

    /// ⌘0.
    package func actualSize() {
        change { $0.actualSize() }
    }

    /// ⌘9.
    package func zoomToFit() {
        change { $0.fit() }
    }

    /// A double click at `point` of the picture: fitted and actual size (or 200 percent), about that point.
    package func toggle(about point: NSPoint) {
        guard var zoom else {
            return
        }
        zoom.toggle()
        apply(zoom, about: contentView.convert(point, from: imageView))
    }

    /// Pans by `delta` points of the area, while the picture overfills it (an arrow key moves 40 pt).
    package func pan(by delta: CGVector) {
        let clip = contentView
        var origin = clip.bounds.origin
        origin.x += delta.dx / magnification
        origin.y += delta.dy / magnification
        clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: origin, size: clip.bounds.size)).origin)
        reflectScrolledClipView(clip)
    }

    /// Applies a change to the zoom about the area's centre.
    private func change(_ edit: (inout MediaViewerZoom) -> Void) {
        guard var zoom else {
            return
        }
        edit(&zoom)
        let centre = CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        apply(zoom, about: centre)
    }

    /// Takes `zoom` as the view's: its limits as the scroll view's, its scale as the magnification, centred on `point` of
    /// the picture when given.
    private func apply(_ zoom: MediaViewerZoom, about point: NSPoint? = nil) {
        self.zoom = zoom
        minMagnification = CGFloat(zoom.minimum)
        maxMagnification = CGFloat(MediaViewerZoom.maximum)
        if let point, zoomDuration > 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = zoomDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().setMagnification(zoom.scale, centeredAt: point)
            }
        } else if let point {
            setMagnification(zoom.scale, centeredAt: point)
        } else {
            magnification = zoom.scale
        }
        imageView.overfills = zoom.overfills
        onZoom(zoom)
    }

    /// A pinch: the scroll view magnifies within the model's limits, and when the gesture ends the model takes the
    /// scale it left.
    override package func magnify(with event: NSEvent) {
        super.magnify(with: event)
        guard event.phase == .ended || event.phase == .cancelled, var zoom else {
            return
        }
        zoom.set(magnification)
        apply(zoom)
    }
}

/// The picture at actual size: double clicks zoom, drags pan while it overfills the area (the open hand, the closed hand
/// while dragging); a single click does nothing. It never takes the first click into an inactive window.
@MainActor
package final class MediaViewerImageView: NSImageView {
    /// The zoom and paging actions VoiceOver can perform on the picture.
    var viewerActions: [NSAccessibilityCustomAction]?

    /// AppKit presents the image cell to external accessibility clients.
    override package class var cellClass: AnyClass? {
        get { MediaViewerImageCell.self }
        set {}
    }

    /// The picture's actions for in-process accessibility clients.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        viewerActions
    }

    /// Hears a double click, at its point in the picture.
    var onDoubleClick: (NSPoint) -> Void = { _ in }
    /// Whether the picture is larger than its area, so it pans.
    var overfills = false
    /// Resolves the appropriate cursor after the drag crosses another view.
    var panReleaseCursor: (CGPoint) -> NSCursor = { _ in .arrow }
    /// Where the last drag event was, in window coordinates.
    private var dragLast: NSPoint?

    /// A picture view that scales its image to its frame and animates an animated image.
    init() {
        super.init(frame: .zero)
        (cell as? MediaViewerImageCell)?.picture = self
        imageScaling = .scaleAxesIndependently
        animates = true
        isEditable = false
        imageFrameStyle = .none
        unregisterDraggedTypes()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The hand while the picture pans.
    override package func resetCursorRects() {
        if overfills {
            addCursorRect(visibleRect, cursor: .openHand)
        }
    }

    /// A double click zooms; a press starts a pan.
    override package func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick(convert(event.locationInWindow, from: nil))
            return
        }
        dragLast = overfills ? event.locationInWindow : nil
        if overfills {
            NSCursor.closedHand.set()
        }
    }

    /// Pans with the pointer while the picture overfills.
    override package func mouseDragged(with event: NSEvent) {
        guard let last = dragLast, let scroll = enclosingScrollView as? MediaViewerPictureView else {
            return
        }
        let now = event.locationInWindow
        dragLast = now
        // Window points already measure the distance the picture should move.
        // pan(by:) converts that distance to document coordinates exactly once.
        scroll.pan(by: CGVector(dx: last.x - now.x, dy: now.y - last.y))
    }

    /// The pan ends.
    override package func mouseUp(with event: NSEvent) {
        if dragLast != nil {
            panReleaseCursor(event.locationInWindow).set()
        }
        dragLast = nil
    }
}

/// The image cell external accessibility clients query for the picture's actions.
private final class MediaViewerImageCell: NSImageCell {
    /// The picture whose actions the cell exposes.
    weak var picture: MediaViewerImageView?

    /// The zoom and paging actions currently available.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        picture?.accessibilityCustomActions()
    }
}

/// The clip view that keeps a picture smaller than its area in the area's centre.
@MainActor
final class MediaViewerClipView: NSClipView {
    /// Forwards the start of a backdrop click.
    var onPress: (NSEvent) -> Void = { _ in }
    /// Forwards the end of a backdrop click.
    var onRelease: (NSEvent) -> Void = { _ in }

    /// Blank clip space is part of the viewer backdrop.
    override func mouseDown(with event: NSEvent) { onPress(event) }

    /// The viewer checks where this click ended before dismissing.
    override func mouseUp(with event: NSEvent) { onRelease(event) }

    /// The bounds the scroll view may show, centred on the picture along each side it does not fill.
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else {
            return rect
        }
        if rect.width > document.frame.width {
            rect.origin.x = (document.frame.width - rect.width) / 2
        }
        if rect.height > document.frame.height {
            rect.origin.y = (document.frame.height - rect.height) / 2
        }
        return rect
    }

    /// The picture is never flipped against its clip.
    override var isFlipped: Bool {
        true
    }
}
