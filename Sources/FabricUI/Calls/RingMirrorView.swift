package import AppKit
package import FabricCore
internal import FabricVoIP

/// The ring mirror: Slack's incoming call invitation card at the foot of the list pane, rebuilt in Liquid Glass
/// (DESIGN.md 3.25.3).
///
/// 244 x 100 pt. A 16 pt regular-glass card holds the caller's 36 pt avatar, its name in 14 pt Bold and the kind of
/// call in 12.5 pt; Decline and Accept sit over the card's bottom row as sibling glass capsules, 106 pt wide and 8 pt
/// apart, in one `NSGlassEffectContainerView(spacing: 10)`, so they render as one surface and nothing glass sits inside
/// glass. Accept is the mirror's one tint (`primaryGreen`) and its default button; Decline is untinted with a red
/// status glyph. Where the room refuses the user `m.call.answer` Decline is drawn alone in its own place.
///
/// The mirror is silent: the system notification is the only ringing sound (PN 1.9). It never sets an appearance, so
/// its glass takes the look of what lies under it.
package final class RingMirrorView: NSView {
    /// The mirror's size.
    package static let size = CGSize(width: 244, height: 100)
    /// The padding inside the card.
    static let padding: CGFloat = 12
    /// The avatar's side.
    static let avatarSide: CGFloat = 36
    /// The space between the avatar and the words.
    static let avatarGap: CGFloat = 10
    /// The buttons' size.
    static let buttonSize = CGSize(width: 106, height: 28)
    /// The space between the buttons.
    static let buttonGap: CGFloat = 8
    /// The kind line's colour. Over the list pane the mirror's glass is dark and takes the pane's aubergine, where
    /// `secondaryLabelColor`'s neutral grey falls under 3:1, so the dark form is Slack's light sidebar grey (white mixed
    /// a fifth of the way to `callStage`, #D1D2D3), still a step under the name's white; the light form, for the
    /// screen-corner fallback in a light appearance, is the glass's own secondary label.
    static let kindInk = NSColor(name: "ringMirrorKind") { appearance in
        guard appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else {
            return FabricColor.color(.glassSecondary)
        }
        return FabricColor.color(.callControlOn).blended(withFraction: 0.2, of: FabricColor.color(.callStage)) ?? FabricColor.color(.callControlOn)
    }

    /// The glass container, the mirror's design region.
    package let container = NSGlassEffectContainerView()
    /// The card.
    package let card = NSGlassEffectView()
    /// The caller's avatar.
    package let avatar = AvatarView(side: RingMirrorView.avatarSide, surface: .card)
    /// The caller's name.
    package let nameLabel = NSTextField(labelWithString: "")
    /// The kind of call.
    package let kindLabel = NSTextField(labelWithString: "")
    /// The buttons, Decline then Accept.
    private var buttons: [CallControl: CallGlassButton] = [:]
    /// What the mirror shows.
    package private(set) var content: RingMirrorContent

    /// The card's corner radius: Slack's invitation card's 8 pt.
    package static let cornerRadius: CGFloat = 8

    /// A mirror for `content` naming the caller `name` with `face`; presses go to `onPress`.
    package init(content: RingMirrorContent, name: UserText, face: AvatarContent, onPress: @escaping (CallControl) -> Void) {
        self.content = content
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        card.style = .regular
        // Slack's incoming huddle invitation card's radius (`huddles/049`); Fabric's card is glass where Slack's is blue.
        card.cornerRadius = Self.cornerRadius
        let cardContent = NSView(frame: bounds)
        nameLabel.font = CallType.mirrorName
        nameLabel.textColor = FabricColor.color(.glassLabel)
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.maximumNumberOfLines = 1
        kindLabel.font = CallType.mirrorKind
        kindLabel.textColor = Self.kindInk
        kindLabel.lineBreakMode = .byTruncatingTail
        kindLabel.maximumNumberOfLines = 1
        [nameLabel, kindLabel].forEach { $0.setAccessibilityElement(false) }
        [avatar, nameLabel, kindLabel].forEach(cardContent.addSubview)
        card.contentView = cardContent
        let content = NSView(frame: bounds)
        content.addSubview(card)
        let decline = CallGlassButton(
            state: CallControlState(control: .decline, availability: .available, reading: .notAToggle), shape: .capsule, tint: .none,
            glyphRole: .destructive, glyphSize: 13, font: CallType.capsuleButton, spacing: 5, onPress: onPress)
        let accept = CallGlassButton(
            state: CallControlState(control: .answer, availability: .available, reading: .notAToggle), shape: .capsule, tint: .primary(.primaryGreen),
            glyphSize: 13, font: CallType.capsuleButton, spacing: 5, onPress: onPress)
        accept.keyEquivalent = "\r"
        buttons[.decline] = decline
        buttons[.answer] = accept
        content.addSubview(decline)
        content.addSubview(accept)
        container.spacing = 10
        container.contentView = content
        container.identifier = CallRegion.ringMirror
        addSubview(container)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        show(self.content, name: name, face: face)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The button of `control`, when the mirror draws it.
    package func button(for control: CallControl) -> CallControlButton? {
        guard let button = buttons[control], let holder = container.contentView, GlassPresence.isShown(button, in: holder) else {
            return nil
        }
        return button
    }

    /// The caption VoiceOver reads: "Video call from Ava Chen".
    package var text: String {
        accessibilityLabel() ?? ""
    }

    /// Shows `content` naming the caller `name` with `face`: the kind line, Accept's glyph, and Accept only where the
    /// answering fact holds.
    func show(_ content: RingMirrorContent, name: UserText, face: AvatarContent) {
        self.content = content
        avatar.show(face)
        nameLabel.stringValue = name.revealForDisplay()
        kindLabel.stringValue = content.account.map { "\(content.kind.line) \u{00B7} \($0.revealForDisplay())" } ?? content.kind.line
        let answerable = content.controls.contains { $0.control == .answer }
        if let accept = buttons[.answer], let holder = container.contentView {
            GlassPresence.set(accept, shown: answerable, in: holder)
        }
        if let accept = buttons[.answer] {
            accept.apply(accept.controlState, symbol: content.kind.acceptSymbol)
        }
        setAccessibilityLabel(content.kind.announcement(name))
        needsLayout = true
    }

    /// Lays the card, the top row and the buttons out.
    override package func layout() {
        super.layout()
        container.frame = bounds
        container.contentView?.frame = bounds
        card.frame = bounds
        card.contentView?.frame = card.bounds
        let top = bounds.height - Self.padding
        avatar.frame = CGRect(x: Self.padding, y: top - Self.avatarSide, width: Self.avatarSide, height: Self.avatarSide)
        let textX = avatar.frame.maxX + Self.avatarGap
        let textWidth = max(0, bounds.width - textX - Self.padding)
        let nameHeight = ceil(nameLabel.fittingSize.height)
        let kindHeight = ceil(kindLabel.fittingSize.height)
        let textTop = avatar.frame.midY + (nameHeight + kindHeight) / 2
        nameLabel.frame = CGRect(x: textX, y: (textTop - nameHeight).rounded(), width: textWidth, height: nameHeight)
        kindLabel.frame = CGRect(x: textX, y: (textTop - nameHeight - kindHeight).rounded(), width: textWidth, height: kindHeight)
        let buttonY = Self.padding
        buttons[.decline]?.frame = CGRect(origin: CGPoint(x: Self.padding, y: buttonY), size: Self.buttonSize)
        buttons[.answer]?.frame = CGRect(origin: CGPoint(x: Self.padding + Self.buttonSize.width + Self.buttonGap, y: buttonY), size: Self.buttonSize)
    }
}
