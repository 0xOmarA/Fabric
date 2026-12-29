package import AppKit
package import FabricComponents
package import FabricTextLayout

/// The pieces the room forms of DESIGN.md 3.15 to 3.18 share, in AppKit: Slack's modal anatomy (a 22 pt Bold title, the
/// close ×, the controls, the step at the footer's leading end and the buttons at its trailing end), its 36 pt bordered
/// field, its radio list with a grey line under each choice, and the switch row. Every colour is a role of DESIGN.md
/// 2.6 resolved in the view's own appearance, so one view draws light, dark and Increase Contrast alike.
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
    package static func symbol(_ name: SymbolName, size: CGFloat, weight: LatoWeight = .regular, ink: ColourRole) -> NSImageView {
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
        let outlined = style.hasEdge
        return button(
            title, style: style, height: dialogButtonHeight, minimumWidth: dialogButtonMinimumWidth, font: dialogButtonFont,
            radius: dialogButtonRadius, ink: outlined ? .nameText : nil, edge: outlined ? .dialogButtonEdge : nil)
    }

    /// A dialog footer button's corner radius.
    package static let dialogButtonRadius: CGFloat = 8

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
    /// `dialogFilledFont`, its corners Slack's (`c-dialog__go`).
    package static func dialogFilledButton(_ title: String, style: ContentButtonStyle, minimumWidth: CGFloat = 0) -> FormButton {
        button(
            title, style: style, height: dialogButtonHeight, minimumWidth: max(minimumWidth, dialogButtonMinimumWidth), font: dialogFilledFont,
            radius: dialogButtonRadius)
    }

    /// The width an outlined dialog footer button takes for `title`: its title's, at least the footer's least.
    package static func dialogWidth(_ title: String, style: ContentButtonStyle) -> CGFloat {
        max(dialogButtonMinimumWidth, FormButton(title: title, style: style, font: dialogButtonFont).intrinsicContentSize.width)
    }

    /// The width a filled dialog footer button of `style` takes for `title`: its title's, at least the footer's least.
    package static func dialogFilledWidth(_ title: String, style: ContentButtonStyle) -> CGFloat {
        max(dialogButtonMinimumWidth, FormButton(title: title, style: style, font: dialogFilledFont).intrinsicContentSize.width)
    }

    /// A content button of `style` ([C67]) at `height`, wide enough for its title and at least `minimumWidth`, its title
    /// in `font` (the style's when nil).
    package static func button(
        _ title: String, style: ContentButtonStyle, height: CGFloat = 28, minimumWidth: CGFloat = 0, font: NSFont? = nil, radius: CGFloat? = nil,
        ink: ColourRole? = nil, edge: ColourRole? = nil
    ) -> FormButton {
        let button = FormButton(title: title, style: style, font: font, radius: radius, ink: ink, edge: edge)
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
        AppKitFormWindow.containing(view)
    }

    /// A vertical stack of `views`, leading-aligned, `spacing` apart.
    package static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        AppKitFormLayout.column(views, spacing: spacing)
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

/// The shared native content button with the app's colour, first-click and pointer policies.
package class FormButton: ContentButtonView, PointerHoverable {
    /// The style from the app's button tokens.
    package let style: ContentButtonStyle
    package let titleFont: NSFont
    /// The title's or symbol's role.
    package let ink: ColourRole
    /// The edge's role, for the styles that draw one.
    private let edgeRole: ColourRole
    /// The pointer can reach the button.
    package var isHovered: Bool { isHovering }
    /// The native button is tracking a press.
    package var isPressed: Bool { isTrackingPress }
    /// Whether the button takes part in the row's hover treatment.
    package var litByRow = false {
        didSet {
            if litByRow != oldValue {
                setColours(Self.palette(style: style, ink: ink, edge: edgeRole, litByRow: litByRow))
            }
        }
    }
    /// Whether the action changes shared state and refuses a first click in an inactive window.
    package var refusesFirstClick = false
    /// The hover checks whether a click would reach the button.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where the button can be reached.
    package let pointerHand = PointerHand()
    /// Whether the default button follows the sheet's keyboard focus.
    package var ringFollowsFocus = false {
        didSet {
            guard ringFollowsFocus != oldValue else { return }
            focusRingType = ringFollowsFocus ? .none : .default
            followAvailability()
            followFocus()
        }
    }
    /// The window's first responder when the ring follows focus.
    private var focusObservation: NSKeyValueObservation?

    /// The visible focus ring, used by keyboard navigation and offscreen samples.
    package var drawsFocusRing: Bool {
        get { showsExteriorFocus }
        set { showsExteriorFocus = newValue }
    }
    /// The button face without the exterior focus ring.
    package var surface: CGRect { faceBounds }

    /// A native text button with the placement's font and style; `radius`, `ink` and `edge` replace the style's own.
    package init(title: String, style: ContentButtonStyle, font: NSFont? = nil, radius: CGFloat? = nil, ink: ColourRole? = nil, edge: ColourRole? = nil) {
        self.style = style
        self.ink = ink ?? style.ink
        edgeRole = edge ?? .controlEdge
        titleFont = font ?? style.font
        let edgeLayer = InsideEdgeLayer()
        super.init(
            .title(title, titleFont), metrics: Self.metrics(style, radius: radius), edgeLayer: edgeLayer,
            placeEdge: { bounds, metrics, colour in
                edgeLayer.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: ContentButtonPalette(Self.palette(style: style, ink: ink ?? style.ink, edge: edge ?? .controlEdge, litByRow: false))
        )
        configurePointer()
    }

    /// An image-only button (a dialog's close ×) with the accessible name and matching tooltip, its face `radius` round.
    package init(image: NSImage, label: String, ink: ColourRole, radius: CGFloat) {
        style = .plain
        self.ink = ink
        edgeRole = .controlEdge
        titleFont = ContentButtonStyle.plain.font
        super.init(
            .icon(image, label), metrics: Self.metrics(.plain, radius: radius, icon: true),
            palette: ContentButtonPalette(Self.palette(style: .plain, ink: ink, edge: .controlEdge, litByRow: false))
        )
        configurePointer()
    }

    /// A symbol-only button with the accessible name and matching tooltip.
    package init(symbol: SymbolUse, label: String, ink: ColourRole = ContentButtonStyle.plain.ink) {
        style = .plain
        self.ink = ink
        edgeRole = .controlEdge
        titleFont = ContentButtonStyle.plain.font
        // Keyboard focus rings the button's square, as on its text buttons, never the glyph's own shape, which drew a
        // page's focused Close × as a heavy blurred cross (N28M-3, N28M-6).
        super.init(
            .icon(FabricSymbol.image(symbol), label), metrics: Self.metrics(.plain, icon: true),
            palette: ContentButtonPalette(Self.palette(style: .plain, ink: ink, edge: .controlEdge, litByRow: false))
        )
        configurePointer()
    }

    /// Buttons are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Conveys the app's C67 measurements to the shared button.
    private static func metrics(_ style: ContentButtonStyle, radius: CGFloat? = nil, icon: Bool = false) -> ContentButtonMetrics {
        ContentButtonMetrics(
            height: style.height, radius: radius ?? style.radius, padding: style.padding, outlineWidth: style.edgeWidth,
            fixedWidth: icon ? style.height : nil, followsFaceFocusShape: icon
        )
    }

    /// Uses the current row and availability to resolve the visible style.
    private static func drawnStyle(_ style: ContentButtonStyle, rowLit: Bool, enabled: Bool) -> ContentButtonStyle {
        rowLit && enabled && style.hasEdge ? .green : style
    }

    /// Resolves the current appearance's roles for the shared title, plate, edge and focus ring.
    private static func palette(
        style: ContentButtonStyle, ink: ColourRole, edge: ColourRole, litByRow: Bool
    ) -> @MainActor (NSAppearance, ButtonFaceState, Bool) -> ContentButtonColours {
        { native, state, enabled in
            let appearance = DesignAppearance(native)
            let drawn = drawnStyle(style, rowLit: litByRow, enabled: enabled)
            let disabledPrimary = !enabled && style == .green
            // A dialog footer's outlined button keeps its fill under the pointer, as Slack's secondary button does.
            let keepsFill = edge == .dialogButtonEdge && drawn == style && state == .hovered
            let look = keepsFill ? .rest : ContentButtonState(state)
            let fill = disabledPrimary
                ? FabricColor.resolved(.primaryDisabledFill, in: appearance).color
                : ContentButtonLook.fill(of: drawn, in: enabled ? look : .rest, appearance: appearance)
            let title = disabledPrimary ? .primaryDisabledText : drawn == style ? ink : drawn.ink
            return ContentButtonColours(
                fill: fill, ink: FabricColor.resolved(title, in: appearance).color,
                edge: drawn.hasEdge ? FabricColor.resolved(drawn == style ? edge : .controlEdge, in: appearance).color : nil,
                focus: FabricColor.resolved(.link, in: appearance).color, opacity: enabled || disabledPrimary ? 1 : 0.45
            )
        }
    }

    /// Hooks the shared button to the window's reach and cursor tracking.
    private func configurePointer() {
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Projects reachable hover into the shared button's face.
    package func pointerHoverChanged(_ hovered: Bool) { setHovered(hovered) }

    /// Rebinds focus observation when the button moves windows.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        followFocus()
    }

    /// Follows the sheet's first responder while this is its default action.
    private func followFocus() {
        focusObservation = nil
        guard ringFollowsFocus else { return }
        if let window = FormKit.window(of: self) {
            focusObservation = window.observe(\.firstResponder, options: []) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateFocusRing() }
            }
        }
        updateFocusRing()
    }

    /// A default action that becomes available or unavailable takes or drops its ring at once.
    private func followAvailability() {
        guard ringFollowsFocus else {
            onEnabledChange = nil
            return
        }
        onEnabledChange = { [weak self] in
            self?.updateFocusRing()
        }
    }

    /// A different control or field editor takes the default action's ring away, and so does the default action's own
    /// unavailability: a disabled default draws no ring, so it never looks like the action Return takes (B-76: Forward
    /// wore the ring while no conversation was chosen).
    private func updateFocusRing() {
        guard ringFollowsFocus else { return }
        let responder = FormKit.window(of: self)?.firstResponder as? NSView
        drawsFocusRing = isEnabled && (responder == nil || responder === self)
    }


    /// The style visible when a row's highlight is active.
    package var drawnStyle: ContentButtonStyle {
        Self.drawnStyle(style, rowLit: litByRow, enabled: isEnabled)
    }

    /// The visible state of the native button.
    package var lookState: ContentButtonState { ContentButtonState(faceState) }

    /// The role on the button's face, for component samples and caller diagnostics.
    package var fill: ColourRole? {
        let drawn = drawnStyle
        if !isEnabled && style == .green { return .primaryDisabledFill }
        return lookState != .rest && (drawn.hasEdge || drawn == .plain) ? .rowHover : drawn.fill
    }

    /// The resolved face colour, including hover, press and disabled treatments.
    package func fillColour(in appearance: DesignAppearance) -> NSColor? {
        if !isEnabled && style == .green {
            return FabricColor.resolved(.primaryDisabledFill, in: appearance).color
        }
        return ContentButtonLook.fill(of: drawnStyle, in: isEnabled ? lookState : .rest, appearance: appearance)
    }
}

/// Resolves app colour roles for the shared AppKit form surface.
package class FormSurfaceView: AppKitFormSurface {
    /// The fill role, when the placement has one.
    package var fill: ColourRole? {
        didSet { if fill != oldValue { updateColours() } }
    }
    /// The inside edge role, when the placement has one.
    package var edge: ColourRole? {
        didSet { if edge != oldValue { updateColours() } }
    }
    /// The display options' contrast.
    package var contrast: ContrastSetting = .standard {
        didSet { if contrast != oldValue { updateColours() } }
    }

    /// A surface backed by the app's palette.
    package init(fill: ColourRole?, edge: ColourRole?, radius: CGFloat) {
        self.fill = fill
        self.edge = edge
        super.init(radius: radius, colours: { _ in (nil, nil, nil) })
        updateColours()
    }

    /// The space reserved by the rendered focus halo.
    package var haloOutset: CGFloat { focusHaloOutset }

    /// Whether the surface shows its focus halo.
    package var showsHalo: Bool {
        get { showsFocusHalo }
        set { showsFocusHalo = newValue }
    }

    /// The app's appearance and configured contrast, also used by custom form decorations.
    package var designAppearance: DesignAppearance {
        DesignAppearance(effectiveAppearance, contrast: contrast)
    }

    /// Supplies appearance-resolved fill, edge and focus roles.
    private func updateColours() {
        colours = { [fill, edge, contrast] native in
            let appearance = DesignAppearance(native, contrast: contrast)
            return (
                fill.map { FabricColor.resolved($0, in: appearance).color },
                edge.map { FabricColor.resolved($0, in: appearance).color },
                FabricColor.resolved(.link, in: appearance).color
            )
        }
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
    /// Handles Escape while the native field editor is active.
    package var onEscape: (() -> Bool)?
    /// Whether the field is being edited (draws the focus look).
    package private(set) var isEditing = false {
        didSet {
            guard isEditing != oldValue else {
                return
            }
            edge = !isEditing ? restEdge : focusBand == 0 ? .link : clearsEdgeOnFocus ? nil : restEdge
            showsHalo = isEditing
            needsDisplay = true
        }
    }
    /// The edge while the field is not being edited.
    private let restEdge: ColourRole
    /// Whether the edge gives way to the focus ring outside it while editing, as Slack's dialog fields do.
    private var clearsEdgeOnFocus = false

    /// A box with `text`, `placeholder`, an optional leading `glyph`, `lines` lines of text tall (one line is `height`
    /// tall: 45.5 pt in a sheet, 28 pt for a page's search field).
    package convenience init(text: String = "", placeholder: String, glyph: SymbolName? = nil, lines: Int = 1, height: CGFloat = FormTextBox.sheetHeight) {
        let font = height >= Self.sheetHeight || lines > 1 ? FormKit.inputFont : FormKit.bodyFont
        let icon = glyph.map { FormKit.symbol($0, size: font.pointSize - 2, ink: .metaText) }
        self.init(text: text, placeholder: placeholder, icon: icon, iconGap: nil, restEdge: .controlEdge, placeholderInk: .placeholder, lines: lines, height: height)
    }

    /// A one-line box led by the template `image`, focused as Slack's page search fields: edge kept, ring and halo outside.
    package convenience init(
        placeholder: String, image: NSImage, imageInk: ColourRole, imageGap: CGFloat, restEdge: ColourRole, placeholderInk: ColourRole, height: CGFloat
    ) {
        let icon = NSImageView(image: image)
        icon.hideFromVoiceOver()
        icon.contentTintColor = FabricColor.color(imageInk)
        icon.imageScaling = .scaleNone
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        self.init(text: "", placeholder: placeholder, icon: icon, iconGap: imageGap, restEdge: restEdge, placeholderInk: placeholderInk, lines: 1, height: height)
        focusBand = ComponentSlackFocus.edge
    }

    /// Slack's large dialog field (`c-input_text--large`), its edge giving way to the focus ring, with an optional `prefix`.
    package convenience init(dialogText text: String, placeholder: String, prefix: NSImage? = nil, lines: Int = 1) {
        let icon = prefix.map { image -> NSImageView in
            let view = NSImageView(image: image)
            view.hideFromVoiceOver()
            view.contentTintColor = FabricColor.color(.iconButtonGlyph)
            view.imageScaling = .scaleNone
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
            return view
        }
        self.init(
            text: text, placeholder: placeholder, icon: icon, iconGap: Self.dialogPrefixGap, restEdge: .dialogFieldEdge, placeholderInk: .placeholder,
            lines: lines, height: Self.dialogHeight, radius: Self.dialogRadius, textInk: .nameText, font: FormKit.inputFont)
        clearsEdgeOnFocus = true
        focusBand = ComponentSlackFocus.edge
        (field as? SheetLineTextField)?.caretInk = .nameText
        if lines > 1 {
            (field as? AccessibleTextField)?.keyboardChanged = { [weak self] focused in self?.isEditing = focused }
        }
    }

    /// Slack's dialog field (`c-input_text`): one line of body text, its edge giving way to the focus ring.
    package convenience init(dialogInput text: String, placeholder: String) {
        self.init(
            text: text, placeholder: placeholder, icon: nil, iconGap: nil, restEdge: .dialogFieldEdge, placeholderInk: .placeholder,
            lines: 1, height: Self.inputHeight, radius: FormKit.dialogButtonRadius, textInk: .nameText, font: FormKit.bodyFont)
        clearsEdgeOnFocus = true
        focusBand = ComponentSlackFocus.edge
        (field as? SheetLineTextField)?.caretInk = .nameText
    }

    /// Slack's dialog field's height.
    package static let inputHeight: CGFloat = 36
    /// Slack's large dialog field's height.
    package static let dialogHeight: CGFloat = 44
    /// Slack's large dialog field's corner radius.
    package static let dialogRadius: CGFloat = 12
    /// The space from a dialog field's prefix to its text.
    static let dialogPrefixGap: CGFloat = 7

    private init(
        text: String, placeholder: String, icon: NSImageView?, iconGap: CGFloat?, restEdge: ColourRole, placeholderInk: ColourRole, lines: Int, height: CGFloat,
        radius: CGFloat = TextFieldChromeVariant.radius, textInk: ColourRole = .bodyText, font: NSFont? = nil
    ) {
        field = lines == 1 ? SheetLineTextField(string: text) : MultilineFormField(wrappingLabelWithString: text)
        self.restEdge = restEdge
        let font = font ?? (height >= Self.sheetHeight || lines > 1 ? FormKit.inputFont : FormKit.bodyFont)
        super.init(fill: .cardBackground, edge: restEdge, radius: radius)
        AppKitFormLayout.installField(
            in: self, field: field, placeholder: placeholder, font: font,
            textColour: FabricColor.color(textInk), placeholderColour: FabricColor.color(placeholderInk),
            icon: icon, iconGap: iconGap, lines: lines, height: height
        )
        field.delegate = self
        field.target = self
        (field as? SheetLineTextField)?.onFocus = { [weak self] in
            self?.isEditing = true
            self?.revealEditor()
        }
        field.action = #selector(confirmed(_:))
    }

    /// The standard room sheet field height.
    package static let sheetHeight = AppKitFormLayout.sheetFieldHeight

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

    /// Include the field's caption and hint where they fit. The surrounding header and
    /// footer are outside the viewport and should not move when the field comes into view.
    fileprivate func revealEditor() {
        (enclosingScrollView as? AppKitFormViewport)?.reveal(field)
    }

    /// Reports the edit.
    package func controlTextDidChange(_ notification: Notification) {
        revealEditor()
        updateRemaining()
        onChange?(field.stringValue)
    }

    /// The remaining-character count at the trailing edge and the length it counts down from, once shown.
    private var remaining: (label: NSTextField, limit: Int)?

    /// Shows Slack's remaining-character count at the field's trailing edge while it holds text: `limit` less the text's
    /// length, in Slack's quiet ink, the text kept clear of it.
    package func showRemaining(of limit: Int) {
        let label = FormKit.label("", font: field.font ?? FormKit.inputFont, ink: .searchQuietText)
        label.alignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.remainingInset),
            label.centerYAnchor.constraint(equalTo: field.centerYAnchor),
        ])
        for constraint in constraints where constraint.firstAttribute == .trailing && (unsafe constraint.firstItem as? NSView) === field {
            constraint.constant -= Self.remainingWidth
        }
        for constraint in constraints where constraint.secondAttribute == .trailing && (unsafe constraint.secondItem as? NSView) === field {
            constraint.constant += Self.remainingWidth
        }
        remaining = (label, limit)
        updateRemaining()
    }

    /// The count's inset from the trailing edge.
    private static let remainingInset: CGFloat = 12
    /// The room kept for the count after the text.
    private static let remainingWidth: CGFloat = 34

    /// Counts the text down from the limit; hidden while the field is empty.
    private func updateRemaining() {
        guard let remaining else { return }
        remaining.label.stringValue = String(remaining.limit - field.stringValue.count)
        remaining.label.isHidden = field.stringValue.isEmpty
    }

    /// The field's action, which an Accessibility confirm sends: what Return does.
    @objc private func confirmed(_ sender: NSTextField) {
        onReturn?()
    }

    /// Return presses the form's default action.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)), let onEscape {
            return onEscape()
        }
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
package final class FormChoiceRow: ProgrammaticView {
    package let radio: NSButton
    /// The pointing hand over the radio.
    package let pointerHand: PointerHand
    /// The pointing hand over the words, which press the radio.
    package let wordsHand = PointerHand()
    package let label: NSTextField
    /// The line under it.
    package let line: NSTextField?
    /// Where accessory views (a space's chips) go, under the line.
    package let accessory = NSStackView()

    /// A radio row of `title` over `line` sending `action` to `target`; `slack` takes Slack's dialog radio look.
    package init(title: String, line: String?, selected: Bool, target: AnyObject?, action: Selector?, slack: Bool = false) {
        let mark = FabricChoiceMark(kind: .radio, isOn: selected, label: line.map { "\(title), \($0)" } ?? title, webLook: slack)
        radio = mark
        pointerHand = mark.pointerHand
        radio.target = target
        radio.action = action
        radio.toolTip = title
        label = FormKit.label(title, font: FormKit.bodyFont, ink: .bodyText, lines: 0)
        self.line = line.map { FormKit.label($0, font: FormKit.descriptionFont, ink: slack ? .dialogHint : .metaText, lines: 0) }
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wordsHand.install(on: self) { [weak radio] in radio?.isEnabled ?? false }
        AppKitChoiceRows.installRadio(
            in: self, mark: radio, side: PrefsChoiceMark.side, gap: slack ? AppKitChoiceRows.dialogMarkGap : PrefsChoiceMark.gap,
            label: label, capHeight: FormKit.bodyFont.capHeight, help: self.line, accessory: accessory,
            lineGap: slack ? AppKitChoiceRows.dialogLineGap : nil
        )
    }

    /// A click on the label chooses the row, as a radio button's title would.
    override package func mouseDown(with event: NSEvent) {
        radio.performClick(nil)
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
        AppKitChoiceRows.installList(in: self, rows: rows, spacing: spacing)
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
package final class FormSwitchRow: ProgrammaticView {
    package let toggle = FormToggle()

    /// A row with a confirmed value, or a loading placeholder in its switch slot.
    package init(symbol: SymbolName?, title: String, line: String?, isOn: Bool?) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toggle.state = isOn == true ? .on : .off
        toggle.setVoiceOverLabel(title)
        toggle.setAccessibilityHelp(line)
        let track: NSView
        if isOn == nil {
            toggle.isEnabled = false
            track = AppKitChoiceRows.switchPlaceholder(label: FormsCopy.adminReading(title)) { appearance in
                FabricColor.resolved(.skeleton, in: DesignAppearance(appearance)).color
            }
        } else {
            track = toggle
        }
        let titleLabel = FormKit.label(title, font: FormKit.fieldLabelFont, ink: .bodyText)
        let help = line.map { FormKit.label($0, font: FormKit.helpFont, ink: .metaText, lines: 2) }
        let image = symbol.map { FormKit.symbol($0, size: AppKitChoiceRows.switchSymbolSize, weight: .medium, ink: .bodyText) }
        AppKitChoiceRows.installSwitch(in: self, symbol: image, title: titleLabel, help: help, toggle: track)
    }
}

/// The form switch with Fabric's appearance roles and pointer tracking.
package final class FormToggle: FormSwitchControl {
    /// The pointing hand over the enabled switch.
    package let pointerHand = PointerHand()

    /// A native switch using the app's palette.
    package init() {
        super.init(palette: FormSwitchPalette(
            on: FabricColor.color(.primaryGreen), off: FabricColor.color(.prefsChoiceWell), edge: FabricColor.color(.prefsChoiceEdge),
            ink: FabricColor.color(.onPrimary), disabled: FabricColor.color(.cardBackground)
        ))
        pointerHand.install(on: self)
    }

    /// Switches are built in code.
    package required init?(coder: NSCoder) { nil }
}

/// The weather line of DESIGN.md 3.21.1: an outline `exclamationmark.triangle` and a sentence in 13 pt `metaText`, with
/// an optional small outlined button after it (Try Again, Learn More). Never red.
package final class FormWeatherLine: NSStackView {
    /// The button, when the line has one.
    package let button: FormButton?
    /// The mark before the sentence: the warning triangle, or a check mark for a line that reports a success.
    package let symbol: SymbolName

    /// A line reading `text`, with `buttonTitle` when given, sending `action` to `target`; a button whose action `reach`es
    /// others (a Try Again that creates a room) refuses the first click from another app.
    package init(
        _ text: String, symbol: SymbolName = .exclamationmarkTriangle, buttonTitle: String? = nil, target: AnyObject? = nil, action: Selector? = nil,
        reach: FirstClickReach = .onlyHere
    ) {
        button = buttonTitle.map { FormKit.button($0, style: .smallOutlined, height: FormFeedbackStyle.remedyHeight) }
        button?.target = target
        button?.action = action
        button?.refusesFirstClick = reach == .others
        self.symbol = symbol
        super.init(frame: .zero)
        // The whole reason, on as many lines as it needs, the mark and the remedy on its first line (C-300: two lines
        // and a mark centred on the whole block cut the reason the button exists for).
        FormFeedbackStyle.refusal.install(
            in: self, mark: FormKit.symbol(symbol, size: FormFeedbackStyle.refusalMarkSide, ink: .metaText),
            words: FormKit.label(text, font: FormKit.metaFont, ink: .metaText, lines: 0), action: button
        )
        alignment = .firstBaseline
    }

    /// Lines are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// A sheet in Slack's modal anatomy ([C67], `channel-management/005`, `006`): 24 pt padding, the title in 22 pt Bold
/// (`sheetTitle`) with the close × at the top trailing corner, an optional subtitle line under it, the body, then a
/// footer holding the step ("Step 1 of 3", 14 pt `metaText`) at the leading end and the buttons at the trailing end.
/// Its height follows the title and the body, with a preferred width the presentation can constrain.
package final class FormSheetView: FormSurfaceView {
    /// Gives the current form controls a chance to handle assigned keys.
    package var shortcut: (NSEvent) -> Bool = { _ in false }

    /// AppKit offers equivalents to the current form before going through its default route.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        shortcut(event) || super.performKeyEquivalent(with: event)
    }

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
    /// The ordinary width and the constraint used to fit narrower windows.
    private let preferredWidth: CGFloat
    /// The width rule installed by the shared form layout.
    private var widthConstraint: NSLayoutConstraint?

    /// A sheet `width` wide titled `title` (made of `titleParts` when given), with an optional `subtitle` view, the
    /// `body` views `titleGap` under the title, the footer's `step` and `buttons`, and an optional `notice` above the
    /// footer. `modal` lays it out in Slack's modal anatomy instead, the body `titleGap` from the header's foot;
    /// `dialog` in Slack's dialog anatomy, its title and close as the modal's.
    package init(
        width: CGFloat, title: String, titleParts: [NSView] = [], subtitle: NSView? = nil, body views: [NSView], spacing: CGFloat = 16, step: String? = nil,
        buttons: [FormButton], status: NSTextField? = nil, notice: NSView? = nil, closeLabel: String = FormsCopy.close, titleGap: CGFloat = FormKit.titleGap,
        height: CGFloat? = nil, modal: Bool = false, dialog: Bool = false
    ) {
        // The whole title, on as many lines as it needs: a question is never cut mid-sentence (V1N-11, V1N-15).
        let slack = modal || dialog
        let titleFont = slack ? Self.modalTitleFont : FabricFont.font(.sheetTitle)
        titleLabel = FormKit.label(title, font: titleFont, ink: slack ? .bodyText : .nameText, lines: 0)
        titleLabel.setVoiceOverHeading()
        close = slack
            ? FormButton(image: IconOutline.dialogClose.image(side: Self.modalCloseGlyph), label: closeLabel, ink: .iconButtonGlyph, radius: FormKit.dialogButtonRadius)
            : FormButton(symbol: SymbolUse(.xmark, 15, .medium), label: closeLabel, ink: .metaText)
        close.action = #selector(NSResponder.cancelOperation(_:))
        body = FormKit.column(views, spacing: spacing)
        self.buttons = buttons
        self.step = status ?? step.map { FormKit.label($0, font: FormKit.bodyFont, ink: .metaText) }
        self.notice = notice
        preferredWidth = width
        super.init(fill: .cardBackground, edge: nil, radius: 0)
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
        if modal {
            widthConstraint = AppKitFormLayout.installModal(
                in: self, width: width, title: titleRow, titleLine: Self.modalTitleLine, subtitle: subtitle, subtitleLine: Self.modalSubtitleLine,
                close: close, body: body, bodyOffset: titleGap, notice: notice, leading: self.step, actions: buttons, height: height
            )
        } else {
            widthConstraint = AppKitFormLayout.installSheet(
                in: self, width: width, inset: FabricMetric.sheetPadding, title: titleRow, subtitle: subtitle, close: close,
                body: body, titleGap: titleGap, notice: notice, leading: self.step, actions: buttons, height: height, dialog: dialog
            )
        }
    }

    /// A modal's title, in Slack's size and Black weight.
    package static var modalTitleFont: NSFont {
        FabricFont.font(size: 22, weight: .black, design: .standard)
    }
    /// The line box of a modal's title.
    static let modalTitleLine: CGFloat = 27.5
    /// The line box of a modal's subtitle.
    static let modalSubtitleLine: CGFloat = 16.25
    /// The close glyph's canvas side.
    static let modalCloseGlyph: CGFloat = 20

    /// Uses the form's preferred width where it fits and keeps its insets at narrower widths.
    func fitWidth(to available: CGFloat) {
        let width = min(preferredWidth, available)
        guard widthConstraint?.constant != width else { return }
        widthConstraint?.constant = width
    }
}

/// A view controller showing one `FormSheetView` at a time. The window takes the form's fitting size, including
/// when the body changes in place. It takes the title too, so VoiceOver reads what opened.
package class FormSheetController: ProgrammaticViewController {
    /// The current sheet.
    package private(set) var sheet: FormSheetView?
    /// Called when the sheet is cancelled (the close ×, Escape).
    package var onCancel: (() -> Void)?
    /// The window's size budget, also applied when the form changes steps.
    private var availableSize: CGSize?
    private var heightLimit: NSLayoutConstraint?
    /// A form can build its first step before AppKit has attached the controller.
    private weak var pendingFirstResponder: NSView?

    /// A scrolling sheet keeps the heading and actions on screen while its body can shrink.
    func fit(in available: CGSize) -> CGFloat? {
        availableSize = available
        guard let sheet else { return nil }
        sheet.fitWidth(to: available.width)
        if let heightLimit {
            if heightLimit.constant != available.height { heightLimit.constant = available.height }
        } else if let viewport = sheet.body.arrangedSubviews.first as? AppKitFormViewport {
            heightLimit = viewport.limitSheet(sheet, to: available.height)
        }
        return heightLimit == nil ? nil : sheet.fittingSize.height.rounded(.up)
    }

    /// A controller with no sheet yet.
    override package init() {
        super.init()
    }

    /// A container that takes the sheet's size.
    override package func loadView() {
        view = AppKitFormLayout.sheetContainer(cancel: { [weak self] in self?.cancel() })
    }

    /// Shows `sheet` in place of the one shown, making `firstResponder` the first responder when given.
    package func show(_ sheet: FormSheetView, firstResponder: NSView? = nil) {
        self.sheet?.removeFromSuperview()
        self.sheet = sheet
        heightLimit = nil
        if let availableSize { _ = fit(in: availableSize) }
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
        pendingFirstResponder = firstResponder
        if let window = hostWindow { focusFirstControl(in: window) }
    }

    /// Consume the request once so a later layout never takes focus back.
    func focusFirstControl(in window: NSWindow) {
        guard let first = pendingFirstResponder else { return }
        pendingFirstResponder = nil
        window.initialFirstResponder = first
        window.makeFirstResponder(first)
        if let field = first as? NSTextField, let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
    }

    private var lastSize: CGSize?

    /// Follows changes made to the current sheet's body, such as an added validation line or a removed suggestion list.
    override package func viewDidLayout() {
        super.viewDidLayout()
        fitSheet()
        guard lastSize != view.bounds.size else { return }
        lastSize = view.bounds.size
        // The narrower document may rewrap after the window and its clip have already resized.
        // Reveal the field once those frames settle, without fighting a manual scroll.
        guard let viewport = sheet?.body.arrangedSubviews.first as? AppKitFormViewport else { return }
        DispatchQueue.main.async { [weak viewport] in
            guard let viewport, let editor = FormKit.window(of: viewport)?.firstResponder as? NSTextView,
                  let field = editor.delegate as? NSTextField, field.enclosingScrollView === viewport else { return }
            viewport.reveal(field)
        }
    }

    /// Publishes the sheet's natural size. An unchanged proposal needs no further window layout.
    private func fitSheet() {
        guard let sheet else {
            return
        }
        AppKitFormLayout.publishSize(of: sheet, to: self)
    }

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
        self.title = title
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

/// AppKit delivers Return and Shift-Return to the field delegate as the same
/// command. Keep the actual chord here, before the form can save a partial topic
/// or send an unfinished request to join.
private final class MultilineFormField: AccessibleTextField {
    override class var cellClass: AnyClass? {
        get { Cell.self }
        set {}
    }

    private final class Cell: AccessibleTextFieldCell {
        private let editor = Editor(frame: .zero)

        override func fieldEditor(for controlView: NSView) -> NSTextView? {
            editor.isFieldEditor = true
            return editor
        }
    }

    private final class Editor: NSTextView {
        override func keyDown(with event: NSEvent) {
            if !hasMarkedText(), event.keyCode == 36 || event.keyCode == 76,
                event.modifierFlags.intersection([.shift, .command, .option, .control]) == .shift {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }
            super.keyDown(with: event)
        }
    }
}

/// A sheet's one-line text field (`FormTextBox`): the app's field on a cell that draws its text and placeholder on the
/// field editor's line, which `AppKitFormLayout.installField` puts in the middle of the box (C-436).
package final class SheetLineTextField: AccessibleTextField {
    /// The cell that draws the resting line as the field editor does.
    override package class var cellClass: AnyClass? {
        get { SheetLineCell.self }
        set {}
    }

    /// Called once the field takes the keyboard, before any edit begins.
    package var onFocus: (() -> Void)?
    /// The caret's ink, the system's when nil; the window's field editor is shared, so every field sets it.
    package var caretInk: ColourRole?

    /// Reports the focus, which draws the box's focused look before the first keystroke.
    override package func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took {
            (currentEditor() as? NSTextView)?.insertionPointColor = caretInk.map { FabricColor.color($0) } ?? .textInsertionPointColor
            onFocus?()
        }
        return took
    }
}

/// The cell of `SheetLineTextField`: the kit's `SetupLineTextCell`, a placeholder given as a plain string in the field's
/// font and the placeholder role.
final class SheetLineCell: SetupLineTextCell {
    override var placeholderFallback: (font: NSFont, ink: NSColor) {
        (font ?? FormKit.inputFont, FabricColor.color(.placeholder))
    }
}
