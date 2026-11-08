package import AppKit
internal import QuartzCore

/// Glass views inside a glass container are drawn by the container whatever their `isHidden` says, so the call
/// surfaces add and remove them instead of hiding them.
@MainActor
enum GlassPresence {
    /// Puts `view` in `parent` when `shown`, at the top of its siblings, and takes it out otherwise.
    static func set(_ view: NSView, shown: Bool, in parent: NSView) {
        let present = parent.subviews.contains(view)
        if shown && !present {
            parent.addSubview(view)
        } else if !shown && present {
            view.removeFromSuperview()
        }
    }

    /// Whether `view` is in `parent`.
    static func isShown(_ view: NSView, in parent: NSView) -> Bool {
        parent.subviews.contains(view)
    }
}

/// The type sizes of the call surfaces (DESIGN.md 3.25.2 to 3.25.6).
nonisolated enum CallType {
    /// The name capsule's name and the in-call item's label: 13 pt Semibold.
    static var capsuleName: NSFont { FabricFont.font(.callName) }
    /// The audio and ended windows' name: 17 pt Bold.
    static var windowName: NSFont { FabricFont.font(size: 17, weight: .bold, design: .standard) }
    /// The status line: 13 pt with tabular digits.
    static var status: NSFont { FabricFont.font(size: 13, weight: .regular, design: .monospacedDigits) }
    /// The held label over the video: 22 pt Bold.
    static var held: NSFont { FabricFont.font(size: 22, weight: .bold, design: .standard) }
    /// End's word: 15 pt Bold.
    static var end: NSFont { FabricFont.font(size: 15, weight: .bold, design: .standard) }
    /// The words of the ring mirror's and the ended window's capsules: 13 pt Semibold.
    static var capsuleButton: NSFont { FabricFont.font(size: 13, weight: .semibold, design: .standard) }
    /// The ring mirror's caller: 14 pt Bold.
    static var mirrorName: NSFont { FabricFont.font(size: 14, weight: .bold, design: .standard) }
    /// The ring mirror's kind line: 12.5 pt.
    static var mirrorKind: NSFont { FabricFont.font(size: 12.5, weight: .regular, design: .standard) }
    /// The "Sharing Screen" capsule: 12 pt Semibold.
    static var sharing: NSFont { FabricFont.font(size: 12, weight: .semibold, design: .standard) }
}

/// The identifiers through which the call surfaces name their design regions (DESIGN.md 5.5: `fabric.design.<region>`),
/// so `GlassAudit` reads each glass host by region.
nonisolated enum CallRegion {
    /// The video window's control row and name capsule (`call-controls`).
    static let controls = NSUserInterfaceItemIdentifier("fabric.design.call-controls")
    /// The audio window's control row (`call-audio-controls`).
    static let audioControls = NSUserInterfaceItemIdentifier("fabric.design.call-audio-controls")
    /// The ended window's Close and Call Back (`call-ended-actions`).
    static let endedActions = NSUserInterfaceItemIdentifier("fabric.design.call-ended-actions")
    /// The ring mirror (`ring-mirror`).
    static let ringMirror = NSUserInterfaceItemIdentifier("fabric.design.ring-mirror")
    /// The call capsule over the conversation card (`call-capsule`).
    static let callCapsule = NSUserInterfaceItemIdentifier("fabric.design.call-capsule")
}

/// One [Call control]: a 44 pt glass circle with an 18 pt glyph (3.25.4).
///
/// On (the microphone live, the camera on, a share running) a `callControlOn` disc fills the circle, a plain layer in
/// the glass's content view, with the glyph in `callControlOnGlyph`; off it is the bare glass with the slashed glyph in
/// the glass label colour, as Slack's huddle toolbar shows on as a white button. Disabled, the glyph is
/// `disabledGlyph` and the reason is the help text. The transparent button over the content takes the click, the
/// focus and VoiceOver.
///
/// ```swift
/// let circle = CallControlCircle(state: state, style: .clear) { control in … }
/// circle.apply(next)
/// ```
package final class CallControlCircle: NSGlassEffectView {
    /// The circle's side (2.5 `callControl`).
    package static var side: CGFloat { FabricMetric[.callControl] }
    /// The glyph's point size.
    static let glyphSize: CGFloat = 18

    /// The button over the content.
    package let button: CallControlButton
    /// The `callControlOn` disc.
    package let disc = NSView()
    /// The glyph.
    package let glyph = NSImageView()
    /// What the circle shows.
    package private(set) var state: CallControlState

    /// A circle of `style` glass showing `state`; presses go to `onPress`.
    init(state: CallControlState, style: NSGlassEffectView.Style, onPress: @escaping (CallControl) -> Void) {
        self.state = state
        button = CallControlButton(state: state, onPress: onPress)
        let side = Self.side
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        self.style = style
        cornerRadius = side / 2
        let content = NSView(frame: bounds)
        content.autoresizingMask = [.width, .height]
        disc.wantsLayer = true
        disc.layer?.cornerRadius = side / 2
        disc.frame = content.bounds
        disc.autoresizingMask = [.width, .height]
        disc.setAccessibilityElement(false)
        glyph.frame = content.bounds
        glyph.autoresizingMask = [.width, .height]
        glyph.imageScaling = .scaleNone
        glyph.imageAlignment = .alignCenter
        glyph.setAccessibilityElement(false)
        button.isBordered = false
        button.isTransparent = true
        button.frame = content.bounds
        button.autoresizingMask = [.width, .height]
        content.addSubview(disc)
        content.addSubview(glyph)
        content.addSubview(button)
        contentView = content
        apply(state)
    }

    /// Circles are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `state`: the disc while on, the glyph of the state in its colour, and the button's label and enablement.
    func apply(_ state: CallControlState) {
        self.state = state
        button.apply(state)
        disc.isHidden = !state.isOn
        glyph.image = FabricSymbol.image(SymbolUse(state.control.symbol(reading: state.reading), Self.glyphSize, .medium))
        paint()
    }

    /// Resolves the disc's colour in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The disc's and the glyph's colours. A disabled control keeps the look of its state, so the row shows what a
    /// resume restores: on, the disc dimmed halfway to `callStage` under its dark glyph; off, the glyph in
    /// `disabledGlyph`.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let on = FabricColor.color(.callControlOn)
            let fill = state.isEnabled ? on : on.blended(withFraction: 0.5, of: FabricColor.color(.callStage)) ?? on
            disc.layer?.backgroundColor = fill.cgColor
        }
        glyph.contentTintColor =
            if state.isOn {
                FabricColor.color(.callControlOnGlyph)
            } else if !state.isEnabled {
                FabricColor.color(.disabledGlyph)
            } else {
                FabricColor.color(.glassLabel)
            }
    }
}

/// A call control drawn as a glass bezel button holding a glyph and, for capsules, words: End in the call window, the
/// call capsule's End, the ring mirror's Decline and Accept, and the ended window's Close and Call Back (3.25.2 to
/// 3.25.4).
///
/// Tint on glass comes only from `bezelColor` with a prominence (2.9.2): End's red, Accept's and Call Back's green.
/// The glyph and the words are subviews centred on the bezel, in the tinted button's own label colour (`onPrimary`)
/// on a primary tint and in the glass label colour otherwise; a glyph with a status role (Decline's red) keeps it.
package final class CallGlassButton: CallControlButton {
    /// How the bezel is tinted.
    package enum Tint: Equatable {
        /// Untinted glass.
        case none
        /// `bezelColor` at `tintProminence = .primary`.
        case primary(ColourRole)
        /// `bezelColor` at `tintProminence = .secondary`.
        case secondary(ColourRole)
    }

    /// The glyph.
    package let glyph = NSImageView()
    /// The words, empty for a circle.
    package let words = NSTextField(labelWithString: "")
    /// The bezel's tint.
    package let tint: Tint
    /// The glyph's own colour role, when it is a status glyph.
    private let glyphRole: ColourRole?
    /// The glyph's point size.
    private let glyphSize: CGFloat
    /// The space between the glyph and the words.
    private let spacing: CGFloat
    /// Whether the button shows words beside its glyph.
    private let showsWords: Bool
    /// What it shows.
    package private(set) var controlState: CallControlState
    /// The glyph shown in place of the control's own, for Accept's kind.
    private var symbolOverride: SymbolName?

    /// A glass `shape` button showing `state`, tinted by `tint`, its glyph `glyphSize` pt (in `glyphRole` when given)
    /// and, with `words`, its words in `font` `spacing` pt after the glyph.
    init(
        state: CallControlState, shape: NSControl.BorderShape, tint: Tint, glyphRole: ColourRole? = nil, glyphSize: CGFloat, font: NSFont?,
        spacing: CGFloat, onPress: @escaping (CallControl) -> Void = { _ in }
    ) {
        controlState = state
        self.tint = tint
        self.glyphRole = glyphRole
        self.glyphSize = glyphSize
        self.spacing = spacing
        showsWords = font != nil
        super.init(state: state, onPress: onPress)
        bezelStyle = .glass
        borderShape = shape
        controlSize = .large
        switch tint {
        case .none: break
        case .primary(let role):
            bezelColor = FabricColor.color(role)
            tintProminence = .primary
        case .secondary(let role):
            bezelColor = FabricColor.color(role)
            tintProminence = .secondary
        }
        glyph.imageScaling = .scaleNone
        glyph.setAccessibilityElement(false)
        words.font = font
        words.lineBreakMode = .byTruncatingTail
        words.setAccessibilityElement(false)
        words.isHidden = !showsWords
        addSubview(glyph)
        addSubview(words)
        apply(state)
    }

    /// Buttons are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `state`, drawing `symbol` in place of the control's glyph when given (Accept's kind).
    func apply(_ state: CallControlState, symbol: SymbolName?) {
        symbolOverride = symbol
        apply(state)
    }

    /// Shows `state`: the glyph, the words and their colours, and the button's label and enablement.
    override func apply(_ state: CallControlState) {
        super.apply(state)
        controlState = state
        let name = symbolOverride ?? state.control.symbol(reading: state.reading)
        glyph.image = FabricSymbol.image(SymbolUse(name, glyphSize, .medium))
        words.stringValue = state.control == .hangUp ? CallStrings.end : state.label
        paint()
        needsLayout = true
    }

    /// The width the glyph and the words take, without padding.
    package var contentWidth: CGFloat {
        let glyphWidth = glyph.image?.size.width ?? 0
        guard showsWords else {
            return glyphWidth
        }
        return glyphWidth + spacing + wordsWidth
    }

    /// The words' width as the label draws them, its own padding included.
    private var wordsWidth: CGFloat {
        showsWords ? ceil(words.fittingSize.width) : 0
    }

    /// Centres the glyph and the words as one line.
    override package func layout() {
        super.layout()
        let glyphSize = glyph.image?.size ?? .zero
        let wordsWidth = wordsWidth
        let wordsHeight = showsWords ? ceil(words.fittingSize.height) : 0
        let total = contentWidth
        var x = ((bounds.width - total) / 2).rounded()
        glyph.frame = CGRect(x: x, y: ((bounds.height - glyphSize.height) / 2).rounded(), width: glyphSize.width, height: glyphSize.height)
        x += glyphSize.width + spacing
        let room = max(0, bounds.width - x - 4)
        words.frame = CGRect(x: x, y: ((bounds.height - wordsHeight) / 2).rounded(), width: min(wordsWidth, room), height: wordsHeight)
    }

    /// Resolves the colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The glyph's and the words' colours.
    private func paint() {
        let ink: NSColor =
            switch (controlState.isEnabled, tint) {
            case (false, _): FabricColor.color(.disabledGlyph)
            case (true, .primary): FabricColor.color(.onPrimary)
            case (true, .none), (true, .secondary): FabricColor.color(.glassLabel)
            }
        words.textColor = ink
        glyph.contentTintColor = controlState.isEnabled ? glyphRole.map { FabricColor.color($0) } ?? ink : ink
    }
}

/// The [Name capsule]: a 28 pt clear-glass capsule centred on the traffic lights' line holding the peer's 20 pt avatar
/// and its name in 13 pt Semibold, tail-truncated at 320 pt (3.25.4). It is a button that opens the call's
/// conversation; a remote share and the failure texts take its words.
package final class NameCapsule: NSGlassEffectView {
    /// The capsule's height.
    static let height: CGFloat = 28
    /// The avatar's side.
    static let avatarSide: CGFloat = 20
    /// The padding before the avatar.
    static let leading: CGFloat = 6
    /// The space between the avatar and the words.
    static let gap: CGFloat = 6
    /// The padding after the words.
    static let trailing: CGFloat = 12
    /// The words' widest run before they truncate.
    static let maxWords: CGFloat = 320

    /// The button over the content.
    package let button = NSButton(title: "", target: nil, action: nil)
    /// The peer's avatar.
    package let avatar = AvatarView(side: NameCapsule.avatarSide, surface: .card)
    /// The words.
    package let words = NSTextField(labelWithString: "")
    /// What a press does.
    var onPress: () -> Void

    /// A capsule whose press calls `onPress`.
    init(onPress: @escaping () -> Void = {}) {
        self.onPress = onPress
        super.init(frame: CGRect(x: 0, y: 0, width: 160, height: Self.height))
        style = .clear
        cornerRadius = Self.height / 2
        let content = NSView(frame: bounds)
        content.autoresizingMask = [.width, .height]
        words.font = CallType.capsuleName
        words.textColor = FabricColor.color(.glassLabel)
        words.lineBreakMode = .byTruncatingTail
        words.setAccessibilityElement(false)
        button.isBordered = false
        button.isTransparent = true
        button.target = self
        button.action = #selector(pressed)
        button.toolTip = CallStrings.showConversation
        button.setAccessibilityHelp(CallStrings.showConversation)
        button.identifier = NSUserInterfaceItemIdentifier("nameCapsule")
        content.addSubview(avatar)
        content.addSubview(words)
        content.addSubview(button)
        contentView = content
    }

    /// Capsules are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `text` beside `face`.
    func show(_ text: String, face: AvatarContent) {
        words.stringValue = text
        button.setAccessibilityLabel(text)
        avatar.show(face)
        needsLayout = true
    }

    /// The capsule's width: the padding, the avatar, the gap and the words up to 320 pt.
    package var fittingWidth: CGFloat {
        Self.leading + Self.avatarSide + Self.gap + min(ceil(words.fittingSize.width), Self.maxWords) + Self.trailing
    }

    /// Lays the avatar, the words and the button out.
    override package func layout() {
        super.layout()
        let height = bounds.height
        avatar.frame = CGRect(x: Self.leading, y: ((height - Self.avatarSide) / 2).rounded(), width: Self.avatarSide, height: Self.avatarSide)
        let wordsHeight = ceil(words.fittingSize.height)
        let x = Self.leading + Self.avatarSide + Self.gap
        words.frame = CGRect(x: x, y: ((height - wordsHeight) / 2).rounded(), width: max(0, bounds.width - x - Self.trailing), height: wordsHeight)
        button.frame = bounds
    }

    /// Forwards a press.
    @objc private func pressed() {
        onPress()
    }
}

/// A [Call tile]: `callSelfView` (200 x 125 pt) with `selfViewRadius` and a 0.5 pt `callTileEdge`, aspect fill
/// (3.25.4). The share preview carries the "Sharing Screen" capsule centred 6 pt inside its top edge: content, not
/// glass, since it is status and holds no control (3.25.6).
package final class CallTileView: NSView {
    /// The tile's size (2.5 `callSelfView`).
    package static var size: CGSize { CallWindowLayout.tileSize }

    /// Which tile.
    package let kind: CallTile
    /// The "Sharing Screen" capsule of the share preview.
    package let sharingCapsule: NSTextField?
    /// The capsule's fill.
    private let sharingFill: NSView?
    /// The picture.
    private var picture: NSView?
    /// The layer of a camera preview, when the picture is one.
    private var pictureLayer: CALayer?

    /// A tile of `kind`.
    init(kind: CallTile) {
        self.kind = kind
        switch kind {
        case .sharePreview:
            let words = NSTextField(labelWithString: CallStrings.sharingScreen)
            words.font = CallType.sharing
            words.textColor = FabricColor.color(.glassLabel)
            words.alignment = .center
            sharingCapsule = words
            sharingFill = NSView()
        case .selfCamera, .peerCamera:
            sharingCapsule = nil
            sharingFill = nil
        }
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        layer?.cornerRadius = FabricMetric[.selfViewRadius]
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        if let sharingFill, let sharingCapsule {
            sharingFill.wantsLayer = true
            sharingFill.layer?.cornerRadius = 10
            addSubview(sharingFill)
            addSubview(sharingCapsule)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        switch kind {
        case .selfCamera: setAccessibilityLabel(CallStrings.yourCamera)
        case .sharePreview: setAccessibilityLabel(CallStrings.sharingScreen)
        case .peerCamera: break
        }
        paint()
    }

    /// Tiles are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `view` as the tile's picture, aspect fill.
    func show(_ view: NSView?) {
        guard view !== picture else {
            return
        }
        picture?.removeFromSuperview()
        pictureLayer?.removeFromSuperlayer()
        pictureLayer = nil
        picture = view
        if let view {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view, positioned: .below, relativeTo: sharingFill)
        }
    }

    /// Shows `layer` (a camera preview) as the tile's picture, aspect fill.
    func show(layer preview: CALayer?) {
        guard preview !== pictureLayer else {
            return
        }
        picture?.removeFromSuperview()
        picture = nil
        pictureLayer?.removeFromSuperlayer()
        pictureLayer = preview
        if let preview {
            preview.frame = bounds
            preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer?.insertSublayer(preview, at: 0)
        }
    }

    /// Places the "Sharing Screen" capsule: 20 pt tall, 8 pt side padding, centred 6 pt inside the top edge.
    override package func layout() {
        super.layout()
        guard let sharingCapsule, let sharingFill else {
            return
        }
        let width = ceil(sharingCapsule.fittingSize.width) + 16
        let height: CGFloat = 20
        let frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: bounds.height - 6 - height, width: width, height: height)
        sharingFill.frame = frame
        let wordsHeight = ceil(sharingCapsule.fittingSize.height)
        sharingCapsule.frame = CGRect(x: frame.minX, y: frame.midY - wordsHeight / 2, width: width, height: wordsHeight)
    }

    /// Resolves the edge and the capsule fill in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The edge's and the capsule's colours.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = FabricColor.color(.callTileEdge).cgColor
            layer?.backgroundColor = FabricColor.color(.callStage).cgColor
            sharingFill?.layer?.backgroundColor = FabricColor.color(.mediaDim).cgColor
        }
    }
}

/// One of the video window's two `mediaDim` scrims: 120 pt along the bottom and 64 pt along the top, from `mediaDim` at
/// the edge to clear, shown with the controls so the light glyphs and the name keep their contrast over a bright frame
/// (3.25.4, 2.9.7 rule 12).
final class ScrimView: NSView {
    /// Which edge the scrim darkens.
    enum Edge {
        /// The window's bottom edge.
        case bottom
        /// The window's top edge.
        case top
    }

    /// The edge.
    private let edge: Edge
    /// The gradient.
    private let gradient = CAGradientLayer()

    /// A scrim along `edge`.
    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        wantsLayer = true
        layer?.addSublayer(gradient)
        gradient.startPoint = CGPoint(x: 0.5, y: edge == .bottom ? 0 : 1)
        gradient.endPoint = CGPoint(x: 0.5, y: edge == .bottom ? 1 : 0)
        setAccessibilityElement(false)
        paint()
    }

    /// Scrims are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The gradient fills the scrim.
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }

    /// Resolves `mediaDim` in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The gradient's colours.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dim = FabricColor.color(.mediaDim)
            gradient.colors = [dim.cgColor, dim.withAlphaComponent(0).cgColor]
        }
    }

    /// The scrim takes no clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
