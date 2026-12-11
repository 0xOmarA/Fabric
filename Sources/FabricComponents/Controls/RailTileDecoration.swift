package import AppKit

extension ActionButtonView {
    /// The painted C31 states of an existing native rail button.
    @MainActor
    package final class RailTileDecoration {
        /// The visual ingredients of a rail button, independent of its navigation or account identity.
        nonisolated package enum Kind: Equatable, Sendable {
            /// A selector with a glyph and selected fill.
            case tab
            /// A monogram with a hover or menu ring.
            case account
            /// A photo or monogram with a selected plate and optional mark.
            case space
            /// A circle with a mark that turns while its menu is open.
            case create
            /// An avatar with the same ring as the account monogram.
            case profile
        }

        /// The host's rail role measurements.
        package struct Measure {
            /// The tile's own corner radius.
            package let radius: CGFloat
            /// The stroke around a hovered account or profile, or the chosen space.
            package let ringWidth: CGFloat
            /// The outer radius of that ring.
            package let ringRadius: CGFloat

            /// Supplies the same rail measures the shell uses to place controls.
            package init(radius: CGFloat, ringWidth: CGFloat, ringRadius: CGFloat) {
                self.radius = radius
                self.ringWidth = ringWidth
                self.ringRadius = ringRadius
            }
        }

        /// Tokens resolved against the tile's appearance.
        package struct Colours {
            /// The glyph and keyboard focus stroke.
            package let glyph: NSColor
            /// The chosen tab or space plate.
            package let selected: NSColor
            /// The hovered or pressed overlay and the account ring.
            package let hover: NSColor
            /// The monogram backing.
            package let account: NSColor
            /// The monogram's text.
            package let initials: NSColor
            /// The unread mark.
            package let dot: NSColor
            /// The create control's circle.
            package let create: NSColor
            /// The optional increased-contrast selected border.
            package let selectedEdge: CGColor?
            /// The account tile's thin ring at rest, where the theme draws one.
            package let accountEdge: CGColor?
            /// The ring round the chosen space's tile.
            package let spaceRing: NSColor

            /// Supplies the current rail roles.
            package init(glyph: NSColor, selected: NSColor, hover: NSColor, account: NSColor, initials: NSColor,
                         dot: NSColor, create: NSColor, selectedEdge: CGColor?, accountEdge: CGColor? = nil, spaceRing: NSColor? = nil) {
                self.glyph = glyph
                self.selected = selected
                self.hover = hover
                self.account = account
                self.initials = initials
                self.dot = dot
                self.create = create
                self.selectedEdge = selectedEdge
                self.accountEdge = accountEdge
                self.spaceRing = spaceRing ?? selected
            }
        }

        /// Transient flags reported by native tracking and the host.
        package struct State {
            /// Marks the selected rail destination.
            package let selected: Bool
            /// Tracks the button highlight while AppKit holds it.
            package let pressed: Bool
            /// Tracks the current hit-tested hover.
            package let hovered: Bool
            /// Holds the ring while the item's menu is open.
            package let menuOpen: Bool
            /// Draws the rail focus ring.
            package let focused: Bool
            /// Gives space tiles their unread mark.
            package let unread: Bool
            /// A photo replaces the space's monogram backing.
            package let photo: Bool

            /// Gives the painter the current button state in one update.
            package init(selected: Bool = false, pressed: Bool = false, hovered: Bool = false, menuOpen: Bool = false,
                         focused: Bool = false, unread: Bool = false, photo: Bool = false) {
                self.selected = selected
                self.pressed = pressed
                self.hovered = hovered
                self.menuOpen = menuOpen
                self.focused = focused
                self.unread = unread
                self.photo = photo
            }
        }

        /// The native owner retains the interaction and the backing layer.
        private unowned let button: NSButton
        /// The type and token geometry of the tile.
        private let kind: Kind
        /// The outline measures.
        private let measure: Measure
        /// The optional monogram and a space's photo layer.
        package let initials: NSTextField = CentredLineLabel(centring: "")
        /// Photo or monogram fill for a space.
        private let face = CALayer()
        /// The hover ring or chosen space plate.
        private let ring = CAShapeLayer()
        /// The account and space tiles' ring just outside their edge.
        private let edge = CAShapeLayer()
        /// The press or hover fill above a tile.
        private let cover = CAShapeLayer()
        /// The keyboard halo.
        private let focus = CAShapeLayer()
        /// The unread mark.
        private let dot = CAShapeLayer()
        /// The create mark.
        private let plus = CALayer()

        /// Diameter of the unread space mark.
        package static let dotSide: CGFloat = 7
        /// Centre offset from the tile's top trailing corner.
        package static let dotOffset = CGPoint(x: 1.25, y: 1.75)
        /// Size of the account-role type when a space uses two initials.
        package static let twoInitialsSize: CGFloat = 19
        /// Size of the account-role type when a space uses three initials.
        package static let threeInitialsSize: CGFloat = 12
        /// The focus ring stroke.
        package static let focusWidth: CGFloat = 2
        /// Room between the tile and the outer rings.
        private static let ringGap: CGFloat = 2
        /// The key by which the latest turn replaces a previous one.
        private static let turnKey = "turn"
        /// The ease-out timing function's inner control points, (0, 0) and (0.58, 1) on its unit square;
        /// a turn's displayed angle follows it.
        private static let easeOut = (x1: 0.0, y1: 0.0, x2: 0.58, y2: 1.0)
        /// The turn running now: when it began on the media clock, its angles and its length, so an interrupted turn
        /// starts its way back from the angle on screen (B-53), not from the model's end angle.
        private var running: (start: CFTimeInterval, from: CGFloat, to: CGFloat, duration: TimeInterval)?

        /// Mounts the decoration around the supplied native button and any existing avatar.
        package init(button: NSButton, kind: Kind, measure: Measure, font: NSFont) {
            self.button = button
            self.kind = kind
            self.measure = measure
            button.wantsLayer = true
            button.layer?.cornerRadius = measure.radius
            button.layer?.cornerCurve = kind == .create ? .circular : .continuous
            button.layer?.masksToBounds = false
            if kind == .space {
                face.frame = button.bounds
                face.cornerRadius = measure.radius
                face.cornerCurve = .continuous
                face.masksToBounds = true
                face.contentsGravity = .resizeAspectFill
                button.layer?.addSublayer(face)
            }
            if kind == .account || kind == .space {
                initials.font = font
                initials.alignment = .center
                // Two wide initials overflow the tile as Slack's do, cut alike at both edges.
                (initials.cell as? CentredLineCell)?.centresOverflow = true
                initials.clipsToBounds = true
                initials.setAccessibilityElement(false)
                initials.cell?.setAccessibilityElement(false)
                button.addSubview(initials)
            }
            ring.fillColor = nil
            ring.lineWidth = measure.ringWidth
            if kind == .space {
                button.layer?.insertSublayer(ring, at: 0)
            } else {
                button.layer?.addSublayer(ring)
            }
            // Slack's workspace icons, the account's and a space's, carry the same thin edge.
            if kind == .account || kind == .space {
                edge.fillColor = nil
                edge.lineWidth = 1
                button.layer?.addSublayer(edge)
            }
            dot.isHidden = true
            button.layer?.addSublayer(dot)
            cover.isHidden = true
            button.layer?.addSublayer(cover)
            if kind == .create {
                plus.contentsGravity = .center
                button.layer?.addSublayer(plus)
            }
            focus.fillColor = nil
            focus.lineWidth = Self.focusWidth
            focus.isHidden = true
            button.layer?.addSublayer(focus)
            button.focusRingType = .none
        }

        /// Uses the native glyph and supplies the layers for the current state in one paint pass.
        package func paint(_ state: State, colours: Colours, image: NSImage? = nil) {
            // A tile's state shows whole in the frame it changes: its own sublayers (the ring, the plate, the mark, the
            // cover, the halo) take no implicit fade (DECISIONS.md, Motion).
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let layer = button.layer
            button.image = kind == .tab ? image : nil
            button.contentTintColor = kind == .tab ? colours.glyph : nil
            switch kind {
            case .tab:
                // A press shows the hover fill, never the chosen square: what is chosen changes with the content, in
                // one frame, not on the press (DECISIONS.md, Motion).
                layer?.backgroundColor = state.selected ? colours.selected.cgColor : state.hovered || state.pressed ? colours.hover.cgColor : nil
            case .account:
                layer?.backgroundColor = colours.account.cgColor
                initials.textColor = colours.initials
            case .space:
                face.backgroundColor = state.photo ? nil : colours.account.cgColor
                initials.textColor = colours.initials
            case .create:
                layer?.backgroundColor = (state.selected ? colours.selected : colours.create).cgColor
                plus.contents = Self.tinted(image, colours.glyph)
                plus.contentsScale = layer?.contentsScale ?? 2
            case .profile:
                break
            }
            ring.strokeColor =
                kind == .space ? (state.selected ? colours.spaceRing.cgColor : nil)
                : (kind == .account || kind == .profile) && (state.hovered || state.menuOpen) ? colours.hover.cgColor : nil
            ring.fillColor = nil
            edge.strokeColor = colours.accountEdge
            dot.fillColor = colours.dot.cgColor
            dot.isHidden = !state.unread
            cover.fillColor = colours.hover.cgColor
            cover.isHidden = !(kind == .create && state.hovered || kind == .space && state.pressed)
            focus.strokeColor = colours.glyph.cgColor
            focus.isHidden = !state.focused
            let edge = kind == .tab && state.selected ? colours.selectedEdge : nil
            layer?.borderWidth = edge == nil ? 0 : 1
            layer?.borderColor = edge
        }

        /// Replaces the space picture, or clears it when the monogram returns.
        package func setPhoto(_ image: CGImage?) {
            face.contents = image
        }

        /// Places the overlay, outlines, mark and monogram within the native button's current bounds.
        package func place(unread: Bool, unreadFrame: CGRect? = nil) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let bounds = button.bounds
            placeUnreadDot(in: unread ? unreadFrame ?? dotFrame : nil)
            // The whole tile, so the label's cell puts the initials' capitals on the tile's middle (`CentredLineCell`;
            // centring the label's own line box put them 0.78 pt low).
            // Past the cell's own padding, so two wide initials such as "OW" are never clipped inside the tile.
            initials.frame = bounds.insetBy(dx: -Self.ringGap, dy: 0)
            face.frame = bounds
            cover.frame = bounds
            cover.path = outline(bounds)
            edge.frame = bounds
            edge.path = Self.rounded(bounds.insetBy(dx: -0.5, dy: -0.5), radius: measure.radius + 0.5)
            plus.bounds = bounds
            plus.position = CGPoint(x: bounds.midX, y: bounds.midY)
            let focusOutset = Self.ringGap + Self.focusWidth / 2
            focus.frame = bounds
            focus.path = outline(bounds.insetBy(dx: -focusOutset, dy: -focusOutset), outset: focusOutset)
            // The chosen space's ring is the account ring, as Slack rings its chosen workspace.
            let halfStroke = measure.ringWidth / 2
            let outset = Self.ringGap + halfStroke
            ring.lineWidth = measure.ringWidth
            ring.path = Self.rounded(bounds.insetBy(dx: -outset, dy: -outset), radius: measure.ringRadius - halfStroke)
        }

        /// Moves the unread mark clear of the viewport edge while its tile remains visible.
        package func placeUnreadDot(in frame: CGRect?) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dot.frame = button.bounds
            let path = CGMutablePath()
            if let frame { path.addEllipse(in: frame) }
            dot.path = path
            CATransaction.commit()
        }

        /// The unread mark's frame in the button's own coordinate system.
        package var dotFrame: CGRect {
            let bounds = button.bounds
            let offset = Self.dotOffset
            let x = bounds.maxX + offset.x
            let y = button.isFlipped ? bounds.minY - offset.y : bounds.maxY + offset.y
            let side = Self.dotSide
            return CGRect(x: x - side / 2, y: y - side / 2, width: side, height: side)
        }

        /// A mark pill stands above and past the button's top trailing corner, where Slack's rail sets its badge.
        package func badgeFrame(size: CGSize) -> CGRect {
            let bounds = button.bounds
            let reach = Self.badgeReach
            let top = button.isFlipped ? bounds.minY - reach.above : bounds.maxY + reach.above - size.height
            return CGRect(x: bounds.maxX + reach.past - size.width, y: top, width: size.width, height: size.height).integral
        }

        /// How far the badge's top edge stands above the tile and its trailing edge past it.
        private static let badgeReach = (above: CGFloat(4), past: CGFloat(6))

        /// Turns the create glyph for an opened or closed menu, with zero duration for Reduce Motion. A turn that replaces
        /// one still running starts from the angle that one shows at `now` on the media clock.
        package func turn(menuOpen: Bool, duration: TimeInterval, now: CFTimeInterval = MediaClock.now()) {
            guard kind == .create else { return }
            let angle: CGFloat = menuOpen ? -.pi / 4 : 0
            let from = displayedAngle(at: now)
            plus.removeAnimation(forKey: Self.turnKey)
            plus.setAffineTransform(CGAffineTransform(rotationAngle: angle))
            running = nil
            guard duration > 0 else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = from
            turn.toValue = angle
            turn.duration = duration
            turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
            plus.add(turn, forKey: Self.turnKey)
            running = (start: now, from: from, to: angle, duration: duration)
        }

        /// The angle the create glyph shows at `now`: along the running turn's ease-out curve, else its resting angle.
        package func displayedAngle(at now: CFTimeInterval) -> CGFloat {
            guard let running, plus.animation(forKey: Self.turnKey) != nil, running.duration > 0 else {
                return plusAngle
            }
            let elapsed = min(max((now - running.start) / running.duration, 0), 1)
            return running.from + (running.to - running.from) * CGFloat(Self.eased(elapsed))
        }

        /// The ease-out curve's progress at the fraction `x` of its time: the cubic Bézier's y where its x is `x`.
        private static func eased(_ x: Double) -> Double {
            let curve = easeOut
            /// One coordinate of the cubic Bézier from 0 to 1 through the inner control values `first` and `second`.
            func bezier(_ t: Double, _ first: Double, _ second: Double) -> Double {
                let u = 1 - t
                return 3 * u * u * t * first + 3 * u * t * t * second + t * t * t
            }
            var low = 0.0
            var high = 1.0
            for _ in 0..<40 {
                let middle = (low + high) / 2
                if bezier(middle, curve.x1, curve.x2) < x {
                    low = middle
                } else {
                    high = middle
                }
            }
            return bezier((low + high) / 2, curve.y1, curve.y2)
        }

        /// The current create animation, available to presentation checks.
        package var plusTurn: CAAnimation? { plus.animation(forKey: Self.turnKey) }
        /// The final angle of the create glyph.
        package var plusAngle: CGFloat {
            let transform = plus.affineTransform()
            return atan2(transform.b, transform.a)
        }
        /// The displayed cover colour, absent when the cover is hidden.
        package var coverFill: CGColor? { cover.isHidden ? nil : cover.fillColor }
        /// The visible hover ring stroke.
        package var ringStroke: CGColor? { ring.strokeColor }
        /// The monogram's displayed fill.
        package var faceFill: CGColor? { face.backgroundColor }
        /// The chosen space's ring's outer bounds, when a space shows it.
        package var plateBounds: CGRect? {
            guard kind == .space, ring.strokeColor != nil, let path = ring.path else { return nil }
            return path.boundingBoxOfPath.insetBy(dx: -ring.lineWidth / 2, dy: -ring.lineWidth / 2)
        }
        /// The focus outline visible around the tile.
        package var drawnFocusRing: (colour: CGColor?, bounds: CGRect)? {
            guard !focus.isHidden, let path = focus.path else { return nil }
            return (focus.strokeColor, path.boundingBoxOfPath.insetBy(dx: -focus.lineWidth / 2, dy: -focus.lineWidth / 2))
        }

        /// Reports the current selected plate from its actual painted colour.
        package func drawsChosen(_ colour: CGColor) -> Bool {
            if kind == .tab || kind == .create { return button.layer?.backgroundColor == colour }
            return kind == .space && ring.strokeColor == colour
        }

        /// A circle or rounded tile outline, with concentric radius outsets for the focus ring.
        private func outline(_ rect: CGRect, outset: CGFloat = 0) -> CGPath {
            guard kind == .create else { return Self.rounded(rect, radius: measure.radius + outset) }
            let path = CGMutablePath()
            path.addEllipse(in: rect)
            return path
        }

        /// Draws a clamped circular-corner shape in the supplied coordinates.
        private static func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
            let path = CGMutablePath()
            let clamped = max(0, min(radius, min(rect.width, rect.height) / 2))
            path.addRoundedRect(in: rect, cornerWidth: clamped, cornerHeight: clamped)
            return path
        }

        /// Resolves the create mark into the backing layer's ink.
        private static func tinted(_ image: NSImage?, _ colour: NSColor) -> NSImage? {
            guard let image else { return nil }
            // The ink's alpha goes into the coverage, so a translucent ink leaves none of the template's black.
            return NSImage(size: image.size, flipped: false) { @Sendable rect in
                image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: colour.alphaComponent)
                colour.withAlphaComponent(1).set()
                rect.fill(using: .sourceAtop)
                return true
            }
        }
    }
}
