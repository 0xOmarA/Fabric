package import AppKit

/// The pieces the room forms of DESIGN.md 3.15 to 3.18 share, in AppKit: Slack's modal anatomy (a 22 pt Bold title, the
/// close ×, the controls, the step at the footer's leading end and the buttons at its trailing end), its 36 pt bordered
/// field, its radio list with a grey line under each choice, and the switch row. Every colour is a role of DESIGN.md
/// 2.6 resolved in the view's own appearance, so one view draws light, dark and Increase Contrast alike.
///
/// ```swift
/// let name = FormKit.label("Name", font: FormKit.fieldLabelFont, ink: .bodyText)
/// ```
@MainActor
package enum FormKit {
    /// A field's label above it: 15 pt Bold, as Slack's dialogs label their fields and lists ("Name", "Visibility",
    /// `channel-management/005`, `006`).
    package static var fieldLabelFont: NSFont {
        FabricFont.font(size: 15, weight: .bold, design: .standard)
    }

    /// A row's help line: 13 pt, Slack's helper under a field (`channel-management/005`).
    package static var helpFont: NSFont {
        FabricFont.font(size: 13, weight: .regular, design: .standard)
    }

    /// Body text in a sheet: 15 pt, Slack's dialog text.
    package static var bodyFont: NSFont {
        FabricFont.font(size: 15, weight: .regular, design: .standard)
    }

    /// A choice's description under its label: 15 pt, as Slack's "Can only be viewed or joined by invitation"
    /// (`channel-management/006`).
    package static var descriptionFont: NSFont {
        FabricFont.font(size: 15, weight: .regular, design: .standard)
    }

    /// Secondary text: 13 pt.
    package static var inputFont: NSFont {
        FabricFont.font(size: 18, weight: .regular, design: .standard)
    }

    /// The text of a dialog's field, Slack's 18 pt input text (`channel-management/005`).
    package static var metaFont: NSFont {
        FabricFont.font(size: 13, weight: .regular, design: .standard)
    }

    /// The space a list reserves at its trailing edge for either style of regular scroller.
    static let listScrollerWidth = max(
        NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay),
        NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    )

    /// A non-editable label of `text` in `font` and `ink`, wrapping over at most `lines` lines (0 for any number).
    package static func label(_ text: String, font: NSFont, ink: ColourRole, lines: Int = 1) -> NSTextField {
        let label = lines == 1 ? NSTextField(labelWithString: text) : NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = FabricColor.color(ink)
        label.maximumNumberOfLines = lines
        label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        label.isSelectable = false
        label.drawsBackground = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    /// A label whose text runs are styled: `parts` in order, each with its own font and ink.
    package static func label(parts: [(String, NSFont, ColourRole)], lines: Int = 1) -> NSTextField {
        let text = NSMutableAttributedString()
        for (string, font, ink) in parts {
            text.append(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: FabricColor.color(ink)]))
        }
        let label = lines == 1 ? NSTextField(labelWithAttributedString: text) : NSTextField(wrappingLabelWithString: "")
        if lines != 1 {
            label.attributedStringValue = text
        }
        label.maximumNumberOfLines = lines
        label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        label.isSelectable = false
        label.drawsBackground = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    /// An SF Symbol of `name` at `size` in `ink`, as an image view sized to the symbol. A form's symbol sits beside the
    /// words that say what it shows (a switch's title, a field, a name), so VoiceOver never reads it: it would read the
    /// symbol's built-in words ("lock", "Checkmark in a shield"), which DESIGN.md 3.32.3 keeps out.
    package static func symbol(_ name: SymbolName, size: CGFloat, weight: FontWeight = .regular, ink: ColourRole) -> NSImageView {
        let view = NSImageView()
        view.hideFromVoiceOver()
        view.image = FabricSymbol.image(SymbolUse(name, size, weight))
        view.contentTintColor = FabricColor.color(ink)
        view.imageScaling = .scaleNone
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        return view
    }

    /// A dialog's footer button (Next, Back, Create, Add, Save Changes, Join, Ask to Join, Join All): Slack's medium
    /// button, 36 pt tall, its title in 15 pt Bold 12 pt in, at least 80 pt wide (`channel-management/005`, `006`, `016`).
    package static func dialogButton(_ title: String, style: ContentButtonStyle) -> FormButton {
        button(title, style: style, height: dialogButtonHeight, minimumWidth: dialogButtonMinimumWidth, font: dialogButtonFont)
    }

    /// A dialog footer button's height.
    package static let dialogButtonHeight: CGFloat = 36
    /// A dialog footer button's least width.
    package static let dialogButtonMinimumWidth: CGFloat = 80
    /// A dialog footer button's title: 15 pt Bold.
    package static var dialogButtonFont: NSFont {
        FabricFont.font(size: 15, weight: .bold, design: .standard)
    }

    /// The white title of a confirm dialog's filled primary button (Quit Anyway, a question's red or green button): 15 pt
    /// Semibold, as Slack's white "Delete" on its red fill reads lighter than the Bold "Cancel" beside it
    /// (`states/046`, `states/059`).
    package static var dialogFilledFont: NSFont {
        FabricFont.font(size: 15, weight: .semibold, design: .standard)
    }

    /// A confirm dialog's filled primary button of `style` (green or destructive): `dialogButton`'s size with
    /// `dialogFilledFont`.
    package static func dialogFilledButton(_ title: String, style: ContentButtonStyle) -> FormButton {
        button(title, style: style, height: dialogButtonHeight, minimumWidth: dialogButtonMinimumWidth, font: dialogFilledFont)
    }

    /// A content button of `style` ([C67]) at `height`, wide enough for its title and at least `minimumWidth`, its title
    /// in `font` (the style's when nil).
    package static func button(_ title: String, style: ContentButtonStyle, height: CGFloat = 28, minimumWidth: CGFloat = 0, font: NSFont? = nil) -> FormButton {
        let button = FormButton(title: title, style: style, font: font)
        button.translatesAutoresizingMaskIntoConstraints = false
        let width = max(minimumWidth, button.intrinsicContentSize.width)
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: height),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: width),
        ])
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }

    /// The window showing `view`, found among the app's windows (a view's own `window` is an unowned reference).
    package static func window(of view: NSView) -> NSWindow? {
        NSApp?.windows.first { window in
            window.contentView.map { view.isDescendant(of: $0) } ?? false
        }
    }

    /// A vertical stack of `views`, leading-aligned, `spacing` apart.
    package static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    /// A horizontal stack of `views`, centred on one line, `spacing` apart.
    package static func row(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    /// Makes every view of `stack` as wide as the stack.
    package static func fillWidth(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    /// The space between a field's label and the field: Slack's dialogs put the field's edge 22 pt under the label's
    /// baseline (`channel-management/005`'s "Name", 44 px in the side-by-sides at 2x), which a 15 pt label line ends 3 pt
    /// under.
    package static let labelGap: CGFloat = 19

    /// The space between a dialog's title (or its subtitle) and the body: Slack's first label's cap sits 33 pt under the
    /// title's baseline (`channel-management/005`, 66 px at 2x).
    package static let titleGap: CGFloat = 24

    /// Add People's space between its title and the field: Slack's "Add people to" dialog puts the field's edge 35 pt under
    /// the title's baseline (`channel-management/016`, 70 px at 2x), farther than a labelled dialog's first label.
    package static let addPeopleTitleGap: CGFloat = 30

    /// A label over `field`, `labelGap` apart and as wide as the column, with `after` under the field `spacing` apart. A
    /// text box under the label reads the label's words ("Name"), not its example placeholder ("e.g. Design Review"),
    /// which VoiceOver reads as the placeholder it is (DESIGN.md 3.32.3).
    package static func labelled(_ title: String, _ field: NSView, after: [NSView] = [], spacing: CGFloat = 8) -> NSStackView {
        (field as? FormTextBox)?.field.setVoiceOverLabel(title)
        let stack = Self.column([Self.label(title, font: fieldLabelFont, ink: .bodyText), field] + after, spacing: spacing)
        stack.setCustomSpacing(labelGap, after: stack.arrangedSubviews[0])
        fillWidth(stack)
        return stack
    }

    /// A clear spacer `height` tall.
    package static func gap(_ height: CGFloat) -> NSView {
        let view = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        return view
    }
}

/// A content button of [C67] for autolayout forms: the look of `ContentButton` (the style's fill, 1 pt `controlEdge`,
/// radius and Semibold title; `ContentButtonLook`'s hover and pressed fills: `rowHover` while hovered and one step more
/// while pressed on an outlined or plain button, a filled button a step darker on hover and two while pressed), applied
/// when the appearance, the hover, the press or the size changes and never from a frame change alone, so a layout pass
/// that sets its frame does not start another. The hover follows `PointerHover`, so it shows only where a click would
/// reach the button (never under a scrim or a card over it), and the pointing hand follows `PointerHand`. A disabled
/// green button is Slack's disabled primary, `primaryDisabledFill` under a `primaryDisabledText` title; others dim; a
/// disabled button takes no hover. A dialog's primary button can draw Slack's focus ring round it (`drawsFocusRing`),
/// and draws it while it holds the keyboard or nothing else in its window does (`ringFollowsFocus`).
package class FormButton: NSButton, PointerHoverable {
    /// The style.
    package let style: ContentButtonStyle
    /// The title's font.
    package let titleFont: NSFont
    /// The title's or symbol's role.
    package let ink: ColourRole
    /// Whether the pointer is over the button where a click would reach it.
    package private(set) var isHovered = false {
        didSet { if isHovered != oldValue { applyLook() } }
    }
    /// Whether the mouse is down on the button: the cell's tracking highlights it.
    package private(set) var isPressed = false {
        didSet { if isPressed != oldValue { applyLook() } }
    }
    /// The hover: only where the pointer is over the button and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the button acts.
    package let pointerHand = PointerHand()
    /// Whether the button draws Slack's focus ring as the keyboard focus says (a dialog's primary button, opening
    /// focused): while it holds the keyboard, or while nothing else in its window does (no other control, no text being
    /// typed), so the dialog's default reads as focused and the ring moves off it as soon as Tab moves the keyboard to
    /// another control. It draws no system ring then.
    package var ringFollowsFocus = false {
        didSet {
            guard ringFollowsFocus != oldValue else {
                return
            }
            focusRingType = ringFollowsFocus ? .none : .default
            followFocus()
        }
    }
    /// The window's first responder, followed while the ring follows focus.
    private var focusObservation: NSKeyValueObservation?
    /// Whether the button's row is hovered and the button turns green for it (3.16.1: a directory row's Join, Ask to
    /// Join and Ask Again fill `primaryGreen` with `onPrimary` text while their row is hovered): an outlined button is then
    /// drawn as a green one, with the green button's hover and pressed looks. A disabled button stays as it is.
    package var litByRow = false {
        didSet { if litByRow != oldValue { applyLook() } }
    }
    /// The 1 pt edge.
    private let edgeLayer = InsideEdgeLayer()
    /// Whether the button does something other people see at once (sends an invitation, creates a room, saves a room
    /// setting, confirms a prompt that does), so a first click from another app only brings the window forward
    /// (`FirstClick.swift`).
    package var refusesFirstClick = false
    /// Whether the button draws Slack's focus ring round it, as Slack's confirm dialogs open with their primary button
    /// focused (`states/046`, `states/048`, `states/051`): `SlackFocus`'s 1 pt `link` line just outside the button and
    /// its 4 pt halo outside that. The ring lies outside the button's alignment rectangle, so layout places the button
    /// where it stands without one.
    package var drawsFocusRing = false {
        didSet {
            guard drawsFocusRing != oldValue else {
                return
            }
            invalidateIntrinsicContentSize()
            applyLook()
        }
    }
    /// The fill while the ring shows, drawn inside the ring's room.
    private let fillLayer = CAShapeLayer()
    /// The ring's 1 pt line.
    private let ringLayer = CAShapeLayer()
    /// The ring's halo.
    private let haloLayer = FocusHaloLayer()

    /// How far the focus ring reaches past the button: its line and its halo.
    package static let focusRingOutset = SlackFocus.edge + SlackFocus.halo

    /// A text button of `style`, its title in `font` (the style's when nil).
    package init(title: String, style: ContentButtonStyle, font: NSFont? = nil) {
        self.style = style
        ink = style.ink
        titleFont = font ?? style.font
        super.init(frame: .zero)
        self.title = title
        configure()
    }

    /// A symbol-only plain button in `ink`, labelled for VoiceOver and the tooltip.
    package init(symbol: SymbolUse, label: String, ink: ColourRole = ContentButtonStyle.plain.ink) {
        style = .plain
        self.ink = ink
        titleFont = style.font
        super.init(frame: .zero)
        title = ""
        image = FabricSymbol.image(symbol)
        imagePosition = .imageOnly
        setVoiceOverLabel(label)
        toolTip = label
        configure()
    }

    /// Buttons are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The style's metrics and the hover area.
    private func configure() {
        isBordered = false
        bezelStyle = .regularSquare
        wantsLayer = true
        for ring in [fillLayer, ringLayer] {
            ring.isHidden = true
            ring.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        }
        ringLayer.fillColor = nil
        ringLayer.lineWidth = SlackFocus.edge
        // In list order under the title: captures draw sublayers in list order, whatever their `zPosition`.
        layer?.insertSublayer(haloLayer, at: 0)
        layer?.insertSublayer(fillLayer, at: 1)
        layer?.insertSublayer(ringLayer, at: 2)
        layer?.masksToBounds = false
        layer?.addSublayer(edgeLayer)
        font = titleFont
        pointerHover.install(on: self)
        pointerHand.install(on: self)
        applyLook()
    }

    /// Shows or drops the hover look as the pointer hover changed; a disabled button takes none.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// The cell's tracking highlights or unhighlights the button: the pressed look follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// The state the button draws: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// The button joined a window: the ring follows that window's first responder.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        followFocus()
    }

    /// Follows the window's first responder while the ring follows focus, and draws the ring as it says now.
    private func followFocus() {
        focusObservation = nil
        guard ringFollowsFocus else {
            return
        }
        if let window = FormKit.window(of: self) {
            focusObservation = window.observe(\.firstResponder, options: []) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateFocusRing() }
            }
        }
        updateFocusRing()
    }

    /// The ring shows while the button holds the keyboard or nothing else in its window does: another view holding it
    /// (another control, or the field editor of text being typed) takes the ring off; the window itself holding it does not.
    private func updateFocusRing() {
        guard ringFollowsFocus else {
            return
        }
        let responder = FormKit.window(of: self)?.firstResponder as? NSView
        drawsFocusRing = responder == nil || responder === self
    }

    /// The title's width plus the padding, at the style's height; a plain button is square.
    override package var intrinsicContentSize: NSSize {
        guard style != .plain else {
            return NSSize(width: style.height, height: style.height)
        }
        return NSSize(width: (NSAttributedString(string: title, attributes: [.font: titleFont]).size().width + 2 * style.padding).rounded(.up), height: style.height)
    }

    /// The room the focus ring takes on each side: its outset while it shows, else none.
    private var ringRoom: CGFloat {
        drawsFocusRing ? Self.focusRingOutset : 0
    }

    /// The button inside the focus ring's room while it shows.
    override package var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: ringRoom, left: ringRoom, bottom: ringRoom, right: ringRoom)
    }

    /// The button's own shape: its bounds, less the focus ring's room while it shows.
    package var surface: CGRect {
        bounds.insetBy(dx: ringRoom, dy: ringRoom)
    }

    /// Places the edge along the new bounds.
    override package func layout() {
        super.layout()
        placeEdge()
    }

    /// Re-resolves the colours.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyLook()
    }

    /// Dims while disabled; a disabled button drops its hover.
    override package var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
            }
            if isEnabled != oldValue {
                applyLook()
            }
        }
    }

    /// The appearance the button's colours resolve in.
    private var designAppearance: DesignAppearance {
        DesignAppearance(effectiveAppearance)
    }

    /// The style the button draws now: green while its row lights an enabled outlined button, else its own.
    package var drawnStyle: ContentButtonStyle {
        litByRow && isEnabled && style.hasEdge ? .green : style
    }

    /// The edge and, while it shows, the focus ring and the fill inside it, in the current appearance.
    private func placeEdge() {
        let appearance = designAppearance
        let shape = surface
        edgeLayer.place(
            in: shape, radius: style.radius, width: drawnStyle.hasEdge ? 1 : 0, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        fillLayer.isHidden = !drawsFocusRing
        ringLayer.isHidden = !drawsFocusRing
        guard drawsFocusRing else {
            haloLayer.place(around: shape, radius: style.radius, link: nil, shown: false)
            return
        }
        let link = FabricColor.resolved(.link, in: appearance).color.cgColor
        fillLayer.frame = bounds
        fillLayer.path = Shapes.continuousRoundedRect(shape, radius: style.radius)
        fillLayer.fillColor = fillColour(in: appearance)?.cgColor
        ringLayer.frame = bounds
        let line = SlackFocus.edge
        ringLayer.path = Shapes.continuousRoundedRect(shape.insetBy(dx: -line / 2, dy: -line / 2), radius: style.radius + line / 2)
        ringLayer.strokeColor = link
        haloLayer.place(around: shape.insetBy(dx: -line, dy: -line), radius: style.radius + line, link: link, shown: true)
    }

    /// The fill role now: Slack's disabled primary, `rowHover` while hovered or pressed on an outlined or plain button,
    /// else the style's (a filled button darkens its own role, `fillColour`).
    package var fill: ColourRole? {
        let disabledPrimary = !isEnabled && style == .green
        let drawn = drawnStyle
        return disabledPrimary ? .primaryDisabledFill : lookState != .rest && (drawn.hasEdge || drawn == .plain) ? .rowHover : drawn.fill
    }

    /// The fill drawn now in `appearance`: Slack's disabled primary, else `ContentButtonLook`'s fill of the style in the
    /// state the button draws.
    package func fillColour(in appearance: DesignAppearance) -> NSColor? {
        guard isEnabled || style != .green else {
            return FabricColor.resolved(.primaryDisabledFill, in: appearance).color
        }
        return ContentButtonLook.fill(of: drawnStyle, in: isEnabled ? lookState : .rest, appearance: appearance)
    }

    /// Applies the fill, edge, radius and title colour.
    private func applyLook() {
        let appearance = designAppearance
        layer?.cornerRadius = drawsFocusRing ? 0 : style.radius
        layer?.cornerCurve = .continuous
        let disabledPrimary = !isEnabled && style == .green
        // While the ring shows, the fill is drawn inside its room by `fillLayer`.
        layer?.backgroundColor = drawsFocusRing ? nil : fillColour(in: appearance)?.cgColor
        alphaValue = isEnabled || disabledPrimary ? 1 : 0.45
        placeEdge()
        let colour = FabricColor.resolved(disabledPrimary ? .primaryDisabledText : drawnStyle == style ? ink : drawnStyle.ink, in: appearance).color
        contentTintColor = colour
        if !title.isEmpty {
            attributedTitle = NSAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: colour, .paragraphStyle: Self.centred])
        }
    }

    /// A centred paragraph.
    private static let centred: NSParagraphStyle = centredParagraph()

    /// Builds the centred paragraph.
    private static func centredParagraph() -> NSParagraphStyle {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        return centred
    }
}

/// A flipped, layer-backed view that paints a fill, a 1 pt inside edge and a radius from colour roles, resolved in the
/// view's own appearance whenever it draws, so it follows light, dark and Increase Contrast.
package class FormSurfaceView: NSView {
    /// The fill, nil for none.
    package var fill: ColourRole? {
        didSet { if fill != oldValue { needsDisplay = true } }
    }
    /// The 1 pt edge, nil for none.
    package var edge: ColourRole? {
        didSet { if edge != oldValue { needsDisplay = true } }
    }
    /// The edge's width.
    package var edgeWidth: CGFloat = 1 {
        didSet { if edgeWidth != oldValue { needsDisplay = true } }
    }
    /// The corner radius.
    package var radius: CGFloat {
        didSet { if radius != oldValue { needsDisplay = true } }
    }
    /// The display options' contrast, which Fabric's own colours follow.
    package var contrast: ContrastSetting = .standard {
        didSet { if contrast != oldValue { needsDisplay = true } }
    }
    /// The edge, drawn inside the bounds.
    private let edgeLayer = InsideEdgeLayer()
    /// Room around the surface for Slack's focus halo (`SlackFocus.halo`), 0 for none: the frame reaches that far past
    /// the surface on every side while layout places the surface itself (the alignment rectangle), so the halo is drawn
    /// inside the view's bounds, where every capture of the view draws it.
    package private(set) var haloOutset: CGFloat = 0
    /// The fill of a surface with a halo outset, drawn inside the outset.
    private let fillLayer = CAShapeLayer()
    /// The halo, shown while `showsHalo`.
    private let haloLayer = FocusHaloLayer()
    /// Whether the focus halo shows.
    package var showsHalo = false {
        didSet { if showsHalo != oldValue { needsDisplay = true } }
    }

    /// A surface of `fill` and `edge` with corners of `radius`.
    package init(fill: ColourRole?, edge: ColourRole?, radius: CGFloat) {
        self.fill = fill
        self.edge = edge
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(edgeLayer)
        translatesAutoresizingMaskIntoConstraints = false
    }

    /// Surfaces are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The surface paints its layer.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// Makes room for Slack's focus halo around the surface (fields and boxes that take focus).
    package func reserveHaloRoom() {
        haloOutset = SlackFocus.halo
        fillLayer.zPosition = -2
        fillLayer.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
        /* First in the layer's list: captures draw sublayers in list order, whatever their `zPosition`, so the fill
           stays under the edge and the field. */
        layer?.insertSublayer(haloLayer, at: 0)
        layer?.insertSublayer(fillLayer, at: 0)
        layer?.masksToBounds = false
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// The surface inside the halo room.
    override package var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: haloOutset, left: haloOutset, bottom: haloOutset, right: haloOutset)
    }

    /// The appearance the surface's colours resolve in.
    package var designAppearance: DesignAppearance {
        DesignAppearance(effectiveAppearance, contrast: contrast)
    }

    /// Paints the fill, the edge and the radius, and the halo while it shows.
    override package func updateLayer() {
        let appearance = designAppearance
        let surface = bounds.insetBy(dx: haloOutset, dy: haloOutset)
        let fillColour = fill.map { FabricColor.resolved($0, in: appearance).color.cgColor }
        if haloOutset > 0 {
            layer?.backgroundColor = nil
            fillLayer.frame = bounds
            fillLayer.path = Shapes.continuousRoundedRect(surface, radius: radius)
            fillLayer.fillColor = fillColour
            haloLayer.place(around: surface, radius: radius, link: FabricColor.resolved(.link, in: appearance).color.cgColor, shown: showsHalo)
        } else {
            layer?.cornerRadius = radius
            layer?.cornerCurve = .continuous
            layer?.backgroundColor = fillColour
        }
        edgeLayer.place(in: surface, radius: radius, width: edge == nil ? 0 : edgeWidth, colour: edge.map { FabricColor.resolved($0, in: appearance).color.cgColor })
    }

    /// Repaints at a new size.
    override package func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsDisplay = true
        }
    }

    /// Repaints in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Slack's bordered field ([C69], `channel-management/005`): 45.5 pt tall, radius 8, a 1 pt `controlEdge`, and while
/// editing Slack's focus look (`SlackFocus`: a 1 pt `link` edge in a 4 pt halo), never the system accent; an optional leading glyph (the join
/// rule's `number` or `lock`), the text in Slack's 18 pt input text (15 pt in a page's 28 pt search or address field)
/// and a placeholder in `placeholder`. `lines` above 1 makes a wrapping field that many lines tall, 24 pt a line.
package final class FormTextBox: FormSurfaceView, NSTextFieldDelegate {
    /// The editable text.
    package let field: NSTextField
    /// Called after every edit.
    package var onChange: ((String) -> Void)?
    /// Called on Return.
    package var onReturn: (() -> Void)?
    /// Called on ↓ (a page's search field moves keyboard focus to its first row, DESIGN.md 3.16.6); answers whether it
    /// did something, otherwise the field moves its insertion point as usual.
    package var onDown: (() -> Bool)?
    /// Whether the field is being edited (draws the focus look).
    package private(set) var isEditing = false {
        didSet {
            guard isEditing != oldValue else {
                return
            }
            edge = isEditing ? .link : .controlEdge
            showsHalo = isEditing
            needsDisplay = true
        }
    }

    /// A box with `text`, `placeholder`, an optional leading `glyph`, `lines` lines of text tall (one line is `height`
    /// tall: 45.5 pt in a sheet, 28 pt for a page's search field).
    package init(text: String = "", placeholder: String, glyph: SymbolName? = nil, lines: Int = 1, height: CGFloat = FormTextBox.sheetHeight) {
        field = lines == 1 ? AccessibleTextField(string: text) : AccessibleTextField(wrappingLabelWithString: text)
        let font = height >= Self.sheetHeight || lines > 1 ? FormKit.inputFont : FormKit.bodyFont
        super.init(fill: .cardBackground, edge: .controlEdge, radius: 8)
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = FabricColor.color(.bodyText)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder, attributes: [.font: font, .foregroundColor: FabricColor.color(.placeholder)])
        // Named by its placeholder until a label over it names it (`FormKit.labelled`): a field without a visible label
        // (a page's search field) has only its placeholder to say what it asks for.
        field.setVoiceOverLabel(placeholder)
        field.delegate = self
        // An Accessibility confirm (VoiceOver, Voice Control, a password manager, any client by process id) sends the
        // field's action: it does what Return does. Return itself is taken in `doCommandBy`, so it never sends both.
        field.target = self
        field.action = #selector(confirmed(_:))
        // Only Return and an Accessibility confirm act, never the end of editing: Tab or a click elsewhere leaving the
        // field must not run a page's search again (dropping its rows and the keyboard focus on them) or open the room an
        // address field names (3.16.6).
        field.cell?.sendsActionOnEndEditing = false
        field.translatesAutoresizingMaskIntoConstraints = false
        if lines > 1 {
            field.cell?.wraps = true
            field.cell?.isScrollable = false
            field.maximumNumberOfLines = 0
        } else {
            field.cell?.isScrollable = true
            field.cell?.usesSingleLineMode = true
        }
        reserveHaloRoom()
        addSubview(field)
        var leading = leadingAnchor
        var inset: CGFloat = 12
        if let glyph {
            let image = FormKit.symbol(glyph, size: font.pointSize - 2, weight: .regular, ink: .metaText)
            image.hideFromVoiceOver()
            addSubview(image)
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                image.centerYAnchor.constraint(equalTo: topAnchor, constant: lines > 1 ? 22 : height / 2),
            ])
            leading = image.trailingAnchor
            inset = 8
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: lines > 1 ? CGFloat(lines) * Self.lineHeight + 2 * Self.textTop : height),
            field.leadingAnchor.constraint(equalTo: leading, constant: inset),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            lines > 1 ? field.topAnchor.constraint(equalTo: topAnchor, constant: Self.textTop) : field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    /// Boxes are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A sheet field's height: Slack's dialog input (`channel-management/005`, `016`: 84 px at the captures' 1.85x, 91 px
    /// in the side-by-sides at 2x).
    package static let sheetHeight: CGFloat = 45.5
    /// A wrapping field's line pitch for 18 pt text.
    package static let lineHeight: CGFloat = 24
    /// A wrapping field's inset above its first line and below its last.
    package static let textTop: CGFloat = 10

    /// The text.
    package var text: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }

    /// Draws the box as being edited, as Slack's focused field (`channel-management/032`), without taking focus: the
    /// renders of a typed field show the look a person sees while typing.
    package func showEditingLook(_ editing: Bool) {
        isEditing = editing
        if editing, let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
    }

    /// The edit began.
    package func controlTextDidBeginEditing(_ notification: Notification) {
        isEditing = true
    }

    /// The edit ended.
    package func controlTextDidEndEditing(_ notification: Notification) {
        isEditing = false
    }

    /// Reports the edit.
    package func controlTextDidChange(_ notification: Notification) {
        onChange?(field.stringValue)
    }

    /// The field's action, which an Accessibility confirm sends: what Return does.
    @objc private func confirmed(_ sender: NSTextField) {
        onReturn?()
    }

    /// Return presses the form's default action.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.moveDown(_:)), let onDown {
            return onDown()
        }
        guard selector == #selector(NSResponder.insertNewline(_:)), let onReturn else {
            return false
        }
        onReturn()
        return true
    }

}

/// One choice of a radio list ([C69], Slack's visibility list `channel-management/006`): Slack's 13 pt radio
/// (`PrefsChoiceMark`, on an `NSButton` radio so VoiceOver and the keyboard stay AppKit's) centred on the label's cap
/// height, the label 13 pt after it in 15 pt `bodyText` and a 15 pt `metaText` line under it aligned with the label.
/// The radio and the words (a click on them presses the radio) show the pointing hand while the radio is enabled, and the
/// radio, holding the keyboard, the system's focus ring round its circle (DESIGN.md 3.32.5).
package final class FormChoiceRow: NSView {
    /// The radio button.
    package let radio: NSButton
    /// The pointing hand over the radio.
    package let pointerHand = PointerHand()
    /// The pointing hand over the words, which press the radio.
    package let wordsHand = PointerHand()
    /// The label.
    package let label: NSTextField
    /// The line under it.
    package let line: NSTextField?
    /// Where accessory views (a space's chips) go, under the line.
    package let accessory = NSStackView()

    /// A row reading `title` over `line`, selected or not, sending `action` to `target` when chosen.
    package init(title: String, line: String?, selected: Bool, target: AnyObject?, action: Selector?) {
        radio = FormRadioMark(target: target, action: action)
        radio.imagePosition = .imageOnly
        radio.isBordered = false
        radio.focusRingType = .exterior
        radio.image = PrefsChoiceMark.image(.radio, on: false, contrast: .standard)
        radio.alternateImage = PrefsChoiceMark.image(.radio, on: true, contrast: .standard)
        radio.state = selected ? .on : .off
        // AppKit reads a radio button drawn by its own images as a checkbox ("toggle button"): its role is set back.
        radio.setVoiceOverRole(.radioButton)
        radio.setVoiceOverLabel(line.map { "\(title), \($0)" } ?? title)
        // The radio shows only its mark: its tooltip names it, as every symbol-only control's does (DESIGN.md 3.32.3).
        radio.toolTip = title
        label = FormKit.label(title, font: FormKit.bodyFont, ink: .bodyText)
        self.line = line.map { FormKit.label($0, font: FormKit.descriptionFont, ink: .metaText, lines: 2) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        radio.translatesAutoresizingMaskIntoConstraints = false
        accessory.orientation = .horizontal
        accessory.spacing = 4
        accessory.translatesAutoresizingMaskIntoConstraints = false
        let text = FormKit.column([label] + [self.line].compactMap { $0 } + [accessory], spacing: 2)
        text.setCustomSpacing(6, after: self.line ?? label)
        pointerHand.install(on: radio)
        wordsHand.install(on: self) { [weak radio] in radio?.isEnabled ?? false }
        addSubview(radio)
        addSubview(text)
        NSLayoutConstraint.activate([
            radio.leadingAnchor.constraint(equalTo: leadingAnchor),
            radio.widthAnchor.constraint(equalToConstant: PrefsChoiceMark.side),
            radio.heightAnchor.constraint(equalToConstant: PrefsChoiceMark.side),
            radio.centerYAnchor.constraint(equalTo: label.firstBaselineAnchor, constant: -FormKit.bodyFont.capHeight / 2),
            text.leadingAnchor.constraint(equalTo: radio.trailingAnchor, constant: PrefsChoiceMark.gap),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            text.topAnchor.constraint(equalTo: topAnchor),
            text.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// Rows are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A click on the label chooses the row, as a radio button's title would.
    override package func mouseDown(with event: NSEvent) {
        radio.performClick(nil)
    }
}

/// A choice row's radio: AppKit's radio button drawn by `PrefsChoiceMark`'s images, its focus ring round the circle.
private final class FormRadioMark: NSButton {
    /// A radio with no title sending `action` to `target`.
    init(target: AnyObject?, action: Selector?) {
        super.init(frame: NSRect(x: 0, y: 0, width: PrefsChoiceMark.side, height: PrefsChoiceMark.side))
        title = ""
        setButtonType(.radio)
        self.target = target
        self.action = action
    }

    /// Marks are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// A first click from another app only brings the window forward, as the Settings window's marks do; the radio lives
    /// in sheets, which show only on an active window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// The ring's bounds: the mark's.
    override var focusRingMaskBounds: NSRect {
        bounds
    }

    /// The circle the system draws its focus ring round.
    override func drawFocusRingMask() {
        NSBezierPath(ovalIn: bounds).fill()
    }
}

/// A radio list of [C69] (Slack's visibility list, `channel-management/006`): its `FormChoiceRow`s in a column, `spacing`
/// apart, which VoiceOver reads as one radio group named after the question the list answers ("Who can join"), the rows'
/// radio buttons inside it (DESIGN.md 3.32.2), so it says which question a choice answers and how many choices it has.
package final class FormChoiceList: NSStackView {
    /// The rows, in order.
    package let rows: [FormChoiceRow]
    /// The question, the group's name.
    package let question: String
    /// The radio group VoiceOver reads the rows' radio buttons in.
    private lazy var group = VoiceOverGroup(role: .radioGroup, label: question, host: self, members: rows.map(\.radio))

    /// A list of `rows` answering `question`.
    package init(question: String, rows: [FormChoiceRow], spacing: CGFloat) {
        self.rows = rows
        self.question = question
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        self.spacing = spacing
        translatesAutoresizingMaskIntoConstraints = false
        rows.forEach(addArrangedSubview)
    }

    /// Lists are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The list's elements, the radio buttons inside their group.
    override package func accessibilityChildren() -> [Any]? {
        group.gather(super.accessibilityChildren())
    }
}

/// A switch row (Slack's settings switch, [C69], `channel-management/012`'s Make private): a leading symbol, the title
/// in 15 pt Bold with a 13 pt `metaText` line under it, and Slack's toggle (`FormToggle`) at the trailing end.
package final class FormSwitchRow: NSView {
    /// The toggle.
    package let toggle = FormToggle()

    /// A row with `symbol`, `title` and `line`, on or off.
    package init(symbol: SymbolName?, title: String, line: String?, isOn: Bool) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toggle.state = isOn ? .on : .off
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.setVoiceOverLabel(title)
        let titleLabel = FormKit.label(title, font: FormKit.fieldLabelFont, ink: .bodyText)
        let text = FormKit.column([titleLabel] + [line.map { FormKit.label($0, font: FormKit.helpFont, ink: .metaText, lines: 2) }].compactMap { $0 }, spacing: 2)
        addSubview(text)
        addSubview(toggle)
        var leading = leadingAnchor
        var inset: CGFloat = 0
        if let symbol {
            let image = FormKit.symbol(symbol, size: 14, weight: .medium, ink: .bodyText)
            addSubview(image)
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: leadingAnchor),
                image.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 18),
            ])
            leading = image.trailingAnchor
            inset = 8
        }
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: leading, constant: inset),
            text.topAnchor.constraint(equalTo: topAnchor),
            text.bottomAnchor.constraint(equalTo: bottomAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: toggle.leadingAnchor, constant: -12),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    /// Rows are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// Slack's toggle (`channel-management/012`'s Make private): a 54 by 30 pt pill. Off, a 1.5 pt `prefsChoiceEdge` edge
/// on `prefsChoiceWell` with a 22 pt knob of the edge's colour at the leading end; on, `primaryGreen` with a white knob
/// at the trailing end and a white check left of it. A `.switch` `NSButton` underneath, so a click, Space and VoiceOver ("switch") are AppKit's. It
/// shows the pointing hand and, holding the keyboard, the system's focus ring round its pill (DESIGN.md 3.32.5).
package final class FormToggle: NSButton {
    /// The pointing hand over the toggle.
    package let pointerHand = PointerHand()
    /// The pill's size (Slack's 54 by 30 pt, `gallery-2026-11/03…/02-create-channel/05`).
    package static let size = NSSize(width: 54, height: 30)
    /// The knob's side.
    package static let knob: CGFloat = 22

    /// A toggle, off.
    package init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setButtonType(.switch)
        title = ""
        imagePosition = .imageOnly
        isBordered = false
        focusRingType = .exterior
        setVoiceOverRole(.checkBox)
        setAccessibilitySubrole(.switch)
        cell?.setAccessibilitySubrole(.switch)
        pointerHand.install(on: self)
    }

    /// The focus ring's shape: the pill.
    override package func drawFocusRingMask() {
        Self.pill(in: .zero).fill()
    }

    /// The focus ring's bounds: the pill's.
    override package var focusRingMaskBounds: NSRect {
        NSRect(origin: .zero, size: Self.size)
    }

    /// The pill's outline, its top-left corner at `origin`.
    static func pill(in origin: NSPoint) -> NSBezierPath {
        let pill = NSRect(origin: origin, size: Self.size).insetBy(dx: 0.75, dy: 0.75)
        return NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2)
    }

    /// Not used.
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// The pill's size.
    override package var intrinsicContentSize: NSSize {
        Self.size
    }

    /// The pill and the knob in place of the system's checkbox.
    override package func draw(_ dirtyRect: NSRect) {
        let on = state == .on
        let path = Self.pill(in: .zero)
        let edge = FabricColor.color(.prefsChoiceEdge)
        if on {
            FabricColor.color(.primaryGreen).setFill()
            path.fill()
        } else {
            FabricColor.color(.prefsChoiceWell).setFill()
            path.fill()
            edge.setStroke()
            path.lineWidth = 1.5
            path.stroke()
        }
        let inset = (Self.size.height - Self.knob) / 2
        let x = on ? Self.size.width - inset - Self.knob : inset
        (on ? FabricColor.color(.onPrimary) : edge).setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: inset, width: Self.knob, height: Self.knob)).fill()
        if on {
            checkMark().stroke()
        }
        if !isEnabled {
            FabricColor.color(.cardBackground).withAlphaComponent(0.5).setFill()
            path.fill()
        }
    }
}

extension FormToggle {
    /// The white check Slack draws inside the on pill, left of the knob: 2 pt round strokes from (10.5, 14.5) down to
    /// (13.8, 17.8) and up to (19.6, 11) from the pill's top leading corner (`02-create-channel/05`), set in
    /// `onPrimary`.
    func checkMark() -> NSBezierPath {
        let height = Self.size.height
        let point = { (x: CGFloat, y: CGFloat) in NSPoint(x: x, y: self.isFlipped ? y : height - y) }
        let check = NSBezierPath()
        check.move(to: point(10.5, 14.5))
        check.line(to: point(13.8, 17.8))
        check.line(to: point(19.6, 11))
        check.lineWidth = 2
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        FabricColor.color(.onPrimary).setStroke()
        return check
    }
}

/// The weather line of DESIGN.md 3.21.1: an outline `exclamationmark.triangle` and a sentence in 13 pt `metaText`, with
/// an optional small outlined button after it (Try Again, Learn More). Never red.
package final class FormWeatherLine: NSStackView {
    /// The button, when the line has one.
    package let button: FormButton?

    /// A line reading `text`, with `buttonTitle` when given, sending `action` to `target`; a button whose action `reach`es
    /// others (a Try Again that creates a room) refuses the first click from another app.
    package init(
        _ text: String, symbol: SymbolName = .exclamationmarkTriangle, buttonTitle: String? = nil, target: AnyObject? = nil, action: Selector? = nil,
        reach: FirstClickReach = .onlyHere
    ) {
        button = buttonTitle.map { FormKit.button($0, style: .smallOutlined, height: 24) }
        button?.target = target
        button?.action = action
        button?.refusesFirstClick = reach == .others
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        let label = FormKit.label(text, font: FormKit.metaFont, ink: .metaText, lines: 2)
        for view in [FormKit.symbol(symbol, size: 13, ink: .metaText), label] + [button].compactMap({ $0 }) {
            addArrangedSubview(view)
        }
        if let button {
            setCustomSpacing(8, after: label)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
    }

    /// Lines are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// A sheet in Slack's modal anatomy ([C67], `channel-management/005`, `006`): 24 pt padding, the title in 22 pt Bold
/// (`sheetTitle`) with the close × at the top trailing corner, an optional subtitle line under it, the body, then a
/// footer holding the step ("Step 1 of 3", 14 pt `metaText`) at the leading end and the buttons at the trailing end.
/// Its height follows the body; its width is fixed.
package final class FormSheetView: FormSurfaceView {
    /// The title.
    package let titleLabel: NSTextField
    /// The close ×, which cancels as Escape does.
    package let close: FormButton
    /// The body's column.
    package let body: NSStackView
    /// The footer's buttons, leading to trailing.
    package let buttons: [FormButton]
    /// The step at the footer's leading end.
    package let step: NSTextField?
    /// A view above the footer (the weather line of a refusal), when one shows.
    package let notice: NSView?

    /// A sheet `width` wide titled `title` (made of `titleParts` when given), with an optional `subtitle` view, the
    /// `body` views `titleGap` under the title, the footer's `step` and `buttons`, and an optional `notice` above the
    /// footer.
    package init(
        width: CGFloat, title: String, titleParts: [NSView] = [], subtitle: NSView? = nil, body views: [NSView], spacing: CGFloat = 16, step: String? = nil,
        buttons: [FormButton], notice: NSView? = nil, closeLabel: String = FormsCopy.close, titleGap: CGFloat = FormKit.titleGap
    ) {
        titleLabel = FormKit.label(title, font: FabricFont.font(.sheetTitle), ink: .nameText, lines: 2)
        titleLabel.setVoiceOverHeading()
        close = FormButton(symbol: SymbolUse(.xmark, 15, .medium), label: closeLabel, ink: .metaText)
        close.action = #selector(NSResponder.cancelOperation(_:))
        close.translatesAutoresizingMaskIntoConstraints = false
        body = FormKit.column(views, spacing: spacing)
        self.buttons = buttons
        self.step = step.map { FormKit.label($0, font: FormKit.bodyFont, ink: .metaText) }
        self.notice = notice
        super.init(fill: .cardBackground, edge: nil, radius: 0)
        let padding = FabricMetric[.sheetPadding]
        let titleRow: NSView
        if titleParts.isEmpty {
            titleRow = titleLabel
        } else {
            // A title of parts ("Add People to", the glyph, the name) reads as one heading: the whole title, its parts
            // hidden (3.32.4).
            titleRow = FormKit.row(titleParts, spacing: 6)
            titleParts.forEach { $0.hideTreeFromVoiceOver() }
            titleRow.setAccessibilityElement(true)
            titleRow.setAccessibilityRole(VoiceOverHeading.role)
            titleRow.setAccessibilityLabel(title)
        }
        let header = FormKit.column([titleRow] + [subtitle].compactMap { $0 }, spacing: 2)
        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 10
        footer.translatesAutoresizingMaskIntoConstraints = false
        if let stepLabel = self.step {
            footer.addArrangedSubview(stepLabel)
        }
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(spacer)
        for button in buttons {
            footer.addArrangedSubview(button)
        }
        var stack: [NSView] = [header, body]
        if let notice {
            stack.append(notice)
        }
        stack.append(footer)
        let column = FormKit.column(stack, spacing: 20)
        column.setCustomSpacing(24, after: notice ?? body)
        column.setCustomSpacing(views.isEmpty ? 0 : titleGap, after: header)
        addSubview(column)
        addSubview(close)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: width),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padding),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding),
            column.topAnchor.constraint(equalTo: topAnchor, constant: padding),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -padding),
            header.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor, constant: -32),
            body.widthAnchor.constraint(equalTo: column.widthAnchor),
            footer.widthAnchor.constraint(equalTo: column.widthAnchor),
            close.widthAnchor.constraint(equalToConstant: 28),
            close.heightAnchor.constraint(equalToConstant: 28),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padding + 6),
            close.centerYAnchor.constraint(equalTo: titleRow.centerYAnchor),
        ])
        if let notice {
            notice.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true
        }
        for view in views {
            view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
    }

    /// Sheets are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// A view controller showing one `FormSheetView` at a time. The window takes the form's fitting size, including
/// when the body changes in place. It takes the title too, so VoiceOver reads what opened.
package class FormSheetController: NSViewController {
    /// The current sheet.
    package private(set) var sheet: FormSheetView?
    /// Called when the sheet is cancelled (the close ×, Escape).
    package var onCancel: (() -> Void)?

    /// A controller with no sheet yet.
    package init() {
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A container that takes the sheet's size.
    override package func loadView() {
        let container = SheetContainerView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.cancel = { [weak self] in self?.cancel() }
        view = container
    }

    /// Shows `sheet` in place of the one shown, making `firstResponder` the first responder when given.
    package func show(_ sheet: FormSheetView, firstResponder: NSView? = nil) {
        self.sheet?.removeFromSuperview()
        self.sheet = sheet
        view.addSubview(sheet)
        NSLayoutConstraint.activate([
            sheet.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sheet.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            sheet.topAnchor.constraint(equalTo: view.topAnchor),
            sheet.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        sheet.close.target = self
        sheet.close.action = #selector(closePressed)
        view.layoutSubtreeIfNeeded()
        fitSheet()
        nameWindow()
        if let firstResponder, let window = hostWindow {
            window.makeFirstResponder(firstResponder)
            if let field = firstResponder as? NSTextField, let editor = field.currentEditor() {
                editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
            }
        }
    }

    /// Follows changes made to the current sheet's body, such as an added validation line or a removed suggestion list.
    override package func viewDidLayout() {
        super.viewDidLayout()
        fitSheet()
    }

    /// Publishes the sheet's natural size. An unchanged proposal needs no further window layout.
    private func fitSheet() {
        guard let sheet else {
            return
        }
        let size = sheet.fittingSize
        if size != preferredContentSize {
            preferredContentSize = size
        }
    }

    /// The window showing the sheet.
    package var hostWindow: NSWindow? {
        isViewLoaded ? FormKit.window(of: view) : nil
    }

    /// Names the window about to show the sheet.
    override package func viewWillAppear() {
        super.viewWillAppear()
        nameWindow()
    }

    /// Gives the shown sheet the plain title `title`: its heading, and the name VoiceOver reads for its window, which
    /// otherwise keeps the title the sheet had when it was shown (row B38, 2026-11-19: Seen by read "Seen by 25" to
    /// VoiceOver after Reload while its heading read "Seen by 26").
    package func retitle(_ title: String) {
        sheet?.titleLabel.stringValue = title
        nameWindow()
    }

    /// Names the window showing the sheet by the shown sheet's title, while both exist.
    private func nameWindow() {
        guard let title = sheet?.titleLabel.stringValue, !title.isEmpty, let window = hostWindow else {
            return
        }
        SheetWindow.name(window, title)
    }

    /// The close × was pressed.
    @objc private func closePressed() {
        cancel()
    }

    /// Cancels the sheet: the owner closes it.
    package func cancel() {
        onCancel?()
    }
}

/// The sheet controller's root view, which answers Escape with the controller's cancel.
private final class SheetContainerView: NSView {
    /// What Escape does.
    var cancel: (() -> Void)?

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Escape cancels the sheet.
    override func cancelOperation(_ sender: Any?) {
        cancel?()
    }
}
