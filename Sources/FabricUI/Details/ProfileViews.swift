package import AppKit
package import FabricPlatform
internal import FabricCore
internal import FabricStrings

/// A profile's scrolling body (DESIGN.md 3.13.3), shared by the profile panel and the person page pushed inside the
/// details sheet, as Slack's profile pane: the square photo, the identity block (the name in 22 pt Black with the seal,
/// then the user ID, the presence line, the status message and the Local Time line in 15 pt on 22 pt lines 8 pt apart),
/// the row of outlined 30 pt buttons (radius 8, 15 pt Bold words), each half the row less the square overflow, then the
/// sections, each under a hairline across the pane.
package final class ProfileBodyView: NSView {
    /// What it shows.
    package private(set) var content: ProfileContent
    /// The body's side insets.
    private let inset: CGFloat
    /// The photo.
    private let photo = NSView()
    /// The name and the seal.
    package let name = detailsLabel("", font: DetailsType.profileName, lines: 2)
    /// The user ID.
    package let userID = detailsLabel("", font: DetailsType.identity)
    /// The presence mark.
    private let presenceMark = CAShapeLayer()
    /// The presence words.
    package let presence = detailsLabel("", font: DetailsType.identity)
    /// The status message.
    package let status = detailsLabel("", font: DetailsType.identity, lines: 2)
    /// The clock of the Local Time line.
    private let clock = NSImageView()
    /// The Local Time line.
    package let localTime = detailsLabel("", font: DetailsType.identity)
    /// The buttons, in the content's order; the call split button's entry is its call segment.
    package private(set) var buttons: [DetailsPillButton] = []
    /// The call split button, where the content has one.
    package private(set) var callSplit: DetailsCallSplitButton?
    /// The cards.
    package private(set) var cardViews: [DetailsCardView] = []
    /// What the controls ask.
    private let command: @MainActor (DetailsCommand) -> Void
    /// The overflow button's menu (Copy User ID, Block or Unblock, Report…), made when the button is clicked.
    package var overflowMenu: (@MainActor () -> NSMenu?)?
    /// The call split button's menu (the header's: Video Call, Voice Call, Share My Screen…), made when its chevron is
    /// clicked.
    package var callMenu: (@MainActor () -> NSMenu?)?

    /// A body of `content` with `inset` side insets, its controls sending `command`.
    package init(content: ProfileContent, inset: CGFloat, command: @escaping @MainActor (DetailsCommand) -> Void) {
        self.content = content
        self.inset = inset
        self.command = command
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
        wantsLayer = true
        photo.wantsLayer = true
        photo.layer?.cornerRadius = DetailsMetrics.photoRadius
        photo.layer?.cornerCurve = .continuous
        photo.layer?.masksToBounds = true
        photo.layer?.contentsGravity = .resizeAspectFill
        userID.isSelectable = true
        userID.lineBreakMode = .byTruncatingMiddle
        clock.image = DetailsGlyphs.clock()
        for view in [photo, name, userID, presence, status, clock, localTime] {
            addSubview(view)
        }
        layer?.addSublayer(presenceMark)
        show(content)
    }

    /// Bodies are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Shows `content`.
    package func show(_ content: ProfileContent) {
        self.content = content
        userID.stringValue = content.userID
        presence.stringValue = content.presence.map(Self.longText) ?? ""
        DetailsType.setLined(status, content.status ?? "")
        status.toolTip = content.status
        localTime.stringValue = content.localTime?.line(locale: .autoupdatingCurrent) ?? ""
        localTime.setVoiceOverLabel(content.localTime?.spoken(locale: .autoupdatingCurrent))
        buttons.forEach { $0.removeFromSuperview() }
        callSplit?.removeFromSuperview()
        callSplit = nil
        buttons = content.buttons.map { button in
            let pill: DetailsPillButton
            switch button {
            case .message:
                // Slack's profile leads with its round speech bubble, its tail at the bottom trailing corner.
                pill = DetailsPillButton(symbol: .message, title: L10n.detailsMessage(), size: .profile)
                pill.drawnGlyph = DetailsGlyphs.roundBubble()
                // Its label is its title, "Message", so Voice Control's "Click Message" finds it (DESIGN.md 3.32.3);
                // whom it messages is its help.
                pill.setVoiceOverLabel(L10n.detailsMessage())
                pill.setVoiceOverHelp(L10n.detailsMessagePerson(name: UserText(content.name)))
                pill.action = #selector(messageClicked(_:))
            case .call(let item):
                let split = DetailsCallSplitButton(item: item)
                split.onMenu = { [weak self] chevron in
                    self?.callMenu?()?.popUp(positioning: nil, at: CGPoint(x: 0, y: chevron.bounds.maxY + 4), in: chevron)
                }
                callSplit = split
                addSubview(split)
                split.call.target = self
                split.call.action = #selector(callClicked(_:))
                return split.call
            case .overflow:
                // Slack's profile overflow is the vertical ⋮.
                pill = DetailsPillButton(symbol: .ellipsis, title: nil, size: .profile)
                pill.drawnGlyph = DetailsGlyphs.verticalEllipsis()
                pill.setVoiceOverLabel(L10n.detailsMoreActions())
                pill.toolTip = L10n.detailsMoreActions()
                pill.action = #selector(overflowClicked(_:))
            }
            pill.target = self
            addSubview(pill)
            return pill
        }
        cardViews.forEach { $0.removeFromSuperview() }
        cardViews = content.cards.map { DetailsCardView(card: $0, style: .section(inset: inset), command: command) }
        cardViews.forEach(addSubview)
        // The seal is a picture inside the name, which VoiceOver cannot read: the name says "Verified" in words, its
        // tooltip says who is verified (3.14.5), and the body is one group whose label holds the whole identity block,
        // so a reader of the window finds the person's standing beside their user ID.
        name.setVoiceOverLabel(([content.name] + (content.isVerified ? [L10n.detailsVerified()] : [])).joined(separator: ", "))
        name.toolTip = content.isVerified ? L10n.trustPersonVerified(name: UserText(content.name)) : nil
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(
            ([content.name] + (content.isVerified ? [L10n.detailsVerified()] : []) + [content.userID] + [presence.stringValue, content.status ?? ""])
                .filter { !$0.isEmpty }.joined(separator: ", "))
        needsLayout = true
    }

    /// The long form of a presence (3.13.12).
    private static func longText(_ presence: DetailsPresence) -> String {
        presence.shortText
    }

    /// The photo's side at `width`: Slack's, min(256 pt, the width less 86 pt).
    private func photoSide(width: CGFloat) -> CGFloat {
        max(min(DetailsMetrics.photoMaximum, width - DetailsMetrics.photoMargin), 0)
    }

    /// The body's height at `width`.
    package func height(forWidth width: CGFloat) -> CGFloat {
        layoutParts(width: width, apply: false)
    }

    /// Lays the parts out.
    override package func layout() {
        super.layout()
        _ = layoutParts(width: bounds.width, apply: true)
        applyColours()
    }

    /// Places every part at `width` when `apply`, and returns the height they take.
    private func layoutParts(width: CGFloat, apply: Bool) -> CGFloat {
        let textWidth = max(width - 2 * inset, 0)
        let side = photoSide(width: width)
        let line = DetailsMetrics.rowLine
        var y = DetailsMetrics.photoTop
        if apply {
            photo.frame = CGRect(x: ((width - side) / 2).rounded(), y: y, width: side, height: side)
        }
        y += side + 16
        name.attributedStringValue = nameString(in: DesignAppearance(effectiveAppearance))
        let nameHeight = name.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
        if apply {
            name.frame = CGRect(x: inset, y: y, width: textWidth, height: nameHeight)
        }
        y += nameHeight
        /// Places `label` on the next 22 pt line, `lead` points in for its glyph, and returns the line's top.
        func place(_ label: NSTextField, lead: CGFloat = 0) -> CGFloat {
            y += DetailsMetrics.identityGap
            label.sizeToFit()
            let height = label.frame.height
            if apply {
                label.frame = CGRect(x: inset + lead, y: (y + (line - height) / 2).rounded(), width: textWidth - lead, height: height)
            }
            let top = y
            y += line
            return top
        }
        _ = place(userID)
        presence.isHidden = presence.stringValue.isEmpty
        presenceMark.isHidden = presence.isHidden || content.presence?.mark == AvatarMark.none
        if !presence.isHidden {
            let markWidth: CGFloat = presenceMark.isHidden ? 0 : 20
            let top = place(presence, lead: markWidth)
            if apply {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                presenceMark.frame = CGRect(x: inset + 3, y: top + (line - 10) / 2, width: 10, height: 10)
                presenceMark.path = Shapes.ellipse(CGRect(x: 1, y: 1, width: 8, height: 8))
                CATransaction.commit()
            }
        }
        status.isHidden = status.stringValue.isEmpty
        if !status.isHidden {
            y += DetailsMetrics.identityGap
            let height = status.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
            if apply {
                status.frame = CGRect(x: inset, y: y + max((line - height) / 2, 0).rounded(), width: textWidth, height: height)
            }
            y += max(height, line)
        }
        localTime.isHidden = localTime.stringValue.isEmpty
        clock.isHidden = localTime.isHidden
        if !localTime.isHidden {
            // Slack's pane: its 18 pt clock at the inset, the words 27 pt in (`people/024`).
            let top = place(localTime, lead: 27)
            if apply {
                clock.frame = CGRect(x: inset, y: top + (line - 18) / 2, width: 18, height: 18)
            }
        }
        if !buttons.isEmpty {
            y += 16
            // Slack's buttons sit side by side, each taking one of two equal shares of the row less the overflow (about
            // 45 percent of the pane, `people/033`, the gallery's profile), a lone one too; the overflow is a square
            // after them.
            let stretching = content.buttons.count { $0 != .overflow }
            let shares = max(stretching, DetailsMetrics.profileButtonShares)
            let fixed = DetailsMetrics.overflowSide + DetailsMetrics.pillGap
            let shared = ((textWidth - fixed - CGFloat(shares - 1) * DetailsMetrics.pillGap) / CGFloat(shares)).rounded(.down)
            var x = inset
            for (index, button) in buttons.enumerated() {
                let buttonWidth = content.buttons[index] == .overflow ? DetailsMetrics.overflowSide : shared
                if apply {
                    let frame = CGRect(x: x, y: y, width: buttonWidth, height: DetailsMetrics.profileButtonHeight)
                    if case .call = content.buttons[index], let split = callSplit {
                        split.frame = frame
                    } else {
                        button.frame = frame
                    }
                }
                x += buttonWidth + DetailsMetrics.pillGap
            }
            y += DetailsMetrics.profileButtonHeight
        }
        y += cardViews.isEmpty ? 0 : 16
        for card in cardViews {
            let height = card.height(forWidth: width)
            if apply {
                card.frame = CGRect(x: 0, y: y, width: width, height: height)
            }
            y += height
        }
        return y + DetailsMetrics.bodyFoot
    }

    /// The name with the seal after a verified person's.
    private func nameString(in appearance: DesignAppearance) -> NSAttributedString {
        let string = NSMutableAttributedString(
            string: content.name, attributes: [.font: DetailsType.profileName, .foregroundColor: FabricColor.resolved(.nameText, in: appearance).color])
        if content.isVerified, let seal = FabricSymbol.image(SymbolUse(.checkmarkSealFill, 15)) {
            let attachment = NSTextAttachment()
            attachment.image = seal
            attachment.bounds = CGRect(x: 0, y: -1, width: 17, height: 17)
            string.append(NSAttributedString(string: " "))
            string.append(NSAttributedString(attachment: attachment))
            string.addAttribute(.foregroundColor, value: FabricColor.resolved(.accent, in: appearance).color, range: NSRange(location: string.length - 1, length: 1))
        }
        return string
    }

    /// Every colour in the body's appearance, and the photo at its side.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance)
        func ink(_ role: ColourRole) -> NSColor {
            FabricColor.resolved(role, in: appearance).color
        }
        userID.textColor = ink(.metaText)
        presence.textColor = ink(.bodyText)
        status.textColor = ink(.bodyText)
        localTime.textColor = ink(.bodyText)
        clock.contentTintColor = ink(.bodyText)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch content.presence {
        case .online:
            presenceMark.fillColor = ink(.presenceOnline).cgColor
            presenceMark.strokeColor = nil
        case .away:
            presenceMark.fillColor = nil
            presenceMark.strokeColor = ink(.metaText).cgColor
            presenceMark.lineWidth = 1.6
        case .lastActive, .offline, nil:
            presenceMark.fillColor = nil
            presenceMark.strokeColor = nil
        }
        let side = photo.bounds.width
        if side > 0 {
            photo.layer?.contents = Self.photoImage(of: content.photo, side: side)
        }
        CATransaction.commit()
    }

    /// The photo at `side`: the person's picture, or Slack's default avatar at that size (C28).
    private static func photoImage(of content: AvatarContent, side: CGFloat) -> Any? {
        switch content {
        case .photo(let image):
            return image
        case .defaultAvatar(let userID):
            return DefaultAvatarRenderer.image(DefaultAvatarPalette.pair(for: userID), side: side)
        case .roomMonogram(let roomID, let name):
            return MonogramRenderer.image(MonogramInitials.room(name: name, roomID: roomID, locale: .current), hue: MonogramPalette.hue(for: roomID), side: side)
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Message.
    @objc private func messageClicked(_ sender: Any?) {
        command(.message)
    }

    /// The call split button's call segment: what the header's call segment does in this state.
    @objc private func callClicked(_ sender: Any?) {
        command(.call)
    }

    /// The overflow button: its menu under it, leading edges aligned.
    @objc private func overflowClicked(_ sender: NSButton) {
        overflowMenu?()?.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }
}

/// The profile panel's header (DESIGN.md 3.13.3), Slack's profile pane's title row: "Profile" in 18 pt Black (or a
/// page's title) and the close button in its 28 pt glass circle, 44 pt tall with no edge under it. It fills the right
/// card's header slot, which takes its height.
package final class ProfilePanelHeaderView: NSView {
    /// The title.
    package let titleLabel = detailsLabel(L10n.detailsProfile(), font: DetailsType.panelTitle)
    /// The back button, while a page is pushed: a stop of the window's key-view loop and of F6 while Keyboard Navigation
    /// is on, as the thread card's header buttons are (3.32.5); C67's plain button, `rowHover` while hovered and a step
    /// darker while pressed.
    package let back = DetailsHeaderIconButton(radius: 6)
    /// The close button inside its glass circle, a key-view stop like `back`, its round plate shown the same way.
    package let close = DetailsHeaderIconButton(radius: DetailsMetrics.closeSide / 2)
    /// The 28 pt glass circle the close button sits in (2.9).
    private let closeGlass = NSGlassEffectView()
    /// The context row's symbol.
    private let contextGlyph = NSImageView()
    /// The context row's words.
    package let contextLabel = detailsLabel("", font: DetailsType.meta)
    /// The hard edge.
    private let edge = CALayer()
    /// What close does.
    var onClose: (@MainActor () -> Void)?
    /// What back does.
    var onBack: (@MainActor () -> Void)?

    /// An empty header.
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: DetailsMetrics.panelHeader))
        wantsLayer = true
        titleLabel.setVoiceOverHeading()
        close.isBordered = false
        close.image = FabricSymbol.image(SymbolUse(.xmark, 12.5, .semibold))
        close.imagePosition = .imageOnly
        close.title = ""
        close.toolTip = L10n.detailsClose()
        close.setVoiceOverLabel(L10n.detailsClose())
        close.target = self
        close.action = #selector(closeClicked(_:))
        closeGlass.cornerRadius = DetailsMetrics.closeSide / 2
        let closeContent = NSView()
        closeContent.addSubview(close)
        closeGlass.contentView = closeContent
        back.isBordered = false
        back.image = FabricSymbol.image(SymbolUse(.chevronLeft, 13, .semibold))
        back.imagePosition = .imageOnly
        back.title = ""
        back.toolTip = L10n.detailsBack()
        back.setVoiceOverLabel(L10n.detailsBack())
        back.target = self
        back.action = #selector(backClicked(_:))
        back.isHidden = true
        for view in [back, titleLabel, closeGlass, contextGlyph, contextLabel] {
            addSubview(view)
        }
        layer?.addSublayer(edge)
    }

    /// Headers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Shows the context of `content`.
    func show(_ context: ProfileContext?) {
        switch context {
        case .person(let name):
            contextGlyph.image = FabricSymbol.image(SymbolUse(.bubbleLeft, 12))
            contextLabel.stringValue = name
        case .room(let name, let isPublic):
            contextGlyph.image = FabricSymbol.image(SymbolUse(isPublic ? .number : .lock, 12))
            contextLabel.stringValue = name
        case nil:
            contextGlyph.image = nil
            contextLabel.stringValue = ""
        }
        needsLayout = true
    }

    /// Titles the header for a page titled `title` with its back button, or for the profile with none.
    func showPage(_ title: String?) {
        titleLabel.stringValue = title ?? L10n.detailsProfile()
        back.isHidden = title == nil
        needsLayout = true
    }

    /// Lays the title row out and colours it, as Slack's profile pane: "Profile" at the pane's inset, the close at the
    /// trailing end, no context row and no edge under it.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let titleCentre = DetailsMetrics.panelTitleRow / 2
        let titleLeading: CGFloat = back.isHidden ? DetailsMetrics.panelInset : 8 + DetailsMetrics.closeSide + 4
        back.frame = CGRect(x: 12, y: titleCentre - DetailsMetrics.closeSide / 2, width: DetailsMetrics.closeSide, height: DetailsMetrics.closeSide)
        titleLabel.sizeToFit()
        titleLabel.frame = CGRect(
            x: titleLeading, y: titleCentre - titleLabel.frame.height / 2, width: width - titleLeading - 56, height: titleLabel.frame.height)
        closeGlass.frame = CGRect(
            x: width - 12 - DetailsMetrics.closeSide, y: titleCentre - DetailsMetrics.closeSide / 2, width: DetailsMetrics.closeSide, height: DetailsMetrics.closeSide)
        close.frame = CGRect(x: 0, y: 0, width: DetailsMetrics.closeSide, height: DetailsMetrics.closeSide)
        // Slack's pane names no conversation under its title: the panel's conversation is the one beside it.
        contextGlyph.isHidden = true
        contextLabel.isHidden = true
        let appearance = DesignAppearance(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.isHidden = true
        CATransaction.commit()
        titleLabel.textColor = FabricColor.resolved(.nameText, in: appearance).color
        contextGlyph.contentTintColor = FabricColor.resolved(.metaText, in: appearance).color
        contextLabel.textColor = FabricColor.resolved(.metaText, in: appearance).color
        close.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
        back.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Close.
    @objc private func closeClicked(_ sender: Any?) {
        onClose?()
    }

    /// Back.
    @objc private func backClicked(_ sender: Any?) {
        onBack?()
    }
}

/// The profile panel's header as a controller, for the right card's header slot.
package final class ProfilePanelHeaderController: NSViewController {
    /// The header.
    private let header: ProfilePanelHeaderView

    /// A slot controller of `header`, asking the slot for Slack's pane title row rather than the conversation header's
    /// height.
    init(header: ProfilePanelHeaderView) {
        self.header = header
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 0, height: DetailsMetrics.panelHeader)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The header is the view.
    override package func loadView() {
        view = header
    }
}

/// The profile panel (DESIGN.md 3.13.3, C30): the card in the right slot that the thread card uses, 400 pt wide, with
/// its 78 pt header (`ProfilePanelHeaderView`) over the scrolling profile body. In the window the header fills the right
/// card's header slot (`headerController`) and the panel is the body; alone (`embedsHeader`) the panel draws both.
///
/// ```swift
/// let panel = ProfilePanelController(content: profile, embedsHeader: false) { command in window.handleDetails(command) }
/// sideCard.slots.fill(.header, with: panel.headerController)
/// inspector.show(.profile(user), controller: panel)
/// ```
package final class ProfilePanelController: NSViewController {
    /// What the panel shows.
    package private(set) var content: ProfileContent
    /// The header.
    package let header = ProfilePanelHeaderView()
    /// The header as a controller for the right card's header slot.
    package private(set) lazy var headerController = ProfilePanelHeaderController(header: header)
    /// Whether the panel draws its header itself rather than in the right card's header slot.
    package let embedsHeader: Bool
    /// The scroll view of the body, which keeps the body as wide as its clip view through every change of width, the
    /// scroller style's included.
    package let scrollView: NSScrollView
    /// The body.
    package let body: ProfileBodyView
    /// The pages pushed over the profile (Encryption, Shared Conversations), innermost last.
    package private(set) var pages: [DetailsPage] = []
    /// What the panel's controls ask.
    private let command: @MainActor (DetailsCommand) -> Void

    /// A panel of `content`, drawing its header when `embedsHeader`, whose controls send `command`.
    package init(content: ProfileContent, embedsHeader: Bool = true, command: @escaping @MainActor (DetailsCommand) -> Void) {
        self.content = content
        self.embedsHeader = embedsHeader
        self.command = command
        body = ProfileBodyView(content: content, inset: DetailsMetrics.panelInset, command: command)
        scrollView = DetailsPageScrollView(body: body)
        super.init(nibName: nil, bundle: nil)
        header.onClose = { command(.close) }
        header.show(content.context)
        header.onBack = { [weak self] in self?.pop() }
    }

    /// Pushes `page` over the profile: the header shows its title and the back button.
    package func push(_ page: DetailsPage) {
        (pages.last?.body ?? scrollView).isHidden = true
        pages.append(page)
        view.addSubview(page.body)
        header.showPage(page.title)
        view.needsLayout = true
    }

    /// Returns to what pushed the innermost page.
    package func pop() {
        guard let page = pages.popLast() else {
            return
        }
        page.body.removeFromSuperview()
        (pages.last?.body ?? scrollView).isHidden = false
        header.showPage(pages.last?.title)
        view.needsLayout = true
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The title, for tests: the header's.
    package var titleLabel: NSTextField {
        header.titleLabel
    }

    /// The header (when embedded) and the scrolling body.
    override package func loadView() {
        let container = ProfilePanelView(frame: CGRect(x: 0, y: 0, width: 400, height: 700))
        container.wantsLayer = true
        container.addSubview(scrollView)
        if embedsHeader {
            container.addSubview(header)
        }
        container.setAccessibilityElement(true)
        container.setAccessibilityRole(.group)
        container.setAccessibilityLabel(L10n.detailsProfile())
        container.onLayout = { [weak self] in self?.layoutParts() }
        view = container
    }

    /// Shows `content`.
    package func show(_ content: ProfileContent) {
        self.content = content
        body.show(content)
        header.show(content.context)
        viewIfLoaded?.needsLayout = true
    }

    /// Lays the header and the body out.
    private func layoutParts() {
        let bounds = view.bounds
        let top = embedsHeader ? DetailsMetrics.panelHeader : 0
        if embedsHeader {
            header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: DetailsMetrics.panelHeader)
        }
        scrollView.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        scrollView.tile()
        for page in pages {
            page.body.frame = scrollView.frame
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: DesignAppearance(view.effectiveAppearance)).color.cgColor
        CATransaction.commit()
    }

    /// Escape closes the panel.
    override package func cancelOperation(_ sender: Any?) {
        command(.close)
    }
}

/// The profile panel's container: top-left coordinates, laid out by its controller, colours following the appearance.
final class ProfilePanelView: NSView {
    /// Lays the panel out.
    var onLayout: (@MainActor () -> Void)?

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The controller lays the parts out.
    override func layout() {
        super.layout()
        onLayout?()
    }

    /// Colours follow the appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// An icon button of the profile panel's header (3.13.3): a key-view stop with the pointing hand (`KeyStopButton`), no
/// fill at rest, `rowHover` while the pointer is over it where a click reaches it and that fill a step darker while it is
/// pressed (C67's plain look, the lead's rule for quiet buttons of 2026-11-13), in a rounded rect of `radius`. Only the
/// layer's fill changes on a hover or a press.
package final class DetailsHeaderIconButton: KeyStopButton, PointerHoverable {
    /// The hover: only where the pointer is over the button and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The plate's corner radius.
    private let radius: CGFloat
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

    /// A button whose plate has corners of `radius`.
    init(radius: CGFloat) {
        self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        pointerHover.install(on: self)
    }

    /// Built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The state the button draws: pressed over hovered over rest; a disabled button stays at rest.
    package var lookState: ContentButtonState {
        guard isEnabled else {
            return .rest
        }
        return isPressed ? .pressed : isHovered ? .hovered : .rest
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

    /// The fill follows the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyFill()
    }

    /// The focus ring follows the plate.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    /// The ring's bounds.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// Sets the layer's fill for the state.
    private func applyFill() {
        HoverWork.lookChanges += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = ContentButtonLook.fill(of: .plain, in: lookState, appearance: DesignAppearance(effectiveAppearance))?.cgColor
        CATransaction.commit()
    }
}

/// What the in-app driver reads of the profile's photo as drawn (`SuitePictures`): whose picture it is and what it
/// draws, read from the photo's own layer.
extension ProfileBodyView: SuiteDrawnPicture {
    /// The profile's photo as the driver names it.
    package var suitePicture: SuitePictureState? {
        switch content.photo {
        case .photo: SuitePictureState(owner: "", kind: "photo", view: photo)
        case .defaultAvatar(let userID): SuitePictureState(owner: userID, kind: "generated", view: photo)
        case .roomMonogram(let roomID, _): SuitePictureState(owner: roomID, kind: "monogram", view: photo)
        }
    }
}
