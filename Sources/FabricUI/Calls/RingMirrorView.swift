package import AppKit
package import FabricCore
internal import FabricVoIP

/// The ring mirror: Slack's incoming call invitation card at the foot of the list pane (`huddles/049`, `huddles/050`), a
/// solid card in Slack's invitation blue (`ringCard`) in both appearances (DESIGN.md 3.25.3); it is not one of the glass
/// surfaces.
///
/// 244 x 124 pt, radius 8, as Slack's card. One sentence, as Slack's "<name> is inviting you to a huddle": the caller's
/// 20 pt avatar inline at its start, the name in Bold, "is inviting you to a video call" (a voice call, to see their
/// screen) in 15 pt white, wrapping under the first line's text, past the avatar. Slack's two buttons sit right-aligned
/// along the card's bottom, 16 pt in, 8 pt apart: 34 pt rectangles of radius 6, "Not Now" (which declines) a lighter blue
/// with white words (`ringDecline`), and "Join" (which answers) white with Slack's blue words after the outlined
/// headphones. Join is the default button. Where the room refuses the user `m.call.answer` Not Now is drawn alone in
/// Join's place at the trailing end.
///
/// The mirror is silent: the system notification is the only ringing sound (PN 1.9).
package final class RingMirrorView: NSView {
    /// The mirror's size.
    package static let size = CGSize(width: 244, height: 124)
    /// The padding inside the card.
    static let padding: CGFloat = 12
    /// The inline avatar's side.
    static let avatarSide: CGFloat = 20
    /// The space between the avatar and the sentence's first line.
    static let avatarGap: CGFloat = 6
    /// The buttons' height.
    static let buttonHeight: CGFloat = 34
    /// The buttons' inset from the card's trailing and bottom edges.
    static let buttonInset: CGFloat = 16
    /// The space between the buttons.
    static let buttonGap: CGFloat = 8
    /// The card's corner radius: Slack's invitation card's 8 pt.
    package static let cornerRadius: CGFloat = 8

    /// The card: Slack's blue, the mirror's design region.
    package let card = NSView()
    /// The caller's avatar, inline at the sentence's start.
    package let avatar = AvatarView(side: RingMirrorView.avatarSide, surface: .card)
    /// The sentence.
    package let sentence = NSTextField(wrappingLabelWithString: "")
    /// The buttons, Not Now (`.decline`) then Join (`.answer`).
    private var buttons: [CallControl: CallFlatButton] = [:]
    /// What the mirror shows.
    package private(set) var content: RingMirrorContent

    /// A mirror for `content` naming the caller `name` with `face`; presses go to `onPress`.
    package init(content: RingMirrorContent, name: UserText, face: AvatarContent, onPress: @escaping (CallControl) -> Void) {
        self.content = content
        super.init(frame: CGRect(origin: .zero, size: Self.size))
        wantsLayer = true
        card.wantsLayer = true
        card.layer?.cornerRadius = Self.cornerRadius
        card.layer?.cornerCurve = .continuous
        sentence.maximumNumberOfLines = 2
        sentence.lineBreakMode = .byTruncatingTail
        sentence.hideFromVoiceOver()
        let decline = CallFlatButton(
            state: CallControlState(control: .decline, availability: .available, reading: .notAToggle), look: .ringDecline, onPress: onPress)
        let accept = CallFlatButton(
            state: CallControlState(control: .answer, availability: .available, reading: .notAToggle), look: .ringJoin, glyph: .headphones,
            onPress: onPress)
        accept.keyEquivalent = "\r"
        buttons[.decline] = decline
        buttons[.answer] = accept
        [avatar, sentence, decline, accept].forEach(card.addSubview)
        card.identifier = CallRegion.ringMirror
        // The card fills the mirror from the start, so it draws before the mirror's first layout pass.
        card.frame = bounds
        card.autoresizingMask = [.width, .height]
        addSubview(card)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        show(self.content, name: name, face: face)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The button of `control`, when the mirror draws it.
    package func button(for control: CallControl) -> CallFlatButton? {
        guard let button = buttons[control], !button.isHidden else {
            return nil
        }
        return button
    }

    /// The caption VoiceOver reads: "Video call from Ava Chen".
    package var text: String {
        accessibilityLabel() ?? ""
    }

    /// Shows `content` naming the caller `name` with `face`: the sentence with the account when there are two, and the
    /// buttons `content` holds, each enabled as it says (`RingResponse`).
    func show(_ content: RingMirrorContent, name: UserText, face: AvatarContent) {
        self.content = content
        avatar.show(face)
        sentence.attributedStringValue = Self.sentence(content, name: name)
        for (control, button) in buttons {
            let state = content.controls.first { $0.control == control }
            button.isHidden = state == nil
            if let state {
                button.apply(state)
            }
        }
        buttons[.answer]?.show(glyph: content.kind.acceptSymbol)
        setAccessibilityLabel(content.kind.announcement(name))
        paint()
        needsLayout = true
    }

    /// The sentence of `content`: the caller's name in Bold, then the invitation, then " · " and the called account
    /// when two or more are signed in; every line indented past the inline avatar, so the second line starts under the
    /// first line's text and not under the avatar, as Slack's invitation hangs its sentence (`huddles/049`, `huddles/050`).
    static func sentence(_ content: RingMirrorContent, name: UserText) -> NSAttributedString {
        let shown = name.revealForDisplay()
        var words = content.kind.sentence(name)
        if let account = content.account {
            words += " \u{00B7} " + account.revealForDisplay()
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = avatarSide + avatarGap
        paragraph.headIndent = avatarSide + avatarGap
        paragraph.lineBreakMode = .byWordWrapping
        let ink = FabricColor.color(.onPrimary)
        let text = NSMutableAttributedString(string: words, attributes: [.font: CallType.mirrorSentence, .foregroundColor: ink, .paragraphStyle: paragraph])
        if let range = words.range(of: shown) {
            text.addAttribute(.font, value: CallType.mirrorName, range: NSRange(range, in: words))
        }
        return text
    }

    /// Resolves the card's colour in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The card's blue.
    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = FabricColor.color(.ringCard).cgColor
        }
    }

    /// Lays the card, the sentence and the buttons out.
    override package func layout() {
        super.layout()
        card.frame = bounds
        let width = bounds.width - 2 * Self.padding
        let height = ceil(sentence.attributedStringValue.boundingRect(with: CGSize(width: width, height: 200), options: [.usesLineFragmentOrigin]).height)
        let top = bounds.height - Self.padding
        sentence.frame = CGRect(x: Self.padding, y: top - height, width: width, height: height)
        let lineHeight = ceil(CallType.mirrorSentence.ascender - CallType.mirrorSentence.descender + CallType.mirrorSentence.leading)
        avatar.frame = CGRect(x: Self.padding + 2, y: (top - (lineHeight + Self.avatarSide) / 2).rounded(), width: Self.avatarSide, height: Self.avatarSide)
        var x = bounds.width - Self.buttonInset
        for control in [CallControl.answer, .decline] {
            guard let button = buttons[control], !button.isHidden else {
                continue
            }
            let buttonWidth = max(button.fittingWidth, 72)
            x -= buttonWidth
            button.frame = CGRect(x: x, y: Self.buttonInset, width: buttonWidth, height: Self.buttonHeight)
            x -= Self.buttonGap
        }
    }
}
