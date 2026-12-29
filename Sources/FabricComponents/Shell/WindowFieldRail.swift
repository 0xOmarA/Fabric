package import AppKit
internal import FabricCore

extension WindowFieldSurface {
    /// Supplies the rail's existing token geometry to its scroll view, clipping and space tiles.
    nonisolated package struct RailPitch: Sendable {
        /// Space between tile centres.
        package let pitch: CGFloat
        private let tileSide: CGFloat
        /// The first tile's distance from the head of the column.
        private let firstTileTop: CGFloat

        /// Uses the rail's token values.
        package init(pitch: CGFloat, tileSide: CGFloat, firstTileTop: CGFloat) {
            self.pitch = pitch
            self.tileSide = tileSide
            self.firstTileTop = firstTileTop
        }

        /// The gap between two tile faces.
        package var gap: CGFloat { pitch - tileSide }

        /// The offset of a tile's top in the document.
        package func tileTop(at index: Int) -> CGFloat {
            CGFloat(index) * pitch + gap / 2
        }

        /// Even in a short window, use the spare margin before sacrificing a whole tile.
        package func region(columnHeight: CGFloat) -> ClosedRange<CGFloat> {
            let height = max(columnHeight, 0)
            let whole = (height / pitch).rounded(.down) * pitch
            let top = min(max(firstTileTop - gap / 2, 0), height - whole)
            return top...(top + whole)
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

    /// A scroll region that rests on complete spaces. Badges and the scroll
    /// buttons follow the native clip without painting over the tiles.
    package final class RailViewport: FlippedProgrammaticView {
        package private(set) var region: NSView?
        package var visibleBoundsChanged: ((CGRect) -> Void)?
        private let measure: RailPitch
        private var scrollObservation: NotificationObservation?
        fileprivate var minimumHeight: CGFloat { measure.pitch }

        package init(measure: RailPitch, frame: CGRect = .zero) {
            self.measure = measure
            super.init(frame: frame)
            setAccessibilityElement(false)
        }

        package func show(_ region: NSView?) {
            scrollObservation = nil
            self.region?.removeFromSuperview()
            self.region = region
            if let region { addSubview(region) }
            if let clip = (region as? NSScrollView)?.contentView {
                clip.postsBoundsChangedNotifications = true
                scrollObservation = NotificationObservation(
                    center: .default, names: [NSView.boundsDidChangeNotification], object: clip, delivery: .duringPost
                ) { [weak self] in self?.notifyVisibleBounds() }
            }
            needsLayout = true
        }

        override package func layout() {
            super.layout()
            let span = measure.region(columnHeight: bounds.height)
            region?.frame = CGRect(x: 0, y: span.lowerBound, width: bounds.width, height: span.upperBound - span.lowerBound)
            region?.layoutSubtreeIfNeeded()
            notifyVisibleBounds()
        }

        package var overflow: (above: Bool, below: Bool) {
            guard let scroll = region as? NSScrollView, let document = scroll.documentView,
                  !scroll.isHidden, !scroll.contentView.bounds.isEmpty else { return (false, false) }
            let visible = scroll.contentView.bounds
            return (visible.minY > 0.5, visible.maxY < document.frame.height - 0.5)
        }

        private func notifyVisibleBounds() {
            if let scroll = region as? NSScrollView { visibleBoundsChanged?(scroll.contentView.bounds) }
        }
    }

    /// The field faded into the clip at one scroll edge.
    package final class EdgeFade: FlippedProgrammaticView {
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
        private let spaceClearance: CGFloat

        /// The receding rule between destinations and spaces.
        package static let ruleGap: CGFloat = 12
        /// The length of the rule between tabs and spaces.
        package static let ruleWidth: CGFloat = 24
        /// The rule uses a quiet fraction of the caption ink.
        private static let ruleAlpha: CGFloat = 0.25

        /// Creates a frame for the window's token values.
        package init(tile: CGFloat, accountTop: CGFloat, tabTop: CGFloat, tabPitch: CGFloat, labelGap: CGFloat,
                     createFromBottom: CGFloat, avatarFromBottom: CGFloat, spaceClearance: CGFloat) {
            self.tile = tile
            self.accountTop = accountTop
            self.tabTop = tabTop
            self.tabPitch = tabPitch
            self.labelGap = labelGap
            self.createFromBottom = createFromBottom
            self.avatarFromBottom = avatarFromBottom
            self.spaceClearance = spaceClearance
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
            captions.forEach { $0.sizeToFit() }
            // Share a shortfall between the gaps above and below the spaces.
            // An update offer used to consume the last tile in a short window.
            let lowerPitch = createFromBottom - avatarFromBottom
            let firstTab = accountTop + tile + tabTop
            let lastLabel = firstTab + CGFloat(max(0, tabs.count - 1)) * tabPitch + tile + labelGap + (captions.last?.frame.height ?? 0)
            let ruleGap = max(Self.ruleGap, spaceClearance)
            let lower = createFromBottom + (update == nil ? 0 : lowerPitch + 4)
            let minimum = (spaces as? RailViewport)?.minimumHeight ?? 0
            let needed = lastLabel + ruleGap + 1 + minimum + spaceClearance + lower
            let gaps = CGFloat(tabs.count + (update == nil ? 2 : 3))
            let tighten = spaces.isHidden ? 0 : min(max(0, ceil((needed - bounds.height) / gaps)), max(0, lowerPitch - tile - 4))
            for (index, (button, label)) in zip(tabs, captions).enumerated() {
                let top = firstTab - tighten + CGFloat(index) * (tabPitch - tighten)
                button.frame = CGRect(x: x, y: top, width: tile, height: tile)
                label.frame = CGRect(x: 0, y: top + tile + labelGap, width: bounds.width, height: label.frame.height)
            }
            let createTop = bounds.height - createFromBottom + 2 * tighten
            create.frame = CGRect(x: x, y: createTop, width: tile, height: tile)
            let labelsBottom = captions.last?.frame.maxY ?? firstTab
            let ruleTop = (labelsBottom + ruleGap).rounded()
            rule.frame = CGRect(x: ((bounds.width - Self.ruleWidth) / 2).rounded(), y: ruleTop, width: Self.ruleWidth, height: 1)
            let regionTop = ruleTop + 1
            update?.frame = create.frame.offsetBy(dx: 0, dy: tighten - lowerPitch).insetBy(dx: -4, dy: -4)
            let regionEnd = (update?.frame.minY ?? createTop) - spaceClearance
            spaces.frame = CGRect(x: 0, y: regionTop, width: bounds.width, height: max(regionEnd - regionTop, 0))
            avatar.frame = CGRect(x: x, y: bounds.height - avatarFromBottom + tighten, width: tile, height: tile)
        }

        /// Paints the captions and their separator from one resolved role.
        package func paint(captions: [NSTextField], rule: NSView, ink: NSColor) {
            for caption in captions { caption.textColor = ink }
            rule.layer?.backgroundColor = ink.withAlphaComponent(Self.ruleAlpha).cgColor
        }
    }
}
