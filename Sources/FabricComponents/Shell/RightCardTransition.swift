package import AppKit

/// Slides the right card while the old and new conversation layouts blend at the moving divider.
package final class RightCardTransition {
    /// Transient views carrying the previous frame until the animation completes.
    private var pictures: [NSView] = []
    /// The layers and animation keys that a new presentation can revoke.
    private var animations: [(CALayer, String)] = []
    /// Prevents completion of an interrupted transition from removing a later one.
    private var generation = 0

    /// A transition for one shell.
    package init() {}

    /// Clears outgoing pictures and reveals the current native layout immediately.
    package func cancel() {
        generation += 1
        for picture in pictures { picture.removeFromSuperview() }
        for (layer, key) in animations { layer.removeAnimation(forKey: key) }
        pictures.removeAll()
        animations.removeAll()
    }

    /// Presents the outgoing pictures over the installed native split.
    package func perform(
        opening: Bool, reduced: Bool, duration: TimeInterval, rightToLeft: Bool, gutter: CGFloat, split: NSView, host: NSView,
        conversation: NSView, conversationFill: NSView, side: NSView, stackedWhenOpen: () -> Bool = { false }, apply: () -> Void
    ) {
        cancel()
        let before = conversation.convert(conversation.bounds, to: host)
        let outgoing = snapshot(of: reduced ? split : conversation, in: host)
        let departingCard = !reduced && !opening ? snapshot(of: side, in: host) : nil
        apply()
        let after = conversation.convert(conversation.bounds, to: host)

        let presentation = generation
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == presentation else { return }
                self.cancel()
            }
        }
        defer { CATransaction.commit() }

        if reduced {
            if let outgoing { fade(outgoing, in: host, duration: duration) }
            return
        }

        let widthDelta = before.width - after.width
        let leftDelta = before.minX - after.minX
        if opening && stackedWhenOpen() {
            if let outgoing {
                coverStackedConversation(outgoing, in: host, from: before, rightToLeft: rightToLeft, duration: duration)
            }
        } else {
            resize(conversation.layer, widthDelta: widthDelta, leftDelta: leftDelta, duration: duration)
            resize(conversationFill.layer, widthDelta: widthDelta, leftDelta: 0, duration: duration)
            if let outgoing, !conversation.isHiddenOrHasHiddenAncestor, after.width > 0 {
                blendConversation(outgoing, in: host, endingAt: after, from: before, rightToLeft: rightToLeft, duration: duration)
            }
        }
        let direction: CGFloat = rightToLeft ? -1 : 1
        if opening, let layer = side.layer {
            let offset = direction * (side.bounds.width + gutter)
            animate(layer, property: "position", from: CGPoint(x: layer.position.x + offset, y: layer.position.y), duration: duration)
        } else if let departingCard, let layer = install(departingCard, in: host) {
            let start = layer.position
            let offset = direction * (departingCard.frame.width + gutter)
            animate(layer, property: "position", from: start, to: CGPoint(x: start.x + offset, y: start.y), duration: duration)
        }
    }

    /// Keeps the old conversation visible beside the sliding card even when AppKit has already collapsed its item.
    private func coverStackedConversation(_ outgoing: NSView, in host: NSView, from start: CGRect, rightToLeft: Bool, duration: TimeInterval) {
        let clip = RightCardPictureClip(frame: start, flipped: host.isFlipped)
        guard let layer = install(clip, in: host) else { return }
        clip.addSubview(outgoing)
        outgoing.frame.origin = .zero
        let startingBounds = layer.bounds
        var endingBounds = startingBounds
        endingBounds.size.width = 0
        if rightToLeft { endingBounds.origin.x += startingBounds.width }
        let from = layer.position
        let progress = rightToLeft ? 1 - layer.anchorPoint.x : -layer.anchorPoint.x
        let to = CGPoint(x: from.x + progress * startingBounds.width, y: from.y)
        animate(layer, property: "bounds", from: startingBounds, to: endingBounds, duration: duration)
        animate(layer, property: "position", from: from, to: to, duration: duration)
    }

    /// Keeps the old words at their original size and clips them to the divider while the new wrapping comes through.
    private func blendConversation(
        _ outgoing: NSView, in host: NSView, endingAt end: CGRect, from start: CGRect, rightToLeft: Bool, duration: TimeInterval
    ) {
        let clip = RightCardPictureClip(frame: end, flipped: host.isFlipped)
        guard let layer = install(clip, in: host) else { return }
        clip.addSubview(outgoing)
        outgoing.frame.origin = CGPoint(x: rightToLeft ? end.width - start.width : 0, y: start.minY - end.minY)
        outgoing.wantsLayer = true
        let widthDelta = start.width - end.width
        resize(layer, widthDelta: widthDelta, leftDelta: start.minX - end.minX, duration: duration)
        if rightToLeft, let imageLayer = outgoing.layer, widthDelta != 0 {
            let point = imageLayer.position
            animate(imageLayer, property: "position", from: CGPoint(x: point.x + widthDelta, y: point.y), duration: duration)
        }
        animate(layer, property: "opacity", from: 1, to: 0, duration: duration)
    }

    /// Starts the rendered surface at the preceding width and horizontal position.
    private func resize(_ layer: CALayer?, widthDelta: CGFloat, leftDelta: CGFloat, duration: TimeInterval) {
        guard let layer, layer.bounds.width + widthDelta > 0, widthDelta != 0 || leftDelta != 0 else { return }
        var bounds = layer.bounds
        bounds.size.width += widthDelta
        animate(layer, property: "bounds", from: bounds, duration: duration)
        let shift = leftDelta + widthDelta * layer.anchorPoint.x
        animate(layer, property: "position", from: CGPoint(x: layer.position.x + shift, y: layer.position.y), duration: duration)
    }

    /// The compositor presents an ease-out change while native geometry is already at the destination.
    private func animate(_ layer: CALayer, property: String, from: Any, to: Any? = nil, duration: TimeInterval) {
        let animation = CABasicAnimation(keyPath: property)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        if to != nil {
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
        }
        let key = "rightCard.\(property)"
        layer.add(animation, forKey: key)
        animations.append((layer, key))
    }

    /// Captures the previous view at its native size and position in the shell.
    private func snapshot(of view: NSView, in host: NSView) -> NSView? {
        let bounds = view.bounds
        guard !view.isHiddenOrHasHiddenAncestor, bounds.width > 0, bounds.height > 0,
            let rep = view.bitmapImageRepForCachingDisplay(in: bounds)
        else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return RightCardPicture(image: image, frame: view.convert(bounds, to: host))
    }

    /// Adds a temporary picture above the mounted split.
    private func install(_ picture: NSView, in host: NSView) -> CALayer? {
        picture.wantsLayer = true
        host.addSubview(picture, positioned: .above, relativeTo: nil)
        pictures.append(picture)
        return picture.layer
    }

    /// Shows the old layout only as a crossfade under Reduce Motion.
    private func fade(_ picture: NSView, in host: NSView, duration: TimeInterval) {
        if let layer = install(picture, in: host) {
            animate(layer, property: "opacity", from: 1, to: 0, duration: duration)
        }
    }
}

/// An outgoing card image has no controls of its own.
private final class RightCardPicture: NSView {
    /// The outgoing layout at its native size.
    private let image: NSImage

    /// The picture is decorative while the real card retains its keyboard stops.
    init(image: NSImage, frame: NSRect) {
        self.image = image
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    /// The transition creates its own pictures in code.
    required init?(coder: NSCoder) { nil }

    /// Draws the old layout at its native size.
    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds)
    }

    /// The installed card layout owns the pointer.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A picture of the card is no stop of the key loop; the card's own controls are.
    override var acceptsFirstResponder: Bool { false }

    /// Tab passes over the picture while it stands in for the card.
    override var canBecomeKeyView: Bool { false }
}

/// Clips an unscaled image to the divider while the conversation changes width.
private final class RightCardPictureClip: NSView {
    /// Matches the shell's coordinate system so the picture keeps its vertical position.
    private let usesFlippedCoordinates: Bool

    /// A temporary clip over the conversation.
    init(frame: NSRect, flipped: Bool) {
        usesFlippedCoordinates = flipped
        super.init(frame: frame)
        clipsToBounds = true
        setAccessibilityElement(false)
    }

    /// Clips are created for the component's current presentation.
    required init?(coder: NSCoder) { nil }

    /// Uses the shell's vertical axis.
    override var isFlipped: Bool { usesFlippedCoordinates }

    /// The live transcript handles pointer input.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
