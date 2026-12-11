package import AppKit
internal import FabricCore

extension WindowFieldSurface {
    /// Supplies the rail's existing token geometry to its scroll view, clipping and space tiles.
    nonisolated package struct RailPitch: Sendable {
        /// Space between tile centres.
        package let pitch: CGFloat
        /// The side of a tile.
        private let tileSide: CGFloat
        /// The first tile's distance from the head of the column.
        private let firstTileTop: CGFloat
        /// The maximum depth of the blended field at either end.
        private let fadeWidth: CGFloat

        /// Uses the rail's token values.
        package init(pitch: CGFloat, tileSide: CGFloat, firstTileTop: CGFloat, fadeWidth: CGFloat) {
            self.pitch = pitch
            self.tileSide = tileSide
            self.firstTileTop = firstTileTop
            self.fadeWidth = fadeWidth
        }

        /// The gap between two tile faces.
        package var gap: CGFloat { pitch - tileSide }
        /// The fade never covers a whole tile at rest.
        package var fadeReach: CGFloat { min(fadeWidth, gap / 2) }

        /// The offset of a tile's top in the document.
        package func tileTop(at index: Int) -> CGFloat {
            CGFloat(index) * pitch + gap / 2
        }

        /// Shows whole pitches when all tiles fit, and the clipped next tile when the space list overflows.
        package func region(columnHeight: CGFloat, contentHeight: CGFloat = 0) -> ClosedRange<CGFloat> {
            let top = max(firstTileTop - gap / 2, 0)
            let wholePitches = (max(columnHeight - top, 0) / pitch).rounded(.down) * pitch
            let bottom = contentHeight > wholePitches ? max(columnHeight, top) : top + wholePitches
            return top...bottom
        }

        /// The nearest full pitch or the exact end when it is closer.
        package func settled(offset: CGFloat, maximum: CGFloat) -> CGFloat {
            let nearest = min((offset / pitch).rounded() * pitch, maximum)
            return abs(maximum - offset) < abs(nearest - offset) ? maximum : max(nearest, 0)
        }

        /// A wheel notch moves up or down one pitch from the current resting point.
        package func stepped(offset: CGFloat, notches: Int, maximum: CGFloat) -> CGFloat {
            let resting = settled(offset: offset, maximum: maximum)
            let target = resting - CGFloat(notches) * pitch
            return settled(offset: min(max(target, 0), maximum), maximum: maximum)
        }

        /// Scrolls enough to show the named tile.
        package func revealing(index: Int, offset: CGFloat, visible: CGFloat, maximum: CGFloat) -> CGFloat {
            let top = CGFloat(index) * pitch
            let bottom = top + pitch
            if top < offset {
                return settled(offset: top, maximum: maximum)
            }
            if bottom > offset + visible {
                let whole = ((bottom - visible) / pitch).rounded(.up) * pitch
                return min(whole, maximum)
            }
            return settled(offset: offset, maximum: maximum)
        }
    }

    /// The scroll region under the rail tabs. The clipped tiles fade into the same field they occupy.
    package final class RailViewport: NSView {
        /// The hosted scroll region, if a column is available.
        package private(set) var region: NSView?
        /// The field at the region's leading scroll edge.
        package let topFade = EdgeFade(edge: .top)
        /// The field at the region's trailing scroll edge.
        package let bottomFade = EdgeFade(edge: .bottom)
        /// The host may know the content's final size before AppKit updates the document.
        package var contentHeight: () -> CGFloat? = { nil }
        /// The clip and the area clear of both fades, in the tiles' document coordinates.
        package var visibleBoundsChanged: ((CGRect, CGRect) -> Void)?
        /// The common pitch and fade geometry.
        private let measure: RailPitch
        /// Updates the two fades as the live clip moves.
        private var scrollObservation: NotificationObservation?

        /// Places one scroll region, retaining both field fades as its host changes.
        package init(measure: RailPitch, frame: CGRect = .zero) {
            self.measure = measure
            super.init(frame: frame)
            wantsLayer = true
            setAccessibilityElement(false)
            for fade in [topFade, bottomFade] {
                fade.isHidden = true
                addSubview(fade)
            }
        }

        /// The rail supplies its scroll region in code.
        package required init?(coder: NSCoder) { nil }

        /// Coordinates follow the top-down window field.
        override package var isFlipped: Bool { true }

        /// Connects both fades to the field's existing live paint.
        package func useField(_ field: NSView, paint: @escaping (CGContext, CGRect) -> Void) {
            topFade.useField(field, paint: paint)
            bottomFade.useField(field, paint: paint)
        }

        /// Invalidates both fades after a host palette change.
        package func refreshField() {
            topFade.needsDisplay = true
            bottomFade.needsDisplay = true
        }

        /// Keeps the new scroll region below the two field overlays.
        package func show(_ region: NSView?) {
            scrollObservation = nil
            self.region?.removeFromSuperview()
            self.region = region
            if let region { addSubview(region, positioned: .below, relativeTo: topFade) }
            if let clip = (region as? NSScrollView)?.contentView {
                clip.postsBoundsChangedNotifications = true
                scrollObservation = NotificationObservation(
                    center: .default, names: [NSView.boundsDidChangeNotification], object: clip, delivery: .duringPost
                ) { [weak self] in self?.placeFades() }
            }
            needsLayout = true
        }

        /// Frames the scroll view in its measured region and places its fades above it.
        override package func layout() {
            super.layout()
            let documentHeight = (region as? NSScrollView)?.documentView?.frame.height ?? 0
            let span = measure.region(columnHeight: bounds.height, contentHeight: contentHeight() ?? documentHeight)
            region?.frame = CGRect(x: 0, y: span.lowerBound, width: bounds.width, height: span.upperBound - span.lowerBound)
            region?.layoutSubtreeIfNeeded()
            placeFades()
        }

        /// Shows only those fades with clipped content beyond the corresponding edge.
        package func placeFades() {
            guard let scroll = region as? NSScrollView, let document = scroll.documentView, !scroll.isHidden else {
                topFade.isHidden = true
                bottomFade.isHidden = true
                return
            }
            let span = scroll.frame
            let reach = measure.fadeReach
            let visible = scroll.contentView.bounds
            topFade.frame = CGRect(x: span.minX, y: span.minY, width: span.width, height: reach)
            bottomFade.frame = CGRect(x: span.minX, y: span.maxY - reach, width: span.width, height: reach)
            topFade.isHidden = visible.minY <= 0.5
            bottomFade.isHidden = visible.maxY >= document.frame.height - 0.5
            if let visibleBoundsChanged {
                let top = visible.minY + (topFade.isHidden ? 0 : reach)
                let bottom = visible.maxY - (bottomFade.isHidden ? 0 : reach)
                let clear = CGRect(x: visible.minX, y: top, width: visible.width, height: max(bottom - top, 0))
                visibleBoundsChanged(visible, clear)
            }
        }
    }

    /// The field faded into the clip at one scroll edge.
    package final class EdgeFade: NSView {
        /// Which end is backed by the full field.
        nonisolated package enum Edge: Equatable, Sendable {
            /// Full field at the top, clear below.
            case top
            /// Clear above the full field at the bottom.
            case bottom
        }

        /// The edge and the host field's renderer.
        private let edge: Edge
        /// The field in whose coordinates the renderer paints.
        private weak var field: NSView?
        /// The same artwork as the host field's.
        private var paint: ((CGContext, CGRect) -> Void)?

        /// Makes a non-interactive field overlay.
        package init(edge: Edge) {
            self.edge = edge
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            setAccessibilityElement(false)
        }

        /// The rail creates its overlays in code.
        package required init?(coder: NSCoder) { nil }

        /// Uses the window field's coordinate direction.
        override package var isFlipped: Bool { true }

        /// Passes clicks through to the clipped tiles.
        override package func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// Aligns this fade with the same artwork underneath the rail.
        package func useField(_ field: NSView, paint: @escaping (CGContext, CGRect) -> Void) {
            self.field = field
            self.paint = paint
            needsDisplay = true
        }

        /// A size change reveals a different area of the field.
        override package func setFrameSize(_ newSize: NSSize) {
            let changed = newSize != frame.size
            super.setFrameSize(newSize)
            if changed { needsDisplay = true }
        }

        /// A move reveals a different area of the field.
        override package func setFrameOrigin(_ newOrigin: NSPoint) {
            let changed = newOrigin != frame.origin
            super.setFrameOrigin(newOrigin)
            if changed { needsDisplay = true }
        }

        /// The current paint provider follows changes in effective appearance.
        override package func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        /// Draws a window-aligned patch of the field with a gradient alpha mask.
        override package func draw(_ dirtyRect: NSRect) {
            guard let field, let paint, let context = NSGraphicsContext.current?.cgContext else { return }
            let place = convert(bounds, to: field)
            context.saveGState()
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.translateBy(x: -place.minX, y: -place.minY)
            paint(context, place)
            context.translateBy(x: place.minX, y: place.minY)
            context.setBlendMode(.destinationIn)
            let full = CGPoint(x: 0, y: edge == .top ? 0 : bounds.height)
            let clear = CGPoint(x: 0, y: edge == .top ? bounds.height : 0)
            NSGradient(starting: .black, ending: .black.withAlphaComponent(0))?.draw(from: full, to: clear, options: [])
            context.endTransparencyLayer()
            context.restoreGState()
            // A small directional mark is visible even when the next tile is entirely outside the viewport.
            let centre = bounds.midX
            let upper = bounds.midY - 1.5
            let lower = bounds.midY + 1.5
            let mark = NSBezierPath()
            mark.move(to: CGPoint(x: centre - 3, y: edge == .top ? lower : upper))
            mark.line(to: CGPoint(x: centre, y: edge == .top ? upper : lower))
            mark.line(to: CGPoint(x: centre + 3, y: edge == .top ? lower : upper))
            mark.lineWidth = 1.5
            mark.lineCapStyle = .round
            NSColor.labelColor.withAlphaComponent(0.65).setStroke()
            mark.stroke()
        }
    }

    /// A native space scroll view that follows precise drags and rests at whole tile pitches.
    package final class RailScrollView: NSScrollView {
        /// The clip follows the finger while a precise scroll is active.
        private let railClip: PitchClip
        /// Tile geometry shared with the viewport and document.
        private let measure: RailPitch

        /// A clear scroll view with a pitch-aware native clip.
        package init(measure: RailPitch) {
            self.measure = measure
            railClip = PitchClip(measure: measure)
            super.init(frame: .zero)
            contentView = railClip
            hasVerticalScroller = false
            hasHorizontalScroller = false
            drawsBackground = false
            borderType = .noBorder
        }

        /// The scroll view receives its pitch at construction time.
        package required init?(coder: NSCoder) { nil }

        /// Allows precise scroll motion until the native gesture ends.
        package var isLiveScrolling: Bool {
            get { railClip.liveScroll }
            set { railClip.liveScroll = newValue }
        }

        /// A line scroll moves a full pitch. AppKit still handles precise deltas.
        override package func scrollWheel(with event: NSEvent) {
            guard !event.hasPreciseScrollingDeltas else {
                super.scrollWheel(with: event)
                return
            }
            step(scrollingDeltaY: event.scrollingDeltaY)
        }

        /// Moves each mouse-wheel notch one pitch, ignoring a zero delta.
        package func step(scrollingDeltaY delta: CGFloat) {
            guard delta != 0, let document = documentView else { return }
            let clip = contentView
            let maximum = max(document.frame.height - clip.bounds.height, 0)
            let notches = delta > 0 ? max(Int(delta.rounded()), 1) : min(Int(delta.rounded()), -1)
            let target = measure.stepped(offset: clip.bounds.minY, notches: notches, maximum: maximum)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: target))
            reflectScrolledClipView(clip)
        }
    }

    /// Constrains native scroll requests, including keyboard focus, to the same pitch as wheel steps.
    private final class PitchClip: NSClipView {
        /// Whether a precise scroll is running.
        var liveScroll = false
        /// The same geometry as the owning scroll view.
        private let measure: RailPitch

        /// A native clip with a fixed row pitch.
        init(measure: RailPitch) {
            self.measure = measure
            super.init(frame: .zero)
        }

        /// The pitch is provided by the owning scroll view.
        required init?(coder: NSCoder) { nil }

        /// Keeps precise scrolling free and settles every other request.
        override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
            var bounds = super.constrainBoundsRect(proposedBounds)
            guard !liveScroll, let document = documentView else { return bounds }
            let maximum = max(document.frame.height - bounds.height, 0)
            bounds.origin.y = measure.settled(offset: bounds.origin.y, maximum: maximum)
            return bounds
        }
    }
}

extension WindowFieldSurface {
    /// Places the window rail's available control and caption roles.
    package struct RailColumn {
        /// The side of each of the fixed controls.
        private let tile: CGFloat
        /// The account button's top edge.
        private let accountTop: CGFloat
        /// The space before the first destination tab.
        private let tabTop: CGFloat
        /// The width of a whole tab row including its caption.
        private let tabPitch: CGFloat
        /// The space from a button to its caption.
        private let labelGap: CGFloat
        /// The start of the create control measured from the bottom.
        private let createFromBottom: CGFloat
        /// The start of the avatar measured from the bottom.
        private let avatarFromBottom: CGFloat
        /// The last distance from the space viewport to the create control.
        private let fadeSpace: CGFloat

        /// The receding rule between destinations and spaces.
        package static let ruleGap: CGFloat = 12
        /// The length of the rule between tabs and spaces.
        package static let ruleWidth: CGFloat = 24
        /// The rule uses a quiet fraction of the caption ink.
        private static let ruleAlpha: CGFloat = 0.25

        /// Creates a frame for the window's token values.
        package init(tile: CGFloat, accountTop: CGFloat, tabTop: CGFloat, tabPitch: CGFloat, labelGap: CGFloat,
                     createFromBottom: CGFloat, avatarFromBottom: CGFloat, fadeSpace: CGFloat) {
            self.tile = tile
            self.accountTop = accountTop
            self.tabTop = tabTop
            self.tabPitch = tabPitch
            self.labelGap = labelGap
            self.createFromBottom = createFromBottom
            self.avatarFromBottom = avatarFromBottom
            self.fadeSpace = fadeSpace
        }

        /// A decoratively captioned control already carries its accessible name.
        package static func caption(_ title: String, font: NSFont) -> NSTextField {
            let label = NSTextField(labelWithString: title)
            label.font = font
            label.alignment = .center
            label.setAccessibilityElement(false)
            label.cell?.setAccessibilityElement(false)
            return label
        }

        /// The thin rail separator with no interactive or spoken content.
        package static func rule() -> NSView {
            let rule = NSView()
            rule.wantsLayer = true
            rule.setAccessibilityElement(false)
            rule.isHidden = true
            return rule
        }

        /// Positions the fixed controls and the visible space region between them.
        package func place(
            in bounds: CGRect, account: NSView, tabs: [NSView], captions: [NSTextField],
            create: NSView, avatar: NSView, rule: NSView, spaces: NSView, update: NSView? = nil
        ) {
            let x = (bounds.width - tile) / 2
            account.frame = CGRect(x: x, y: accountTop, width: tile, height: tile)
            let firstTab = accountTop + tile + tabTop
            for (index, (button, label)) in zip(tabs, captions).enumerated() {
                let top = firstTab + CGFloat(index) * tabPitch
                button.frame = CGRect(x: x, y: top, width: tile, height: tile)
                label.sizeToFit()
                label.frame = CGRect(x: 0, y: top + tile + labelGap, width: bounds.width, height: label.frame.height)
            }
            let createTop = bounds.height - createFromBottom
            create.frame = CGRect(x: x, y: createTop, width: tile, height: tile)
            let labelsBottom = captions.last?.frame.maxY ?? firstTab
            let ruleTop = (labelsBottom + Self.ruleGap).rounded()
            rule.frame = CGRect(x: ((bounds.width - Self.ruleWidth) / 2).rounded(), y: ruleTop, width: Self.ruleWidth, height: 1)
            let regionTop = ruleTop + 1
            let pitch = createFromBottom - avatarFromBottom
            update?.frame = create.frame.offsetBy(dx: 0, dy: -pitch).insetBy(dx: -4, dy: -4)
            let regionEnd = (update?.frame.minY ?? createTop) - fadeSpace
            spaces.frame = CGRect(x: 0, y: regionTop, width: bounds.width, height: max(regionEnd - regionTop, 0))
            avatar.frame = CGRect(x: x, y: bounds.height - avatarFromBottom, width: tile, height: tile)
        }

        /// Paints the captions and their separator from one resolved role.
        package func paint(captions: [NSTextField], rule: NSView, ink: NSColor) {
            for caption in captions { caption.textColor = ink }
            rule.layer?.backgroundColor = ink.withAlphaComponent(Self.ruleAlpha).cgColor
        }
    }
}
