package import AppKit
package import FabricComponents
internal import FabricStrings

/// Maps conversation facts and commands to the details sheet's fixed header (DESIGN.md 3.13.2): the 61 pt title row (the kind's glyph or avatar, the name in
/// 22 pt Bold, the "Not encrypted" badge, the close button), the 28 pt pills row of a group (favourite and
/// notifications), and the 44 pt tab row whose last point is the 1 pt `hairline` across the sheet. On a pushed page the
/// title row shows the back button and the page's title, and the pills and tabs give way.
package final class DetailsSheetHeaderView: ConversationDetailsHeader {
    /// What the header shows.
    package enum Mode: Equatable {
        /// The sheet's own header with `selected` chosen.
        case tabs(DetailsSheetContent, selected: DetailsTab)
        /// A pushed page titled `title`.
        case page(title: String)
    }

    /// What the header shows now.
    package private(set) var mode: Mode
    /// The room's glyph, drawn and not read: the title names the room.
    private let glyph = DecorativeImageView()
    /// A group's or space's avatar.
    private let avatar = AvatarView(side: DetailsMetrics.titleAvatar, surface: .card)
    /// The name, or the page's title.
    package let titleLabel: NSTextField
    /// The "Not encrypted" badge.
    private let badge = PrivacyBadgeStyle.make()
    /// The close button: C67's 28 pt plain button, `rowHover` while hovered and a step darker while pressed, the
    /// pointing hand over it.
    package let close: ContentButton
    /// A page's back button, as the close button.
    package let back = ContentButton(symbol: SymbolUse(.chevronLeft, DetailsHeaderTokens.backGlyph, .semibold), label: L10n.detailsBack())
    /// The favourite pill.
    package let favourite = DetailsPillButton(symbol: .star, title: nil)
    /// The notifications pill.
    package let notifications = DetailsPillButton(symbol: .bell, title: "", chevron: true)
    /// The tabs, in the content's order.
    package private(set) var tabButtons: [DetailsTabButton] = []
    /// The tab group VoiceOver reads the tabs in, named "Details Sections"; the tabs are made again with the content.
    private var tabGroup: VoiceOverGroup?
    /// What the header's controls ask.
    private let command: @MainActor (DetailsCommand) -> Void
    /// A tab was chosen.
    private let chose: @MainActor (DetailsTab) -> Void

    /// A header in `mode`, its controls sending `command` and its tabs `chose`.
    package init(mode: Mode, command: @escaping @MainActor (DetailsCommand) -> Void, chose: @escaping @MainActor (DetailsTab) -> Void) {
        self.mode = mode
        self.command = command
        self.chose = chose
        let titleLabel = detailsLabel("", font: DetailsType.title)
        let close = ContentButton(modalClose: SlackComposerGlyph.detailsClose.image(side: DetailsHeaderTokens.closeGlyph), label: L10n.detailsClose())
        self.titleLabel = titleLabel
        self.close = close
        super.init(title: titleLabel, close: close)
        tabGroup = VoiceOverGroup(role: .tabGroup, label: L10n.a11yDetailsTabs(), host: self) { [weak self] in self?.tabButtons ?? [] }
        close.target = self
        close.action = #selector(closeClicked(_:))
        close.keyEquivalent = "\u{1b}"
        back.target = self
        back.action = #selector(backClicked(_:))
        favourite.target = self
        favourite.action = #selector(favouriteClicked(_:))
        notifications.target = self
        notifications.action = #selector(notificationsClicked(_:))
        for view in [glyph, avatar, titleLabel, badge, close, back, favourite, notifications] as [NSView] {
            addSubview(view)
        }
        apply(mode)
        frame.size.height = height
    }

    /// Headers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The header's height in its current mode.
    package var height: CGFloat {
        switch mode {
        case .tabs(let content, _): ConversationDetailsHeaderContent.height(hasPills: content.showsPills, hasTabs: true)
        case .page: ConversationDetailsHeaderContent.height(hasPills: false, hasTabs: false)
        }
    }

    /// Shows `mode`.
    package func apply(_ mode: Mode) {
        self.mode = mode
        tabButtons.forEach { $0.removeFromSuperview() }
        tabButtons = []
        switch mode {
        case .tabs(let content, let selected):
            titleLabel.stringValue = content.title
            titleLabel.toolTip = content.title
            switch content.kind {
            case .room(let isPublic):
                // Slack's channel-filled # in its 22 pt box; its private channel's padlock is a filled one, 15 x 18 pt.
                glyph.image = isPublic ? SlackComposerGlyph.channelFilled.image(side: DetailsHeaderTokens.numberGlyph) : DetailsGlyphs.filledLock(height: DetailsHeaderTokens.lockSize)
            case .group(let face), .space(let face):
                avatar.show(face)
            }
            favourite.symbol = content.star == .on ? .starFill : .star
            // Slack's outlined star; the starred state keeps the filled symbol.
            favourite.drawnGlyph = content.star == .on ? nil : SlackComposerGlyph.star.image(side: DetailsHeaderTokens.starGlyph)
            // Slack's "Star channel" callout over the star; VoiceOver keeps the favourite's name.
            favourite.slackTooltip = SlackTooltip(content.star == .on ? L10n.tooltipUnstarRoom() : L10n.tooltipStarRoom(), placement: .above)
            favourite.setVoiceOverLabel(content.star == .on ? L10n.detailsFavouriteRemove() : L10n.detailsFavouriteAdd())
            if let level = content.notifications {
                notifications.symbol = level.symbol
                notifications.drawnGlyph = level.ringsBell ? SlackComposerGlyph.allNewPosts.image(side: DetailsHeaderTokens.bellGlyph) : nil
                notifications.label = level.title
                notifications.setVoiceOverLabel(level.title)
            }
            for tab in content.tabs {
                let button = DetailsTabButton(tab: tab, content: content)
                button.target = self
                button.action = #selector(tabClicked(_:))
                button.isSelected = tab == selected
                addSubview(button)
                tabButtons.append(button)
            }
        case .page(let title):
            titleLabel.stringValue = title
            titleLabel.toolTip = title
        }
        needsLayout = true
    }

    /// The header's elements, with the tabs inside their tab group.
    override package func accessibilityChildren() -> [Any]? {
        tabGroup?.gather(super.accessibilityChildren()) ?? super.accessibilityChildren()
    }

    /// Maps room facts to the title decoration, available actions and sections.
    private var headerContent: ConversationDetailsHeaderContent {
        guard case .tabs(let content, let selected) = mode else {
            return ConversationDetailsHeaderContent(leading: .back(back))
        }
        let leading: ConversationDetailsHeaderContent.Leading
        if case .room(let isPublic) = content.kind {
            let size = glyph.image?.size ?? CGSize(width: DetailsHeaderTokens.lockSize, height: DetailsHeaderTokens.lockSize)
            leading = .roomGlyph(.init(glyph, width: size.width), height: size.height, isPublic: isPublic)
        } else {
            leading = .avatar(avatar)
        }
        var pills: [ConversationDetailsHeaderContent.Item] = []
        if content.showsPills, content.star != .absent {
            pills.append(.init(favourite, width: favourite.fittingWidth))
        }
        if content.showsPills, content.notifications != nil {
            pills.append(.init(notifications, width: notifications.fittingWidth))
        }
        return ConversationDetailsHeaderContent(
            leading: leading,
            badge: nil,
            pills: pills,
            tabs: tabButtons.map { .init($0, width: $0.fittingWidth) },
            selectedTab: tabButtons.firstIndex { $0.tab == selected })
    }

    /// Binds the header's palette to the sheet appearance.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        layoutHeader(headerContent, divider: FabricColor.resolved(.containerRim, in: appearance).color,
                     selection: FabricColor.resolved(.pageTabBar, in: appearance).color)
        titleLabel.textColor = FabricColor.resolved(.bodyText, in: appearance).color
        glyph.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
        if case .tabs(let content, _) = mode {
            favourite.symbolInk = content.star == .on ? .favouriteStar : .listButtonText
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// Close.
    @objc private func closeClicked(_ sender: Any?) {
        command(.close)
    }

    /// Back.
    @objc private func backClicked(_ sender: Any?) {
        command(.back)
    }

    /// The favourite pill.
    @objc private func favouriteClicked(_ sender: Any?) {
        command(.favourite)
    }

    /// The notifications pill opens the notification level menu under it, leading edges aligned, as the window's menu card
    /// (every menu of the window is one; an AppKit pop-up showed nothing from VoiceOver in a window that is not active).
    @objc private func notificationsClicked(_ sender: NSButton) {
        guard case .tabs(let content, _) = mode, let level = content.notifications, let menu = menuFor(level) else {
            return
        }
        MenuCard.show(menu, from: sender, placement: .belowLeading)
    }

    /// The notification menu the pill opens, each item sending its level.
    package var notificationMenu: NSMenu? {
        guard case .tabs(let content, _) = mode, let level = content.notifications else {
            return nil
        }
        return menuFor(level)
    }

    /// The level menu for the current `level`, without the pull-down's title item.
    private func menuFor(_ level: DetailsNotificationLevel) -> NSMenu? {
        guard case .tabs(let content, _) = mode else {
            return nil
        }
        let menu = DetailsNotificationMenuBuilder.menu(content.notificationMenu, current: level, title: level.title)
        menu.removeItem(at: 0)
        for item in menu.items {
            item.target = self
            item.action = #selector(levelChosen(_:))
        }
        return menu
    }

    /// A level was chosen from the pill's menu.
    @objc private func levelChosen(_ sender: NSMenuItem) {
        guard case .tabs(let content, _) = mode, content.notifications != nil else {
            return
        }
        let levels = content.notificationMenu.levels
        if levels.indices.contains(sender.tag) {
            command(.notificationLevel(levels[sender.tag]))
        }
    }

    /// A tab was clicked.
    @objc private func tabClicked(_ sender: DetailsTabButton) {
        chose(sender.tab)
    }

    /// ← and → move between tabs while the tab row has focus.
    override package func keyDown(with event: NSEvent) {
        guard case .tabs(let content, let selected) = mode, let index = content.tabs.firstIndex(of: selected) else {
            super.keyDown(with: event)
            return
        }
        switch event.specialKey {
        case .some(.leftArrow) where index > 0: chose(content.tabs[index - 1])
        case .some(.rightArrow) where index < content.tabs.count - 1: chose(content.tabs[index + 1])
        default: super.keyDown(with: event)
        }
    }
}

/// The measured Details action roles for the conversation header, profiles and Members.
nonisolated package enum DetailsPillSize: Sendable, Hashable {
    /// The sheet header's 28 pt action.
    case header
    /// The profile's buttons.
    case profile
    /// A trailing member or request action.
    case member

    /// The pill's height.
    package var height: CGFloat {
        switch self {
        case .header: DetailsMetrics.pillHeight
        case .profile: DetailsMetrics.profileButtonHeight
        case .member: DetailsMemberRowMetrics.accessory
        }
    }

    /// The pill's corner radius.
    package var radius: CGFloat {
        switch self {
        case .header: DetailsMetrics.pillRadius
        case .profile: DetailsMetrics.profileButtonRadius
        case .member: DetailsMemberRowMetrics.actionRadius
        }
    }

    /// The words' font.
    @MainActor var font: NSFont {
        switch self {
        case .header, .member: DetailsType.link
        case .profile: DetailsType.profileButton
        }
    }
}

/// Adapts the room and profile facts to the common compound pill action.
package final class DetailsPillButton: PillAction, PointerHoverable {
    /// Tracks the pointer only where a click would reach the action.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)

    /// VoiceOver's press (and the outside driver's) goes through the same target as a click and answers whether that
    /// target handled it, as `ContentButton`'s does: AppKit's own answer for this push button was false although its
    /// action ran, which a client reads as a refused press (B12, 2026-11-27).
    override package func accessibilityPerformPress() -> Bool {
        isEnabled && sendAction(action, to: target)
    }
    /// Shows the pointing hand at the action's actual reach.
    package let pointerHand = PointerHand()
    /// The leading symbol.
    package var symbol: SymbolName {
        didSet { needsLayout = true }
    }
    /// A supplied glyph when the system symbols do not have the required shape.
    package var drawnGlyph: NSImage? {
        didSet { needsLayout = true }
    }
    /// The optional visible title.
    package var label: String? {
        didSet { needsLayout = true }
    }
    /// The glyph's role in the current state.
    package var symbolInk: ColourRole = .listButtonText {
        didSet { needsLayout = true }
    }
    /// Whether the action shows a trailing menu indication.
    private let chevron: Bool
    /// The action's measured placement.
    package let size: DetailsPillSize

    /// Binds the room or profile action with its palette and native pointer handling.
    package init(symbol: SymbolName, title: String?, chevron: Bool = false, outlined: Bool = true, size: DetailsPillSize = .header, primary: Bool = false) {
        self.symbol = symbol
        label = title
        self.chevron = chevron
        self.size = size
        let edge = InsideEdgeLayer()
        super.init(
            placement: .details, words: detailsLabel("", font: size.font), height: size.height, radius: size.radius,
            outlined: outlined || primary, edge: edge, placeEdge: { rect, radius, width, colour in
                edge.place(in: rect, radius: radius, width: width, colour: colour)
            }, palette: { native, state, enabled in
                Self.colours(in: native, state: state, enabled: enabled, symbol: .listButtonText, outlined: outlined, primary: primary)
            })
        palette = { [weak self] native, state, enabled in
            Self.colours(in: native, state: state, enabled: enabled, symbol: self?.symbolInk ?? .listButtonText, outlined: outlined, primary: primary)
        }
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Actions are built in code only.
    package required init?(coder: NSCoder) { nil }

    /// Carries pointer reach through to the common paint.
    package func pointerHoverChanged(_ hovered: Bool) {
        let before = self.hovered
        setPillHovered(hovered)
        if self.hovered != before {
            HoverWork.lookChanges += 1
        }
    }

    /// Carries AppKit press changes through to its usual diagnostics.
    override package func highlight(_ flag: Bool) {
        let before = pressed
        super.highlight(flag)
        if pressed != before {
            HoverWork.lookChanges += 1
        }
    }

    /// A Call or request answer starts something others see and waits for window activation.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        isEnabled && !FirstClick.lies(self, inside: { $0 is DetailsCallSplitButton || $0 is DetailsRequestButtons })
    }

    /// The current state in the details button's caller-facing vocabulary.
    package var lookState: ContentButtonState { ContentButtonState(pillState) }

    /// The title and available icon define the spaced pill width.
    package var fittingWidth: CGFloat {
        bindContent()
        return intrinsicContentSize.width
    }

    /// Installs the image and title using the measured slots.
    private func bindContent() {
        let image = drawnGlyph ?? FabricSymbol.image(SymbolUse(symbol, DetailsHeaderTokens.pillGlyph))
        let width = drawnGlyph?.size.width ?? max(PillActionMetrics.symbolSide, (image?.size.width ?? 0).rounded(.up))
        let menu = chevron ? FabricSymbol.image(SymbolUse(.chevronDown, PillActionMetrics.menuSize.width, .semibold)) : nil
        showPill(title: label, image: image, width: width, menuImage: menu)
    }

    /// Resolves the action's roles before the kit places and paints the face.
    override package func layout() {
        bindContent()
        super.layout()
    }

    /// Resolves the same C67 roles for the profile card and the details pills.
    static func colours(in native: NSAppearance, state: ButtonFaceState, enabled: Bool, symbol: ColourRole, outlined: Bool, primary: Bool = false) -> PillAction.Palette {
        let appearance = DesignAppearance(native)
        let ink: ColourRole = enabled ? (primary ? .onPrimary : .listButtonText) : .disabledGlyph
        let style: ContentButtonStyle = primary ? .green : outlined ? .outlined : .plain
        return PillAction.Palette(
            fill: ContentButtonLook.fill(of: style, in: ContentButtonState(state), appearance: appearance),
            text: FabricColor.resolved(ink, in: appearance).color,
            glyph: FabricColor.resolved(enabled ? (primary ? .onPrimary : symbol) : .disabledGlyph, in: appearance).color,
            outline: outlined ? FabricColor.resolved(.listButtonEdge, in: appearance).color : nil)
    }
}

/// Binds the shared details tab to the current sheet section and its accessibility name.
package final class DetailsTabButton: DetailsSectionTab, PointerHoverable {
    /// The section opened when this tab is activated.
    package let tab: DetailsTab
    /// Reaches the tab only when it can take a click.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The hand shown over the native tab.
    package let pointerHand = PointerHand()

    /// Applies the member count and outstanding requests or the Settings upgrade mark, where appropriate.
    init(tab: DetailsTab, content: DetailsSheetContent) {
        self.tab = tab
        let count = tab == .members ? content.members?.count : nil
        let requests = tab == .members ? content.members?.requests ?? 0 : 0
        let upgrade = tab == .settings && content.settings == .upgradeRecommended
        super.init(
            title: tab.title, count: count?.formatted(),
            upgrade: upgrade ? FabricSymbol.image(SymbolUse(.exclamationmarkCircle, DetailsHeaderTokens.upgradeGlyph)) : nil,
            requestsWait: requests > 0, font: DetailsType.link, countFont: DetailsType.count
        ) { native in
            let appearance = DesignAppearance(native)
            let rest = FabricColor.resolved(.pageTabText, in: appearance).color
            return DetailsSectionTab.Palette(
                normal: rest, active: FabricColor.resolved(.pageTabSelected, in: appearance).color, detail: rest,
                badge: FabricColor.resolved(.accent, in: appearance).color)
        }
        setVoiceOverRole(.radioButton)
        if let count {
            setVoiceOverLabel(requests > 0 ? L10n.detailsTabMembersRequests(count: count, requests: requests) : "\(tab.title), \(count)")
        } else if upgrade {
            setVoiceOverLabel("\(tab.title), \(L10n.detailsUpgradeRecommended())")
        } else {
            setVoiceOverLabel(tab.title)
        }
        if upgrade {
            toolTip = L10n.detailsUpgradeRecommended()
        }
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Tabs are constructed from the sheet's current content.
    package required init?(coder: NSCoder) { nil }

    /// Follows actual pointer reach without making the header lay out again.
    package func pointerHoverChanged(_ hovered: Bool) {
        guard hovered != isHovered else {
            return
        }
        isHovered = hovered
        HoverWork.lookChanges += 1
    }
}
