package import AppKit
internal import FabricComponents
package import FabricPlatform
internal import FabricCore
internal import FabricStrings

/// A profile's scrolling body (DESIGN.md 3.13.3), shared by the profile panel and the person page pushed inside the
/// details sheet, as Slack's profile pane: the square photo, the identity block (the name in 22 pt Black with the seal,
/// then the user ID, the presence line, the status message and the Local Time line in 15 pt on 22 pt lines 4 pt apart),
/// the row of outlined 30 pt buttons (radius 8, 15 pt Bold words), each half the row less the square overflow, then the
/// sections, each under a hairline across the pane.
package final class ProfileBodyView: ProfileDocument {
    /// What it shows.
    package private(set) var content: ProfileContent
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
        self.command = command
        super.init(
            inset: inset, photo: PersonPictureView(size: .profile(availableWidth: 0)),
            name: detailsLabel("", font: DetailsType.profileName, lines: 2),
            userID: detailsLabel("", font: DetailsType.identity), presence: detailsLabel("", font: DetailsType.identity),
            status: detailsLabel("", font: DetailsType.identity, lines: 2), clock: NSImageView(),
            localTime: detailsLabel("", font: DetailsType.identity),
            serverStatus: detailsLabel(L10n.detailsProfileServerUnavailable(), font: DetailsType.meta, lines: 2))
        userID.isSelectable = true
        userID.lineBreakMode = .byTruncatingMiddle
        clock.image = DetailsGlyphs.clock(side: ProfileIdentityLines.clockSide)
        show(content)
    }

    /// Bodies are assembled in code.
    package required init?(coder: NSCoder) { nil }

    /// Shows `content`.
    package func show(_ content: ProfileContent) {
        self.content = content
        serverStatus.isHidden = !content.serverUnavailable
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
        actionSlots = zip(content.buttons, buttons).map { role, button in
            if case .call = role, let callSplit {
                return .init(callSplit, overflow: false)
            }
            return .init(button, overflow: role == .overflow)
        }
        cardViews.forEach { $0.removeFromSuperview() }
        cardViews = content.cards.map { DetailsCardView(card: $0, style: .section(inset: inset), command: command) }
        cardViews.forEach(addSubview)
        sections = cardViews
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

    /// The body's height at `width`.
    package func height(forWidth width: CGFloat) -> CGFloat {
        prepareIdentity()
        return layoutProfile(width: width, apply: false)
    }

    /// Lays the parts out.
    override package func layout() {
        super.layout()
        prepareIdentity()
        _ = layoutProfile(width: bounds.width, apply: true)
    }

    /// Resolves the identity before measuring it through either host.
    private func prepareIdentity() {
        name.attributedStringValue = nameString(in: DesignAppearance(effectiveAppearance))
        applyColours()
    }

    /// The name with the seal after a verified person's.
    private func nameString(in appearance: DesignAppearance) -> NSAttributedString {
        let string = NSMutableAttributedString(
            string: content.name, attributes: [.font: DetailsType.profileName, .foregroundColor: FabricColor.resolved(.nameText, in: appearance).color])
        if content.isVerified, let seal = FabricSymbol.image(SymbolUse(.checkmarkSealFill, DetailsHeaderTokens.profileSealGlyph)) {
            let attachment = NSTextAttachment()
            attachment.image = seal
            attachment.bounds = CGRect(x: 0, y: DetailsHeaderTokens.profileSealBaseline, width: DetailsHeaderTokens.profileSealBox, height: DetailsHeaderTokens.profileSealBox)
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
        localTime.textColor = ink(.bodyText)
        serverStatus.textColor = ink(.metaText)
        clock.contentTintColor = ink(.bodyText)
        let look: ProfileDocument.PresenceLook =
            switch content.presence {
            case .online: .online
            case .away: .away
            case .lastActive, .offline, nil: .none
            }
        showPresence(look, online: ink(.presenceOnline), away: ink(.metaText))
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
    /// What Close does.
    var onClose: (@MainActor () -> Void)?
    /// What Back does.
    var onBack: (@MainActor () -> Void)?

    /// Installs the native actions in the measured pane heading.
    init() {
        let title = detailsLabel(L10n.detailsProfile(), font: DetailsType.panelTitle)
        let back = DetailsHeaderIconButton(symbol: SymbolUse(.chevronLeft, DetailsHeaderTokens.backGlyph, .semibold),
                                           label: L10n.detailsBack(), radius: DetailsHeaderTokens.profileBackRadius)
        let close = DetailsHeaderIconButton(symbol: SymbolUse(.xmark, DetailsHeaderTokens.profileCloseGlyph, .semibold),
                                            label: L10n.detailsClose(), radius: DetailsMetrics.closeSide / 2)
        titleLabel = title
        self.back = back
        self.close = close
        super.init(heading: title, back: back, close: close)
        title.setVoiceOverHeading()
        close.target = self
        close.action = #selector(closeClicked(_:))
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

    /// The title uses the current pane appearance.
    override package func layout() {
        super.layout()
        titleLabel.textColor = FabricColor.resolved(.nameText, in: DesignAppearance(effectiveAppearance)).color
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
        let container = DetailsPaneSurface(frame: CGRect(origin: .zero, size: DetailsMetrics.profilePanelInitialSize)) { native in
            (FabricColor.resolved(.cardBackground, in: DesignAppearance(native)).color, nil)
        }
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
    }

    /// Escape closes the panel.
    override package func cancelOperation(_ sender: Any?) {
        command(.close)
    }
}

/// Gives the shared C67 control the profile window's pointer and keyboard policy.
package final class DetailsHeaderIconButton: ContentButtonView, PointerHoverable {
    /// Checks that the pointer reaches the control.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// Shows the hand at its actual reach.
    package let pointerHand = PointerHand()

    /// Uses either the rounded Back slot or the glass Close circle.
    init(symbol: SymbolUse, label: String, radius: CGFloat) {
        let geometry = ContentButtonMetrics(height: DetailsMetrics.closeSide, radius: radius, padding: 0, outlineWidth: 0)
        super.init(.icon(FabricSymbol.image(symbol), label), metrics: geometry) { native, state, _ in
            let appearance = DesignAppearance(native)
            return ContentButtonColours(
                fill: ContentButtonLook.fill(of: .plain, in: ContentButtonState(state), appearance: appearance),
                ink: FabricColor.resolved(.bodyText, in: appearance).color)
        }
        keyboardNavigation = { [weak self] in
            guard let self else {
                return false
            }
            return ShellWindow.keyboardNavigation(for: self)
        }
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// The pane installs its controls in code.
    package required init?(coder: NSCoder) { nil }

    /// Feeds pointer reach to the shared C67 face.
    package func pointerHoverChanged(_ hovered: Bool) {
        setHovered(hovered)
    }

    /// The system focus indicator follows the visible shape.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: metrics.radius, yRadius: metrics.radius).fill()
    }

    /// The system applies the focus mask to the button's hit area.
    override package var focusRingMaskBounds: NSRect { bounds }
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
