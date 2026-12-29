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
    /// Keep the scroll view's document axis-aligned even for a sideways image.
    private let canvas = NSView()
    /// Temporary presentation of the decoded picture during a rotation.
    private let turnLayer = CALayer()
    /// Share the decoded frame with the viewer. No redraw or new decode on R.
    package private(set) var pixels: CGImage?
    /// Shared animation key so a new turn can replace an unfinished one.
    private static let turnKey = "viewer.turn"
    /// Current orientation in right-angle steps relative to the decoded picture.
    package private(set) var quarterTurns = 0
    /// The zoom; nil until a picture's size is known.
    package private(set) var zoom: MediaViewerZoom?
    /// The part of a picture being inspected when paging to a neighbour.
    package struct Position {
        fileprivate let zoom: MediaViewerZoom
        fileprivate let turns: Int
        fileprivate let centre: CGPoint
    }

    package var positionInPicture: Position? {
        guard let zoom, imageView.image != nil else { return nil }
        return Position(zoom: zoom, turns: quarterTurns, centre: CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
    }

    /// Restore the same document point, clamped to the current window.
    package func restore(_ position: Position) {
        let size = imageView.bounds.size
        let turned = position.turns.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width)
        guard position.zoom.picture == turned else { return }
        quarterTurns = position.turns
        placePicture(size)
        apply(position.zoom.resized(to: bounds.size))
        centreViewport(on: position.centre)
    }
    /// Hears every change of scale (the controls' enabled states and VoiceOver's value follow it).
    package var onZoom: (MediaViewerZoom) -> Void = { _ in }
    /// Duration of a keyboard or double-click zoom. Zero changes the geometry immediately.
    package var zoomDuration: TimeInterval = 0
    private weak var hostWindow: NSWindow?

    override package func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        hostWindow = newWindow
    }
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
        wantsLayer = true
        layer?.masksToBounds = true
        canvas.wantsLayer = true
        canvas.addSubview(imageView)
        documentView = canvas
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
    package func show(_ image: NSImage?, size: CGSize, keepingScale: Bool, pixels: CGImage? = nil) {
        imageView.image = image
        self.pixels = pixels
        if !keepingScale {
            endTurn()
            quarterTurns = 0
        }
        placePicture(size)
        let area = bounds.size
        let picture = canvas.frame.size
        if keepingScale, let zoom, zoom.picture == picture {
            apply(zoom.resized(to: area))
        } else {
            apply(MediaViewerZoom(picture: picture, area: area))
        }
    }

    /// Preserve the real image and its animation. Only the image view turns.
    private func placePicture(_ size: CGSize) {
        let turned = quarterTurns.isMultiple(of: 2) ? size : CGSize(width: size.height, height: size.width)
        imageView.frameCenterRotation = 0
        canvas.setFrameSize(turned)
        imageView.frame = CGRect(x: (turned.width - size.width) / 2, y: (turned.height - size.height) / 2, width: size.width, height: size.height)
        imageView.frameCenterRotation = CGFloat(-90 * quarterTurns)
    }

    /// A fitted picture stays fitted. When zoomed in, keep the same part of the
    /// image under the centre of the viewport unless an edge prevents it.
    package func rotateClockwise() {
        guard let zoom, imageView.image != nil else { return }
        let focus = imageView.convert(CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY), from: contentView)
        let original = quarterTurns.isMultiple(of: 2) ? zoom.picture : CGSize(width: zoom.picture.height, height: zoom.picture.width)
        quarterTurns = (quarterTurns + 1) % 4
        placePicture(original)
        var rotated = MediaViewerZoom(picture: canvas.frame.size, area: bounds.size)
        if !zoom.isFitted { rotated.set(zoom.scale) }
        apply(rotated)
        centreViewport(on: contentView.convert(focus, from: imageView))
        animateTurn(from: zoom, to: rotated, keeping: focus)
    }

    private func centreViewport(on centre: CGPoint) {
        let size = contentView.bounds.size
        let view = CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
        contentView.scroll(to: contentView.constrainBoundsRect(view).origin)
        reflectScrolledClipView(contentView)
    }

    /// A magnified scroll document draws only its visible rectangle. Turn the
    /// decoded picture over the viewport so the incoming corners are visible too.
    /// The live image and scroll position underneath are already at rest.
    private func animateTurn(from before: MediaViewerZoom, to after: MediaViewerZoom, keeping focus: CGPoint) {
        guard let document = canvas.layer, let host = layer, zoomDuration > 0, after.scale > 0,
              let pixels = (imageView.image?.representations.first as? NSBitmapImageRep)?.cgImage ?? pixels else { return }
        let image = imageView.bounds
        let end = contentView.convert(focus, from: imageView)
        let offset = CGPoint(x: (end.x - contentView.bounds.midX) * after.scale, y: (contentView.bounds.midY - end.y) * after.scale)
        let quarter = CGFloat.pi / 2
        let angleAtRest = CGFloat(quarterTurns) * quarter
        let relative = CGPoint(x: focus.x - image.midX, y: image.midY - focus.y)
        var arc = quarter
        var initialScale = before.scale
        var initialOffset = CGPoint.zero
        // Two quick presses should make one smooth half-turn. Until the first
        // frame is committed the layer model holds the starting pose.
        if turnLayer.animation(forKey: Self.turnKey) != nil {
            let pose = turnLayer.presentation().flatMap { $0.contents == nil ? nil : $0.affineTransform() } ?? turnLayer.affineTransform()
            initialScale = hypot(pose.a, pose.b)
            initialOffset = relative.applying(pose)
            arc = (angleAtRest - atan2(pose.b, pose.a)).truncatingRemainder(dividingBy: 4 * quarter)
            if arc < 0 { arc += 4 * quarter }
            if arc < 0.001 || 4 * quarter - arc < 0.001 {
                endTurn()
                return
            }
        }
        let duration = zoomDuration * sqrt(arc / quarter)
        let steps = Int(ceil(18 * arc / quarter))
        let turn = CAKeyframeAnimation(keyPath: "transform")
        turn.duration = duration
        turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
        turn.values = (0...steps).map { index -> NSValue in
            let progress = CGFloat(index) / CGFloat(steps)
            let angle = angleAtRest - (1 - progress) * arc
            let scale: CGFloat
            if before.isFitted {
                let width = image.width * abs(cos(angle)) + image.height * abs(sin(angle))
                let height = image.height * abs(cos(angle)) + image.width * abs(sin(angle))
                scale = MediaViewerZoom.fittedScale(picture: CGSize(width: width, height: height), area: after.area)
            } else {
                scale = initialScale + (after.scale - initialScale) * progress
            }
            let x = initialOffset.x + (offset.x - initialOffset.x) * progress
            let y = initialOffset.y + (offset.y - initialOffset.y) * progress
            let transform = CGAffineTransform(translationX: x, y: y)
                .rotated(by: angle).scaledBy(x: scale, y: scale)
                .translatedBy(x: -relative.x, y: -relative.y)
            return NSValue(caTransform3D: CATransform3DMakeAffineTransform(transform))
        }
        // Only the animation holds the pixels. Replacing or cancelling it also
        // reveals the live document, including an animated image, in that frame.
        let texture = CABasicAnimation(keyPath: "contents")
        texture.duration = duration
        texture.fromValue = pixels
        texture.toValue = pixels
        let group = CAAnimationGroup()
        group.duration = duration
        group.animations = [turn, texture]
        let hide = CABasicAnimation(keyPath: "opacity")
        hide.duration = duration
        hide.fromValue = 0
        hide.toValue = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if turnLayer.superlayer !== host { host.addSublayer(turnLayer) }
        turnLayer.bounds = image
        turnLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        if let start = turn.values?.first as? NSValue { turnLayer.transform = start.caTransform3DValue }
        turnLayer.add(group, forKey: Self.turnKey)
        document.add(hide, forKey: Self.turnKey)
        CATransaction.commit()
    }

    /// Removes both animations and the temporary layer once the canvas can stand alone.
    private func endTurn() {
        guard turnLayer.superlayer != nil else { return }
        turnLayer.removeAnimation(forKey: Self.turnKey)
        canvas.layer?.removeAnimation(forKey: Self.turnKey)
        turnLayer.removeFromSuperlayer()
    }

    /// Fits the zoom to a new area when the view's size changes.
    override package func setFrameSize(_ newSize: NSSize) {
        guard newSize != frame.size else {
            super.setFrameSize(newSize)
            return
        }
        endTurn()
        let previous = contentView.bounds
        super.setFrameSize(newSize)
        guard let zoom else { return }
        apply(zoom.resized(to: newSize))
        if !zoom.isFitted {
            centreViewport(on: CGPoint(x: previous.midX, y: previous.midY))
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
        endTurn()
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
        if point != nil { endTurn() }
        self.zoom = zoom
        minMagnification = CGFloat(zoom.minimum)
        maxMagnification = CGFloat(MediaViewerZoom.maximum)
        // AppKit can suspend an obscured scroll view's magnification animation,
        // leaving the clip and the controls at different scales when it returns.
        if let point, zoomDuration > 0, hostWindow?.occlusionState.contains(.visible) == true {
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
        endTurn()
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
