package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricStrings

/// What the profile card shows (DESIGN.md 3.13.3, Slack's profile card `people/023`): the person as Fabric already
/// holds them (the stored member name, the presence and status the runtime received); the card asks the server nothing.
nonisolated package struct ProfileCardContent: Sendable, Hashable {
    /// The display name, or the user ID without one.
    package let name: String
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
    /// Whether the card can open an existing direct chat or start one with this person.
    package let offersMessage: Bool
    /// Whether the card is the user's own: "(you)" follows the name, as on Slack's own card (`people/022`, `people/024`).
    package let isYou: Bool
    /// The person's role in the conversation the card opened from (Creator, Admin, Moderator), nil for everyone else
    /// (C-431).
    package let role: String?

    package init(
        name: String, userID: String, avatar: AvatarContent, isVerified: Bool, presence: PresenceMark?, status: String?, localTime: String?,
        offersMessage: Bool, isYou: Bool = false, role: String? = nil
    ) {
        self.isYou = isYou
        self.role = role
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
    /// Set a status: the user's own status, from their own hover card.
    case setStatus
    /// Upload Photo: the user's own photo, from their own hover card.
    case uploadPhoto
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
package final class ProfileCardController: ProgrammaticViewController {
    package static let width = ProfilePopoverMetrics.width
    package static let photoSide = ProfilePopoverMetrics.photoSide

    package let content: ProfileCardContent
    /// The preview over a sender offers Message, or status and photo controls for the current user.
    package let isHover: Bool
    private var inline: Bool {
        isHover && !content.isYou && content.status?.isEmpty != false && content.localTime == nil
    }
    /// What its buttons ask.
    private let command: @MainActor (ProfileCardCommand) -> Void
    /// The buttons, Message first where it shows.
    package private(set) var buttons: [ProfileCardButton] = []

    /// A card of `content` whose buttons ask `command`; `hover` makes it the hover card of a message's picture.
    package init(content: ProfileCardContent, hover: Bool = false, command: @escaping @MainActor (ProfileCardCommand) -> Void) {
        self.content = content
        self.isHover = hover
        self.command = command
        super.init()
    }

    /// The card's view, sized to its content.
    override package func loadView() {
        var buttons: [ProfileCardButton] = []
        if isHover, content.isYou {
            buttons = [
                ProfileCardButton(title: L10n.detailsSetStatus(), glyph: nil, command: .setStatus),
                ProfileCardButton(title: L10n.detailsUploadPhoto(), glyph: nil, command: .uploadPhoto),
            ]
        } else if content.offersMessage {
            // Message and View Profile are Slack's two outlined card buttons, words alone.
            let message = ProfileCardButton(title: L10n.detailsMessage(), glyph: nil, command: .message)
            // Its label stays its title, so Voice Control's "Click Message" finds it (DESIGN.md 3.32.3); whom it
            // messages is its help.
            message.setVoiceOverHelp(L10n.detailsMessagePerson(name: UserText(content.name)))
            buttons.append(message)
        }
        if !isHover {
            buttons.append(ProfileCardButton(title: L10n.timelineIntroViewProfile(), glyph: nil, command: .viewProfile))
        }
        buttons.first?.keyEquivalent = isHover ? "" : "\r"
        for button in buttons {
            button.target = self
            button.action = #selector(pressed(_:))
        }
        self.buttons = buttons
        let card = ProfileCardView(content: content, buttons: buttons, inline: inline, showsUserID: !isHover || !content.isYou)
        card.frame = CGRect(x: 0, y: 0, width: card.cardWidth, height: card.height)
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

    /// The photo's top under the card's top: under the role banner where there is one.
    package var photoTop: CGFloat {
        (content.role == nil ? 0 : ProfilePopoverMetrics.bannerHeight) + (inline ? ProfilePopoverMetrics.previewInset : ProfilePopoverMetrics.padding)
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

/// Binds a profile card command to its native, compound footer action.
package final class ProfileCardButton: PillAction, PointerHoverable {
    /// The command performed through the existing popover controller.
    package let command: ProfileCardCommand
    /// The hover, limited to points where a click would reach the face.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The cursor while the native control can be reached.
    package let pointerHand = PointerHand()

    /// Whether this is a filled primary action; the card's are all outlined, as Slack's.
    package let isPrimary = false

    /// Centres the title and optional glyph in the measured footer slot, on Slack's small outlined face.
    init(title: String, glyph image: NSImage?, command: ProfileCardCommand) {
        self.command = command
        let edge = InsideEdgeLayer()
        super.init(
            placement: .profilePopover, words: detailsLabel(title, font: DetailsType.link),
            height: ProfilePopoverMetrics.actionHeight, radius: PillActionMetrics.compactRadius, outlined: true, edge: edge,
            placeEdge: { rect, radius, width, colour in edge.place(in: rect, radius: radius, width: width, colour: colour) },
            palette: { native, state, _ in
                let appearance = DesignAppearance(native)
                let ink = FabricColor.resolved(.listButtonText, in: appearance).color
                return PillAction.Palette(
                    fill: ContentButtonLook.fill(of: .outlined, in: ContentButtonState(state), appearance: appearance), text: ink, glyph: ink,
                    outline: FabricColor.resolved(.listButtonEdge, in: appearance).color)
            })
        showPill(title: title, image: image, width: image?.size.width ?? 0, menuImage: nil)
        setVoiceOverLabel(title)
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) { nil }

    /// Updates the plate without refitting the popover.
    package func pointerHoverChanged(_ hovered: Bool) {
        let before = self.hovered
        setPillHovered(hovered)
        if self.hovered != before {
            HoverWork.lookChanges += 1
        }
    }
}

/// The card's body (`ProfileCardController`'s geometry).
package final class ProfileCardView: ProfilePopover, NSTextFieldDelegate {
    /// What it shows.
    private let content: ProfileCardContent
    private let photo: AvatarView
    /// The name, the seal and the presence dot.
    private let name: NSTextField
    private let userID: NSTextField
    /// The status line, if any.
    private let status: NSTextField?
    /// The Local Time line, if any.
    private let localTime: NSTextField?
    /// The clock before the Local Time line.
    private let clock: NSImageView
    /// The role banner's words, if the person has a role in the conversation.
    package let roleLine: NSTextField?

    /// The name's type: 15 pt Black, as Slack's card names the person.
    static var nameFont: NSFont {
        ProfilePopoverType.name
    }

    /// The user ID's type: 12 pt.
    static var userIDFont: NSFont {
        ProfilePopoverType.userID
    }

    /// The status and Local Time lines' type: 15 pt, as the pane's lines.
    private static var lineFont: NSFont {
        DetailsType.row
    }

    /// The preview identifies the sender even when two people share a display name.
    init(content: ProfileCardContent, buttons: [ProfileCardButton], inline: Bool, showsUserID: Bool) {
        self.content = content
        let photo = AvatarView(side: inline ? ProfilePopoverMetrics.previewSide : ProfileCardController.photoSide, surface: .card)
        let name = detailsLabel("", font: Self.nameFont, selectable: true)
        let address = showsUserID && content.name != content.userID ? content.userID : ""
        let userID = detailsLabel(address, font: Self.userIDFont, selectable: true)
        let status = content.status.flatMap { $0.isEmpty ? nil : detailsLabel($0, font: Self.lineFont, selectable: true) }
        let localTime = content.localTime.map { detailsLabel(L10n.detailsLocalTime(time: $0), font: Self.lineFont, selectable: true) }
        let statusEmoji = detailsLabel("\u{1F4AC}", font: FabricFont.emoji(size: ProfilePopoverType.statusEmoji))
        let clock = DetailsGlyphs.decorativeView(IconOutline.clock.image(side: ProfilePopoverMetrics.glyphSide))
        let role = content.role.map { detailsLabel($0, font: DetailsType.link, selectable: true) }
        self.photo = photo
        roleLine = role
        self.name = name
        self.userID = userID
        self.status = status
        self.localTime = localTime
        self.clock = clock
        let details: [ProfilePopover.Detail] = [
            status.map { ProfilePopover.Detail(label: $0, glyph: statusEmoji, fitGlyph: true) },
            localTime.map { ProfilePopover.Detail(label: $0, glyph: clock) },
        ].compactMap { $0 }
        super.init(portrait: photo, name: name, user: userID, banner: role, details: details, actions: buttons, inline: inline)
        name.attributedStringValue = nameString(in: DesignAppearance(effectiveAppearance))
        userID.lineBreakMode = .byTruncatingMiddle
        if content.name == content.userID { name.lineBreakMode = .byTruncatingMiddle }
        name.delegate = self
        userID.delegate = self
        status?.delegate = self
        localTime?.delegate = self
        role?.delegate = self
        status?.toolTip = content.status
        photo.show(content.avatar)
        name.toolTip = content.isVerified ? L10n.trustPersonVerified(name: UserText(content.name)) : nil
    }

    /// Sends Escape to the card's panel while a label's field editor has focus.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), let window = FormKit.window(of: self) as? CardPopoverPanel else {
            return false
        }
        window.cancelOperation(self)
        return true
    }

    var photoContent: AvatarContent {
        photo.content
    }

    /// Shows the person's photo in place of the default avatar.
    func show(photo image: CGImage) {
        photo.show(.photo(image))
    }

    /// Supplies the localized identity and the card's colour roles to the kit.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        name.attributedStringValue = nameString(in: appearance)
        layoutPopover(background: FabricColor.resolved(.cardBackground, in: appearance).color,
                      divider: FabricColor.resolved(.threadDividerRule, in: appearance).color,
                      bannerFill: FabricColor.resolved(.profileCardBanner, in: appearance).color)
        userID.textColor = FabricColor.resolved(.metaText, in: appearance).color
        status?.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        localTime?.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        clock.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
        roleLine?.textColor = FabricColor.resolved(.listButtonText, in: appearance).color
    }

    /// The name in `nameText` with " (you)" after the user's own in the same type, as Slack's own card writes it, the seal
    /// in `accent` after a verified person's, and Slack's 9 pt presence dot 6 pt after them.
    private func nameString(in appearance: DesignAppearance) -> NSAttributedString {
        var marks: [ProfileIdentityName.Mark] = []
        if content.isVerified, let seal = FabricSymbol.image(SymbolUse(.checkmarkSealFill, ProfilePopoverType.sealSide)) {
            let bounds = CGRect(x: 0, y: ProfilePopoverType.sealBaseline, width: ProfilePopoverType.sealSide, height: ProfilePopoverType.sealSide)
            marks.append(.init(image: seal, bounds: bounds, separated: true))
        }
        if let presence = content.presence {
            let image = DetailsMemberCell.presenceImage(presence, in: appearance, side: ProfilePopoverType.presenceSide, leading: ProfilePopoverType.presenceGap)
            let bounds = CGRect(x: 0, y: ProfilePopoverType.presenceBaseline, width: ProfilePopoverType.presenceSide + ProfilePopoverType.presenceGap,
                                height: ProfilePopoverType.presenceSide)
            marks.append(.init(image: image, bounds: bounds))
        }
        return ProfileIdentityName.text(
            content.name, suffix: content.isYou ? L10n.detailsYou() : nil, font: Self.nameFont,
            ink: FabricColor.resolved(.bodyText, in: appearance).color, marks: marks)
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
