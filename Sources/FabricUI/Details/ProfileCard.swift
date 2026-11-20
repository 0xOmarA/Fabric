package import AppKit
internal import FabricCore
internal import FabricStrings

/// What the profile card shows (DESIGN.md 3.13.3, Slack's profile card `people/023`): the person as Fabric already
/// holds them (the stored member name, the presence and status the runtime received); the card asks the server nothing.
nonisolated package struct ProfileCardContent: Sendable, Hashable {
    /// The display name, or the user ID without one.
    package let name: String
    /// The user ID.
    package let userID: String
    /// The photo or the default avatar.
    package let avatar: AvatarContent
    /// Whether the person is verified: the seal follows the name.
    package let isVerified: Bool
    /// The presence dot after the name, nil while none was received or the person is offline.
    package let presence: PresenceMark?
    /// The status message, one line.
    package let status: String?
    /// The Local Time line's time ("4:12 PM"), nil where Fabric holds no time zone.
    package let localTime: String?
    /// Whether Message is offered: never on the user's own card, nor where the account cannot start a direct chat.
    package let offersMessage: Bool
    /// Whether the card is the user's own: "(you)" follows the name, as on Slack's own card (`people/022`, `people/024`).
    package let isYou: Bool

    /// A card of these parts.
    package init(
        name: String, userID: String, avatar: AvatarContent, isVerified: Bool, presence: PresenceMark?, status: String?, localTime: String?,
        offersMessage: Bool, isYou: Bool = false
    ) {
        self.isYou = isYou
        self.name = name
        self.userID = userID
        self.avatar = avatar
        self.isVerified = isVerified
        self.presence = presence
        self.status = status
        self.localTime = localTime
        self.offersMessage = offersMessage
    }
}

/// What a button of the profile card asks.
nonisolated package enum ProfileCardCommand: Sendable, Hashable {
    /// Message: the one-to-one conversation with the person, or New Message with them in "To:".
    case message
    /// View Profile: the person page in the profile panel.
    case viewProfile
}

/// Slack's profile card as its current captures draw it (`people/022`, `people/024`, both at 2x): 340 pt wide; a 72 pt
/// photo, radius 12, 16 pt in from the top and the leading edge; 12 pt after it the name in 15 pt Black with the presence
/// dot after it and the user ID in 12 pt `metaText` under it, the two centred on the photo; a hairline across 21 pt under
/// the photo; the status line (Slack's default 💬, the message cut at its end) and the Local Time line (the clock) in 15 pt,
/// their baselines 33 pt under the hairline and 26 pt apart, their words 45 pt in after an 18 pt glyph; then Message and View
/// Profile as two equal 28 pt outlined buttons, 18 pt in and 8 pt apart, their tops 17.5 pt under the last baseline, with
/// 16 pt under them. Return presses Message where it shows, else View Profile; Escape closes the popover that holds the card.
///
/// ```swift
/// let card = ProfileCardController(content: content) { command in window.act(on: command) }
/// popover.contentViewController = card
/// ```
package final class ProfileCardController: NSViewController {
    /// The card's width.
    package static let width: CGFloat = 340
    /// The padding around the photo and under the buttons.
    static let padding: CGFloat = 16
    /// The buttons' side insets.
    static let buttonInset: CGFloat = 18
    /// The photo's side.
    package static let photoSide: CGFloat = 72

    /// What the card shows.
    package let content: ProfileCardContent
    /// What its buttons ask.
    private let command: @MainActor (ProfileCardCommand) -> Void
    /// The buttons, Message first where it shows.
    package private(set) var buttons: [ProfileCardButton] = []

    /// A card of `content` whose buttons ask `command`.
    package init(content: ProfileCardContent, command: @escaping @MainActor (ProfileCardCommand) -> Void) {
        self.content = content
        self.command = command
        super.init(nibName: nil, bundle: nil)
    }

    /// Cards are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The card's view, sized to its content.
    override package func loadView() {
        var buttons: [ProfileCardButton] = []
        if content.offersMessage {
            let message = ProfileCardButton(title: L10n.detailsMessage(), glyph: DetailsGlyphs.roundBubble(side: 14), command: .message)
            // Its label stays its title, so Voice Control's "Click Message" finds it (DESIGN.md 3.32.3); whom it
            // messages is its help.
            message.setVoiceOverHelp(L10n.detailsMessagePerson(name: UserText(content.name)))
            buttons.append(message)
        }
        buttons.append(ProfileCardButton(title: L10n.timelineIntroViewProfile(), glyph: nil, command: .viewProfile))
        buttons.first?.keyEquivalent = "\r"
        for button in buttons {
            button.target = self
            button.action = #selector(pressed(_:))
        }
        self.buttons = buttons
        let card = ProfileCardView(content: content, buttons: buttons)
        card.frame = CGRect(x: 0, y: 0, width: Self.width, height: card.height)
        view = card
        preferredContentSize = card.frame.size
        card.setAccessibilityLabel(Self.spoken(content))
    }

    /// What VoiceOver reads for the card: whose profile it is, "(you)" on the user's own, and the presence the name's dot
    /// shows ("Profile of Zoe Maxwell, Online"), which is otherwise only a picture.
    static func spoken(_ content: ProfileCardContent) -> String {
        let you = content.isYou ? [L10n.detailsYou()] : []
        let presence: [String] =
            switch content.presence {
            case .online?: [L10n.detailsOnline()]
            case .away?: [L10n.detailsAway()]
            case nil: []
            }
        let verified = content.isVerified ? [L10n.detailsVerified()] : []
        return ([L10n.detailsProfileCard(name: UserText(content.name))] + you + verified + presence).joined(separator: ", ")
    }

    /// The photo shown: the person's once it arrived, else the default avatar.
    package var photo: AvatarContent {
        (view as? ProfileCardView)?.photoContent ?? content.avatar
    }

    /// Shows the person's photo in place of the default avatar.
    package func show(photo image: CGImage) {
        (view as? ProfileCardView)?.show(photo: image)
    }

    /// Presses the button doing `command`, as a click on it does.
    package func press(_ command: ProfileCardCommand) {
        guard let button = buttons.first(where: { $0.command == command }) else {
            return
        }
        pressed(button)
    }

    /// A button was pressed.
    @objc private func pressed(_ sender: ProfileCardButton) {
        command(sender.command)
    }
}

/// An outlined button of the profile card: 28 pt tall, radius 4, a 1 pt `controlEdge` on `cardBackground`, an optional
/// drawn glyph and the title in 13 pt Bold, centred, the title's ink 5 pt after the glyph's; `rowHover` while the pointer
/// is over it where a click reaches it and a step darker while pressed (C67's outlined look), the pointing hand there, and
/// the focus ring on its rounded rect.
package final class ProfileCardButton: NSButton, PointerHoverable {
    /// The button's height.
    static let height: CGFloat = 28
    /// What it asks.
    package let command: ProfileCardCommand
    /// The glyph's view.
    private let glyph = NSImageView()
    /// The title's view.
    private let words: NSTextField
    /// The outline.
    private let edge = InsideEdgeLayer()
    /// The hover: only where the pointer is over the button and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the button acts.
    package let pointerHand = PointerHand()
    /// Whether the pointer is over the button.
    package private(set) var isHovered = false {
        didSet {
            if isHovered != oldValue {
                applyFill()
            }
        }
    }
    /// Whether the mouse is down on the button.
    package private(set) var isPressed = false {
        didSet {
            if isPressed != oldValue {
                applyFill()
            }
        }
    }

    /// A button reading `title` after `glyph`.
    init(title: String, glyph image: NSImage?, command: ProfileCardCommand) {
        self.command = command
        words = detailsLabel(title, font: DetailsType.link)
        super.init(frame: CGRect(x: 0, y: 0, width: 148, height: Self.height))
        isBordered = false
        self.title = ""
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
        layer?.addSublayer(edge)
        glyph.image = image
        glyph.isHidden = image == nil
        addSubview(glyph)
        addSubview(words)
        setVoiceOverLabel(title)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// The state the button draws: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered
    }

    /// The cell's tracking highlights or unhighlights the button: the pressed look follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// The focus ring follows the rounded rect: the words and glyph are subviews, so AppKit has no shape of its own for it.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
    }

    /// The ring's bounds.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// The pressed look came or went: only the layer's fill changes.
    private func applyFill() {
        HoverWork.lookChanges += 1
        fillLayer()
    }

    /// Sets the layer's fill for the state.
    private func fillLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = ContentButtonLook.fill(of: .outlined, in: lookState, appearance: DesignAppearance(effectiveAppearance))?.cgColor
        CATransaction.commit()
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The glyph and the title centred together, and the colours.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        words.sizeToFit()
        let side = glyph.image?.size.width ?? 0
        let glyphWidth: CGFloat = glyph.isHidden ? 0 : side + DetailsPillButton.titleGap
        var x = ((bounds.width - glyphWidth - words.frame.width) / 2).rounded()
        if !glyph.isHidden {
            glyph.frame = CGRect(x: x, y: ((bounds.height - side) / 2).rounded(), width: side, height: side)
            x = glyph.frame.maxX + DetailsPillButton.titleGap
        }
        words.frame = CGRect(x: x, y: ((bounds.height - words.frame.height) / 2).rounded(), width: words.frame.width, height: words.frame.height)
        words.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        glyph.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.place(in: bounds, radius: 4, width: 1, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        CATransaction.commit()
        fillLayer()
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// The card's body (`ProfileCardController`'s geometry).
final class ProfileCardView: NSView, NSTextFieldDelegate {
    /// What it shows.
    private let content: ProfileCardContent
    /// The photo.
    private let photo = AvatarView(side: ProfileCardController.photoSide, surface: .card)
    /// The name, the seal and the presence dot.
    private let name = detailsLabel("", font: ProfileCardView.nameFont, selectable: true)
    /// The user ID.
    private let userID: NSTextField
    /// The hairline under the photo.
    private let hairline = CALayer()
    /// The status line, if any.
    private let status: NSTextField?
    /// Slack's default status emoji before the status line.
    private let statusEmoji = NSTextField(labelWithString: "\u{1F4AC}")
    /// The Local Time line, if any.
    private let localTime: NSTextField?
    /// The clock before the Local Time line.
    private let clock = NSImageView()
    /// The buttons.
    private let buttons: [ProfileCardButton]

    /// The name's type: 15 pt Black, as Slack's card names the person.
    static var nameFont: NSFont {
        FabricFont.font(size: 15, weight: .black, design: .standard)
    }

    /// The user ID's type: 12 pt.
    static var userIDFont: NSFont {
        FabricFont.font(size: 12, weight: .regular, design: .standard)
    }

    /// The status and Local Time lines' type: 15 pt, as the pane's lines.
    private static var lineFont: NSFont {
        DetailsType.row
    }

    /// The space between the name's line and the user ID's.
    private static let nameGap: CGFloat = 2
    /// The hairline's distance under the photo.
    private static let hairlineGap: CGFloat = 21
    /// The first line's baseline under the hairline.
    private static let firstBaseline: CGFloat = 33
    /// The distance between the lines' baselines.
    private static let linePitch: CGFloat = 26
    /// The buttons' top under the last line's baseline.
    private static let buttonsGap: CGFloat = 17.5
    /// Where a line's words start: after the 18 pt glyph that starts 17 pt in.
    private static let lineText: CGFloat = 45
    /// A line's glyph: its side and its leading edge.
    private static let lineGlyph: (side: CGFloat, x: CGFloat) = (18, 17)

    /// A body of `content` with `buttons`.
    init(content: ProfileCardContent, buttons: [ProfileCardButton]) {
        self.content = content
        self.buttons = buttons
        userID = detailsLabel(content.userID, font: Self.userIDFont, selectable: true)
        userID.lineBreakMode = .byTruncatingMiddle
        status = content.status.flatMap { $0.isEmpty ? nil : detailsLabel($0, font: Self.lineFont, selectable: true) }
        status?.toolTip = content.status
        localTime = content.localTime.map { detailsLabel(L10n.detailsLocalTime(time: $0), font: Self.lineFont, selectable: true) }
        super.init(frame: CGRect(x: 0, y: 0, width: ProfileCardController.width, height: 200))
        name.delegate = self
        userID.delegate = self
        status?.delegate = self
        localTime?.delegate = self
        wantsLayer = true
        layer?.addSublayer(hairline)
        photo.show(content.avatar)
        clock.image = DetailsGlyphs.clock()
        clock.isHidden = localTime == nil
        statusEmoji.font = FabricFont.emoji(size: 17)
        statusEmoji.isHidden = status == nil
        statusEmoji.hideFromVoiceOver()
        // The seal is a picture inside the name: its tooltip says who is verified (3.14.5), as the profile pane's does.
        name.toolTip = content.isVerified ? L10n.trustPersonVerified(name: UserText(content.name)) : nil
        for view in [photo, name, userID, statusEmoji, status, localTime, clock] as [NSView?] {
            if let view {
                addSubview(view)
            }
        }
        buttons.forEach(addSubview)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Bodies are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Sends Escape to the card's panel while a label's field editor has focus.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), let window = FormKit.window(of: self) as? CardPopoverPanel else {
            return false
        }
        window.cancelOperation(self)
        return true
    }

    /// The photo shown.
    var photoContent: AvatarContent {
        photo.content
    }

    /// Shows the person's photo in place of the default avatar.
    func show(photo image: CGImage) {
        photo.show(.photo(image))
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The hairline's place: 21 pt under the photo.
    private var hairlineY: CGFloat {
        ProfileCardController.padding + ProfileCardController.photoSide + Self.hairlineGap
    }

    /// The lines under the hairline.
    private var lines: [NSTextField] {
        [status, localTime].compactMap { $0 }
    }

    /// The card's height: the photo's section, the lines, the buttons and the padding under them.
    var height: CGFloat {
        (buttonsY + ProfileCardButton.height + ProfileCardController.padding).rounded(.up)
    }

    /// The baseline of line `index` under the hairline.
    private func baseline(of index: Int) -> CGFloat {
        hairlineY + Self.firstBaseline + CGFloat(index) * Self.linePitch
    }

    /// The buttons' top: 17.5 pt under the last line's baseline, or the padding under the hairline with no line.
    private var buttonsY: CGFloat {
        lines.isEmpty ? hairlineY + ProfileCardController.padding : baseline(of: lines.count - 1) + Self.buttonsGap
    }

    /// Places every part by Slack's geometry.
    override func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        let padding = ProfileCardController.padding
        let side = ProfileCardController.photoSide
        let width = bounds.width
        photo.frame = CGRect(x: padding, y: padding, width: side, height: side)
        let textX = photo.frame.maxX + 12
        let textWidth = max(width - padding - textX, 40)
        name.attributedStringValue = nameString(in: appearance)
        name.sizeToFit()
        userID.sizeToFit()
        let block = name.frame.height + Self.nameGap + userID.frame.height
        let blockTop = (photo.frame.midY - block / 2).rounded()
        name.frame = CGRect(x: textX, y: blockTop, width: min(name.frame.width, textWidth), height: name.frame.height)
        userID.frame = CGRect(x: textX, y: name.frame.maxY + Self.nameGap, width: min(userID.frame.width, textWidth), height: userID.frame.height)
        let font = Self.lineFont
        for (index, line) in lines.enumerated() {
            let baseline = baseline(of: index)
            line.sizeToFit()
            let leading = Self.lineText - 2
            line.frame = CGRect(
                x: leading, y: (baseline - font.ascender).rounded(), width: min(line.frame.width, width - padding - leading), height: line.frame.height)
            let glyph = Self.lineGlyph
            let glyphFrame = CGRect(x: glyph.x, y: (baseline - 5.5 - glyph.side / 2).rounded(), width: glyph.side, height: glyph.side)
            if line === localTime {
                clock.frame = glyphFrame
            } else {
                statusEmoji.sizeToFit()
                statusEmoji.frame = CGRect(
                    x: glyphFrame.midX - statusEmoji.frame.width / 2, y: glyphFrame.midY - statusEmoji.frame.height / 2, width: statusEmoji.frame.width,
                    height: statusEmoji.frame.height)
            }
        }
        let gap = DetailsMetrics.pillGap
        let inset = ProfileCardController.buttonInset
        let buttonWidth = buttons.count > 1 ? ((width - 2 * inset - gap) / 2).rounded(.down) : width - 2 * inset
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: inset + CGFloat(index) * (buttonWidth + gap), y: buttonsY, width: buttonWidth, height: ProfileCardButton.height)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        hairline.frame = CGRect(x: 0, y: hairlineY, width: width, height: 1)
        hairline.backgroundColor = FabricColor.resolved(.hairline, in: appearance).color.cgColor
        CATransaction.commit()
        userID.textColor = FabricColor.resolved(.metaText, in: appearance).color
        status?.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        localTime?.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        clock.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
    }

    /// The name in `nameText` with " (you)" after the user's own in the same type, as Slack's own card writes it, the seal
    /// in `accent` after a verified person's, and Slack's 9 pt presence dot 6 pt after them.
    private func nameString(in appearance: DesignAppearance) -> NSAttributedString {
        let font = Self.nameFont
        let ink = FabricColor.resolved(.nameText, in: appearance).color
        let string = NSMutableAttributedString(string: content.name, attributes: [.font: font, .foregroundColor: ink])
        if content.isYou {
            string.append(NSAttributedString(string: " \(L10n.detailsYou())", attributes: [.font: font, .foregroundColor: ink]))
        }
        if content.isVerified, let seal = FabricSymbol.image(SymbolUse(.checkmarkSealFill, 13)) {
            let attachment = NSTextAttachment()
            attachment.image = seal
            attachment.bounds = CGRect(x: 0, y: -2, width: 13, height: 13)
            string.append(NSAttributedString(string: " "))
            string.append(NSAttributedString(attachment: attachment))
        }
        if let presence = content.presence {
            let attachment = NSTextAttachment()
            attachment.image = DetailsMemberCell.presenceImage(presence, in: appearance, side: 9, leading: 6)
            attachment.bounds = CGRect(x: 0, y: 3.25, width: 15, height: 9)
            string.append(NSAttributedString(attachment: attachment))
        }
        return string
    }

    /// Colours follow the appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
