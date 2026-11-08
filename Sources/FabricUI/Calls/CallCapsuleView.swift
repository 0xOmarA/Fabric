package import AppKit
package import FabricCore
package import FabricVoIP

/// The [Call capsule]: Slack's docked huddle bar, rebuilt as a small glass capsule over the conversation card while the
/// call window is hidden (DESIGN.md 3.25.2).
///
/// One `NSGlassEffectContainerView` holds a 36 pt glass capsule and, 8 pt after it, End. The capsule holds the peer's
/// 24 pt avatar as a button in a 36 pt cell (it shows the call window) and a 31 pt mute cell; End is a 36 pt glass
/// circle with `phone.down.fill`, `systemRed` at the secondary prominence, the capsule's one tint.
///
/// ```swift
/// let capsule = CallCapsuleView(name: name, face: face, microphone: .unmuted, held: false) { control in … }
/// card.floatingControls.addSubview(capsule)
/// ```
package final class CallCapsuleView: NSView {
    /// The capsule's height (2.5 `callCapsule`).
    package static var height: CGFloat { FabricMetric[.callCapsule] }
    /// The avatar's cell.
    static let avatarCell: CGFloat = 36
    /// The avatar's side.
    static let avatarSide: CGFloat = 24
    /// The mute cell.
    static let muteCell: CGFloat = 31
    /// The space between the capsule and End.
    static let gap: CGFloat = 8
    /// The space the card's message list keeps under the newest message while the capsule shows: its height and 8 pt.
    package static var listInset: CGFloat { height + gap }
    /// The capsule's distance from the card's trailing edge.
    package static let trailing: CGFloat = 16
    /// The capsule's distance above the card's bottom accessory, or above the card's bottom edge without one.
    package static let aboveAccessory: CGFloat = 8
    /// The capsule's distance above the card's bottom edge when the card shows no bottom accessory.
    package static let aboveEdge: CGFloat = 16

    /// The glass container, the capsule's design region.
    package let container = NSGlassEffectContainerView()
    /// The capsule.
    package let capsule = NSGlassEffectView()
    /// The peer's avatar.
    package let avatar = AvatarView(side: CallCapsuleView.avatarSide, surface: .card)
    /// The avatar's button: it shows the call window.
    package let avatarButton = NSButton(title: "", target: nil, action: nil)
    /// The mute cell's glyph.
    package let muteGlyph = NSImageView()
    /// The mute cell's button.
    package let muteButton = NSButton(title: "", target: nil, action: nil)
    /// End.
    package let endButton: CallGlassButton
    /// What a press asks for: `.more` stands for the avatar (show the call window), `.microphone` for mute, `.hangUp`
    /// for End. The window hands the capsule the shown account's presses each time it draws it, so after an account
    /// switch the capsule acts on the call it shows.
    package var onPress: (CallControl) -> Void {
        didSet {
            endButton.onPress = onPress
        }
    }

    /// A capsule naming the peer `name` with `face`, its microphone `microphone`, mute disabled while `held`; presses go
    /// to `onPress`.
    package init(name: UserText, face: AvatarContent, microphone: MuteState, held: Bool, duration: String, onPress: @escaping (CallControl) -> Void) {
        self.onPress = onPress
        endButton = CallGlassButton(
            state: CallControlState(control: .hangUp, availability: .available, reading: .notAToggle), shape: .circle,
            tint: .secondary(.destructive), glyphRole: .destructive, glyphSize: 15, font: nil, spacing: 0, onPress: onPress)
        let width = Self.avatarCell + Self.muteCell + Self.gap + Self.height
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: Self.height))
        capsule.style = .regular
        capsule.cornerRadius = Self.height / 2
        let capsuleContent = NSView()
        avatarButton.isBordered = false
        avatarButton.isTransparent = true
        avatarButton.target = self
        avatarButton.action = #selector(showCallWindow)
        avatarButton.toolTip = CallStrings.showCallWindow
        avatarButton.identifier = NSUserInterfaceItemIdentifier("callCapsule.avatar")
        muteButton.isBordered = false
        muteButton.isTransparent = true
        muteButton.target = self
        muteButton.action = #selector(toggleMute)
        muteButton.identifier = NSUserInterfaceItemIdentifier(CallControl.microphone.rawValue)
        muteGlyph.imageScaling = .scaleNone
        muteGlyph.setAccessibilityElement(false)
        [avatar, avatarButton, muteGlyph, muteButton].forEach(capsuleContent.addSubview)
        capsule.contentView = capsuleContent
        let content = NSView()
        content.addSubview(capsule)
        content.addSubview(endButton)
        container.spacing = 0
        container.contentView = content
        container.identifier = CallRegion.callCapsule
        addSubview(container)
        show(name: name, face: face, microphone: microphone, held: held, duration: duration)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows the peer, the microphone's state and whether the call is held.
    package func show(name: UserText, face: AvatarContent, microphone: MuteState, held: Bool, duration: String) {
        avatar.show(face)
        avatarButton.setAccessibilityLabel("\(CallStrings.inCallLabel(name)), \(duration)")
        let reading = ToggleReading(microphone)
        let state = CallControlState(control: .microphone, availability: held ? .unavailable(.held) : .available, reading: reading)
        muteGlyph.image = FabricSymbol.image(SymbolUse(CallControl.microphone.symbol(reading: reading), 15, .medium))
        muteGlyph.contentTintColor = held ? FabricColor.color(.disabledGlyph) : FabricColor.color(.glassLabel)
        muteButton.isEnabled = !held
        muteButton.setAccessibilityLabel(state.label)
        muteButton.toolTip = state.help ?? state.label
        muteButton.setAccessibilityHelp(state.help)
        needsLayout = true
    }

    /// Lays the capsule and End out.
    override package func layout() {
        super.layout()
        let height = Self.height
        container.frame = bounds
        container.contentView?.frame = bounds
        capsule.frame = CGRect(x: 0, y: 0, width: Self.avatarCell + Self.muteCell, height: height)
        capsule.contentView?.frame = capsule.bounds
        let inset = (Self.avatarCell - Self.avatarSide) / 2
        avatar.frame = CGRect(x: inset + 2, y: (height - Self.avatarSide) / 2, width: Self.avatarSide, height: Self.avatarSide)
        avatarButton.frame = CGRect(x: 0, y: 0, width: Self.avatarCell, height: height)
        let glyphSize = muteGlyph.image?.size ?? .zero
        muteGlyph.frame = CGRect(
            x: Self.avatarCell + ((Self.muteCell - glyphSize.width) / 2).rounded() - 2, y: ((height - glyphSize.height) / 2).rounded(), width: glyphSize.width,
            height: glyphSize.height)
        muteButton.frame = CGRect(x: Self.avatarCell, y: 0, width: Self.muteCell, height: height)
        endButton.frame = CGRect(x: capsule.frame.maxX + Self.gap, y: 0, width: height, height: height)
    }

    /// The capsule's size.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: Self.avatarCell + Self.muteCell + Self.gap + Self.height, height: Self.height)
    }

    /// The capsule's frame on a card of `bounds`, above a bottom accessory whose top is `accessoryTop` (nil without
    /// one), in the card's unflipped coordinates.
    package static func frame(in bounds: CGRect, accessoryTop: CGFloat?) -> CGRect {
        let width = avatarCell + muteCell + gap + height
        let bottom = accessoryTop.map { $0 + aboveAccessory } ?? bounds.minY + aboveEdge
        return CGRect(x: bounds.maxX - trailing - width, y: bottom, width: width, height: height)
    }

    /// The avatar asks for the call window.
    @objc private func showCallWindow() {
        onPress(.more)
    }

    /// Mute asks for the microphone to change.
    @objc private func toggleMute() {
        onPress(.microphone)
    }
}
