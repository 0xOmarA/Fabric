package import AppKit
package import FabricComponents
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
    private let photo = PersonPictureView(size: .profile(availableWidth: 0))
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
    package let localTime = detailsLabel("", font: DetailsType.meta)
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
        userID.isSelectable = true
        userID.lineBreakMode = .byTruncatingMiddle
        clock.image = DetailsGlyphs.clock(side: ProfileIdentityLines.clockSide)
        clock.hideFromVoiceOver()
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
        updatePicture(content.photo)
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

    /// Shows the new sharing count in the mounted native row.
    package func showSharedConversationsCount(_ count: String?) {
        content = content.with(sharedConversationsCount: count)
        cardViews.lazy.flatMap(\.rowViews).first { $0.rowCommand == .sharedConversations }?.showSharedConversationsCount(count)
    }

    /// The long form of a presence (3.13.12).
    private static func longText(_ presence: DetailsPresence) -> String {
        presence.shortText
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
        let pictureSize = PersonPictureSize.profile(availableWidth: width)
        let side = pictureSize.side
        var y = DetailsMetrics.photoTop
        if apply {
            photo.pictureSize = pictureSize
            photo.frame = CGRect(x: inset, y: y, width: side, height: side)
        }
        y += side + 16
        name.attributedStringValue = nameString(in: DesignAppearance(effectiveAppearance))
        let nameHeight = name.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
        if apply {
            name.frame = CGRect(x: inset, y: y, width: textWidth, height: nameHeight)
        }
        y += nameHeight
        /// Places the visible label after its predecessor and returns its optional mark's frame.
        func place(_ label: NSTextField, glyphSide: CGFloat = 0, wraps: Bool = false) -> CGRect {
            let textHeight = wraps
                ? label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude)).height
                : label.fittingSize.height
            let line = ProfileIdentityLines.line(after: y, inset: inset, width: textWidth, textHeight: textHeight, glyphSide: glyphSide)
            if apply {
                label.frame = line.text
            }
            y = line.bottom
            return line.glyph
        }
        _ = place(userID)
        presence.isHidden = presence.stringValue.isEmpty
        presenceMark.isHidden = presence.isHidden || content.presence?.mark == AvatarMark.none
        if !presence.isHidden {
            let pathInset = ProfileIdentityLines.presencePathInset
            let side = presenceMark.isHidden ? 0 : ProfileIdentityLines.presenceSide + 2 * pathInset
            let glyph = place(presence, glyphSide: side)
            if apply, !presenceMark.isHidden {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                presenceMark.frame = glyph
                let path = CGMutablePath()
                path.addEllipse(in: CGRect(origin: .zero, size: glyph.size).insetBy(dx: pathInset, dy: pathInset))
                presenceMark.path = path
                CATransaction.commit()
            }
        }
        status.isHidden = status.stringValue.isEmpty
        if !status.isHidden {
            _ = place(status, wraps: true)
        }
        localTime.isHidden = localTime.stringValue.isEmpty
        clock.isHidden = localTime.isHidden
        if !localTime.isHidden {
            let glyph = place(localTime, glyphSide: ProfileIdentityLines.clockSide)
            if apply {
                clock.frame = glyph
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

    /// Every colour in the body's appearance.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance)
        func ink(_ role: ColourRole) -> NSColor {
            FabricColor.resolved(role, in: appearance).color
        }
        if case .personNotKnown = content.photo {
            photo.unknownFill = ink(.skeleton)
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
            presenceMark.lineWidth = ProfileIdentityLines.awayStroke
        case .lastActive, .offline, nil:
            presenceMark.fillColor = nil
            presenceMark.strokeColor = nil
        }
        CATransaction.commit()
    }

    /// Routes the panel portrait through the shared picture tile.
    private func updatePicture(_ content: AvatarContent) {
        switch content {
        case .photo(let image):
            photo.show(.photo(try? UserId(self.content.userID), image))
        case .defaultAvatar(let user):
            photo.show(.generated(user))
        case .personNotKnown:
            photo.show(.unknown)
        case .roomMonogram:
            photo.showRoom(content.image(side: photo.pictureSize.side))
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

/// Binds the profile pane's navigation to its window and translated title.
package final class ProfilePanelHeaderView: ProfilePaneHeading {
    /// The native title exposed to the pane's controller.
    package let titleLabel: NSTextField
    /// Back is available while a page is pushed.
    package let back: DetailsHeaderIconButton
    /// Close dismisses the panel.
    package let close: DetailsHeaderIconButton
    /// The conversation link, when a composer is available.
    package let conversationLink: ContentLinkButton
    /// The room name when the conversation has no composer.
    private let conversationLabel: NSTextField
    /// The conversation kind.
    private let conversationKind: NSImageView
    /// What Close does.
    var onClose: (@MainActor () -> Void)?
    /// What Back does.
    var onBack: (@MainActor () -> Void)?
    /// Where the conversation link sends focus.
    var onConversation: (@MainActor () -> Void)?

    /// Installs the native actions in the measured pane heading.
    init() {
        let title = detailsLabel(L10n.detailsProfile(), font: DetailsType.panelTitle)
        let back = DetailsHeaderIconButton(radius: DetailsHeaderTokens.profileBackRadius)
        let close = DetailsHeaderIconButton(radius: DetailsMetrics.closeSide / 2)
        let link = ContentLinkButton(title: "", font: DetailsType.panelContext, ink: .fixed(.metaText))
        let label = detailsLabel("", font: DetailsType.panelContext)
        let kind = NSImageView()
        titleLabel = title
        self.back = back
        self.close = close
        conversationLink = link
        conversationLabel = label
        conversationKind = kind
        super.init(heading: title, back: back, close: close, contextLink: link, contextLabel: label, contextKind: kind)
        title.setVoiceOverHeading()
        link.cell?.lineBreakMode = .byTruncatingTail
        label.lineBreakMode = .byTruncatingTail
        kind.hideFromVoiceOver()
        link.target = self
        link.action = #selector(conversationClicked(_:))
        close.isBordered = false
        close.image = FabricSymbol.image(SymbolUse(.xmark, DetailsHeaderTokens.profileCloseGlyph, .semibold))
        close.imagePosition = .imageOnly
        close.title = ""
        close.toolTip = L10n.detailsClose()
        close.setVoiceOverLabel(L10n.detailsClose())
        close.target = self
        close.action = #selector(closeClicked(_:))
        back.isBordered = false
        back.image = FabricSymbol.image(SymbolUse(.chevronLeft, DetailsHeaderTokens.backGlyph, .semibold))
        back.imagePosition = .imageOnly
        back.title = ""
        back.toolTip = L10n.detailsBack()
        back.setVoiceOverLabel(L10n.detailsBack())
        back.target = self
        back.action = #selector(backClicked(_:))
        showPage(nil)
    }

    /// Headers are built in code only.
    required init?(coder: NSCoder) { nil }

    /// Titles a pushed page and makes its Back action reachable.
    func showPage(_ title: String?) {
        showTitle(title ?? L10n.detailsProfile(), canGoBack: title != nil)
    }

    /// Names the conversation independently of the person whose profile is open.
    func showConversation(_ context: ProfileContext?) {
        let name: String
        let symbol: SymbolName
        switch context {
        case .person(let person):
            name = person
            symbol = .bubbleLeft
        case .room(let room, let isPublic):
            name = room
            symbol = isPublic ? .number : .lock
        case nil:
            showContext(nil, kind: nil, canLink: false)
            return
        }
        conversationLink.toolTip = name
        let image = FabricSymbol.image(SymbolUse(symbol, ProfilePaneHeadingMetrics.contextGlyph))
        showContext(name, kind: image, canLink: onConversation != nil)
    }

    /// The title, context and rule use the current pane appearance.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        titleLabel.textColor = FabricColor.resolved(.nameText, in: appearance).color
        close.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
        back.contentTintColor = close.contentTintColor
        conversationLabel.textColor = FabricColor.resolved(.metaText, in: appearance).color
        conversationKind.contentTintColor = conversationLabel.textColor
        contextRule.layer?.backgroundColor = FabricColor.resolved(.hairline, in: appearance).color.cgColor
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Close was pressed.
    @objc private func closeClicked(_ sender: Any?) {
        onClose?()
    }

    /// Back was pressed.
    @objc private func backClicked(_ sender: Any?) {
        onBack?()
    }

    /// Focuses the conversation's composer without closing the profile.
    @objc private func conversationClicked(_ sender: Any?) {
        onConversation?()
    }
}

/// The profile panel (DESIGN.md 3.13.3, C30): the card in the right slot that the thread card uses, 400 pt wide, with
/// its title and optional conversation context over the scrolling profile body. In the window the header fills the right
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
    package private(set) lazy var headerController: NSViewController = {
        /// Attaches the existing profile header to the right card's header slot.
        let controller = NSViewController()
        controller.view = header
        controller.preferredContentSize.height = header.height
        return controller
    }()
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

    /// The source conversation of a person page with no conversation rows of its own.
    private let origin: ProfileContext?

    /// A panel of `content`, drawing its header when `embedsHeader`, whose controls send `command`.
    package init(
        content: ProfileContent, embedsHeader: Bool = true, origin: ProfileContext? = nil,
        focusConversation: (@MainActor () -> Void)? = nil, command: @escaping @MainActor (DetailsCommand) -> Void
    ) {
        self.origin = origin
        self.content = content
        self.embedsHeader = embedsHeader
        self.command = command
        body = ProfileBodyView(content: content, inset: DetailsMetrics.panelInset, command: command)
        scrollView = DetailsPageScrollView(body: body)
        super.init(nibName: nil, bundle: nil)
        header.onClose = { command(.close) }
        header.onConversation = focusConversation
        header.showConversation(content.context ?? origin)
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
        header.showConversation(content.context ?? origin)
        if !embedsHeader, headerController.preferredContentSize.height != header.height {
            headerController.preferredContentSize.height = header.height
        }
        viewIfLoaded?.needsLayout = true
    }

    /// Follows the disclosure's count without refreshing the rest of the pane.
    package func showSharedConversationsCount(_ count: String?) {
        body.showSharedConversationsCount(count)
        content = body.content
    }

    /// Lays the header and the body out.
    private func layoutParts() {
        let bounds = view.bounds
        let top = embedsHeader ? header.height : 0
        if embedsHeader {
            header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top)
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
        case .defaultAvatar(let userID): SuitePictureState(owner: userID.rawValue, kind: "generated", view: photo)
        case .roomMonogram(let roomID, _): SuitePictureState(owner: roomID, kind: "monogram", view: photo)
        case .personNotKnown: SuitePictureState(owner: "", kind: "not-known", view: photo)
        }
    }
}
