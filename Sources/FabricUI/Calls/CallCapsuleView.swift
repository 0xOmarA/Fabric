package import AppKit
package import FabricCore

/// The [Call capsule]: Slack's docked huddle bar along the foot of the main window while the call window is hidden
/// (DESIGN.md 3.25.2, `huddles/038` light, `huddles/032` dark).
///
/// A 56 pt bar the width of the window, under the rail, the list pane and the cards, in Slack's bar colour
/// (`callDockBar`: #512052 light, #211225 dark). At its leading end, 16 pt in: Slack's outlined headphones, 20 pt wide,
/// and 8 pt after them "Call with Ava Chen" in 17 pt Bold white. At its trailing end, 16 pt in and 8 pt apart: Show Call
/// Window (Slack's pop-out: a square holding an arrow in front of a hatched square behind it) and the red Leave. Like
/// Slack's bar it has no microphone; the call window holds the call's controls. VoiceOver reads the bar as a group named
/// for the call and its duration, holding Show Call Window and Leave under their own names.
///
/// ```swift
/// let bar = CallCapsuleView(name: name, face: face, duration: "1:02") { control in … }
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
    /// The headphones' width (`huddles/038`: 20 pt).
    package static let headphones: CGFloat = 20
    /// The space between the headphones and the title (`huddles/038`: 8 pt).
    package static let headphonesGap: CGFloat = 8

    /// The headphones glyph.
    package let glyph = NSImageView()
    /// The title.
    package let title = NSTextField(labelWithString: "")
    /// Show Call Window, Slack's pop-out square.
    package let showWindowButton = CallPressableButton(frame: .zero)
    /// Leave.
    package let endButton: CallFlatButton
    /// What a press asks for: `.more` stands for Show Call Window, `.hangUp` for Leave. The
    /// window hands the bar the shown account's presses each time it draws it, so after an account switch the bar acts
    /// on the call it shows.
    package var onPress: (CallControl) -> Void {
        didSet {
            endButton.onPress = onPress
        }
    }

    /// A bar naming the peer `name`; presses go to `onPress`.
    package init(name: UserText, face: AvatarContent, duration: String, onPress: @escaping (CallControl) -> Void) {
        self.onPress = onPress
        endButton = CallFlatButton(
            state: CallControlState(control: .hangUp, availability: .available, reading: .notAToggle),
            look: .leave(radius: CallWindowLayout.controlRadius, fill: .callDockLeave), words: CallStrings.leave, onPress: onPress)
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: Self.height))
        wantsLayer = true
        identifier = CallRegion.callCapsule
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        glyph.imageScaling = .scaleNone
        glyph.image = SlackGlyph.headphones.image(width: Self.headphones, label: "")
        glyph.hideFromVoiceOver()
        title.font = CallType.dockTitle
        title.lineBreakMode = .byTruncatingTail
        title.hideFromVoiceOver()
        showWindowButton.title = ""
        showWindowButton.isBordered = false
        showWindowButton.imagePosition = .imageOnly
        showWindowButton.wantsLayer = true
        showWindowButton.layer?.cornerRadius = CallWindowLayout.controlRadius
        showWindowButton.layer?.cornerCurve = .continuous
        showWindowButton.target = self
        showWindowButton.action = #selector(showCallWindow)
        showWindowButton.identifier = NSUserInterfaceItemIdentifier("callCapsule.showWindow")
        showWindowButton.image = Self.popOutImage()
        showWindowButton.toolTip = CallStrings.showCallWindow
        showWindowButton.setVoiceOverLabel(CallStrings.showCallWindow)
        [glyph, title, showWindowButton, endButton].forEach(addSubview)
        show(name: name, face: face, duration: duration)
        paint()
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The pop-out's ink across, as Slack's (`huddles/038`: 21 pt).
    static let popOutSide: CGFloat = 21

    /// Slack's pop-out (`huddles/038`, Show Call Window): a square holding an arrow up and forward in front of a second
    /// square behind it, down and leading, the back square's visible part hatched, its ink 21 pt across. A template, so
    /// the button's tint colours it.
    static func popOutImage() -> NSImage? {
        CallGlyph.popOut(side: popOutSide, label: CallStrings.showCallWindow)
    }

    /// Shows the peer and the call's duration, which the bar's group speaks ("Call with Ava Chen, 12:04"); Show Call
    /// Window keeps its own name, which its tooltip starts with (3.32.3).
    package func show(name: UserText, face: AvatarContent, duration: String) {
        title.stringValue = CallStrings.windowTitle(with: name)
        setAccessibilityLabel("\(CallStrings.inCallLabel(name)), \(duration)")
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
        x -= Self.gap + Self.square
        showWindowButton.frame = CGRect(x: x, y: ((height - Self.square) / 2).rounded(), width: Self.square, height: Self.square)
        let titleX = glyph.frame.maxX + Self.headphonesGap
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
            layer?.backgroundColor = FabricColor.color(.callDockBar).cgColor
            showWindowButton.layer?.backgroundColor = FabricColor.color(.callControlOff).cgColor
        }
        title.textColor = FabricColor.color(.onPrimary)
        glyph.contentTintColor = FabricColor.color(.onPrimary)
        showWindowButton.contentTintColor = FabricColor.color(.onPrimary)
    }

    /// Whether the bar is leaving: it fades out, takes no clicks and hides its controls from VoiceOver.
    package private(set) var isLeaving = false

    /// The bar leaves: its controls go at once, its fill fades, and its group leaves VoiceOver with them.
    package func leave() {
        isLeaving = true
        alphaValue = 0
        subviews.forEach { $0.isHidden = true }
        setAccessibilityElement(false)
    }

    /// A leaving bar takes no clicks.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        isLeaving ? nil : super.hitTest(point)
    }

    /// Show Call Window.
    @objc private func showCallWindow() {
        onPress(.more)
    }
}
