package import AppKit
package import FabricComponents
internal import QuartzCore

/// Binds a call command and the optional device menu to the kit's rendered control.
package final class CallControlCircle: CallSplitControl {
    /// The native button for the call command.
    package let button: CallControlButton
    /// The device menu button where the command has a device selector.
    package let chevron: CallPressableButton?
    /// The call command and last applied state.
    package private(set) var state: CallControlState
    /// Opens the device menu from the trailing segment.
    var onChevron: () -> Void = {}

    /// Builds the call control described by the current facts.
    init(state: CallControlState, shape: Shape, chevron chevronLabel: String? = nil, onPress: @escaping (CallControl) -> Void) {
        self.state = state
        button = CallControlButton(state: state, onPress: onPress)
        chevron = chevronLabel.map { _ in CallPressableButton(frame: .zero) }
        super.init(shape: shape, main: button, chevron: chevron,
                   chevronImage: FabricSymbol.image(SymbolUse(.chevronUp, CallVisualMetrics.deviceChevronGlyph, .semibold)), colours: Self.colours)
        button.onPressedChange = { [weak self] in
            guard let self else { return }
            self.setPressed(self.button.isPressed, .main)
        }
        if let chevron {
            chevron.onPressedChange = { [weak self, weak chevron] in
                if let chevron { self?.setPressed(chevron.isPressed, .chevron) }
            }
            chevron.target = self
            chevron.action = #selector(chevronPressed)
            chevron.identifier = NSUserInterfaceItemIdentifier(state.control.rawValue + ".devices")
            chevron.setVoiceOverLabel(chevronLabel)
            chevron.toolTip = chevronLabel
        }
        apply(state)
    }

    /// The control requires the room's action.
    package required init?(coder: NSCoder) { nil }

    /// Applies the current call state to the native action and its measured face.
    func apply(_ state: CallControlState) {
        self.state = state
        button.apply(state)
        refreshFace()
    }

    /// Refreshes the glyph after the controller selects the mini or large window.
    func resize(_ shape: Shape) {
        guard self.shape != shape else { return }
        self.shape = shape
        refreshFace()
    }

    /// Resolves the symbol for each negotiated control state.
    private func refreshFace() {
        let image: NSImage?
        if state.control == .screenShare {
            image = CallGlyph.screen(width: shape.screenWidth, label: state.label)
        } else {
            let name = state.control.symbol(reading: state.reading)
            if name == .headphones {
                image = SlackGlyph.headphones.image(width: shape.glyphSize + CallVisualMetrics.headphonesGlyphExpansion, label: "")
            } else {
                let symbol = FabricSymbol.image(SymbolUse(name, shape.glyphSize, .medium))
                image = state.control == .more ? symbol.map(Self.upright) : symbol
            }
        }
        showFace(isOn: state.isOn, enabled: state.isEnabled, image: image)
    }

    /// Resolves the control roles used independently of the media engine.
    private static func colours(_ appearance: NSAppearance) -> CallSplitColours {
        let design = DesignAppearance(appearance)
        return CallSplitColours(
            onPlate: FabricColor.resolved(.callControlOn, in: design).color,
            offPlate: FabricColor.resolved(.callControlOff, in: design).color,
            stage: FabricColor.resolved(.callStage, in: design).color,
            onInk: FabricColor.resolved(.callControlOnGlyph, in: design).color,
            offInk: FabricColor.resolved(.onPrimary, in: design).color,
            disabledInk: FabricColor.resolved(.disabledGlyph, in: design).color,
            pressed: FabricColor.resolved(.callControlPressed, in: design).color)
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

    /// Opens the current command's device menu.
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
            Look(fill: fill, ink: .onPrimary, radius: radius, size: CallButtonMetrics.leaveTitleSize, weight: .bold)
        }

        /// The translucent white button of the huddle chrome, white words: the ring mirror's Decline, the ended
        /// window's Close.
        package static let translucent = Look(
            fill: .callControlOff, ink: .onPrimary, radius: CallButtonMetrics.radius, size: CallButtonMetrics.titleSize, weight: .bold)

        /// The ring mirror's Decline on the blue card: Slack's Not Now, a lighter blue with white words (`huddles/049`).
        package static let ringDecline = Look(
            fill: .ringDecline, ink: .onPrimary, radius: CallButtonMetrics.radius, size: CallButtonMetrics.titleSize, weight: .bold)

        /// The white button with Slack's blue words: the ring mirror's Accept, Slack's Join.
        package static let ringJoin = Look(
            fill: .onPrimary, ink: .ringAcceptInk, radius: CallButtonMetrics.radius, size: CallButtonMetrics.titleSize, weight: .bold)

        /// The green primary button of Slack's dialogs, white words: the ended window's Call Back.
        package static let primary = Look(
            fill: .primaryGreen, ink: .onPrimary, radius: CallButtonMetrics.radius, size: CallButtonMetrics.titleSize, weight: .bold)
    }

    /// The look.
    package let look: Look
    /// The glyph, if any: Slack's outlined headphones for `.headphones`, else the SF Symbol.
    package private(set) var glyphName: SymbolName?
    /// The words, nil for the control's label.
    private let fixedWords: String?

    /// A button showing `state` drawn with `look`, `glyph` before its words (`words`, else the control's label).
    init(state: CallControlState, look: Look, glyph: SymbolName? = nil, words: String? = nil, onPress: @escaping (CallControl) -> Void = { _ in }) {
        self.look = look
        glyphName = glyph
        fixedWords = words
        super.init(state: state, onPress: onPress)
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
        paint()
    }

    /// Draws `symbol` before the words from now on.
    func show(glyph symbol: SymbolName?) {
        glyphName = symbol
        paint()
    }

    /// The width the words, the glyph and the padding take.
    package var fittingWidth: CGFloat {
        CallButtonFace.fittingWidth(of: self)
    }

    /// Resolves the colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The fill, the glyph and the words.
    private func paint() {
        let words = fixedWords ?? accessibilityLabel() ?? ""
        let font = FabricFont.font(size: look.size, weight: look.weight, design: .standard)
        let glyph: NSImage? = glyphName.flatMap { name in
            // Slack's buttons draw its outlined headphones (the ring mirror's Join), never SF's filled cups.
            name == .headphones ? SlackGlyph.headphones.image(width: look.size + 1, label: "") : FabricSymbol.image(SymbolUse(name, look.size, .semibold))
        }
        CallButtonFace.show(
            on: self, title: words, glyph: glyph, font: font, ink: FabricColor.color(look.ink),
            fill: FabricColor.color(look.fill), radius: look.radius, pressed: isPressed)
    }

    /// The fill: the look's, 24 percent darker while AppKit holds the button pressed. Slack's hovered Leave keeps its red
    /// (`huddles/029`), so there is no hover step.
    private func paintFill() {
        CallButtonFace.placeFill(on: self, colour: FabricColor.color(look.fill), radius: look.radius, pressed: isPressed)
    }
}

/// The call window's measured pressed step.
package typealias CallPressed = FabricComponents.CallPressed

/// Hands a participant's current shared avatar and call glyphs to the tile.
package final class CallParticipantTile: CallParticipantTileView {
    /// The avatar facts currently bound to the tile.
    private var face: AvatarContent?

    /// The badge's passive paper plane, measured from its visible ink.
    private static let invitationGlyph: CountBadgeGlyph? = {
        /// The paper plane at the invitation badge's visual size.
        let symbol = SymbolUse(.paperplane, CountBadgeStyle.invitationGlyphSize, .medium)
        return FabricSymbol.image(symbol).map { CountBadgeGlyph(image: $0, ink: GlyphInk.bounds(of: $0, key: symbol)) }
    }()

    /// Installs the call's labels and glyphs in the measured tile.
    init(role: Role) {
        super.init(
            role: role, nameFont: FabricFont.font(size: CallVisualMetrics.namePillType, weight: .regular, design: .standard),
            muteGlyph: FabricSymbol.image(SymbolUse(.micSlashFill, CallVisualMetrics.muteGlyph, .medium)),
            invitationGlyph: Self.invitationGlyph,
            avatarRadius: { FabricMetric.avatarRadius(side: $0) },
            colours: {
                let a = DesignAppearance($0)
                return CallParticipantColours(
                    tile: FabricColor.resolved(.callBandLight, in: a).color, pill: FabricColor.resolved(.callPill, in: a).color,
                    dim: FabricColor.resolved(.callInvitedDim, in: a).color, text: FabricColor.resolved(.onPrimary, in: a).color,
                    badge: FabricColor.resolved(.callControlOn, in: a).color, badgeInk: FabricColor.resolved(.callStage, in: a).color)
            })
    }

    /// The adapter requires the participant's role.
    package required init?(coder: NSCoder) { nil }

    /// Updates the supplied identity and the tile's mute and invitation markings.
    func show(name: String, face: AvatarContent?, muted: Bool, invited: Bool) {
        if self.face != face {
            self.face = face
            showPortrait { side in
                guard let face else { return nil }
                let avatar = AvatarView(side: side, surface: .card)
                avatar.show(face)
                return avatar
            }
        }
        show(name: name, muted: muted, invited: invited)
    }
}

/// The status of the call on the stage's top leading corner (DESIGN.md 3.25.4): "Calling…", the duration, "On hold",
/// in 12 pt Semibold white with tabular digits on Slack's dark pill, where Slack's stage carries its own top-left pill.
package final class CallStatusPill: CountBadgeView {
    /// The measured status capsule's height.
    static let height = CountBadgeStyle.callStatus.height

    /// The current status text read by the call window.
    package var words: NSTextField { digitsLabel }

    /// An empty status capsule, using the call stage's fill and text roles.
    init() {
        super.init(style: .callStatus) { appearance in
            let design = DesignAppearance(appearance)
            return CountBadgeColours(
                fill: FabricColor.resolved(.callPill, in: design).color,
                ink: FabricColor.resolved(.onPrimary, in: design).color)
        }
        words.font = CallType.status
    }

    /// Pills are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the current status with the stage's tabular font.
    func show(_ text: String) {
        show(style: .callStatus, digits: CountBadgeText(text, font: CallType.status))
    }

    /// The capsule fits the status words inside the space the stage offers.
    func fittingWidth(limit: CGFloat) -> CGFloat {
        min(fittingSize.width, limit)
    }
}
