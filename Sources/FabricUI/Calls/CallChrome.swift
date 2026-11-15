package import AppKit
internal import QuartzCore

/// One of the call window's two bands, Slack's huddle window chrome (`huddles/013`): a horizontal gradient between
/// `callBandLight` and `callBandDark`, the title band light at its leading end and the control band dark there. A band
/// takes no clicks, so the window moves by it.
final class CallBandView: NSView {
    /// Which end of the band is light.
    enum Shade {
        /// Light at the leading end: the title band.
        case lightLeading
        /// Dark at the leading end: the control band.
        case darkLeading
    }

    /// The band's shade.
    let shade: Shade
    /// The gradient.
    private let gradient = CAGradientLayer()

    /// A band of `shade`.
    init(shade: Shade) {
        self.shade = shade
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(gradient)
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        setAccessibilityElement(false)
        paint()
    }

    /// Bands are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The gradient fills the band.
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    /// Resolves the colours in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The gradient's colours, leading to trailing.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let light = FabricColor.color(.callBandLight).cgColor
            let dark = FabricColor.color(.callBandDark).cgColor
            gradient.colors = shade == .lightLeading ? [light, dark] : [dark, light]
        }
    }

    /// The band takes no clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// One [Call control] in Slack's huddle toolbar (DESIGN.md 3.25.4): a filled rounded square (radius 8) with its glyph,
/// the large window's 47 pt square with an 18 pt glyph (`huddles/013`) or the small window's 40 pt one with a 16 pt glyph
/// (`huddles/031`, Slack's current mini window). On (the microphone live, the camera on, a share running) the fill is
/// `callControlOn` under the dark `callControlOnGlyph`; off it is `callControlOff` under the white slashed glyph. The
/// microphone and the camera are Slack's splits, 77 pt in the large window (its main segment 42 pt) and 64 pt in the
/// small one (35 pt): the main segment, a hairline divider and the chevron segment, which opens the device menu. The
/// screen share draws Slack's hollow monitor (`CallGlyph.screen`). Disabled, an on fill is dimmed halfway to `callStage`
/// and an off glyph is `disabledGlyph`, so the row shows what a resume restores. The transparent button over the shape
/// takes the click, the focus and VoiceOver.
///
/// ```swift
/// let circle = CallControlCircle(state: state, shape: .large, chevron: true) { control in … }
/// circle.apply(next)
/// ```
package final class CallControlCircle: NSView {
    /// The control's size: both are rounded squares of radius 8.
    package enum Shape: Equatable {
        /// The large window's 47 pt square.
        case large
        /// The small window's 40 pt square.
        case small

        /// The side of the shape.
        package var side: CGFloat {
            switch self {
            case .large: CallWindowLayout.control
            case .small: CallWindowLayout.smallControl
            }
        }

        /// The width of a split control.
        package var splitWidth: CGFloat {
            switch self {
            case .large: CallWindowLayout.splitControl
            case .small: CallWindowLayout.smallSplitControl
            }
        }

        /// The main segment of a split control, before its divider.
        package var splitMain: CGFloat {
            switch self {
            case .large: CallWindowLayout.splitMain
            case .small: CallWindowLayout.smallSplitMain
            }
        }

        /// The glyph's point size.
        package var glyphSize: CGFloat {
            switch self {
            case .large: 18
            case .small: 16
            }
        }

        /// The screen share monitor's width: Slack's 20 pt in the large window, 18 pt in the small one.
        var screenWidth: CGFloat {
            switch self {
            case .large: 20
            case .small: 18
            }
        }
    }

    /// The button over the shape's main segment.
    package let button: CallControlButton
    /// The fill of the shape.
    package let disc = NSView()
    /// The glyph.
    package let glyph = NSImageView()
    /// The chevron segment's button, which opens the device menu; nil without a segment.
    package let chevron: CallPressableButton?
    /// The chevron's glyph.
    package let chevronGlyph = NSImageView()
    /// The divider between the segments.
    private let divider = NSView()
    /// What each segment lays over the shape's fill, clipped to the shape's rounded corners: the on fill while its menu
    /// is open, and over that black at the pressed step while it is pressed.
    private let overlays = (main: (fill: CALayer(), shade: CALayer()), chevron: (fill: CALayer(), shade: CALayer()))
    /// The segments whose menu shows now.
    package private(set) var openSegments: Set<Segment> = []

    /// A segment of the control.
    package enum Segment: Hashable, Sendable {
        /// The main segment: the control itself, More's menu.
        case main
        /// The chevron segment of a split control: its device menu.
        case chevron
    }

    /// How a segment is drawn now.
    package enum SegmentLook: Equatable, Sendable {
        /// The state's fill.
        case rest
        /// Black at the pressed step over the fill, while AppKit holds the segment pressed, or while the menu of a
        /// segment already drawn in the on fill is open.
        case pressed
        /// The on fill and its dark glyph while the segment's menu is open: Slack's open overflow and open chevron
        /// (`huddles/025`, `huddles/023`).
        case open
        /// The open look with black at the pressed step over it, pressed again while its menu is open.
        case openPressed
    }
    /// What the control shows.
    package private(set) var state: CallControlState
    /// The size.
    package var shape: Shape {
        didSet {
            guard shape != oldValue else {
                return
            }
            showGlyph()
            needsLayout = true
            paint()
        }
    }
    /// What the chevron asks for.
    var onChevron: () -> Void = {}

    /// A control of `shape` showing `state`, with a chevron segment labelled `chevronLabel` when it is given; presses go
    /// to `onPress`.
    init(state: CallControlState, shape: Shape, chevron chevronLabel: String? = nil, onPress: @escaping (CallControl) -> Void) {
        self.state = state
        self.shape = shape
        button = CallControlButton(state: state, onPress: onPress)
        chevron = chevronLabel == nil ? nil : CallPressableButton(frame: .zero)
        super.init(frame: CGRect(x: 0, y: 0, width: shape.side, height: shape.side))
        wantsLayer = true
        disc.wantsLayer = true
        disc.layer?.cornerCurve = .continuous
        disc.layer?.masksToBounds = true
        for layer in [overlays.main.fill, overlays.main.shade, overlays.chevron.fill, overlays.chevron.shade] {
            disc.layer?.addSublayer(layer)
        }
        button.onPressedChange = { [weak self] in
            self?.paintSegments()
        }
        disc.setAccessibilityElement(false)
        glyph.imageScaling = .scaleNone
        glyph.imageAlignment = .alignCenter
        glyph.hideFromVoiceOver()
        button.isBordered = false
        button.isTransparent = true
        addSubview(disc)
        addSubview(glyph)
        addSubview(button)
        if let chevron {
            divider.wantsLayer = true
            divider.setAccessibilityElement(false)
            chevronGlyph.imageScaling = .scaleNone
            chevronGlyph.hideFromVoiceOver()
            chevronGlyph.image = FabricSymbol.image(SymbolUse(.chevronUp, 11, .semibold))
            chevron.title = ""
            chevron.isBordered = false
            chevron.isTransparent = true
            chevron.onPressedChange = { [weak self] in
                self?.paintSegments()
            }
            chevron.target = self
            chevron.action = #selector(chevronPressed)
            chevron.identifier = NSUserInterfaceItemIdentifier(state.control.rawValue + ".devices")
            chevron.setVoiceOverLabel(chevronLabel)
            chevron.toolTip = chevronLabel
            addSubview(divider)
            addSubview(chevronGlyph)
            addSubview(chevron)
        }
        apply(state)
    }

    /// Controls are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Whether the control draws Slack's split: the microphone and the camera, with their chevron segments.
    private var isSplit: Bool {
        chevron != nil
    }

    /// The control's width: the shape's side, or Slack's split (77 pt large, 64 pt small).
    package var width: CGFloat {
        isSplit ? shape.splitWidth : shape.side
    }

    /// Shows `state`: the fill and the glyph of the state in their colours, and the button's label and enablement.
    func apply(_ state: CallControlState) {
        self.state = state
        button.apply(state)
        chevron?.isEnabled = state.isEnabled
        showGlyph()
        paint()
        needsLayout = true
    }

    /// The state's glyph at the shape's size: Slack's hollow monitor for the screen share, the upright ellipsis for more
    /// (Slack's more control), Slack's outlined headphones for `.headphones`, SF Symbols' glyph otherwise.
    private func showGlyph() {
        if state.control == .screenShare {
            glyph.image = CallGlyph.screen(width: shape.screenWidth, label: state.label)
            return
        }
        let name = state.control.symbol(reading: state.reading)
        if name == .headphones {
            glyph.image = SlackGlyph.headphones.image(width: shape.glyphSize + 1, label: "")
            return
        }
        let image = FabricSymbol.image(SymbolUse(name, shape.glyphSize, .medium))
        glyph.image = state.control == .more ? image.map(Self.upright) : image
    }

    /// Lays the segments out.
    override package func layout() {
        super.layout()
        let side = shape.side
        disc.frame = bounds
        disc.layer?.cornerRadius = CallWindowLayout.controlRadius
        let mainWidth = isSplit ? shape.splitMain : side
        let main = CGRect(x: 0, y: 0, width: mainWidth, height: bounds.height)
        glyph.frame = main
        button.frame = main
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let chevronFrame = isSplit ? CGRect(x: mainWidth, y: 0, width: max(0, bounds.width - mainWidth), height: bounds.height) : .zero
        for (layer, frame) in [(overlays.main.fill, main), (overlays.main.shade, main), (overlays.chevron.fill, chevronFrame), (overlays.chevron.shade, chevronFrame)] {
            layer.frame = frame
        }
        CATransaction.commit()
        guard let chevron else {
            return
        }
        let dividerInset: CGFloat = shape == .large ? 12 : 10
        divider.frame = CGRect(x: mainWidth, y: dividerInset, width: 1, height: max(0, bounds.height - 2 * dividerInset))
        let segment = CGRect(x: mainWidth + 1, y: 0, width: max(0, bounds.width - mainWidth - 1), height: bounds.height)
        chevronGlyph.frame = segment
        chevron.frame = segment
    }

    /// Resolves the colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The fill's and the glyphs' colours.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let on = FabricColor.color(.callControlOn)
            let fill: NSColor =
                if state.isOn {
                    state.isEnabled ? on : on.blended(withFraction: 0.5, of: FabricColor.color(.callStage)) ?? on
                } else {
                    FabricColor.color(.callControlOff)
                }
            disc.layer?.backgroundColor = fill.cgColor
            let ink = ink
            divider.layer?.backgroundColor = ink.withAlphaComponent(0.25).cgColor
        }
        paintSegments()
    }

    /// How `segment` is drawn now: pressed while AppKit holds its button pressed, open while its menu shows.
    package func look(of segment: Segment) -> SegmentLook {
        let pressed =
            switch segment {
            case .main: button.isPressed
            case .chevron: chevron?.isPressed == true
            }
        let open = openSegments.contains(segment)
        switch (open && !state.isOn, pressed || open) {
        case (true, _): return pressed ? .openPressed : .open
        case (false, true): return .pressed
        case (false, false): return .rest
        }
    }

    /// Marks `segment`'s menu open or closed: an open segment keeps the open look until its menu closes.
    package func setOpen(_ open: Bool, _ segment: Segment) {
        let before = openSegments
        if open {
            openSegments.insert(segment)
        } else {
            openSegments.remove(segment)
        }
        if openSegments != before {
            paintSegments()
        }
    }

    /// Each segment's overlay and glyph colour for its look; nothing is laid out, only two layers' colours and the
    /// glyphs' tint change.
    private func paintSegments() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let on = FabricColor.color(.callControlOn).cgColor
            let shade = FabricColor.color(.callControlPressed).cgColor
            for (segment, overlay, image) in [(Segment.main, overlays.main, glyph), (.chevron, overlays.chevron, chevronGlyph)] {
                let look = look(of: segment)
                let open = look == .open || look == .openPressed
                overlay.fill.backgroundColor = open ? on : nil
                overlay.shade.backgroundColor = look == .pressed || look == .openPressed ? shade : nil
                image.contentTintColor = open ? FabricColor.color(.callControlOnGlyph) : ink
            }
        }
        CATransaction.commit()
    }

    /// `image` turned a quarter turn, a template still.
    static func upright(_ image: NSImage) -> NSImage {
        let turned = NSImage(size: NSSize(width: image.size.height, height: image.size.width), flipped: false) { rect in
            let transform = NSAffineTransform()
            transform.translateX(by: rect.width / 2, yBy: rect.height / 2)
            transform.rotate(byDegrees: 90)
            transform.translateX(by: -image.size.width / 2, yBy: -image.size.height / 2)
            transform.concat()
            image.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        turned.isTemplate = true
        return turned
    }

    /// The glyph's colour for the state.
    package var ink: NSColor {
        if state.isOn {
            FabricColor.color(.callControlOnGlyph)
        } else if !state.isEnabled {
            FabricColor.color(.disabledGlyph)
        } else {
            FabricColor.color(.onPrimary)
        }
    }

    /// The chevron's press.
    @objc private func chevronPressed() {
        onChevron()
    }
}

/// A labelled call button drawn flat in Slack's huddle language (DESIGN.md 3.25.3, 3.25.4): a filled rounded rectangle
/// with an optional glyph and its words, Leave's Slack red, the ring mirror's white Join and translucent Decline, the
/// ended window's Close and Call Back, the docked bar's Leave.
///
/// ```swift
/// let leave = CallFlatButton(state: hangUp, look: .leave(radius: 8), words: CallStrings.leave)
/// ```
package final class CallFlatButton: CallControlButton {
    /// How the button is drawn.
    package struct Look: Equatable {
        /// The fill.
        package let fill: ColourRole
        /// The glyph's and the words' colour.
        package let ink: ColourRole
        /// The corner radius.
        package let radius: CGFloat
        /// The words' size and weight.
        package let size: CGFloat
        /// The words' weight.
        package let weight: FontWeight

        /// Slack's red Leave of radius `radius`, its word in 15 pt Bold white.
        package static func leave(radius: CGFloat, fill: ColourRole = .callLeave) -> Look {
            Look(fill: fill, ink: .onPrimary, radius: radius, size: 15, weight: .bold)
        }

        /// The translucent white button of the huddle chrome, white words: the ring mirror's Decline, the ended
        /// window's Close.
        package static let translucent = Look(fill: .callControlOff, ink: .onPrimary, radius: 6, size: 14, weight: .bold)

        /// The ring mirror's Decline on the blue card: Slack's Not Now, a lighter blue with white words (`huddles/049`).
        package static let ringDecline = Look(fill: .ringDecline, ink: .onPrimary, radius: 6, size: 14, weight: .bold)

        /// The white button with Slack's blue words: the ring mirror's Accept, Slack's Join.
        package static let ringJoin = Look(fill: .onPrimary, ink: .ringAcceptInk, radius: 6, size: 14, weight: .bold)

        /// The green primary button of Slack's dialogs, white words: the ended window's Call Back.
        package static let primary = Look(fill: .primaryGreen, ink: .onPrimary, radius: 6, size: 14, weight: .bold)
    }

    /// The look.
    package let look: Look
    /// The glyph, if any: Slack's outlined headphones for `.headphones`, else the SF Symbol.
    package private(set) var glyphName: SymbolName?
    /// The words, nil for the control's label.
    private let fixedWords: String?
    /// The space between the glyph and the words.
    static let spacing: CGFloat = 6
    /// The padding on each side of the words.
    static let padding: CGFloat = 16

    /// A button showing `state` drawn with `look`, `glyph` before its words (`words`, else the control's label).
    init(state: CallControlState, look: Look, glyph: SymbolName? = nil, words: String? = nil, onPress: @escaping (CallControl) -> Void = { _ in }) {
        self.look = look
        glyphName = glyph
        fixedWords = words
        super.init(state: state, onPress: onPress)
        isBordered = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        imageHugsTitle = true
        onPressedChange = { [weak self] in
            self?.paintFill()
        }
        apply(state)
    }

    /// Buttons are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The words shown.
    package var words: String {
        attributedTitle.string.trimmingCharacters(in: .whitespaces)
    }

    /// Shows `state`: the words, the glyph, their colour, and the button's label and enablement. A button with words
    /// of its own reads them, its visible title (DESIGN.md 3.32.3), and keeps the control's label as its tooltip.
    override func apply(_ state: CallControlState) {
        super.apply(state)
        if let fixedWords {
            setVoiceOverLabel(fixedWords)
        }
        paint(state)
    }

    /// Draws `symbol` before the words from now on.
    func show(glyph symbol: SymbolName?) {
        glyphName = symbol
        paint(nil)
    }

    /// The width the words, the glyph and the padding take.
    package var fittingWidth: CGFloat {
        let wordsWidth = ceil((words as NSString).size(withAttributes: [.font: font as Any]).width)
        let glyphWidth = image.map { $0.size.width + Self.spacing } ?? 0
        return (wordsWidth + glyphWidth + Self.padding * 2).rounded(.up)
    }

    /// Resolves the colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint(nil)
    }

    /// The fill, the glyph and the words.
    private func paint(_ state: CallControlState?) {
        let words = fixedWords ?? accessibilityLabel() ?? ""
        let ink = FabricColor.color(look.ink)
        let font = FabricFont.font(size: look.size, weight: look.weight, design: .standard)
        self.font = font
        image = glyphName.flatMap { name in
            // Slack's buttons draw its outlined headphones (the ring mirror's Join), never SF's filled cups.
            name == .headphones ? SlackGlyph.headphones.image(width: look.size + 1, label: "") : FabricSymbol.image(SymbolUse(name, look.size, .semibold))
        }
        imagePosition = image == nil ? .noImage : .imageLeading
        contentTintColor = ink
        let prefix = image == nil ? "" : " "
        attributedTitle = NSAttributedString(string: prefix + words, attributes: [.font: font, .foregroundColor: ink])
        paintFill()
        layer?.cornerRadius = look.radius
        alphaValue = isEnabled ? 1 : 0.5
    }

    /// The fill: the look's, 24 percent darker while AppKit holds the button pressed. Slack's hovered Leave keeps its red
    /// (`huddles/029`), so there is no hover step.
    private func paintFill() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill = FabricColor.color(look.fill)
            layer?.backgroundColor = (isPressed ? CallPressed.darkened(fill) : fill).cgColor
        }
    }
}

/// The call window's pressed step (DESIGN.md 3.25.4): a control 24 percent darker while AppKit holds it pressed, the
/// filled button's pressed step (the lead's decisions of 2026-11-13): `callControlPressed`, black at `shade`, over a
/// square of the control row, whose fill lets the stage through, and a flat button's opaque fill darkened by as much, as
/// its words are drawn in its own layer. Slack's huddle toolbar draws no hover look (`huddles/024`), so there is no hover step.
package enum CallPressed {
    /// The pressed step: the black of `callControlPressed`, laid over a pressed square.
    package static let shade: CGFloat = 0.24

    /// `colour` 24 percent darker, its alpha kept: black at `shade` laid over it, in sRGB.
    package static func darkened(_ colour: NSColor) -> NSColor {
        guard let srgb = colour.usingColorSpace(.sRGB) else {
            return colour
        }
        let keep = 1 - shade
        return NSColor(srgbRed: srgb.redComponent * keep, green: srgb.greenComponent * keep, blue: srgb.blueComponent * keep, alpha: srgb.alphaComponent)
    }
}

/// The call window's title: Slack's centred outlined headphones and "Huddle with …" line (`huddles/013`, `huddles/031`),
/// here "Call with Ava Chen" in Bold white, the headphones 13 pt wide before 15 pt words in the large window and 11 pt
/// before 13 pt words in the small one. It is a button that opens the call's conversation; a remote share and the
/// failure texts take its words (3.25.4, 3.25.5).
package final class CallTitleView: NSView {
    /// The button: the glyph and the words.
    package let button = NSButton(title: "", target: nil, action: nil)
    /// The pointing hand over the title, a click on which opens the conversation.
    package let pointerHand = PointerHand()
    /// What a press does.
    var onPress: () -> Void
    /// The words' size: 15 pt in the large window, 13 pt in the small one.
    var size: CGFloat = 15 {
        didSet {
            show(text)
        }
    }
    /// The words shown.
    package private(set) var text = ""

    /// A title whose press calls `onPress`.
    init(onPress: @escaping () -> Void = {}) {
        self.onPress = onPress
        super.init(frame: .zero)
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.target = self
        button.action = #selector(pressed)
        button.toolTip = CallStrings.showConversation
        button.setAccessibilityHelp(CallStrings.showConversation)
        button.identifier = NSUserInterfaceItemIdentifier("nameCapsule")
        (button.cell as? NSButtonCell)?.highlightsBy = []
        addSubview(button)
        pointerHand.install(on: button)
    }

    /// Titles are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `text` after the headphones glyph.
    func show(_ text: String) {
        self.text = text
        let ink = FabricColor.color(.onPrimary)
        let font = FabricFont.font(size: size, weight: .bold, design: .standard)
        button.image = SlackGlyph.headphones.image(width: Self.glyphWidth(forWords: size), label: "")
        button.contentTintColor = ink
        button.attributedTitle = NSAttributedString(string: " " + text, attributes: [.font: font, .foregroundColor: ink])
        button.setVoiceOverLabel(text)
        needsLayout = true
    }

    /// The headphones' width before words of `size`: Slack's 13 pt before 15 pt words (`huddles/013`) and 11 pt before
    /// 13 pt words (`huddles/037`).
    package static func glyphWidth(forWords size: CGFloat) -> CGFloat {
        size - 2
    }

    /// The title's width: the glyph and the words.
    package var fittingWidth: CGFloat {
        ceil(button.fittingSize.width)
    }

    /// The button fills the title.
    override package func layout() {
        super.layout()
        button.frame = bounds
    }

    /// Forwards a press.
    @objc private func pressed() {
        onPress()
    }
}

/// One participant's tile of the call window's stage, as Slack's huddle tiles (`huddles/013`, `huddles/037`): the
/// picture (the camera or the shared screen, aspect fill) over the person's avatar, which fills the tile while no
/// picture shows; a dark name pill at the bottom leading corner of a large tile; while the call still rings for the
/// peer, Slack's invited look: a grey veil over the picture or avatar and the lilac paper plane badge flush in the top
/// leading corner.
package final class CallParticipantTile: NSView {
    /// Whose tile it is.
    package enum Role: Equatable {
        /// This side.
        case me
        /// The other side.
        case peer
        /// This side's shared content.
        case share
    }

    /// Whose tile it is.
    package let role: Role
    /// The name pill.
    package let pill = NSView()
    /// The pill's words.
    package let pillWords = NSTextField(labelWithString: "")
    /// The pill's muted microphone glyph.
    private let pillGlyph = NSImageView()
    /// The invited badge: Slack's lilac square flush in the tile's top leading corner, only its bottom trailing corner
    /// rounded (`huddles/037`); the tile's own corner rounds its top leading one.
    package let badge = CallCornerBadge()
    /// The badge's paper plane.
    package let badgeGlyph = NSImageView()
    /// The grey veil over an invited peer's picture or avatar, under the badge, as Slack dims the tile of a person the
    /// call still rings for.
    package let invitedDim = NSView()
    /// The badge's side (`huddles/037`: 52 px of a 2x capture).
    package static let badgeSide: CGFloat = 26
    /// The radius of the badge's bottom trailing corner.
    package static let badgeRadius: CGFloat = 4
    /// The paper plane's point size: its ink about 15 pt, as Slack's (`huddles/037`: 16 x 14 pt).
    package static let badgeGlyphSize: CGFloat = 14.5
    /// The avatar, rebuilt when the tile's side changes.
    private var avatar: AvatarView?
    /// The avatar's content.
    private var face: AvatarContent?
    /// The picture view, when the picture is one.
    private var picture: NSView?
    /// The picture layer, when the picture is a camera preview.
    private var pictureLayer: CALayer?
    /// Whether the pill shows the muted microphone.
    private var muted = false

    /// A tile for `role`.
    init(role: Role) {
        self.role = role
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        pill.wantsLayer = true
        pillWords.font = FabricFont.font(size: 14, weight: .regular, design: .standard)
        pillWords.lineBreakMode = .byTruncatingTail
        pillGlyph.imageScaling = .scaleNone
        pillGlyph.image = FabricSymbol.image(SymbolUse(.micSlashFill, 12, .medium))
        badge.radius = Self.badgeRadius
        badge.isHidden = true
        badgeGlyph.imageScaling = .scaleNone
        badgeGlyph.imageAlignment = .alignCenter
        badgeGlyph.image = FabricSymbol.image(SymbolUse(.paperplane, Self.badgeGlyphSize, .medium))
        badge.addSubview(badgeGlyph)
        invitedDim.wantsLayer = true
        invitedDim.isHidden = true
        [invitedDim, pill, badge].forEach(addSubview)
        pill.addSubview(pillGlyph)
        pill.addSubview(pillWords)
        [pillWords, pillGlyph, badge, badgeGlyph, invitedDim].forEach { $0.hideFromVoiceOver() }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        paint()
    }

    /// Tiles are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// No help: the tooltip names the person for the pointer, and VoiceOver reads the name once, as the tile's label, not
    /// again as its help, as AppKit would read a view's tooltip.
    override package func accessibilityHelp() -> String? {
        nil
    }

    /// Shows the person `face` named `name`, the pill's muted glyph while `muted`, the invited badge while `invited`.
    func show(name: String, face: AvatarContent?, muted: Bool, invited: Bool) {
        pillWords.stringValue = name
        // Slack names the person when the pointer rests on a tile (`huddles/020`); a small tile shows no pill. The share
        // tile shows its words.
        toolTip = role == .share ? nil : name
        self.muted = muted
        pillGlyph.isHidden = !muted
        badge.isHidden = !invited
        invitedDim.isHidden = !invited
        if self.face != face {
            self.face = face
            avatar?.removeFromSuperview()
            avatar = nil
        }
        needsLayout = true
    }

    /// Shows `view` as the tile's picture, aspect fill, over the avatar.
    func show(picture view: NSView?) {
        guard view !== picture else {
            return
        }
        picture?.removeFromSuperview()
        picture = view
        if let view {
            view.removeFromSuperview()
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view, positioned: .below, relativeTo: invitedDim)
        }
    }

    /// Shows `preview` (a camera preview) as the tile's picture, aspect fill, over the avatar.
    func show(layer preview: CALayer?) {
        guard preview !== pictureLayer else {
            return
        }
        pictureLayer?.removeFromSuperlayer()
        pictureLayer = preview
        if let preview, let layer {
            preview.frame = bounds
            preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer.insertSublayer(preview, above: avatar?.layer)
        }
    }

    /// Whether the picture shows: a picture view that is not hidden, or a camera preview.
    package var showsPicture: Bool {
        (picture.map { !$0.isHidden } ?? false) || pictureLayer != nil
    }

    /// Whether the tile draws its name pill: large tiles do, Slack's small ones do not.
    package var showsPill: Bool {
        bounds.width >= CallWindowLayout.pillTile
    }

    /// Lays the avatar, the picture, the pill and the badge out.
    override package func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        // A small tile takes its avatar's radius, so no band of the tile's fill shows round the avatar's corners.
        layer?.cornerRadius = side >= CallWindowLayout.pillTile ? CallWindowLayout.tileRadius : FabricMetric.avatarRadius(side: side)
        if let face, avatar?.side != side, side > 0 {
            avatar?.removeFromSuperview()
            let made = AvatarView(side: side, surface: .card)
            made.show(face)
            addSubview(made, positioned: .below, relativeTo: picture ?? invitedDim)
            avatar = made
        }
        avatar?.frame = CGRect(x: ((bounds.width - side) / 2).rounded(), y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
        // The picture covers the avatar while it shows; the avatar stands in for a camera that is off.
        avatar?.isHidden = showsPicture
        picture?.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer?.frame = bounds
        CATransaction.commit()
        pill.isHidden = !showsPill || pillWords.stringValue.isEmpty
        let height = CallWindowLayout.pillHeight
        let glyphWidth: CGFloat = muted ? 12 + 6 : 0
        let wordsWidth = min(ceil(pillWords.fittingSize.width), max(0, bounds.width - 2 * CallWindowLayout.pillInset - 24 - glyphWidth))
        let pillWidth = 12 + glyphWidth + wordsWidth + 12
        pill.frame = CGRect(x: CallWindowLayout.pillInset, y: CallWindowLayout.pillInset, width: pillWidth, height: height)
        pill.layer?.cornerRadius = height / 2
        pillGlyph.frame = CGRect(x: 12, y: 0, width: 12, height: height)
        let wordsHeight = ceil(pillWords.fittingSize.height)
        pillWords.frame = CGRect(x: 12 + glyphWidth, y: ((height - wordsHeight) / 2).rounded(), width: wordsWidth, height: wordsHeight)
        invitedDim.frame = bounds
        badge.frame = CGRect(x: 0, y: bounds.height - Self.badgeSide, width: Self.badgeSide, height: Self.badgeSide)
        badgeGlyph.frame = badge.bounds
    }

    /// Resolves the colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The tile's, the pill's and the badge's colours.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = FabricColor.color(.callBandLight).cgColor
            pill.layer?.backgroundColor = FabricColor.color(.callPill).cgColor
            invitedDim.layer?.backgroundColor = FabricColor.color(.callInvitedDim).cgColor
        }
        pillWords.textColor = FabricColor.color(.onPrimary)
        pillGlyph.contentTintColor = FabricColor.color(.onPrimary)
        badgeGlyph.contentTintColor = FabricColor.color(.callStage)
        badge.fill = FabricColor.color(.callControlOn)
    }
}

/// The invited badge's square: filled, only its bottom trailing corner rounded, drawn as a path, so the shape holds
/// in every renderer (a layer's masked corners are not drawn by every one).
package final class CallCornerBadge: NSView {
    /// The fill.
    var fill: NSColor = .clear {
        didSet { needsDisplay = true }
    }
    /// The bottom trailing corner's radius.
    package internal(set) var radius: CGFloat = 4 {
        didSet { needsDisplay = true }
    }

    /// The square, its bottom trailing corner rounded.
    package var shape: CGPath {
        let rect = bounds
        let corner = min(radius, rect.width / 2, rect.height / 2)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - corner, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: corner)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }

    /// Draws the square.
    override package func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        context.addPath(shape)
        context.setFillColor(fill.cgColor)
        context.fillPath()
    }
}

/// The status of the call on the stage's top leading corner (DESIGN.md 3.25.4): "Calling…", the duration, "On hold",
/// in 12 pt Semibold white with tabular digits on Slack's dark pill, where Slack's stage carries its own top-left pill.
package final class CallStatusPill: NSView {
    /// The words.
    package let words = NSTextField(labelWithString: "")
    /// The pill's height.
    static let height: CGFloat = 24

    /// An empty pill.
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        words.font = CallType.status
        words.lineBreakMode = .byTruncatingTail
        words.hideFromVoiceOver()
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        paint()
    }

    /// Pills are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `text`.
    func show(_ text: String) {
        words.stringValue = text
        setAccessibilityLabel(text)
        needsLayout = true
    }

    /// The pill's width for its words, at most `limit`.
    func fittingWidth(limit: CGFloat) -> CGFloat {
        min(ceil(words.fittingSize.width) + 20, limit)
    }

    /// Centres the words.
    override package func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let height = ceil(words.fittingSize.height)
        words.frame = CGRect(x: 10, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - 20), height: height)
    }

    /// Resolves the colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The pill's colours.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = FabricColor.color(.callPill).cgColor
        }
        words.textColor = FabricColor.color(.onPrimary)
    }
}
