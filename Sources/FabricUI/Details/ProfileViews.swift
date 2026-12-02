package import AppKit
package import FabricComponents
package import FabricPlatform
internal import FabricCore
internal import FabricStrings

/// A profile's scrolling body (DESIGN.md 3.13.3), shared by the profile panel and the person page pushed inside the
/// details sheet, as Slack's profile pane: the square photo, the identity block (the name in 22 pt Black with the seal,
/// then the user ID, presence and status in 15 pt and Local Time in 13 pt, on 22 pt lines 4 pt apart),
/// the row of outlined 30 pt buttons (radius 8, 15 pt Bold words), each half the row less the square overflow, then the
/// bordered cards.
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
            status: detailsLabel("", font: DetailsType.identity, lines: 2),
            localTime: detailsLabel("", font: DetailsType.meta),
            serverStatus: detailsLabel(L10n.detailsProfileServerUnavailable(), font: DetailsType.meta, lines: 2))
        userID.isSelectable = true
        userID.lineBreakMode = .byTruncatingMiddle
        show(content)
    }

    /// Bodies are assembled in code.
    package required init?(coder: NSCoder) { nil }

    /// Shows `content`.
    package func show(_ content: ProfileContent) {
        let previous = self.content
        self.content = content
        // One quiet line under the identity: the look-alike sentence (`PersonAsides.lookAlike`), else a silent server.
        serverStatus.stringValue = content.lookAlike ?? L10n.detailsProfileServerUnavailable()
        serverStatus.isHidden = content.lookAlike == nil && !content.serverUnavailable
        if case .photo = content.photo { compactPortrait = false } else { compactPortrait = true }
        updatePicture(content.photo)
        userID.stringValue = content.userID
        presence.stringValue = content.presence.map(Self.longText) ?? ""
        DetailsType.setLined(status, content.status ?? "")
        status.toolTip = content.status
        localTime.stringValue = content.localTime?.line(locale: .autoupdatingCurrent) ?? ""
        localTime.setVoiceOverLabel(content.localTime?.spoken(locale: .autoupdatingCurrent))
        if content.buttons != previous.buttons || buttons.count != content.buttons.count {
            showActions()
        }
        if let index = content.buttons.firstIndex(of: .message), buttons.indices.contains(index) {
            buttons[index].setVoiceOverHelp(L10n.detailsMessagePerson(name: UserText(content.name)))
        }
        if content.cards != previous.cards || cardViews.count != content.cards.count {
            showCards(content.cards)
        }
        // Keep the identity's accessibility group in place while its text changes.
        name.setVoiceOverLabel(([content.name] + (content.isVerified ? [L10n.detailsVerified()] : [])).joined(separator: ", "))
        name.toolTip = content.isVerified ? L10n.trustPersonVerified(name: UserText(content.name)) : nil
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(
            ([content.name] + (content.isVerified ? [L10n.detailsVerified()] : []) + [content.userID] + [presence.stringValue, content.status ?? ""])
                .filter { !$0.isEmpty }.joined(separator: ", "))
        needsLayout = true
    }

    /// Replaces the native targets when the available actions change.
    private func showActions() {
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
                pill.action = #selector(messageClicked(_:))
            case .call(let item):
                let split = DetailsCallSplitButton(item: item)
                split.onMenu = { [weak self] chevron in
                    // The window's menu card, as every menu of the window opens (an AppKit pop-up showed nothing from an
                    // Accessibility press in a window that is not the active app's).
                    guard let menu = self?.callMenu?() else { return }
                    MenuCard.show(menu, from: chevron, placement: .belowLeading)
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
    }

    /// Reuses native targets of cards that still show the same rows.
    private func showCards(_ cards: [DetailsCard]) {
        var replaced = cardViews
        cardViews = cards.map { card in
            if let index = replaced.firstIndex(where: { $0.card == card }) {
                return replaced.remove(at: index)
            }
            let view = DetailsCardView(card: card, command: command)
            addSubview(view)
            return view
        }
        replaced.forEach { $0.removeFromSuperview() }
        sections = cardViews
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

    /// Updates the mounted disclosure's count and leaves its native target in place.
    package func showSharedConversationsCount(_ count: String?) {
        content = content.with(sharedConversationsCount: count)
        cardViews.lazy.flatMap(\.rowViews).first { $0.rowCommand == .sharedConversations }?.showSharedConversationsCount(count)
    }

    /// Resolves the identity before measuring it through either host.
    private func prepareIdentity() {
        name.attributedStringValue = nameString(in: DesignAppearance(effectiveAppearance))
        applyColours()
    }

    /// The name with the seal after a verified person's.
    private func nameString(in appearance: DesignAppearance) -> NSAttributedString {
        var marks: [ProfileIdentityName.Mark] = []
        if content.isVerified, let seal = FabricSymbol.image(SymbolUse(.checkmarkSealFill, DetailsHeaderTokens.profileSealGlyph)) {
            marks.append(.init(
                image: seal, bounds: CGRect(x: 0, y: DetailsHeaderTokens.profileSealBaseline, width: DetailsHeaderTokens.profileSealBox, height: DetailsHeaderTokens.profileSealBox),
                separated: true, ink: FabricColor.resolved(.accent, in: appearance).color))
        }
        return ProfileIdentityName.text(content.name, font: DetailsType.profileName, ink: FabricColor.resolved(.nameText, in: appearance).color, marks: marks)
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
        serverStatus.textColor = ink(.metaText)
        clock.contentTintColor = ink(.metaText)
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

    /// The overflow button: its menu as the window's menu card under it, leading edges aligned, as the message, header
    /// and rail menus open (B12 2026-11-27: the AppKit pop-up showed nothing from an Accessibility press in a window that
    /// is not the active app's).
    @objc private func overflowClicked(_ sender: NSButton) {
        guard let menu = overflowMenu?() else { return }
        MenuCard.show(menu, from: sender, placement: .belowLeading)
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
        let back = DetailsHeaderIconButton(symbol: SymbolUse(.chevronLeft, DetailsHeaderTokens.backGlyph, .semibold),
                                           label: L10n.detailsBack(), radius: DetailsHeaderTokens.profileBackRadius)
        let close = DetailsHeaderIconButton(symbol: SymbolUse(.xmark, DetailsHeaderTokens.profileCloseGlyph, .semibold),
                                            label: L10n.detailsClose(), radius: DetailsMetrics.closeSide / 2)
        let link = ContentLinkButton(title: "", font: DetailsType.panelContext, ink: .fixed(.metaText))
        let label = detailsLabel("", font: DetailsType.panelContext)
        let kind = DetailsGlyphs.decorativeView(nil)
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
        conversationLabel.textColor = FabricColor.resolved(.metaText, in: appearance).color
        conversationKind.contentTintColor = conversationLabel.textColor
        setRuleColour(FabricColor.resolved(.hairline, in: appearance).color)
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

/// The profile panel (DESIGN.md 3.13.3, C30): the card in the right slot that the thread card uses, with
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
    /// Shows that the profile continues below the viewport.
    private let moreBelow = WindowFieldSurface.EdgeFade(edge: .bottom)
    /// Moves the overflow cue as the reader scrolls.
    private var scrolling: NotificationObservation?
    /// The pages pushed over the profile (Encryption, Shared Conversations), innermost last.
    package private(set) var pages: [DetailsPage] = []
    /// What the panel's controls ask.
    private let command: @MainActor (DetailsCommand) -> Void
    /// The conversation from which a person page was opened, when its content has no room rows of its own.
    private let origin: ProfileContext?

    /// A panel of `content`, drawing its header when `embedsHeader`, whose controls send `command`.
    package init(
        content: ProfileContent, embedsHeader: Bool = true, origin: ProfileContext? = nil,
        focusConversation: (@MainActor () -> Void)? = nil, command: @escaping @MainActor (DetailsCommand) -> Void
    ) {
        self.content = content
        self.embedsHeader = embedsHeader
        self.command = command
        self.origin = origin
        body = ProfileBodyView(content: content, inset: DetailsMetrics.panelInset, command: command)
        scrollView = DetailsScrollView(document: body, fittedHeight: body.height(forWidth:))
        super.init(nibName: nil, bundle: nil)
        header.onClose = { command(.close) }
        header.onBack = { [weak self] in self?.pop() }
        header.onConversation = focusConversation
        header.showConversation(content.context ?? origin)
    }

    /// Pushes `page` over the profile: the header shows its title and the back button.
    package func push(_ page: DetailsPage) {
        (pages.last?.body ?? scrollView).isHidden = true
        pages.append(page)
        view.addSubview(page.body)
        header.showPage(page.title)
        moreBelow.isHidden = true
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
        moreBelow.isHidden = true
        moreBelow.useField(container) { [weak container] context, rect in
            guard let container else { return }
            let appearance = DesignAppearance(container.effectiveAppearance)
            context.setFillColor(FabricColor.resolved(.cardBackground, in: appearance).color.cgColor)
            context.fill(rect)
        }
        container.addSubview(moreBelow)
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrolling = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scrollView.contentView, delivery: .duringPost
        ) { [weak self] in self?.updateOverflowCue() }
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

    /// Follows the disclosure's count without rebuilding the pane.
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
        let reach = min(12, scrollView.frame.height)
        moreBelow.frame = CGRect(x: scrollView.frame.minX, y: scrollView.frame.maxY - reach, width: scrollView.contentSize.width, height: reach)
        updateOverflowCue()
        for page in pages {
            page.body.frame = scrollView.frame
        }
    }

    /// Lets the last row read in full when it reaches the end.
    private func updateOverflowCue() {
        moreBelow.isHidden = !pages.isEmpty || scrollView.documentVisibleRect.maxY >= body.bounds.maxY - 0.5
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
        let geometry = ContentButtonMetrics(height: DetailsMetrics.closeSide, radius: radius, padding: 0, outlineWidth: 0, followsFaceFocusShape: true)
        super.init(.icon(FabricSymbol.image(symbol), label), metrics: geometry, palette: ContentButtonPalette { native, state, _ in
            let appearance = DesignAppearance(native)
            return ContentButtonColours(
                fill: ContentButtonLook.fill(of: .plain, in: ContentButtonState(state), appearance: appearance),
                ink: FabricColor.resolved(.bodyText, in: appearance).color)
        })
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
