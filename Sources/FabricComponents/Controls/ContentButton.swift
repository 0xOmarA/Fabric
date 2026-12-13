public import AppKit

/// A reachable drawing state of a C67 text or icon action.
nonisolated package enum ButtonFaceState: CaseIterable, Hashable, Sendable {
    /// At rest.
    case rest
    /// The pointer is over the part of the action it can click.
    case hovered
    /// The native button is tracking a press.
    case pressed

    /// A momentary button uses the rest face for phases with no separate hover or press look.
    package init(interaction: InteractionState) {
        switch interaction.plate {
        case .hovered: self = .hovered
        case .pressed: self = .pressed
        case .rest, .selected, .selectedInactive, .disabled: self = .rest
        }
    }
}

/// The button's native Return policy (DESIGN C67).
nonisolated package enum ContentButtonPurpose: Sendable, Equatable {
    /// An ordinary action which uses mouse, Space and accessibility activation.
    case ordinary
    /// The default action, also invoked by Return.
    case defaultAction
    /// An irreversible action which requires explicit activation.
    case destructive
}

/// The content and spoken name of a C67 button.
package enum ContentButtonLabel {
    /// A title read by VoiceOver and drawn in the supplied font.
    case title(String, NSFont)
    /// A decorative symbol with a spoken name and matching help tooltip.
    case icon(NSImage?, String)
}

/// The dimensions of a measured C67 button variant.
package struct ContentButtonMetrics {
    /// The room photo card's compact edit action.
    package static let roomPhotoEditHeight: CGFloat = 22
    /// The height of the action face.
    package let height: CGFloat
    /// The radius of its continuous corners.
    package let radius: CGFloat
    /// The inset to either side of the text.
    package let padding: CGFloat
    /// The fixed width of a quiet square placement, when present.
    package let fixedWidth: CGFloat?
    /// The stroke drawn inside its face.
    package let outlineWidth: CGFloat
    /// Whether a quiet icon's focus ring follows this face's rounded outline.
    package let followsFaceFocusShape: Bool

    /// Measures the fitted title, optional leading item and both sides of native button padding.
    package static func fittedTitleWidth(title: CGFloat, leadingItem: CGFloat = 0, padding: CGFloat) -> CGFloat {
        (title + leadingItem + 2 * padding).rounded(.up)
    }

    /// Uses the host's existing measurements for the button's role and density.
    package init(height: CGFloat, radius: CGFloat, padding: CGFloat, outlineWidth: CGFloat, fixedWidth: CGFloat? = nil, followsFaceFocusShape: Bool = false) {
        self.height = height
        self.radius = radius
        self.padding = padding
        self.fixedWidth = fixedWidth
        self.outlineWidth = outlineWidth
        self.followsFaceFocusShape = followsFaceFocusShape
    }
}

/// The measured title button in the call window, docked call bar and ring prompt (DESIGN 3.25).
nonisolated package enum CallButtonMetrics {
    /// The ring and ended-window text buttons' corner radius.
    package static let radius: CGFloat = 6
    /// The ring and ended-window text buttons' font size.
    package static let titleSize: CGFloat = 14
    /// The Leave button's font size.
    package static let leaveTitleSize: CGFloat = 15
    /// The space between the call glyph and the button title.
    package static let glyphGap: CGFloat = 6
    /// The left and right padding inside the native button's target.
    package static let padding: CGFloat = 16
}

/// The native call action's title, optional glyph, measured reach and held fill (DESIGN 3.25.4).
package enum CallButtonFace {
    /// Installs the face with the palette and glyph supplied by the call placement.
    package static func show(
        on button: NSButton, title: String, glyph: NSImage?, font: NSFont, ink: NSColor, fill: NSColor, radius: CGFloat, pressed: Bool
    ) {
        button.isBordered = false
        button.wantsLayer = true
        button.imageHugsTitle = true
        button.font = font
        button.image = glyph
        button.imagePosition = glyph == nil ? .noImage : .imageLeading
        button.contentTintColor = ink
        let prefix = glyph == nil ? "" : " "
        button.attributedTitle = NSAttributedString(string: prefix + title, attributes: [.font: font, .foregroundColor: ink])
        button.alphaValue = button.isEnabled ? 1 : 0.5
        placeFill(on: button, colour: fill, radius: radius, pressed: pressed)
    }

    /// Adds one measured held step. Ordinary hover keeps the resting plate.
    package static func placeFill(on button: NSButton, colour: NSColor, radius: CGFloat, pressed: Bool) {
        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            InteractionTreatmentLayer.placeFace(
                on: button.layer, geometry: InteractionGeometry(radius: radius, continuous: true),
                fill: pressed && button.isEnabled ? CallPressed.darkened(colour) : colour)
        }
    }

    /// Fits the visible title, the optional leading glyph and both padding insets.
    package static func fittingWidth(of button: NSButton) -> CGFloat {
        let title = button.attributedTitle.string.trimmingCharacters(in: .whitespaces)
        let titleWidth = ceil((title as NSString).size(withAttributes: [.font: button.font as Any]).width)
        let glyphWidth = button.image.map { $0.size.width + CallButtonMetrics.glyphGap } ?? 0
        return ContentButtonMetrics.fittedTitleWidth(title: titleWidth, leadingItem: glyphWidth, padding: CallButtonMetrics.padding)
    }
}

/// The call action's held step keeps the original colour's alpha (DESIGN 3.25.4).
package enum CallPressed {
    /// The fraction of black added to a pressed face.
    package static let shade: CGFloat = 0.24

    /// Returns `colour` darkened in sRGB, with the same alpha.
    package static func darkened(_ colour: NSColor) -> NSColor {
        guard let srgb = colour.usingColorSpace(.sRGB) else {
            return colour
        }
        let keep = 1 - shade
        return NSColor(srgbRed: srgb.redComponent * keep, green: srgb.greenComponent * keep, blue: srgb.blueComponent * keep, alpha: srgb.alphaComponent)
    }
}

/// The palette and press feedback of a measured C67 button.
package struct ContentButtonColours {
    /// The backing plate, absent on a resting plain icon.
    package let fill: NSColor?
    /// The title or symbol.
    package let ink: NSColor
    /// The inside edge, if outlined.
    package let edge: NSColor?

    /// The color of the measured exterior focus ring, when supported by this placement.
    package let focus: NSColor?
    /// The opacity for this availability and role.
    package let opacity: CGFloat?
    /// Whether `ink` is already the title's colour while the button is disabled (a role such as `primaryDisabledText`,
    /// measured for contrast on its disabled fill), so the title is drawn in it as given and AppKit's own dimming of a
    /// disabled title (half its alpha) is not laid on top.
    package let keepsInkWhenDisabled: Bool

    /// Resolves one reachable drawing state in the current appearance.
    package init(
        fill: NSColor?, ink: NSColor, edge: NSColor? = nil, focus: NSColor? = nil, opacity: CGFloat? = nil, keepsInkWhenDisabled: Bool = false
    ) {
        self.fill = fill
        self.ink = ink
        self.edge = edge
        self.focus = focus
        self.opacity = opacity
        self.keepsInkWhenDisabled = keepsInkWhenDisabled
    }
}

/// Resolves a content button's colours on the main actor.
package final class ContentButtonPalette {
    /// The resolver used by a button as its interaction changes.
    fileprivate var resolve: @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours

    /// Captures the caller's appearance and interaction policy.
    package init(_ resolve: @escaping @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours) {
        self.resolve = resolve
    }
}

/// The native C67 button. The button measures its face, configures its target, and paints the same face for text and icons.
/// The existing inside-edge helper is supplied as a layer so it can be shared by sheets and other controls.
open class ContentButtonView: ActionButtonView {
    /// Whether the current palette gives the disabled title its final ink (`ContentButtonColours.keepsInkWhenDisabled`).
    package private(set) var keepsInkWhenDisabled = false
    /// The measured placement.
    package let metrics: ContentButtonMetrics
    /// The current typography or icon.
    private let content: ContentButtonLabel
    /// Sets the geometry and colour of the supplied decoration.
    private let placeEdge: (CGRect, ContentButtonMetrics, CGColor?) -> Void
    /// The button owns a palette whose resolution can follow row and appearance changes.
    private let palette: ContentButtonPalette
    /// Whether the pointer is where the current button can be clicked.
    package private(set) var isHovering = false
    /// Whether the native button is tracking a press.
    package private(set) var isTrackingPress = false

    /// The focus line and halo extend outside the button's alignment rectangle.
    package static let focusOutset = ComponentSlackFocus.edge + ComponentSlackFocus.halo
    /// Whether the button draws the optional exterior ring.
    package var showsExteriorFocus = false {
        didSet {
            guard showsExteriorFocus != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsLayout = true
            applyLook()
        }
    }
    /// The layer group installed the first time the placement displays a focus ring.
    private var focusLayers: (fill: CAShapeLayer, ring: CAShapeLayer, halo: ComponentFocusHaloLayer)?

    /// The visible button face excludes the focus decoration.
    package var faceBounds: CGRect {
        let inset = showsExteriorFocus ? Self.focusOutset : 0
        return bounds.insetBy(dx: inset, dy: inset)
    }

    /// Exterior focus preserves the button's fitted placement.
    override public var alignmentRectInsets: NSEdgeInsets {
        /// The focus outset on every side, or none without exterior focus.
        let inset = showsExteriorFocus ? Self.focusOutset : 0
        return NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
    }

    /// Configures the button's face and the action's first-click reach. Native target/action attaches separately.
    package init(
        _ content: ContentButtonLabel, metrics: ContentButtonMetrics, purpose: ContentButtonPurpose = .ordinary, reach: ActionButtonReach = .native,
        edgeLayer: CALayer? = nil, placeEdge: @escaping (CGRect, ContentButtonMetrics, CGColor?) -> Void = { _, _, _ in },
        palette: ContentButtonPalette
    ) {
        self.content = content
        self.metrics = metrics
        self.placeEdge = placeEdge
        self.palette = ContentButtonPalette(palette.resolve)
        super.init(frame: .zero)
        self.reach = reach
        isBordered = false
        bezelStyle = .regularSquare
        wantsLayer = true
        if let edgeLayer {
            layer?.addSublayer(edgeLayer)
        }
        switch content {
        case .title(let title, let font):
            self.title = title
            self.font = font
        case .icon(let image, let label):
            title = ""
            self.image = image
            imagePosition = .imageOnly
            setAccessibilityLabel(label)
            cell?.setAccessibilityLabel(label)
            toolTip = label
        }
        setDefaultAction(purpose == .defaultAction)
        setFrameSize(intrinsicContentSize)
        applyLook()
    }

    /// Creates a button from its colour resolver and presentation.
    package convenience init(
        _ content: ContentButtonLabel, metrics: ContentButtonMetrics, purpose: ContentButtonPurpose = .ordinary, reach: ActionButtonReach = .native,
        edgeLayer: CALayer? = nil, placeEdge: @escaping (CGRect, ContentButtonMetrics, CGColor?) -> Void = { _, _, _ in },
        colours: @escaping @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours
    ) {
        self.init(content, metrics: metrics, purpose: purpose, reach: reach, edgeLayer: edgeLayer, placeEdge: placeEdge, palette: ContentButtonPalette(colours))
    }

    /// Buttons are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The pressed face takes precedence over hover. A disabled button displays its rest face.
    package var faceState: ButtonFaceState {
        ButtonFaceState(interaction: InteractionState(isEnabled: isEnabled, isHovered: isHovering, isPressed: isTrackingPress))
    }

    /// An AppKit tracking route supplies whether the pointer can reach the action.
    package func setHovered(_ hovered: Bool) {
        let reachable = hovered && isEnabled
        guard reachable != isHovering else {
            return
        }
        isHovering = reachable
        applyLook()
    }

    /// Changes the palette in place when contrast or control context changes.
    package final func setColours(_ colours: @escaping @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours) {
        palette.resolve = colours
        applyLook()
    }

    /// Hears the button become available or unavailable, after its look changed (a sheet's default action drops its
    /// focus ring while disabled).
    package var onEnabledChange: (() -> Void)?

    /// The hover owner follows a held pointer when AppKit switches the highlighted part of a drag.
    package var onPressDrag: ((NSEvent) -> Void)?

    /// A disabled button drops hover and press at the same time it drops its accessible action.
    override public var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovering = false
                isTrackingPress = false
                if isHighlighted { isHighlighted = false }
            }
            applyLook()
            if isEnabled != oldValue { onEnabledChange?() }
        }
    }

    /// AppKit can start a press on the button and then track the pointer on its cell.
    override public var isHighlighted: Bool {
        didSet { followPress(isHighlighted) }
    }

    /// A drag outside and back in can change just the cell. Paint without sending another highlight to it.
    override public func updateCell(_ cell: NSCell) {
        super.updateCell(cell)
        if cell === self.cell { followPress(cell.isHighlighted) }
    }

    /// Programmatic highlights go through the same face as a native press.
    override public func highlight(_ flag: Bool) {
        super.highlight(flag)
        followPress(flag)
    }

    /// Changing the title during a repaint can cause another cell update.
    private func followPress(_ flag: Bool) {
        let pressed = flag && isEnabled
        guard pressed != isTrackingPress else {
            return
        }
        isTrackingPress = pressed
        if let event = NSApp?.currentEvent, event.type == .leftMouseDragged {
            onPressDrag?(event)
        }
        applyLook()
    }

    /// VoiceOver dispatches through the same target and reports whether that target handled the action.
    override public func accessibilityPerformPress() -> Bool {
        isEnabled && sendAction(action, to: target)
    }

    /// The profile's glyph control has the same visible outline and native keyboard focus shape.
    override public func drawFocusRingMask() {
        guard metrics.followsFaceFocusShape else {
            super.drawFocusRingMask()
            return
        }
        NSBezierPath(roundedRect: bounds, xRadius: metrics.radius, yRadius: metrics.radius).fill()
    }

    /// Focus uses the measured face where it replaces AppKit's default mask.
    override public var focusRingMaskBounds: NSRect {
        metrics.followsFaceFocusShape ? bounds : super.focusRingMaskBounds
    }

    /// Measures a text title and padding or the icon's square. The focus ring does not change the key target.
    override public var intrinsicContentSize: NSSize {
        switch content {
        case .title:
            NSSize(
                width: metrics.fixedWidth ?? ContentButtonMetrics.fittedTitleWidth(title: attributedTitle.size().width, padding: metrics.padding),
                height: metrics.height)
        case .icon:
            NSSize(width: metrics.fixedWidth ?? metrics.height, height: metrics.height)
        }
    }

    /// The inside edge follows new bounds.
    override public func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        applyLook()
    }

    /// Re-resolves its palette in the new effective appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Fits the visible decoration to a new alignment rectangle without changing the title.
    override public func layout() {
        super.layout()
        if showsExteriorFocus {
            placeDecoration(palette.resolve(effectiveAppearance, faceState, isEnabled))
        }
    }

    /// Places the button's fill and inside edge, then its optional exterior line and halo.
    private func placeDecoration(_ palette: ContentButtonColours) {
        let focus = showsExteriorFocus ? palette.focus : nil
        let geometry = InteractionGeometry(radius: metrics.radius, continuous: true)
        InteractionTreatmentLayer.placeFace(on: layer, geometry: geometry, fill: focus == nil ? palette.fill : nil)
        layer?.borderWidth = 0
        let face = faceBounds
        placeEdge(face, metrics, palette.edge?.cgColor)
        guard let focus else {
            focusLayers?.fill.isHidden = true
            focusLayers?.ring.isHidden = true
            focusLayers?.halo.isHidden = true
            return
        }
        let parts = focusLayers ?? makeFocusLayers()
        focusLayers = parts
        let radius = metrics.radius
        let line = ComponentSlackFocus.edge
        parts.fill.isHidden = false
        parts.fill.frame = bounds
        parts.fill.path = ComponentShapes.continuousRoundedRect(face, radius: radius)
        parts.fill.fillColor = palette.fill?.cgColor
        parts.ring.isHidden = false
        parts.ring.frame = bounds
        parts.ring.path = ComponentShapes.continuousRoundedRect(face.insetBy(dx: -line / 2, dy: -line / 2), radius: radius + line / 2)
        parts.ring.strokeColor = focus.cgColor
        parts.halo.placeHalo(around: face.insetBy(dx: -line, dy: -line), radius: radius + line, link: focus.cgColor, shown: true)
    }

    /// Installs the decoration below the button title for screen and offscreen rendering.
    private func makeFocusLayers() -> (fill: CAShapeLayer, ring: CAShapeLayer, halo: ComponentFocusHaloLayer) {
        let fill = CAShapeLayer()
        let ring = CAShapeLayer()
        let halo = ComponentFocusHaloLayer()
        for shape in [fill, ring] {
            shape.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        }
        ring.fillColor = nil
        ring.lineWidth = ComponentSlackFocus.edge
        layer?.insertSublayer(halo, at: 0)
        layer?.insertSublayer(fill, at: 1)
        layer?.insertSublayer(ring, at: 2)
        layer?.masksToBounds = false
        return (fill, ring, halo)
    }

    /// A glyph of `side` points before a title in its ink, `gap` points before the words, as Slack's pencil before Edit.
    package var leadingGlyph: (image: NSImage, side: CGFloat, gap: CGFloat)? {
        didSet {
            applyLook()
            invalidateIntrinsicContentSize()
        }
    }

    /// Resolves the measured face and title in each reachable state.
    private func applyLook() {
        let colours = palette.resolve(effectiveAppearance, faceState, isEnabled)
        placeDecoration(colours)
        keepsInkWhenDisabled = colours.keepsInkWhenDisabled
        if let opacity = colours.opacity { alphaValue = opacity }
        contentTintColor = colours.ink
        if case .title(_, let font) = content {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colours.ink, .paragraphStyle: Self.centred]
            let words = title.hasPrefix(Self.attachmentCharacter) ? String(title.dropFirst()) : title
            let shown = NSMutableAttributedString(string: words, attributes: attributes)
            if let glyph = leadingGlyph {
                let attachment = NSTextAttachment()
                // The gap is part of the attachment: a title's kern after an attachment is neither drawn nor measured.
                let width = glyph.side + glyph.gap
                attachment.image = Self.tinted(glyph.image, colours.ink, side: glyph.side, width: width)
                attachment.bounds = CGRect(x: 0, y: (font.ascender + font.descender - glyph.side) / 2, width: width, height: glyph.side)
                let lead = NSMutableAttributedString(attachment: attachment)
                lead.addAttributes(attributes, range: NSRange(location: 0, length: lead.length))
                shown.insert(lead, at: 0)
            }
            attributedTitle = shown
        }
    }

    /// The character an attachment stands on in a title.
    private static let attachmentCharacter = String(Character(UnicodeScalar(NSTextAttachment.character)!))

    /// `image` filled with `ink`, `side` points square at the leading end of a canvas `width` wide.
    private static func tinted(_ image: NSImage, _ ink: NSColor, side: CGFloat, width: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: width, height: side), flipped: false) { _ in
            let square = NSRect(x: 0, y: 0, width: side, height: side)
            image.draw(in: square)
            ink.set()
            square.fill(using: .sourceAtop)
            return true
        }
    }

    /// The centered label paragraph shared by all text faces.
    private static let centred: NSParagraphStyle = centredParagraph()

    /// Builds the typography for the centered native title.
    private static func centredParagraph() -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        return paragraph
    }
}

/// A content button's cell for a button whose disabled title has its own ink: like AppKit's, but such a title is drawn
/// in that ink, not dimmed again (DESIGN C67: a disabled primary title keeps 4.5:1 on its disabled fill). A button opts
/// in by naming it as its `cellClass`; the others keep AppKit's own cell and its layer-backed title.
package final class ContentButtonCell: NSButtonCell {
    /// Draws the button's own title, in its palette's ink, when the button keeps its ink while disabled (AppKit hands
    /// this method a copy it has already dimmed); otherwise as AppKit does.
    override package func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        guard !isEnabled, let button = controlView as? ContentButtonView, button.keepsInkWhenDisabled else {
            return super.drawTitle(title, withFrame: frame, in: controlView)
        }
        // Centred in the frame as AppKit centres an enabled title (N28F-1: drawn from the frame's top, a disabled Save's
        // word stood 6 pt above Cancel's); AppKit's own drawing would dim the kept ink again.
        let title = button.attributedTitle
        let height = title.boundingRect(with: CGSize(width: frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let line = CGRect(x: frame.minX, y: frame.minY + ((frame.height - height) / 2).rounded(), width: frame.width, height: height)
        title.draw(with: line, options: [.usesLineFragmentOrigin, .usesFontLeading])
        return line
    }
}
