package import AppKit
package import FabricCore
package import FabricVoIP

/// The [Call capsule]: Slack's docked huddle bar along the foot of the main window while the call window is hidden
/// (DESIGN.md 3.25.2, `huddles/038` light, `huddles/032` dark).
///
/// A 56 pt bar the width of the window, under the rail, the list pane and the cards, in the list pane's opaque colour
/// as Slack's bar takes its sidebar's. At its leading end, 16 pt in: Slack's headphones glyph and "Call with Ava Chen"
/// in 17 pt Bold white. At its trailing end, 16 pt in and 8 pt apart: the microphone (a call need Slack's bar leaves to
/// its window, drawn as Slack's square buttons), Show Call Window (Slack's pop-out: two stacked squares, the front one
/// holding an arrow), and the red Leave.
///
/// ```swift
/// let bar = CallCapsuleView(name: name, face: face, microphone: .unmuted, held: false, duration: "1:02") { control in … }
/// shell.dockBar = bar
/// ```
package final class CallCapsuleView: NSView {
    /// The bar's height.
    package static var height: CGFloat { ShellRootController.dockBarHeight }
    /// The square buttons' side.
    static let square: CGFloat = 36
    /// The space between the trailing buttons.
    static let gap: CGFloat = 8
    /// The distance of the title and the buttons from the bar's ends.
    package static let inset: CGFloat = 16

    /// The headphones glyph.
    package let glyph = NSImageView()
    /// The title.
    package let title = NSTextField(labelWithString: "")
    /// Show Call Window, Slack's pop-out square.
    package let showWindowButton = NSButton(title: "", target: nil, action: nil)
    /// The microphone's square.
    package let muteButton = NSButton(title: "", target: nil, action: nil)
    /// Leave.
    package let endButton: CallFlatButton
    /// What a press asks for: `.more` stands for Show Call Window, `.microphone` for mute, `.hangUp` for Leave. The
    /// window hands the bar the shown account's presses each time it draws it, so after an account switch the bar acts
    /// on the call it shows.
    package var onPress: (CallControl) -> Void {
        didSet {
            endButton.onPress = onPress
        }
    }

    /// A bar naming the peer `name`, its microphone `microphone`, mute disabled while `held`; presses go to `onPress`.
    package init(name: UserText, face: AvatarContent, microphone: MuteState, held: Bool, duration: String, onPress: @escaping (CallControl) -> Void) {
        self.onPress = onPress
        endButton = CallFlatButton(
            state: CallControlState(control: .hangUp, availability: .available, reading: .notAToggle),
            look: .leave(radius: CallWindowLayout.controlRadius, fill: .callDockLeave), words: CallStrings.leave, onPress: onPress)
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: Self.height))
        wantsLayer = true
        identifier = CallRegion.callCapsule
        glyph.imageScaling = .scaleNone
        glyph.image = FabricSymbol.image(SymbolUse(.headphones, 17, .semibold))
        glyph.setAccessibilityElement(false)
        title.font = CallType.dockTitle
        title.lineBreakMode = .byTruncatingTail
        title.setAccessibilityElement(false)
        for (button, action, identifier) in [
            (showWindowButton, #selector(showCallWindow), "callCapsule.showWindow"), (muteButton, #selector(toggleMute), CallControl.microphone.rawValue),
        ] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.wantsLayer = true
            button.layer?.cornerRadius = CallWindowLayout.controlRadius
            button.layer?.cornerCurve = .continuous
            button.target = self
            button.action = action
            button.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
        showWindowButton.image = Self.popOutImage()
        showWindowButton.toolTip = CallStrings.showCallWindow
        [glyph, title, muteButton, showWindowButton, endButton].forEach(addSubview)
        show(name: name, face: face, microphone: microphone, held: held, duration: duration)
        paint()
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The pop-out glyph's point size: its front square's ink 15 pt across, as Slack's (`huddles/038`).
    static let popOutGlyph: CGFloat = 17.5
    /// How far the pop-out's back square stands down and leading of its front square.
    static let popOutOffset: CGFloat = 6

    /// Slack's pop-out (`huddles/038`, Show Call Window): a square holding an arrow up and forward in front of a second
    /// square behind it, down and leading, the back square's hidden part cut away, its ink 21 pt across. A template, so
    /// the button's tint colours it.
    static func popOutImage() -> NSImage? {
        guard let front = FabricSymbol.image(SymbolUse(.arrowUpForwardSquare, popOutGlyph, .regular)),
            let back = FabricSymbol.image(SymbolUse(.square, popOutGlyph, .regular))
        else {
            return nil
        }
        let offset = popOutOffset
        let size = NSSize(width: front.size.width + offset, height: front.size.height + offset)
        let image = NSImage(size: size, flipped: false) { _ in
            back.draw(in: CGRect(origin: .zero, size: back.size))
            let place = CGRect(x: offset, y: offset, width: front.size.width, height: front.size.height)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(roundedRect: place.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            front.draw(in: place)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Shows the peer, the microphone's state and whether the call is held.
    package func show(name: UserText, face: AvatarContent, microphone: MuteState, held: Bool, duration: String) {
        title.stringValue = CallStrings.windowTitle(with: name)
        showWindowButton.setAccessibilityLabel("\(CallStrings.inCallLabel(name)), \(duration)")
        let reading = ToggleReading(microphone)
        let state = CallControlState(control: .microphone, availability: held ? .unavailable(.held) : .available, reading: reading)
        muteButton.image = FabricSymbol.image(SymbolUse(CallControl.microphone.symbol(reading: reading), 15, .medium))
        muteButton.contentTintColor = held ? FabricColor.color(.disabledGlyph) : FabricColor.color(.onPrimary)
        muteButton.isEnabled = !held
        muteButton.setAccessibilityLabel(state.label)
        muteButton.toolTip = state.help ?? state.label
        muteButton.setAccessibilityHelp(state.help)
        needsLayout = true
    }

    /// Lays the title and the buttons out.
    override package func layout() {
        super.layout()
        let height = bounds.height
        let glyphSize = glyph.image?.size ?? .zero
        glyph.frame = CGRect(x: Self.inset, y: ((height - glyphSize.height) / 2).rounded(), width: glyphSize.width, height: glyphSize.height)
        var x = bounds.width - Self.inset
        let leaveWidth = max(endButton.fittingWidth, 72)
        x -= leaveWidth
        endButton.frame = CGRect(x: x, y: ((height - Self.square) / 2).rounded(), width: leaveWidth, height: Self.square)
        for button in [showWindowButton, muteButton] {
            x -= Self.gap + Self.square
            button.frame = CGRect(x: x, y: ((height - Self.square) / 2).rounded(), width: Self.square, height: Self.square)
        }
        let titleX = glyph.frame.maxX + 6
        let titleHeight = ceil(title.fittingSize.height)
        title.frame = CGRect(x: titleX, y: ((height - titleHeight) / 2).rounded(), width: max(0, x - 16 - titleX), height: titleHeight)
    }

    /// Resolves the colours in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The bar's, the squares' and the words' colours.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = FabricColor.color(.listWashOpaque).cgColor
            for button in [showWindowButton, muteButton] {
                button.layer?.backgroundColor = FabricColor.color(.callControlOff).cgColor
            }
        }
        title.textColor = FabricColor.color(.onPrimary)
        glyph.contentTintColor = FabricColor.color(.onPrimary)
        showWindowButton.contentTintColor = FabricColor.color(.onPrimary)
    }

    /// Whether the bar is leaving: it fades out, takes no clicks and hides its controls from VoiceOver.
    package private(set) var isLeaving = false

    /// The bar leaves: its controls go at once, its fill fades.
    package func leave() {
        isLeaving = true
        alphaValue = 0
        subviews.forEach { $0.isHidden = true }
    }

    /// A leaving bar takes no clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        isLeaving ? nil : super.hitTest(point)
    }

    /// Show Call Window.
    @objc private func showCallWindow() {
        onPress(.more)
    }

    /// Mute asks for the microphone to change.
    @objc private func toggleMute() {
        onPress(.microphone)
    }
}
