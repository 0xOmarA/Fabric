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

    /// A card of these parts.
    package init(
        name: String, userID: String, avatar: AvatarContent, isVerified: Bool, presence: PresenceMark?, status: String?, localTime: String?,
        offersMessage: Bool
    ) {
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

/// Slack's profile card (`people/023`), measured at 2x: 382 pt wide with 18 pt padding; an 86 pt photo, radius 8,
/// leading; the name in 18 pt Black with the presence dot after it and the user ID in 15 pt `metaText` under it, 14 pt
/// after the photo; a hairline across under the photo 20 pt down; the status and the Local Time line in 18 pt, 36 pt
/// apart; then Message and View Profile as two equal 32 pt outlined buttons 10 pt apart. Return presses Message where it
/// shows, else View Profile; Escape closes the popover that holds the card.
///
/// ```swift
/// let card = ProfileCardController(content: content) { command in window.act(on: command) }
/// popover.contentViewController = card
/// ```
package final class ProfileCardController: NSViewController {
    /// The card's width.
    package static let width: CGFloat = 382
    /// The padding.
    static let padding: CGFloat = 18
    /// The photo's side.
    static let photoSide: CGFloat = 86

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
            let message = ProfileCardButton(title: L10n.detailsMessage(), symbol: .message, command: .message)
            message.setAccessibilityLabel(L10n.detailsMessagePerson(name: UserText(content.name)))
            buttons.append(message)
        }
        buttons.append(ProfileCardButton(title: L10n.detailsViewProfile(), symbol: nil, command: .viewProfile))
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
        card.setAccessibilityLabel(L10n.detailsProfileCard(name: UserText(content.name)))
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

/// An outlined button of the profile card: 32 pt tall, radius 4, a 1 pt `controlEdge` on `cardBackground`, an optional
/// 18 pt symbol and the title in 15 pt Bold, centred.
package final class ProfileCardButton: NSButton {
    /// What it asks.
    package let command: ProfileCardCommand
    /// The symbol's view.
    private let glyph = NSImageView()
    /// The title's view.
    private let words: NSTextField
    /// The outline.
    private let edge = InsideEdgeLayer()

    /// A button reading `title` after `symbol`.
    init(title: String, symbol: SymbolName?, command: ProfileCardCommand) {
        self.command = command
        words = detailsLabel(title, font: DetailsType.label)
        super.init(frame: CGRect(x: 0, y: 0, width: 168, height: 32))
        isBordered = false
        self.title = ""
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.cornerCurve = .continuous
        layer?.addSublayer(edge)
        glyph.image = symbol.map { FabricSymbol.image(SymbolUse($0, 18)) } ?? nil
        glyph.isHidden = symbol == nil
        addSubview(glyph)
        addSubview(words)
        setAccessibilityLabel(title)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The symbol and the title centred together, and the colours.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        words.sizeToFit()
        let glyphWidth: CGFloat = glyph.isHidden ? 0 : 20 + 6
        var x = ((bounds.width - glyphWidth - words.frame.width) / 2).rounded()
        if !glyph.isHidden {
            glyph.frame = CGRect(x: x, y: (bounds.height - 20) / 2, width: 20, height: 20)
            x = glyph.frame.maxX + 6
        }
        words.frame = CGRect(x: x, y: ((bounds.height - words.frame.height) / 2).rounded(), width: words.frame.width, height: words.frame.height)
        words.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        glyph.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: appearance).color.cgColor
        edge.place(in: bounds, radius: 4, width: 1, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        CATransaction.commit()
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// The card's body (`ProfileCardController`'s geometry).
final class ProfileCardView: NSView {
    /// What it shows.
    private let content: ProfileCardContent
    /// The photo.
    private let photo = AvatarView(side: ProfileCardController.photoSide, surface: .card)
    /// The name, the seal and the presence dot.
    private let name = detailsLabel("", font: FabricFont.font(size: 18, weight: .black, design: .standard))
    /// The user ID.
    private let userID: NSTextField
    /// The hairline under the photo.
    private let hairline = CALayer()
    /// The status line, if any.
    private let status: NSTextField?
    /// The Local Time line, if any.
    private let localTime: NSTextField?
    /// The clock before the Local Time line.
    private let clock = NSImageView()
    /// The buttons.
    private let buttons: [ProfileCardButton]

    /// A body of `content` with `buttons`.
    init(content: ProfileCardContent, buttons: [ProfileCardButton]) {
        self.content = content
        self.buttons = buttons
        userID = detailsLabel(content.userID, font: DetailsType.row)
        userID.lineBreakMode = .byTruncatingMiddle
        status = content.status.flatMap { $0.isEmpty ? nil : detailsLabel($0, font: Self.lineFont) }
        status?.toolTip = content.status
        localTime = content.localTime.map { detailsLabel(L10n.detailsLocalTime(time: $0), font: Self.lineFont) }
        super.init(frame: CGRect(x: 0, y: 0, width: ProfileCardController.width, height: 200))
        wantsLayer = true
        layer?.addSublayer(hairline)
        photo.show(content.avatar)
        clock.image = FabricSymbol.image(SymbolUse(.clock, 19))
        clock.isHidden = localTime == nil
        for view in [photo, name, userID, status, localTime, clock] as [NSView?] {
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

    /// The status and Local Time lines' type: 18 pt, as Slack's card sets them.
    private static var lineFont: NSFont {
        FabricFont.font(size: 18, weight: .regular, design: .standard)
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The hairline's place: 20 pt under the photo.
    private var hairlineY: CGFloat {
        ProfileCardController.padding + ProfileCardController.photoSide + 20
    }

    /// The lines under the hairline.
    private var lines: [NSTextField] {
        [status, localTime].compactMap { $0 }
    }

    /// The card's height: the photo's section, the lines 36 pt apart, the buttons and the padding.
    var height: CGFloat {
        buttonsY + 32 + ProfileCardController.padding
    }

    /// The buttons' top: 21 pt under the last line, or the padding under the hairline with no line.
    private var buttonsY: CGFloat {
        lines.isEmpty ? hairlineY + ProfileCardController.padding : hairlineY + 23 + CGFloat(lines.count - 1) * 36 + 22 + 21
    }

    /// Places every part by Slack's geometry.
    override func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        let padding = ProfileCardController.padding
        let side = ProfileCardController.photoSide
        let width = bounds.width
        photo.frame = CGRect(x: padding, y: padding, width: side, height: side)
        let textX = photo.frame.maxX + 14
        let textWidth = max(width - padding - textX, 40)
        name.attributedStringValue = nameString(in: appearance)
        name.sizeToFit()
        name.frame = CGRect(x: textX, y: padding + 7, width: min(name.frame.width, textWidth), height: name.frame.height)
        userID.sizeToFit()
        userID.frame = CGRect(x: textX, y: name.frame.maxY + 9, width: min(userID.frame.width, textWidth), height: userID.frame.height)
        var lineY = hairlineY + 23
        for line in lines {
            line.sizeToFit()
            let leading = line === localTime ? padding + 34 : padding
            line.frame = CGRect(x: leading, y: (lineY + (22 - line.frame.height) / 2).rounded(), width: min(line.frame.width, width - padding - leading), height: line.frame.height)
            if line === localTime {
                clock.frame = CGRect(x: padding, y: lineY, width: 22, height: 22)
            }
            lineY += 36
        }
        let gap: CGFloat = 10
        let buttonWidth = buttons.count > 1 ? ((width - 2 * padding - gap) / 2).rounded(.down) : width - 2 * padding
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: padding + CGFloat(index) * (buttonWidth + gap), y: buttonsY, width: buttonWidth, height: 32)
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

    /// The name in `nameText`, the seal in `accent` after a verified person's, and Slack's presence dot after both.
    private func nameString(in appearance: DesignAppearance) -> NSAttributedString {
        let font = FabricFont.font(size: 18, weight: .black, design: .standard)
        let string = NSMutableAttributedString(string: content.name, attributes: [.font: font, .foregroundColor: FabricColor.resolved(.nameText, in: appearance).color])
        if content.isVerified, let seal = FabricSymbol.image(SymbolUse(.checkmarkSealFill, 15)) {
            let attachment = NSTextAttachment()
            attachment.image = seal
            attachment.bounds = CGRect(x: 0, y: -2, width: 15, height: 15)
            string.append(NSAttributedString(string: " "))
            string.append(NSAttributedString(attachment: attachment))
        }
        if let presence = content.presence {
            let attachment = NSTextAttachment()
            attachment.image = DetailsMemberCell.presenceImage(presence, in: appearance)
            attachment.bounds = CGRect(x: 0, y: 1, width: 10, height: 10)
            string.append(NSAttributedString(string: "  ", attributes: [.font: font]))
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
