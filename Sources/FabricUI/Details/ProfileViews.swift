package import AppKit
internal import FabricCore
internal import FabricStrings

/// A profile's scrolling body (DESIGN.md 3.13.3), shared by the profile panel and the person page pushed inside the
/// details sheet: the square photo, the identity block (name in 22 pt Bold with the seal, the user ID, the presence
/// line, the status message, the Local Time line), the outlined buttons row, then the cards.
package final class ProfileBodyView: NSView {
    /// What it shows.
    package private(set) var content: ProfileContent
    /// The body's side insets.
    private let inset: CGFloat
    /// The photo.
    private let photo = NSView()
    /// The name and the seal.
    package let name = detailsLabel("", font: DetailsType.title, lines: 2)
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
        clock.image = FabricSymbol.image(SymbolUse(.clock, 12))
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
        status.stringValue = content.status ?? ""
        status.toolTip = content.status
        localTime.stringValue = content.localTime.map { L10n.detailsLocalTime(time: $0) } ?? ""
        buttons.forEach { $0.removeFromSuperview() }
        callSplit?.removeFromSuperview()
        callSplit = nil
        buttons = content.buttons.map { button in
            let pill: DetailsPillButton
            switch button {
            case .message:
                pill = DetailsPillButton(symbol: .bubbleLeft, title: L10n.detailsMessage())
                pill.setAccessibilityLabel(L10n.detailsMessagePerson(name: UserText(content.name)))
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
                pill = DetailsPillButton(symbol: .ellipsis, title: nil)
                pill.setAccessibilityLabel(L10n.detailsMoreActions())
                pill.toolTip = L10n.detailsMoreActions()
                pill.action = #selector(overflowClicked(_:))
            }
            pill.target = self
            addSubview(pill)
            return pill
        }
        cardViews.forEach { $0.removeFromSuperview() }
        cardViews = content.cards.map { DetailsCardView(card: $0, command: command) }
        cardViews.forEach(addSubview)
        setAccessibilityLabel(
            ([content.name] + (content.isVerified ? [L10n.detailsVerified()] : []) + [content.userID] + [presence.stringValue, content.status ?? ""])
                .filter { !$0.isEmpty }.joined(separator: ", "))
        needsLayout = true
    }

    /// The long form of a presence (3.13.12).
    private static func longText(_ presence: DetailsPresence) -> String {
        presence.shortText
    }

    /// The photo's side at `width`: min(240 pt, the width less the insets).
    private func photoSide(width: CGFloat) -> CGFloat {
        min(DetailsMetrics.photoMaximum, width - 2 * inset)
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
        var y: CGFloat = 16
        if apply {
            photo.frame = CGRect(x: ((width - side) / 2).rounded(), y: y, width: side, height: side)
        }
        y += side + 16
        name.attributedStringValue = nameString(in: DesignAppearance(effectiveAppearance))
        let nameHeight = name.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
        if apply {
            name.frame = CGRect(x: inset, y: y, width: textWidth, height: nameHeight)
        }
        y += nameHeight + 4
        userID.sizeToFit()
        if apply {
            userID.frame = CGRect(x: inset, y: y, width: textWidth, height: userID.frame.height)
        }
        y += userID.frame.height
        presence.isHidden = presence.stringValue.isEmpty
        presenceMark.isHidden = presence.isHidden || content.presence?.mark == AvatarMark.none
        if !presence.isHidden {
            y += 4
            presence.sizeToFit()
            let markWidth: CGFloat = presenceMark.isHidden ? 0 : 14
            if apply {
                presence.frame = CGRect(x: inset + markWidth, y: y, width: textWidth - markWidth, height: presence.frame.height)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                presenceMark.frame = CGRect(x: inset, y: y + (presence.frame.height - 8) / 2, width: 8, height: 8)
                presenceMark.path = Shapes.ellipse(CGRect(x: 0.8, y: 0.8, width: 6.4, height: 6.4))
                CATransaction.commit()
            }
            y += presence.frame.height
        }
        status.isHidden = status.stringValue.isEmpty
        if !status.isHidden {
            y += 4
            let height = status.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
            if apply {
                status.frame = CGRect(x: inset, y: y, width: textWidth, height: height)
            }
            y += height
        }
        localTime.isHidden = localTime.stringValue.isEmpty
        clock.isHidden = localTime.isHidden
        if !localTime.isHidden {
            y += 4
            localTime.sizeToFit()
            if apply {
                clock.frame = CGRect(x: inset, y: y + (localTime.frame.height - 14) / 2, width: 14, height: 14)
                localTime.frame = CGRect(x: inset + 18, y: y, width: textWidth - 18, height: localTime.frame.height)
            }
            y += localTime.frame.height
        }
        if !buttons.isEmpty {
            y += 16
            let width = { (index: Int) -> CGFloat in
                if case .call = self.content.buttons[index], let split = self.callSplit {
                    return split.fittingWidth
                }
                return self.buttons[index].fittingWidth
            }
            let stretching = content.buttons.count { $0 == .message }
            let fixed = content.buttons.indices.filter { content.buttons[$0] != .message }.reduce(CGFloat(0)) { $0 + width($1) }
            let gaps = CGFloat(buttons.count - 1) * DetailsMetrics.pillGap
            var x = inset
            for (index, button) in buttons.enumerated() {
                let buttonWidth = content.buttons[index] == .message && stretching > 0 ? (textWidth - fixed - gaps) / CGFloat(stretching) : width(index)
                if apply {
                    let frame = CGRect(x: x, y: y, width: buttonWidth, height: DetailsMetrics.pillHeight)
                    if case .call = content.buttons[index], let split = callSplit {
                        split.frame = frame
                    } else {
                        button.frame = frame
                    }
                }
                x += buttonWidth + DetailsMetrics.pillGap
            }
            y += DetailsMetrics.pillHeight
        }
        y += cardViews.isEmpty ? 0 : 20
        for (index, card) in cardViews.enumerated() {
            let height = card.height(forWidth: textWidth)
            if apply {
                card.frame = CGRect(x: inset, y: y, width: textWidth, height: height)
            }
            y += height + (index < cardViews.count - 1 ? DetailsMetrics.cardGap : 0)
        }
        return y + DetailsMetrics.bodyFoot
    }

    /// The name with the seal after a verified person's.
    private func nameString(in appearance: DesignAppearance) -> NSAttributedString {
        let string = NSMutableAttributedString(
            string: content.name, attributes: [.font: DetailsType.title, .foregroundColor: FabricColor.resolved(.nameText, in: appearance).color])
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
        localTime.textColor = ink(.metaText)
        clock.contentTintColor = ink(.metaText)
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

    /// The photo at `side`: the person's picture, or the colour monogram at that size (C28).
    private static func photoImage(of content: AvatarContent, side: CGFloat) -> Any? {
        switch content {
        case .photo(let image):
            return image
        case .personMonogram(let userID, let name):
            return MonogramRenderer.image(
                MonogramInitials.person(name: name, userID: userID, side: side, locale: .current), hue: MonogramPalette.hue(for: userID), side: side)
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

/// The profile panel's 78 pt header (DESIGN.md 3.13.3): the 44 pt title row with "Profile" in 17 pt Bold (or a
/// page's title) and the close button in its 28 pt glass circle, the 34 pt context row naming the conversation the
/// panel belongs to, and the hard edge at its foot, level with the conversation header's. It fills the right card's
/// header slot.
package final class ProfilePanelHeaderView: NSView {
    /// The title.
    package let titleLabel = detailsLabel(L10n.detailsProfile(), font: DetailsType.panelTitle)
    /// The back button, while a page is pushed.
    package let back = NSButton()
    /// The close button inside its glass circle.
    package let close = NSButton()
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
        close.isBordered = false
        close.image = FabricSymbol.image(SymbolUse(.xmark, 12.5, .semibold))
        close.imagePosition = .imageOnly
        close.title = ""
        close.toolTip = L10n.detailsClose()
        close.setAccessibilityLabel(L10n.detailsClose())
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
        back.setAccessibilityLabel(L10n.detailsBack())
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

    /// Lays the rows out and colours them.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let titleCentre = DetailsMetrics.panelTitleRow / 2
        let titleLeading: CGFloat = back.isHidden ? 16 : 12 + DetailsMetrics.closeSide + 4
        back.frame = CGRect(x: 12, y: titleCentre - DetailsMetrics.closeSide / 2, width: DetailsMetrics.closeSide, height: DetailsMetrics.closeSide)
        titleLabel.sizeToFit()
        titleLabel.frame = CGRect(
            x: titleLeading, y: titleCentre - titleLabel.frame.height / 2, width: width - titleLeading - 56, height: titleLabel.frame.height)
        closeGlass.frame = CGRect(
            x: width - 12 - DetailsMetrics.closeSide, y: titleCentre - DetailsMetrics.closeSide / 2, width: DetailsMetrics.closeSide, height: DetailsMetrics.closeSide)
        close.frame = CGRect(x: 0, y: 0, width: DetailsMetrics.closeSide, height: DetailsMetrics.closeSide)
        let contextCentre = DetailsMetrics.panelTitleRow + (DetailsMetrics.panelHeader - DetailsMetrics.panelTitleRow) / 2
        contextGlyph.frame = CGRect(x: 16, y: contextCentre - 7, width: 14, height: 14)
        contextLabel.sizeToFit()
        contextLabel.frame = CGRect(x: 36, y: contextCentre - contextLabel.frame.height / 2, width: width - 52, height: contextLabel.frame.height)
        let appearance = DesignAppearance(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edge.frame = CGRect(x: 0, y: DetailsMetrics.panelHeader - 1, width: width, height: 1)
        edge.backgroundColor = FabricColor.resolved(.hairline, in: appearance).color.cgColor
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

    /// A slot controller of `header`.
    init(header: ProfilePanelHeaderView) {
        self.header = header
        super.init(nibName: nil, bundle: nil)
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
