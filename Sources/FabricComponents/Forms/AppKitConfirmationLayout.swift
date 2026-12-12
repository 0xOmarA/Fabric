public import AppKit

/// The measured rich confirmation inside a conversation (DESIGN.md C68).
nonisolated package struct AppKitConfirmationLayout: Equatable {
    /// The card's fixed measure.
    package static let width: CGFloat = 520
    /// The inset at either side of the title, preview and actions.
    package static let inset: CGFloat = 24
    /// The radius of the confirmation card.
    package static let radius: CGFloat = 8
    /// The title starts this far from the card's top.
    private static let titleTop: CGFloat = 20.5
    /// Extra vertical space around the title's ink.
    private static let titleExtra: CGFloat = 2
    /// Room at the title's trailing edge for Close.
    private static let titleClearance: CGFloat = 36
    /// Space below the title before the question.
    private static let questionGap: CGFloat = 20.5
    /// Space below the question before the preview.
    private static let previewGap: CGFloat = 18
    /// Space between the cancel and confirm actions.
    private static let actionGap: CGFloat = 12
    /// Space under the action row.
    private static let bottomInset: CGFloat = 21
    /// Space between the preview and the action row.
    private static let actionTop: CGFloat = 20
    /// How far Close reaches into the trailing inset.
    private static let closeOutset: CGFloat = 4
    /// How far Close sits above the title's middle.
    private static let closeRise: CGFloat = 1.5

    /// The question and preview use this width.
    package static var contentWidth: CGFloat { width - inset * 2 }

    /// The visible title.
    package let title: CGRect
    /// The question the user must answer.
    package let sentence: CGRect
    /// The bordered preview.
    package let preview: CGRect
    /// The preceding Cancel action.
    package let cancel: CGRect
    /// The trailing destructive action.
    package let delete: CGRect
    /// The close hit target beside the title.
    package let close: CGRect
    /// The fitted card height.
    package let height: CGFloat

    /// Places the existing controls and measured text from top to bottom.
    @MainActor
    package init(
        titleInkHeight: CGFloat, questionHeight: CGFloat, previewHeight: CGFloat, cancellation: CGSize, confirmation: CGSize, width: CGFloat = Self.width
    ) {
        let measure = max(width - Self.inset * 2, 1)
        let title = CGRect(x: Self.inset, y: Self.titleTop, width: measure - Self.titleClearance, height: titleInkHeight + Self.titleExtra)
        let sentence = CGRect(x: Self.inset, y: title.maxY + Self.questionGap, width: measure, height: questionHeight)
        let preview = CGRect(x: Self.inset, y: sentence.maxY + Self.previewGap, width: measure, height: previewHeight)
        let buttonTop = preview.maxY + Self.actionTop
        let delete = CGRect(x: preview.maxX - confirmation.width, y: buttonTop, width: confirmation.width, height: confirmation.height)
        let cancel = CGRect(x: delete.minX - Self.actionGap - cancellation.width, y: buttonTop, width: cancellation.width, height: cancellation.height)
        let closeSide = AppKitFormLayout.closeTarget
        self.title = title
        self.sentence = sentence
        self.preview = preview
        self.delete = delete
        self.cancel = cancel
        close = CGRect(x: preview.maxX + Self.closeOutset - closeSide, y: title.midY - closeSide / 2 - Self.closeRise, width: closeSide, height: closeSide)
        height = max(delete.maxY, cancel.maxY) + Self.bottomInset
    }
}

/// The confirmation card and action share the layout's measurements.
extension AppKitConfirmationLayout {
    /// The full-size confirmation action.
    package static let actionHeight: CGFloat = 36
    /// The action's title inset.
    package static let actionPadding: CGFloat = 12
    /// The smallest confirmation action.
    package static let minimumActionWidth: CGFloat = 80
    /// The action's rounded corners.
    package static let actionRadius: CGFloat = 8

    /// The close mark's measured size.
    package static let closeGlyphSize: CGFloat = 17
    /// The confirmation heading's size.
    package static let headingSize: CGFloat = 22
    /// The question and action title size.
    package static let bodySize: CGFloat = 15

    /// Fits the card using the actual displayed fonts and question.
    @MainActor
    package init(
        titleFont: NSFont, question: String, questionFont: NSFont, previewHeight: CGFloat, cancellation: CGSize, confirmation: CGSize, width: CGFloat = Self.width
    ) {
        let questionHeight = ceil((question as NSString).boundingRect(
            with: CGSize(width: max(width - 2 * Self.inset, 1), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], attributes: [.font: questionFont]
        ).height)
        self.init(
            titleInkHeight: ceil(titleFont.ascender - titleFont.descender), questionHeight: questionHeight, previewHeight: previewHeight,
            cancellation: cancellation, confirmation: confirmation, width: width)
    }

    /// Places the existing floating-card shadow behind the confirmation.
    @MainActor
    package static func cardShadow() -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowOffset = NSSize(width: 0, height: -6)
        shadow.shadowBlurRadius = 20
        return shadow
    }

    /// Draws the card, heading and question in the same frames used for hit testing and VoiceOver.
    @MainActor
    package func draw(
        in bounds: CGRect, heading: String, question: String, fonts: (heading: NSFont, question: NSFont), fill: NSColor, ink: NSColor
    ) {
        let card = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius)
        fill.setFill()
        card.fill()
        NSAttributedString(string: heading, attributes: [.font: fonts.heading, .foregroundColor: ink]).draw(in: title)
        NSAttributedString(string: question, attributes: [.font: fonts.question, .foregroundColor: ink]).draw(
            with: sentence, options: [.usesLineFragmentOrigin])
    }
}

/// The C68 confirmation action's outside focus treatment.
private final class AppKitConfirmationFocus {
    /// The crisp line separating the control from its halo.
    private let line = CAShapeLayer()
    /// The larger focus outline under the line.
    private let halo = ComponentFocusHaloLayer()

    /// Installs both decorations above the native button's face.
    init(on layer: CALayer?) {
        line.fillColor = nil
        line.lineWidth = ComponentSlackFocus.edge
        line.isHidden = true
        line.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer?.masksToBounds = false
        layer?.addSublayer(halo)
        layer?.addSublayer(line)
    }

    /// Follows the action's bounds and active keyboard focus.
    func place(in bounds: CGRect, ink: CGColor, focused: Bool) {
        let edge = ComponentSlackFocus.edge
        let radius = AppKitConfirmationLayout.actionRadius
        line.isHidden = !focused
        line.frame = bounds
        line.path = ComponentShapes.continuousRoundedRect(bounds.insetBy(dx: -edge / 2, dy: -edge / 2), radius: radius + edge / 2)
        line.strokeColor = ink
        halo.placeHalo(around: bounds.insetBy(dx: -edge, dy: -edge), radius: radius + edge, link: ink, shown: focused)
    }
}

/// A measured C68 action with the modal's keyboard policy and optional destructive focus halo.
open class AppKitConfirmationButton: ContentButtonView {
    /// The destructive action uses the custom focus treatment.
    private let isOutlined: Bool
    /// Resolves the focus colour in the current appearance.
    private let focusInk: (NSAppearance) -> NSColor
    /// The destructive action's focus decoration.
    private var focus: AppKitConfirmationFocus?
    /// The destructive action is first responder.
    package private(set) var showsSlackFocus = false {
        didSet { refreshFocus() }
    }

    /// Builds the native face with the caller's localized title and colours.
    package init(
        title: String, font: NSFont, outlined: Bool, focusInk: @escaping (NSAppearance) -> NSColor,
        colours: @escaping @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours
    ) {
        isOutlined = outlined
        self.focusInk = focusInk
        let edge = ComponentInsideEdgeLayer()
        let padding = AppKitConfirmationLayout.actionPadding
        let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
        let width = max(ContentButtonMetrics.fittedTitleWidth(title: textWidth, padding: padding), AppKitConfirmationLayout.minimumActionWidth)
        super.init(
            .title(title, font),
            metrics: ContentButtonMetrics(
                height: AppKitConfirmationLayout.actionHeight, radius: AppKitConfirmationLayout.actionRadius,
                padding: padding, outlineWidth: outlined ? ComponentSlackFocus.edge : 0, fixedWidth: width),
            edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.placeEdge(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: ContentButtonPalette(colours))
        focusRingType = outlined ? .exterior : .none
        if !outlined {
            focus = AppKitConfirmationFocus(on: layer)
        }
        setButtonType(.momentaryPushIn)
    }

    /// A confirmation installs its controls in code.
    public required init?(coder: NSCoder) { nil }

    /// The modal takes keyboard input irrespective of the global navigation setting.
    override public var acceptsFirstResponder: Bool { isEnabled }

    /// Marks a focused destructive action.
    override public func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { showsSlackFocus = !isOutlined }
        return accepted
    }

    /// Drops the focus treatment when another action takes over.
    override public func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { showsSlackFocus = false }
        return resigned
    }

    /// Keeps the outline aligned to the action's bounds.
    override public func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        refreshFocus()
    }

    /// Resolves the outline against the effective appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshFocus()
    }

    /// Applies the picture for the current size and focus.
    private func refreshFocus() {
        focus?.place(in: bounds, ink: focusInk(effectiveAppearance).cgColor, focused: showsSlackFocus)
    }
}
