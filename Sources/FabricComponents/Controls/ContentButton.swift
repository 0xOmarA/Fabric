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

    /// Uses the host's existing measurements for the button's role and density.
    package init(height: CGFloat, radius: CGFloat, padding: CGFloat, outlineWidth: CGFloat, fixedWidth: CGFloat? = nil) {
        self.height = height
        self.radius = radius
        self.padding = padding
        self.fixedWidth = fixedWidth
        self.outlineWidth = outlineWidth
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

    /// Resolves one reachable drawing state in the current appearance.
    package init(fill: NSColor?, ink: NSColor, edge: NSColor? = nil) {
        self.fill = fill
        self.ink = ink
        self.edge = edge
    }
}

/// The native C67 button. The button measures its face, configures its target, and paints the same face for text and icons.
/// The existing inside-edge helper is supplied as a layer so it can be shared by sheets and other controls.
open class ContentButtonView: ActionButtonView {
    /// Keeps the appearance resolver mutable without adding it to a native subclass's method table.
    private final class Palette {
        /// Resolves the button's current face.
        var colours: @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours

        /// Installs the initial appearance resolver.
        init(_ colours: @escaping @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours) {
            self.colours = colours
        }
    }

    /// The measured placement.
    package let metrics: ContentButtonMetrics
    /// The current typography or icon.
    private let content: ContentButtonLabel
    /// Sets the geometry and colour of the supplied decoration.
    private let placeEdge: (CGRect, ContentButtonMetrics, CGColor?) -> Void
    /// The colour resolver for the rendered state and native appearance.
    private let palette: Palette
    /// Whether the pointer is where the current button can be clicked.
    package private(set) var isHovering = false
    /// Whether the native button is tracking a press.
    package private(set) var isTrackingPress = false

    /// Configures the button's face and the action's first-click reach. Native target/action attaches separately.
    package init(
        _ content: ContentButtonLabel, metrics: ContentButtonMetrics, purpose: ContentButtonPurpose = .ordinary, reach: ActionButtonReach = .native,
        edgeLayer: CALayer? = nil, placeEdge: @escaping (CGRect, ContentButtonMetrics, CGColor?) -> Void = { _, _, _ in },
        colours: @escaping @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours
    ) {
        self.content = content
        self.metrics = metrics
        self.placeEdge = placeEdge
        palette = Palette(colours)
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
    package func setColours(_ colours: @escaping @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours) {
        palette.colours = colours
        applyLook()
    }

    /// A disabled button drops hover and press at the same time it drops its accessible action.
    override public var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovering = false
                isTrackingPress = false
            }
            applyLook()
        }
    }

    /// AppKit tells the component when the pointer is down inside the native tracking button.
    override public func highlight(_ flag: Bool) {
        super.highlight(flag)
        let pressed = flag && isEnabled
        guard pressed != isTrackingPress else {
            return
        }
        isTrackingPress = pressed
        applyLook()
    }

    /// VoiceOver dispatches through the same target and reports whether that target handled the action.
    override public func accessibilityPerformPress() -> Bool {
        isEnabled && sendAction(action, to: target)
    }

    /// Measures a text title and padding or the icon's square. The focus ring does not change the key target.
    override public var intrinsicContentSize: NSSize {
        switch content {
        case .title:
            NSSize(width: metrics.fixedWidth ?? (attributedTitle.size().width + 2 * metrics.padding).rounded(.up), height: metrics.height)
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

    /// Installs the face, edge and title in a single drawing path for both content types.
    private func applyLook() {
        let colours = palette.colours(effectiveAppearance, faceState, isEnabled)
        InteractionTreatmentLayer.placeFace(on: layer, geometry: InteractionGeometry(radius: metrics.radius, continuous: true), fill: colours.fill)
        layer?.borderWidth = 0
        placeEdge(bounds, metrics, colours.edge?.cgColor)
        contentTintColor = colours.ink
        if case .title(_, let font) = content {
            attributedTitle = NSAttributedString(
                string: title, attributes: [.font: font, .foregroundColor: colours.ink, .paragraphStyle: Self.centred])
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
