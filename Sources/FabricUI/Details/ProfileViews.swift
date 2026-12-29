package import AppKit
package import FabricComponents
package import FabricPlatform
internal import FabricCore
internal import FabricStrings
internal import FabricTextLayout

/// A profile's scrolling body (DESIGN.md 3.13.3), shared by the profile panel and the person page pushed inside the
/// details sheet, as Slack's profile pane: the square photo with Upload Photo on the user's own, the name with Edit, the
/// presence, status and Local Time lines, the row of outlined buttons, then the Contact information section with the
/// Matrix ID and the person's other sections, each under a rule.
package final class ProfileBodyView: ProfileDocument {
    /// What it shows.
    package private(set) var content: ProfileContent
    /// The buttons, in the content's order; the call split button's entry is its call segment.
    package private(set) var buttons: [NSButton] = []
    /// The call split button, where the content has one.
    package private(set) var callSplit: DetailsCallSplitButton?
    package private(set) var cardViews: [DetailsCardView] = []
    /// Upload Photo over the user's own photo.
    private lazy var uploadPhoto: SidebarOutlinedButton = {
        let button = SidebarOutlinedButton(title: L10n.detailsUploadPhoto(), size: .small)
        button.target = self
        button.action = #selector(editProfileClicked(_:))
        return button
    }()
    /// Edit after the user's own name.
    private lazy var editName: ContentLinkButton = {
        let link = ContentLinkButton(title: L10n.detailsEdit(), font: DetailsType.label, ink: .fixed(.link))
        link.font = DetailsType.label
        link.target = self
        link.action = #selector(editProfileClicked(_:))
        return link
    }()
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
            name: detailsLabel("", font: DetailsType.profileName, lines: 6),
            userID: detailsLabel("", font: DetailsType.identity, lines: 0, selectable: true), presence: detailsLabel("", font: DetailsType.identity),
            status: detailsLabel("", font: DetailsType.identity, lines: 2),
            localTime: detailsLabel("", font: DetailsType.identity),
            serverStatus: detailsLabel(L10n.detailsProfileServerUnavailable(), font: DetailsType.meta, lines: 2),
            contactCaption: detailsLabel(L10n.detailsContactInformation(), font: DetailsType.caption),
            contactLabel: detailsLabel(L10n.detailsMatrixID(), font: DetailsType.link))
        userID.lineBreakMode = .byCharWrapping
        userID.cell?.truncatesLastVisibleLine = false
        clock.image = IconOutline.clock.image(side: ProfileDocumentMetrics.glyphSide)
        contactGlyph.image = IconOutline.mention.image(side: ProfileDocumentMetrics.glyphSide)
        contactCaption.setVoiceOverHeading()
        show(content)
    }

    package func show(_ content: ProfileContent) {
        let previous = self.content
        self.content = content
        // One quiet line under the identity: the look-alike sentence (`PersonAsides.lookAlike`), else a silent server.
        serverStatus.stringValue = content.lookAlike ?? L10n.detailsProfileServerUnavailable()
        serverStatus.isHidden = content.lookAlike == nil && !content.serverUnavailable
        updatePicture(content.photo)
        photoAction = content.edits.contains(.photo) ? uploadPhoto : nil
        nameAction = content.edits.contains(.name) ? editName : nil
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
        name.toolTip = content.isVerified ? L10n.trustPersonVerified(name: UserText(content.name)) : content.name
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
            let action: NSButton
            switch button {
            case .message:
                // Its label is its title, "Message", so Voice Control's "Click Message" finds it (DESIGN.md 3.32.3);
                // whom it messages is its help.
                action = SidebarOutlinedButton(title: L10n.detailsMessage(), size: .medium)
                action.action = #selector(messageClicked(_:))
            case .setStatus:
                action = SidebarOutlinedButton(title: L10n.detailsSetStatus(), size: .medium)
                action.action = #selector(setStatusClicked(_:))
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
                // Slack's profile overflow is its vertical ⋮.
                action = SidebarOutlinedButton(
                    icon: IconOutline.ellipsisVertical.image(side: ProfileDocumentMetrics.glyphSide), label: L10n.detailsMoreActions())
                action.action = #selector(overflowClicked(_:))
            }
            action.target = self
            addSubview(action)
            return action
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
            view.framed = false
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
        let appearance = DesignAppearance(effectiveAppearance)
        name.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        name.attributedStringValue = ProfileIdentityName.text(content.name, font: DetailsType.profileName,
            ink: FabricColor.resolved(.bodyText, in: appearance).color, marks: [])
        nameMark.image = content.isVerified ? FabricSymbol.image(SymbolUse(.checkmarkSealFill, DetailsHeaderTokens.profileSealGlyph)) : nil
        nameMark.contentTintColor = FabricColor.resolved(.accent, in: appearance).color
        nameMark.toolTip = content.isVerified ? L10n.trustPersonVerified(name: UserText(content.name)) : nil
        applyColours()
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
        userID.textColor = ink(.link)
        presence.textColor = ink(.bodyText)
        status.textColor = ink(.bodyText)
        localTime.textColor = ink(.bodyText)
        serverStatus.textColor = ink(.metaText)
        clock.contentTintColor = ink(.bodyText)
        contactCaption.textColor = ink(.bodyText)
        contactLabel.textColor = ink(.profileFieldLabel)
        contactGlyph.contentTintColor = ink(.bodyText)
        showSurfaces(rule: ink(.profileRule), tile: ink(.profileContactTile))
        let look: ProfileDocument.PresenceLook =
            switch content.presence {
            case .online: .online
            case .away: .away
            case .lastActive, .offline, nil: .none
            }
        showPresence(look, online: ink(.directoryPresence), away: ink(.metaText))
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

    @objc private func messageClicked(_ sender: Any?) {
        command(.message)
    }

    @objc private func setStatusClicked(_ sender: Any?) {
        command(.setStatus)
    }

    /// Upload Photo and Edit: the account's own profile in Settings.
    @objc private func editProfileClicked(_ sender: Any?) {
        command(.editOwnProfile)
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
    package let back: IconButton
    /// Close dismisses the panel.
    package let close: IconButton
    var onClose: (@MainActor () -> Void)?
    var onBack: (@MainActor () -> Void)?

    /// Installs the native actions in the measured pane heading.
    init() {
        let title = detailsLabel(L10n.detailsProfile(), font: FabricFont.font(.threadTitle))
        let back = IconButton(
            symbol: SymbolUse(.chevronLeft, DetailsHeaderTokens.backGlyph, .semibold), tint: .bodyIconGlyph, label: L10n.detailsBack(),
            shape: .header, hover: .pointer(.activeInActiveApp))
        let close = IconButton(
            image: FabricSymbol.image(SymbolUse(.xmark, ThreadHeaderTokens.threadCloseGlyph)), tint: .headerIconGlyph, label: L10n.detailsClose())
        close.hoverFill = .threadHeaderIconHover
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

    /// Titles a pushed page and makes its Back action reachable.
    func showPage(_ title: String?) {
        showTitle(title ?? L10n.detailsProfile(), canGoBack: title != nil)
    }

    /// The title uses the current pane appearance.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        titleLabel.textColor = FabricColor.resolved(.bodyText, in: appearance).color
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

/// The profile panel (DESIGN.md 3.13.3, C30): the card in the right slot that the thread card uses, with
/// its title over the scrolling profile body. In the window the header fills the right
/// card's header slot (`headerController`) and the panel is the body; alone (`embedsHeader`) the panel draws both.
///
/// ```swift
/// let panel = ProfilePanelController(content: profile, embedsHeader: false) { command in window.handleDetails(command) }
/// sideCard.slots.fill(.header, with: panel.headerController)
/// inspector.show(.profile(user), controller: panel)
/// ```
package final class ProfilePanelController: ProgrammaticViewController {
    package private(set) var content: ProfileContent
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
    package let body: ProfileBodyView
    /// A dedicated target outside the scrolling rows. A press here can never
    /// activate Verify or Shared conversations as the profile moves.
    private let scrollButton = IconButton(symbol: SymbolUse(.chevronDown, 12, .semibold), label: L10n.profileScrollDown(), shape: .sectionHeading)
    /// Moves the overflow cue as the reader scrolls.
    private var scrolling: NotificationObservation?
    /// The pages pushed over the profile (Encryption, Shared Conversations), innermost last.
    package private(set) var pages: [DetailsPage] = []
    /// What the panel's controls ask.
    private let command: @MainActor (DetailsCommand) -> Void

    /// A panel of `content`, drawing its header when `embedsHeader`, whose controls send `command`.
    package init(
        content: ProfileContent, embedsHeader: Bool = true, command: @escaping @MainActor (DetailsCommand) -> Void
    ) {
        self.content = content
        self.embedsHeader = embedsHeader
        self.command = command
        body = ProfileBodyView(content: content, inset: DetailsMetrics.panelInset, command: command)
        scrollView = DetailsScrollView(document: body, fittedHeight: body.height(forWidth:))
        // Slack's pane hides its scroll bar until scrolling, so the sections reach the pane's edge.
        scrollView.scrollerStyle = .overlay
        super.init()
        header.onClose = { command(.close) }
        header.onBack = { [weak self] in self?.pop() }
    }

    /// Pushes `page` over the profile: the header shows its title and the back button.
    package func push(_ next: DetailsPage) {
        let previous = pages.last?.body ?? scrollView
        var page = next
        header.showPage(page.title)
        // AppKit otherwise transfers focus to the toolbar as soon as the
        // focused control disappears, which opens Search over the new page.
        if let window = FormKit.window(of: previous), let focused = window.firstResponder as? NSView,
           focused === scrollButton || focused.isDescendant(of: previous) {
            page.returnFocus = focused
            if !window.makeFirstResponder(header.back) { window.makeFirstResponder(nil) }
        }
        previous.isHidden = true
        pages.append(page)
        view.addSubview(page.body)
        scrollButton.isHidden = true
        view.needsLayout = true
    }

    /// Returns to what pushed the innermost page.
    package func pop() {
        guard let page = pages.popLast() else {
            return
        }
        (pages.last?.body ?? scrollView).isHidden = false
        updateOverflowCue()
        if let window = FormKit.window(of: page.body), let focused = window.firstResponder as? NSView,
           focused === header.back || focused.isDescendant(of: page.body) {
            let target = page.returnFocus.flatMap { !$0.isHiddenOrHasHiddenAncestor && FormKit.window(of: $0) === window ? $0 : nil }
            if !window.makeFirstResponder(target) { window.makeFirstResponder(nil) }
        }
        page.body.removeFromSuperview()
        header.showPage(pages.last?.title)
        view.needsLayout = true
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
        scrollButton.isHidden = true
        scrollButton.target = self
        scrollButton.action = #selector(scrollProfile)
        scrollButton.accessibilityPress = { [weak self] in
            guard let self, !scrollButton.isHidden else { return false }
            scrollProfile()
            return true
        }
        container.addSubview(scrollButton)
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

    package func show(_ content: ProfileContent) {
        self.content = content
        body.show(content)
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
        let region = CGRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top, 0))
        if body.panelHeight != region.height {
            body.panelHeight = region.height
            body.needsLayout = true
        }
        let scroller = max(0, scrollView.frame.width - scrollView.contentSize.width)
        let overflow = body.height(forWidth: max(1, region.width - scroller)) > region.height + 0.5
        let reach = overflow ? min(26, region.height) : 0
        scrollView.frame = CGRect(x: 0, y: top, width: region.width, height: region.height - reach)
        scrollView.tile()
        scrollButton.frame = CGRect(x: region.midX - 24, y: scrollView.frame.maxY, width: 48, height: reach)
        updateOverflowCue()
        for page in pages {
            page.body.frame = region
        }
    }

    private var atBottom: Bool {
        scrollView.documentVisibleRect.maxY >= body.bounds.maxY - 0.5
    }

    /// Retain one row of context when the profile takes more than two pages.
    @objc private func scrollProfile() {
        guard pages.isEmpty else { return }
        let clip = scrollView.contentView
        let distance = atBottom ? -clip.bounds.minY : max(1, clip.bounds.height - DetailsRowMetrics.row)
        let next = clip.bounds.offsetBy(dx: 0, dy: distance)
        clip.scroll(to: clip.constrainBoundsRect(next).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// Keep the native button and its focus when the last row comes into
    /// view. Hiding a focused button here can send the keyboard to Search.
    private func updateOverflowCue() {
        let hidden = !pages.isEmpty || scrollButton.frame.height == 0
        if hidden, let window = FormKit.window(of: scrollButton), window.firstResponder === scrollButton {
            window.makeFirstResponder(nil)
        }
        scrollButton.isHidden = hidden
        guard !hidden else { return }
        let label = atBottom ? L10n.profileScrollTop() : L10n.profileScrollDown()
        guard scrollButton.toolTip != label else { return }
        scrollButton.image = FabricSymbol.image(SymbolUse(atBottom ? .chevronUp : .chevronDown, 12, .semibold))
        scrollButton.setVoiceOverLabel(label)
        scrollButton.toolTip = label
    }

    /// Escape closes the panel.
    override package func cancelOperation(_ sender: Any?) {
        command(.close)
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
