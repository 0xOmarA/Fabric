package import AppKit

/// The cover over an edited message: the base surface under the text column, and the edit highlight across the row.
package final class InlineEditCover<Editor: NSView>: NSView {
    /// The editor.
    package let editor: Editor
    /// Whether the editor had the keyboard focus when the cover was hidden, so it takes it back when shown.
    package var refocus = false
    /// The leading edge of the text column.
    private let textColumn: CGFloat
    /// The card colour that hides the original text.
    private let background: NSColor
    /// The edit highlight over the entire row.
    private let highlight: NSColor
    /// The adjacent unread marker can draw across the row boundary underneath this cover.
    package var unreadLabel: CGRect = .null

    /// A cover with the supplied editor and transcript palette.
    package init(editor: Editor, textColumn: CGFloat, background: NSColor, highlight: NSColor) {
        self.editor = editor
        self.textColumn = textColumn
        self.background = background
        self.highlight = highlight
        super.init(frame: .zero)
        clipsToBounds = true
        editor.wantsLayer = true
        addSubview(editor)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Rows count from the top, as the table does.
    override package var isFlipped: Bool {
        true
    }

    /// The card under the text column, then the row's yellow across the whole row.
    override package func draw(_ dirtyRect: NSRect) {
        let overlap = bounds.intersection(unreadLabel)
        if !overlap.isEmpty {
            let paint = NSBezierPath(rect: bounds)
            paint.append(NSBezierPath(rect: overlap))
            paint.windingRule = .evenOdd
            paint.addClip()
        }
        background.setFill()
        CGRect(x: textColumn, y: 0, width: max(bounds.width - textColumn, 0), height: bounds.height).fill()
        highlight.setFill()
        bounds.fill(using: .sourceOver)
    }

    /// The editor, and nothing behind it takes clicks over the cover.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in the clip view's coordinates, which share the cover's orientation.
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        guard bounds.contains(local) else {
            return nil
        }
        return editor.hitTest(local) ?? self
    }

    /// Transitions the editor from the already drawn message's window rectangle.
    package func enter(fromWindow source: CGRect?, motion: InlineEditMotion) {
        layoutSubtreeIfNeeded()
        guard let layer = editor.layer else { return }
        layer.removeAnimation(forKey: "inline-edit-geometry")
        layer.removeAnimation(forKey: "inline-edit-opacity")
        if let source, !motion.fadesOnly, !source.isEmpty {
            let origin = editor.convertToLayer(editor.convert(source, from: nil))
            let destination = editor.convertToLayer(editor.bounds)
            let frame = InlineEditMotion.matching(origin, to: destination, anchor: layer.anchorPoint)
            InlineEditMotion.animateTransform(layer, from: frame, to: .identity, duration: motion.duration)
        } else {
            InlineEditMotion.animateOpacity(layer, from: 0, to: 1, duration: motion.duration)
        }
    }

    /// Copies the editor's own drawing into a passive transition view before its native controller is detached.
    package func departingEditor() -> InlineEditDeparture? {
        let bounds = editor.bounds
        guard !isHidden, !bounds.isEmpty, let bitmap = editor.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        editor.cacheDisplay(in: bounds, to: bitmap)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        return InlineEditDeparture(image: image, windowFrame: editor.convert(bounds, to: nil))
    }

    /// The transcript exposes the editor through its own message row, once in the reading order.
    override package func accessibilityChildren() -> [Any]? {
        []
    }
}

/// The geometry and duration for the inline editor’s native transition.
nonisolated package struct InlineEditMotion: Sendable {
    /// The opacity and geometry transition's duration.
    package let duration: TimeInterval
    /// Whether the transition is only an opacity change.
    package let fadesOnly: Bool

    /// C61 supplies standard motion or the Reduce Motion crossfade.
    package init(duration: TimeInterval, fadesOnly: Bool) {
        self.duration = duration
        self.fadesOnly = fadesOnly
    }

    /// Gives the viewport the row height at this point in the authored ease-out.
    package func height(from start: CGFloat, to end: CGFloat, elapsed: TimeInterval) -> CGFloat {
        guard !fadesOnly, duration > 0 else { return end }
        let progress = CGFloat(min(max(elapsed / duration, 0), 1))
        let remaining = 1 - progress
        return start + (end - start) * (1 - remaining * remaining * remaining)
    }

    /// Maps the final editor's centre and size to the message rectangle before layout changed.
    package static func matching(_ source: CGRect, to target: CGRect, anchor: CGPoint) -> CGAffineTransform {
        guard !source.isEmpty, !target.isEmpty else { return .identity }
        let x = source.minX - target.minX + (source.width - target.width) * anchor.x
        let y = source.minY - target.minY + (source.height - target.height) * anchor.y
        return CGAffineTransform(translationX: x, y: y).scaledBy(x: source.width / target.width, y: source.height / target.height)
    }

    /// Authored presentation-only geometry, leaving the native responder at its final position.
    @MainActor fileprivate static func animateTransform(_ layer: CALayer, from: CGAffineTransform, to: CGAffineTransform, duration: TimeInterval) {
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(from))
        animation.toValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(to))
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "inline-edit-geometry")
    }

    /// A fade that does not change the native target.
    @MainActor fileprivate static func animateOpacity(_ layer: CALayer, from: Float, to: Float, duration: TimeInterval) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = to
        layer.add(animation, forKey: "inline-edit-opacity")
        CATransaction.commit()
    }
}

/// The old editor's own offscreen drawing, without inputs or VoiceOver elements, during its exit.
package final class InlineEditDeparture: NSImageView {
    /// The window position before the transcript restored the original message.
    private let windowFrame: CGRect
    /// The one exit wait, which may be cancelled by navigation.
    private var retirement: Task<Void, Never>?

    /// Retains the visual state without retaining the editor's controller or field.
    fileprivate init(image: NSImage, windowFrame: CGRect) {
        self.windowFrame = windowFrame
        super.init(frame: .zero)
        self.image = image
        imageScaling = .scaleAxesIndependently
        wantsLayer = true
        setAccessibilityElement(false)
        cell?.setAccessibilityElement(false)
    }

    /// Departure frames are made by the active editor surface.
    package required init?(coder: NSCoder) { nil }

    /// The former editor cannot take input from the freshly restored message.
    package override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Keeps this former box in the viewport while it travels into the original text or crossfades.
    package func leave(
        in host: NSView, toWindow destination: CGRect?, motion: InlineEditMotion,
        wait: @escaping @MainActor () async throws -> Void, finished: @escaping @MainActor () -> Void
    ) {
        frame = host.convert(windowFrame, from: nil)
        host.addSubview(self)
        if let layer {
            if let destination, !destination.isEmpty, !motion.fadesOnly {
                let target = convertToLayer(convert(destination, from: nil))
                let starting = convertToLayer(bounds)
                let transform = InlineEditMotion.matching(target, to: starting, anchor: layer.anchorPoint)
                InlineEditMotion.animateTransform(layer, from: .identity, to: transform, duration: motion.duration)
            }
            InlineEditMotion.animateOpacity(layer, from: 1, to: 0, duration: motion.duration)
        }
        retirement = ComponentTask.start { [weak self] in
            try? await wait()
            guard let self, !Task.isCancelled else { return }
            self.retirement = nil
            self.removeFromSuperview()
            finished()
        }
    }

    /// Navigation or the next editor can drop the old visual before its scheduled completion.
    package func cancel() {
        retirement?.cancel()
        retirement = nil
        removeFromSuperview()
    }
}
