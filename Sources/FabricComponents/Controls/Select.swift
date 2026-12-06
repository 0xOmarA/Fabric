public import AppKit

/// The common face measurements for pop-up and command select buttons (DESIGN C69 and channel-header/043).
nonisolated package struct SelectMetrics: Sendable {
    /// The height of either visible select face.
    package static let height: CGFloat = 36
    /// The measured inside edge of either face.
    package static let outlineWidth: CGFloat = 1
    /// The settings pop-up includes an exterior halo in its frame.
    package static let preferences = SelectMetrics(radius: 8, leading: 13, trailing: 13, gap: 12, glyphSide: 20, focusRoom: 4)
    /// The channel-details command menu uses a native exterior focus ring.
    package static let details = SelectMetrics(radius: 4, leading: 13, trailing: 16, gap: 12, glyphSide: 10, focusRoom: 0)
    /// Slack's directory filter menus ("All channels ⌄"), the chevron close against the title.
    package static let directoryFilter = SelectMetrics(radius: 8, leading: 13, trailing: 5, gap: 0, glyphSide: 16, focusRoom: 0)
    /// Slack's directory sort button ("Most recommended ⌄"): the order's words, then the chevron clear of the edge.
    package static let directorySort = SelectMetrics(radius: 4, leading: 11, trailing: 13, gap: 1, glyphSide: 16, focusRoom: 0)

    /// The boxed outline's radius.
    package let radius: CGFloat
    /// The title's inset from the leading edge.
    package let leading: CGFloat
    /// The chevron's inset from the trailing edge.
    package let trailing: CGFloat
    /// The minimum space between the title and chevron.
    package let gap: CGFloat
    /// The space reserved for the chevron.
    package let glyphSide: CGFloat
    /// The space outside the face but inside its view.
    package let focusRoom: CGFloat

    /// Measures the visible control from the same content slots it lays out.
    package func fittingWidth(titleWidth: CGFloat) -> CGFloat {
        (leading + titleWidth + gap + glyphSide + trailing).rounded(.up)
    }

    /// The face excludes the space reserved for an offscreen focus halo.
    fileprivate func face(in bounds: CGRect) -> CGRect {
        bounds.insetBy(dx: focusRoom, dy: focusRoom)
    }

    /// The single line's slot, centred in the field with a separate slot for the chevron.
    fileprivate func titleFrame(in face: CGRect, height: CGFloat, pixelAligned: Bool) -> CGRect {
        let y = face.midY - height / 2
        return CGRect(x: face.minX + leading, y: pixelAligned ? y.rounded() : y, width: max(0, face.width - fittingWidth(titleWidth: 0)), height: height)
    }

    /// The chevron's drawable rect in the measured trailing slot.
    fileprivate func glyphFrame(in face: CGRect, size: CGSize) -> CGRect {
        CGRect(x: face.maxX - trailing - size.width, y: face.midY - size.height / 2, width: size.width, height: size.height)
    }
}

/// The colours of a native select at its current press, focus and availability.
package struct SelectColours {
    /// The field's fill, which may change while the command menu is open.
    package let fill: NSColor?
    /// The inside outline at rest or focused.
    package let edge: NSColor
    /// The visible glyph and command-select title.
    package let ink: NSColor
    /// The Settings focus halo with its measured opacity.
    package let halo: NSColor?

    /// Supplies the select's roles in the current appearance and state.
    package init(fill: NSColor?, edge: NSColor, ink: NSColor, halo: NSColor? = nil) {
        self.fill = fill
        self.edge = edge
        self.ink = ink
        self.halo = halo
    }
}

/// The pop-up's cell, which VoiceOver presses: the host's choices show in place of AppKit's menu when it presents them.
private final class ChoicesPopUpCell: NSPopUpButtonCell {
    /// The picker the cell draws.
    private var picker: MenuPickerView? { unsafe controlView as? MenuPickerView }

    /// VoiceOver's press.
    override func accessibilityPerformPress() -> Bool {
        picker?.presentChoices() == true || super.accessibilityPerformPress()
    }

    /// VoiceOver's show-menu.
    override func accessibilityPerformShowMenu() -> Bool {
        picker?.presentChoices() == true || super.accessibilityPerformShowMenu()
    }

    /// A client's Press or Show Menu, which AppKit's pop-up cell takes here rather than through the methods above.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request; overridden, never called")
    nonisolated override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        let performed = MainActor.assumeIsolated {
            action == .press || action == .showMenu ? picker?.presentChoices() == true : false
        }
        if !performed {
            super.accessibilityPerformAction(action)
        }
    }
}

/// The standard native popup. AppKit retains selection, menu tracking, key operation and accessible value.
open class MenuPickerView: NSPopUpButton {
    /// The shape and content slots.
    private let metrics = SelectMetrics.preferences
    /// The passive trailing chevron.
    private let glyph: NSImage?
    /// The title attributes in the current appearance and enabled state.
    private var titleAttributes: (NSAppearance, Bool) -> [NSAttributedString.Key: Any]
    /// Resolves plate roles for current focus.
    private var colours: (NSAppearance, Bool) -> SelectColours
    /// Whether the select paints the custom exterior ring.
    package private(set) var showsFocus = false

    /// Transparent menus use grayscale antialiasing to keep text at the weight of neighbouring labels.
    package var usesGrayscaleText = false

    /// Shows the choices in place of AppKit's pop-up menu, given the picker, when set.
    package var presentsChoices: ((MenuPickerView) -> Void)?

    /// A press shows the host's choices when it presents them.
    override public func mouseDown(with event: NSEvent) {
        guard isEnabled, let presentsChoices else {
            super.mouseDown(with: event)
            return
        }
        presentsChoices(self)
    }

    /// The keyboard's press shows the host's choices when it presents them.
    override public func performClick(_ sender: Any?) {
        guard isEnabled, let presentsChoices else {
            super.performClick(sender)
            return
        }
        presentsChoices(self)
    }

    /// The cell that hands VoiceOver's press to the host's choices.
    override public class var cellClass: AnyClass? {
        get { ChoicesPopUpCell.self }
        set {}
    }

    /// Shows the host's choices for a press the cell took, when the host presents them; false when AppKit's menu should.
    fileprivate func presentChoices() -> Bool {
        guard isEnabled, let presentsChoices else { return false }
        presentsChoices(self)
        return true
    }

    /// A native picker displaying the selected option from its menu.
    package init(
        glyph: NSImage?, font: NSFont, attributes: @escaping (NSAppearance, Bool) -> [NSAttributedString.Key: Any],
        colours: @escaping (NSAppearance, Bool) -> SelectColours
    ) {
        self.glyph = glyph
        titleAttributes = attributes
        self.colours = colours
        super.init(frame: .zero, pullsDown: false)
        isBordered = false
        focusRingType = .none
        self.font = font
    }

    /// Pickers are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Updates contrast or theme in place without replacing the native menu.
    package func setColours(
        attributes: @escaping (NSAppearance, Bool) -> [NSAttributedString.Key: Any],
        colours: @escaping (NSAppearance, Bool) -> SelectColours
    ) {
        titleAttributes = attributes
        self.colours = colours
        needsDisplay = true
    }

    /// The layout rectangle is the visible field, excluding the backing for its focus halo.
    override public var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: metrics.focusRoom, left: metrics.focusRoom, bottom: metrics.focusRoom, right: metrics.focusRoom)
    }

    /// The current menu's widest choice determines the picker width.
    override public var intrinsicContentSize: NSSize {
        NSSize(width: metrics.fittingWidth(titleWidth: widestTitle), height: SelectMetrics.height)
    }

    /// The widest menu option measured in the control's display font.
    private var widestTitle: CGFloat {
        itemTitles.map { NSAttributedString(string: $0, attributes: titleAttributes(effectiveAppearance, true)).size().width }.max() ?? 0
    }

    /// Matches the exterior decoration to native responder changes.
    override public func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        setFocusDecoration(took)
        return took
    }

    /// Clears the exterior decoration when AppKit releases the responder.
    override public func resignFirstResponder() -> Bool {
        let gave = super.resignFirstResponder()
        if gave {
            setFocusDecoration(false)
        }
        return gave
    }

    /// The gallery supplies the same focus state without taking focus in a real window.
    package func setFocusDecoration(_ focused: Bool) {
        showsFocus = focused
        needsDisplay = true
    }

    /// Draws the measured popup face over the native button's menu and accessibility.
    override public func draw(_ dirtyRect: NSRect) {
        let focused = InteractionState(isEnabled: isEnabled, isFocused: showsFocus).drawsFocus
        let palette = colours(effectiveAppearance, focused)
        let face = metrics.face(in: bounds)
        let radius = metrics.radius
        if focused, let halo = palette.halo {
            let outerRadius = radius + metrics.focusRoom
            let outline = NSBezierPath(roundedRect: bounds, xRadius: outerRadius, yRadius: outerRadius)
            outline.append(NSBezierPath(roundedRect: face, xRadius: radius, yRadius: radius))
            outline.windingRule = .evenOdd
            halo.setFill()
            outline.fill()
        }
        let halfStroke = SelectMetrics.outlineWidth / 2
        let outline = NSBezierPath(roundedRect: face.insetBy(dx: halfStroke, dy: halfStroke), xRadius: radius, yRadius: radius)
        if let fill = palette.fill {
            fill.setFill()
            outline.fill()
        }
        palette.edge.setStroke()
        outline.lineWidth = SelectMetrics.outlineWidth
        outline.stroke()
        let title = NSAttributedString(string: titleOfSelectedItem ?? "", attributes: titleAttributes(effectiveAppearance, isEnabled))
        let context = usesGrayscaleText ? NSGraphicsContext.current?.cgContext : nil
        context?.saveGState()
        context?.setAllowsFontSmoothing(false)
        title.draw(
            with: metrics.titleFrame(in: face, height: title.size().height, pixelAligned: false),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        context?.restoreGState()
        drawGlyph(in: face, ink: palette.ink)
    }

    /// Tints the passive chevron and gives the disabled face its measured opacity.
    private func drawGlyph(in face: CGRect, ink: NSColor) {
        guard let glyph else {
            return
        }
        let tinted = NSImage(size: glyph.size, flipped: false) { @Sendable rect in
            glyph.draw(in: rect)
            ink.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(
            in: metrics.glyphFrame(in: face, size: glyph.size), from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.5,
            respectFlipped: true, hints: nil)
    }
}

/// A select that shows a previously committed choice and dispatches a command menu below its field.
open class CommandSelectView: NSButton {
    /// The widest the channel-details select grows, including its title and chevron.
    package static let maximumWidth: CGFloat = 224
    /// The current command menu.
    package var commandMenu: NSMenu
    /// The selected words, including the value VoiceOver reads.
    package var committedChoice: String {
        didSet { needsLayout = true }
    }
    /// Slot geometry shared with the native popup.
    private let metrics: SelectMetrics
    /// The passive title and chevron.
    private let words: NSTextField
    /// The chevron is decorative. Menu value and actions belong to this button.
    private let glyph = NSImageView()
    /// The host's inside-edge decoration.
    private let placeEdge: (CGRect, CGFloat, NSColor) -> Void
    /// Resolves the palette from the same hover and press states as a content button.
    private let colours: (NSAppearance, ButtonFaceState) -> SelectColours
    /// Whether the pointer has reach to the native action.
    private var isHovering = false
    /// Whether AppKit is holding the button's face down before activation.
    private var isHeld = false
    /// The command menu is being tracked.
    package private(set) var menuIsOpen = false
    /// The menu's native presenter, replaceable by an offscreen gallery probe.
    package var menuPresenter: @MainActor (NSMenu, CGPoint, NSView) -> Void
    /// Reports a pair of enter and exit transitions to the host.
    package var onPressChange: () -> Void = {}
    /// The vertical space between the select and its menu (channel-header/043).
    private static let menuGap: CGFloat = 4

    /// The cell reports held changes during native menu-button tracking.
    override public class var cellClass: AnyClass? {
        get { NativeHeldButtonCell.self }
        set {}
    }

    /// Creates the menu trigger and its announced choice and label.
    package init(
        choice: String, choices: NSMenu, label: String, title: NSTextField, glyph: NSImage?, metrics: SelectMetrics = .details,
        edgeLayer: CALayer? = nil, placeEdge: @escaping (CGRect, CGFloat, NSColor) -> Void = { _, _, _ in },
        colours: @escaping (NSAppearance, ButtonFaceState) -> SelectColours
    ) {
        self.metrics = metrics
        committedChoice = choice
        commandMenu = choices
        words = title
        self.placeEdge = placeEdge
        self.colours = colours
        menuPresenter = { menu, point, view in menu.popUp(positioning: nil, at: point, in: view) }
        super.init(frame: CGRect(x: 0, y: 0, width: Self.maximumWidth, height: SelectMetrics.height))
        isBordered = false
        self.title = ""
        wantsLayer = true
        if let edgeLayer {
            layer?.addSublayer(edgeLayer)
        }
        self.glyph.image = glyph
        words.setAccessibilityElement(false)
        words.cell?.setAccessibilityElement(false)
        self.glyph.setAccessibilityElement(false)
        self.glyph.cell?.setAccessibilityElement(false)
        addSubview(words)
        addSubview(self.glyph)
        target = self
        action = #selector(open(_:))
        setAccessibilityRole(.popUpButton)
        cell?.setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
        (cell as? NativeHeldButtonCell)?.heldDidChange = { [weak self] held in self?.setHeld(held) }
    }

    /// Selects are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The natural width, capped by the details card.
    package var measuredWidth: CGFloat {
        min(Self.maximumWidth, metrics.fittingWidth(titleWidth: measuredTitleFrame.width))
    }

    /// Measures the title using the native field used to draw it.
    private var measuredTitleFrame: CGRect {
        words.stringValue = committedChoice
        words.sizeToFit()
        return words.frame
    }

    /// Places the title and glyph into their measured slots.
    override public func layout() {
        super.layout()
        let measured = measuredTitleFrame.size
        let slot = metrics.titleFrame(in: bounds, height: measured.height, pixelAligned: true)
        words.frame = CGRect(x: slot.minX, y: slot.minY, width: min(measured.width, slot.width), height: slot.height)
        glyph.frame = metrics.glyphFrame(in: bounds, size: CGSize(width: metrics.glyphSide, height: metrics.glyphSide))
        let palette = currentColours()
        words.textColor = palette.ink
        glyph.contentTintColor = palette.ink
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeEdge(bounds, metrics.radius, palette.edge)
        placePlate(palette.fill)
        CATransaction.commit()
    }

    /// The pointer reached or left this native control.
    package func setHovered(_ hovered: Bool) {
        let reached = hovered && isEnabled
        guard isHovering != reached else {
            return
        }
        isHovering = reached
        refreshFace()
    }

    /// Updates the face immediately when native tracking holds or cancels the press.
    private func setHeld(_ held: Bool) {
        let pressed = held && isEnabled
        guard isHeld != pressed else {
            return
        }
        isHeld = pressed
        refreshFace()
    }

    /// A disabled select immediately stops painting reach and press.
    override public var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovering = false
                isHeld = false
            }
            refreshFace()
        }
    }

    /// Menu tracking keeps the pressed face even after the mouse press itself has ended.
    package var faceState: ButtonFaceState {
        ButtonFaceState(interaction: InteractionState(
            isEnabled: isEnabled, isHovered: isHovering, isPressed: menuIsOpen || isHeld))
    }

    /// The native focus mask uses the visible outline.
    override public func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: metrics.radius, yRadius: metrics.radius).fill()
    }

    /// The focus mask surrounds exactly the select face.
    override public var focusRingMaskBounds: CGRect { bounds }

    /// Updates role colours after an appearance switch.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Native programmatic activation ends its own highlight after the menu action returns.
    override public func performClick(_ sender: Any?) {
        defer { setHeld(false) }
        super.performClick(sender)
    }

    /// Native mouse, key and accessible activation open one command menu and unwind its pressed look.
    @objc private func open(_ sender: Any?) {
        guard isEnabled, !menuIsOpen else {
            return
        }
        setPressed(true)
        defer { setPressed(false) }
        menuPresenter(commandMenu, CGPoint(x: 0, y: isFlipped ? bounds.maxY + Self.menuGap : -Self.menuGap), self)
    }

    /// Changes only the face while the command menu is being tracked.
    private func setPressed(_ pressed: Bool) {
        menuIsOpen = pressed
        if !pressed {
            isHeld = false
        }
        refreshFace()
        onPressChange()
    }

    /// Uses the shared plate phase without changing the menu's native tracking.
    private func currentColours() -> SelectColours {
        colours(effectiveAppearance, faceState)
    }

    /// Applies the current model immediately. The shared pointer tracking component owns the hover fade.
    private func refreshFace() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placePlate(currentColours().fill)
        CATransaction.commit()
    }

    /// Applies the same interaction plate used on AppKit content buttons.
    private func placePlate(_ fill: NSColor?) {
        InteractionTreatmentLayer.placeFace(on: layer, geometry: InteractionGeometry(radius: metrics.radius, continuous: true), fill: fill)
    }

    /// Speaks the same value as the visible title.
    override public func accessibilityValue() -> Any? {
        committedChoice
    }
}
