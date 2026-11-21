package import AppKit
internal import FabricComponents
internal import FabricStrings

/// The details sheet's fixed header (DESIGN.md 3.13.2): the 56 pt title row (the kind's glyph or avatar, the name in
/// 22 pt Bold, the "Not encrypted" badge, the close button), the 36 pt pills row of a group (favourite and
/// notifications), and the 34 pt tab row whose last point is the 1 pt `hairline` across the sheet. On a pushed page the
/// title row shows the back button and the page's title, and the pills and tabs give way.
package final class DetailsSheetHeaderView: NSView {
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
    package let titleLabel = detailsLabel("", font: DetailsType.title)
    /// The "Not encrypted" badge.
    private let badge = PrivacyBadgeStyle.make()
    /// The close button: C67's 28 pt plain button, `rowHover` while hovered and a step darker while pressed, the
    /// pointing hand over it.
    package let close = ContentButton(symbol: SymbolUse(.xmark, 15, .regular), label: L10n.detailsClose())
    /// A page's back button, as the close button.
    package let back = ContentButton(symbol: SymbolUse(.chevronLeft, 13, .semibold), label: L10n.detailsBack())
    /// The favourite pill.
    package let favourite = DetailsPillButton(symbol: .star, title: nil)
    /// The notifications pill.
    package let notifications = DetailsPillButton(symbol: .bell, title: "", chevron: true)
    /// The tabs, in the content's order.
    package private(set) var tabButtons: [DetailsTabButton] = []
    /// The tab group VoiceOver reads the tabs in, named "Details Sections"; the tabs are made again with the content.
    private var tabGroup: VoiceOverGroup?
    /// The selected tab's underline.
    private let underline = CALayer()
    /// The hairline under the header.
    private let hairline = CALayer()
    /// What the header's controls ask.
    private let command: @MainActor (DetailsCommand) -> Void
    /// A tab was chosen.
    private let chose: @MainActor (DetailsTab) -> Void

    /// A header in `mode`, its controls sending `command` and its tabs `chose`.
    package init(mode: Mode, command: @escaping @MainActor (DetailsCommand) -> Void, chose: @escaping @MainActor (DetailsTab) -> Void) {
        self.mode = mode
        self.command = command
        self.chose = chose
        super.init(frame: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.headerHeight(pills: true, tabs: true)))
        wantsLayer = true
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
        layer?.addSublayer(underline)
        layer?.addSublayer(hairline)
        apply(mode)
    }

    /// Headers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The header's height in its mode.
    package var height: CGFloat {
        switch mode {
        case .tabs(let content, _): DetailsMetrics.headerHeight(pills: content.showsPills, tabs: true)
        case .page: DetailsMetrics.titleRow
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
                // Slack's channel # is 18 pt wide and heavy; its private channel's padlock is a filled one, 15 x 18 pt.
                glyph.image = isPublic ? FabricSymbol.image(SymbolUse(.number, 20.25, .bold)) : DetailsGlyphs.filledLock(height: 18)
            case .group(let face), .space(let face):
                avatar.show(face)
            }
            favourite.symbol = content.star == .on ? .starFill : .star
            favourite.toolTip = content.star == .on ? L10n.detailsFavouriteRemove() : L10n.detailsFavouriteAdd()
            favourite.setVoiceOverLabel(favourite.toolTip)
            if let level = content.notifications {
                notifications.symbol = level.symbol
                notifications.drawnGlyph = level.ringsBell ? DetailsGlyphs.ringingBell() : nil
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

    /// Places every part by 3.13.2's geometry.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let inset = DetailsMetrics.sideInset
        let centre = DetailsMetrics.titleCentre
        close.frame = CGRect(
            x: width - DetailsMetrics.closeCentreInset - DetailsMetrics.closeSide / 2, y: centre - DetailsMetrics.closeSide / 2,
            width: DetailsMetrics.closeSide, height: DetailsMetrics.closeSide)
        var x = inset
        var content: DetailsSheetContent?
        switch mode {
        case .tabs(let shown, _):
            content = shown
            back.isHidden = true
            let isRoom: Bool
            if case .room = shown.kind { isRoom = true } else { isRoom = false }
            glyph.isHidden = !isRoom
            avatar.isHidden = isRoom
            if isRoom {
                // Slack's ink, measured at 2x (`channel-header/039`, `043`): the # from 29 to 46.5 pt and the name's
                // first ink at 51.5 pt; the padlock from 29.5 to 44 pt and the name's ink at 50.5 pt. The symbol's image
                // pads its ink, so both are placed by those numbers rather than by the image's width.
                let size = glyph.image?.size ?? CGSize(width: 18, height: 18)
                let isPublic: Bool = if case .room(true) = shown.kind { true } else { false }
                glyph.frame = CGRect(
                    x: x + (isPublic ? -1.5 : 1.5), y: (centre - size.height / 2 - 1).rounded(), width: size.width, height: size.height)
                x += isPublic ? 21 : 20
            } else {
                avatar.frame = CGRect(x: x, y: centre - DetailsMetrics.titleAvatar / 2, width: DetailsMetrics.titleAvatar, height: DetailsMetrics.titleAvatar)
                x = avatar.frame.maxX + 8
            }
            badge.isHidden = !shown.notEncrypted
        case .page:
            glyph.isHidden = true
            avatar.isHidden = true
            badge.isHidden = true
            back.isHidden = false
            back.frame = CGRect(x: inset - 8, y: centre - DetailsMetrics.closeSide / 2, width: DetailsMetrics.closeSide, height: DetailsMetrics.closeSide)
            x = back.frame.maxX + 6
        }
        titleLabel.sizeToFit()
        let badgeWidth = badge.isHidden ? 0 : badge.fittingWidth + 8
        let titleWidth = min(titleLabel.frame.width, close.frame.minX - 12 - x - badgeWidth)
        titleLabel.frame = CGRect(x: x, y: (centre - titleLabel.frame.height / 2).rounded(), width: max(titleWidth, 0), height: titleLabel.frame.height)
        if !badge.isHidden {
            badge.frame = CGRect(x: titleLabel.frame.maxX + 8, y: centre - 10, width: badge.fittingWidth, height: 20)
        }
        var rowTop = DetailsMetrics.titleRow
        let pills = content?.showsPills ?? false
        favourite.isHidden = !pills || content?.star == .absent
        notifications.isHidden = !pills || content?.notifications == nil
        if pills {
            var pillX = inset
            let pillY = rowTop + (DetailsMetrics.pillsRow - DetailsMetrics.pillHeight) / 2
            if !favourite.isHidden {
                favourite.frame = CGRect(x: pillX, y: pillY, width: favourite.fittingWidth, height: DetailsMetrics.pillHeight)
                pillX = favourite.frame.maxX + DetailsMetrics.pillGap
            }
            if !notifications.isHidden {
                notifications.frame = CGRect(x: pillX, y: pillY, width: notifications.fittingWidth, height: DetailsMetrics.pillHeight)
            }
            rowTop += DetailsMetrics.pillsRow
        }
        let appearance = DesignAppearance(effectiveAppearance)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var tabX = inset
        underline.isHidden = true
        for button in tabButtons {
            let size = button.fittingWidth
            // Slack centres the tabs' words 27 pt under its buttons, the underline on the hairline.
            button.frame = CGRect(x: tabX, y: rowTop + 27 - 11, width: size, height: 22)
            if button.isSelected {
                underline.isHidden = false
                underline.frame = CGRect(x: tabX, y: bounds.height - 1 - 2, width: size, height: 2)
            }
            tabX += size + DetailsMetrics.tabGap
        }
        hairline.frame = CGRect(x: 0, y: bounds.height - 1, width: width, height: 1)
        hairline.backgroundColor = FabricColor.resolved(.hairline, in: appearance).color.cgColor
        underline.cornerRadius = 1
        underline.backgroundColor = FabricColor.resolved(.tabUnderline, in: appearance).color.cgColor
        CATransaction.commit()
        titleLabel.textColor = FabricColor.resolved(.nameText, in: appearance).color
        glyph.contentTintColor = FabricColor.resolved(.bodyText, in: appearance).color
        favourite.symbolInk = content?.star == .on ? .favouriteStar : .bodyText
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

    /// The notifications pill opens the notification level menu under it.
    @objc private func notificationsClicked(_ sender: NSButton) {
        guard case .tabs(let content, _) = mode, let level = content.notifications, let menu = menuFor(level) else {
            return
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.height + 4), in: sender)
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

/// The two sizes of a details pill: the sheet header's (28 pt, radius 4, its words in 13 pt Bold, as Slack's channel
/// details pills, `channel-header/039`) and the profile's buttons (30 pt, radius 8, 15 pt Bold, as Slack's profile pane's
/// Message, `people/027`).
nonisolated package enum DetailsPillSize: Sendable, Hashable {
    /// The sheet header's pills and the members' ⋯.
    case header
    /// The profile's buttons.
    case profile

    /// The pill's height.
    package var height: CGFloat {
        switch self {
        case .header: DetailsMetrics.pillHeight
        case .profile: DetailsMetrics.profileButtonHeight
        }
    }

    /// The pill's corner radius.
    package var radius: CGFloat {
        switch self {
        case .header: DetailsMetrics.pillRadius
        case .profile: DetailsMetrics.profileButtonRadius
        }
    }

    /// The words' font.
    @MainActor var font: NSFont {
        switch self {
        case .header: DetailsType.link
        case .profile: DetailsType.profileButton
        }
    }
}

/// An outlined pill of the sheet's pills row and the profile's buttons row (3.13.2, 3.13.3), as Slack's outlined buttons:
/// its `DetailsPillSize`'s height and radius (28 pt and 4 in the sheet, 30 pt and 8 on the profile), `cardBackground`
/// with a 1 pt `controlEdge`, a leading symbol, an optional Bold title (13 pt in the sheet, 15 pt on the profile) and
/// an optional 9 pt `chevron.down`; a symbol alone sits in a 40 pt pill. A pill that is a segment of a split button (`outlined` false) leaves the fill and the edge to the
/// split and draws only its hover. A disabled pill draws its symbol and title in `disabledGlyph`.
package final class DetailsPillButton: NSButton, PointerHoverable {
    /// The hover: only where the pointer is over the view and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the pill acts.
    package let pointerHand = PointerHand()
    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        self.hovered = hovered
    }
    /// The leading symbol.
    package var symbol: SymbolName {
        didSet { needsLayout = true }
    }
    /// A drawn glyph shown in place of the symbol (`DetailsGlyphs`), for a shape SF Symbols lacks.
    package var drawnGlyph: NSImage? {
        didSet { needsLayout = true }
    }
    /// The title, if any.
    package var label: String? {
        didSet { needsLayout = true }
    }
    /// The symbol's colour role.
    package var symbolInk: ColourRole = .bodyText {
        didSet { needsLayout = true }
    }
    /// Whether the pill ends in a chevron.
    private let chevron: Bool
    /// Whether the pill draws its own fill and edge; a split button's segment does not.
    private let outlined: Bool
    /// The pill's size: the sheet header's or the profile's.
    package let size: DetailsPillSize
    /// The symbol's view.
    private let glyph = NSImageView()
    /// The title's view.
    package let words: NSTextField
    /// The chevron's view.
    private let chevronGlyph = NSImageView()
    /// The edge.
    private let edge = InsideEdgeLayer()
    /// Whether the pointer is over the pill.
    private var hovered = false {
        didSet {
            if hovered != oldValue {
                applyFill()
            }
        }
    }
    /// Whether the pill is pressed: the cell's tracking highlights it while the mouse is down on it.
    private var pressed = false {
        didSet {
            if pressed != oldValue {
                applyFill()
            }
        }
    }

    /// The cell's tracking highlights or unhighlights the pill: the pressed look follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        pressed = flag
    }

    /// The state the pill draws: pressed over hovered over rest; a disabled pill stays at rest.
    package var lookState: ContentButtonState {
        guard isEnabled else {
            return .rest
        }
        return pressed ? .pressed : hovered ? .hovered : .rest
    }

    /// A pill of `size` with `symbol`, an optional `title` and an optional chevron; `outlined` false for a split button's
    /// segment.
    package init(symbol: SymbolName, title: String?, chevron: Bool = false, outlined: Bool = true, size: DetailsPillSize = .header) {
        self.symbol = symbol
        label = title
        self.chevron = chevron
        self.outlined = outlined
        self.size = size
        words = detailsLabel("", font: size.font)
        super.init(frame: CGRect(x: 0, y: 0, width: size.height, height: size.height))
        isBordered = false
        self.title = ""
        wantsLayer = true
        layer?.addSublayer(edge)
        layer?.cornerRadius = outlined ? size.radius : 0
        layer?.cornerCurve = .continuous
        chevronGlyph.image = FabricSymbol.image(SymbolUse(.chevronDown, 9, .semibold))
        for view in [glyph, words, chevronGlyph] {
            addSubview(view)
        }
        pointerHover.install(on: self)
        pointerHand.install(on: self)
    }

    /// Pills are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The pill's width, as Slack's: 14 pt, the symbol, the title with its ink 5 pt after the symbol's, 6 pt and the
    /// chevron, 14 pt; 40 pt with a symbol alone, 28 pt for a split button's segment.
    package var fittingWidth: CGFloat {
        guard let label, !label.isEmpty else {
            return outlined ? Self.symbolWidth : size.height
        }
        words.stringValue = label
        words.sizeToFit()
        return (Self.padding + glyphWidth + Self.titleGap + words.frame.width + (chevron ? 6 + 9 : 0) + Self.padding).rounded(.up)
    }

    /// The symbol's width: a drawn glyph's own, else 16 pt or a wider symbol's own.
    private var glyphWidth: CGFloat {
        drawnGlyph?.size.width ?? max(16, (FabricSymbol.image(SymbolUse(symbol, 14))?.size.width ?? 16).rounded(.up))
    }

    /// The gap between the symbol's frame and the title's: with the title field's 2 pt inset, Slack's 5 pt from the
    /// symbol's ink to the title's ("All new posts", `channel-header/039`; Message, `people/027`).
    static let titleGap: CGFloat = 3

    /// A pill's padding before its symbol and after its title or chevron.
    private static let padding: CGFloat = 14
    /// The width of a pill showing a symbol alone.
    package static let symbolWidth: CGFloat = 40

    /// Places the symbol, the title and the chevron, and colours the pill.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        glyph.image = drawnGlyph ?? FabricSymbol.image(SymbolUse(symbol, 14))
        let hasTitle = !(label ?? "").isEmpty
        words.isHidden = !hasTitle
        chevronGlyph.isHidden = !chevron || !hasTitle
        if hasTitle {
            words.stringValue = label ?? ""
            words.sizeToFit()
            let lead = max(Self.padding, ((bounds.width - fittingWidth) / 2).rounded() + Self.padding)
            glyph.frame = CGRect(x: lead, y: (bounds.height - 16) / 2, width: glyphWidth, height: 16)
            words.frame = CGRect(x: glyph.frame.maxX + Self.titleGap, y: (bounds.height - words.frame.height) / 2, width: words.frame.width, height: words.frame.height)
            chevronGlyph.frame = CGRect(x: words.frame.maxX + 6, y: (bounds.height - 10) / 2, width: 9, height: 10)
        } else {
            glyph.frame = CGRect(x: (bounds.width - 16) / 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
        }
        let ink: ColourRole = isEnabled ? .bodyText : .disabledGlyph
        glyph.contentTintColor = FabricColor.resolved(isEnabled ? symbolInk : .disabledGlyph, in: appearance).color
        words.textColor = FabricColor.resolved(ink, in: appearance).color
        chevronGlyph.contentTintColor = FabricColor.resolved(ink, in: appearance).color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if outlined {
            edge.place(in: bounds, radius: size.radius, width: 1, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
        }
        edge.isHidden = !outlined
        CATransaction.commit()
        fillLayer()
    }

    /// The fill for the pill's state (C67): an outlined pill's `cardBackground` at rest, `rowHover` while hovered and a
    /// step darker while pressed; a split button's segment the same with nothing at rest. Only the layer's fill changes:
    /// a hover or a press lays nothing out.
    private func applyFill() {
        HoverWork.lookChanges += 1
        fillLayer()
    }

    /// Sets the layer's fill for the state.
    private func fillLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = ContentButtonLook.fill(of: outlined ? .outlined : .plain, in: lookState, appearance: DesignAppearance(effectiveAppearance))?.cgColor
        CATransaction.commit()
    }

    /// The focus ring follows the pill's rounded rect: its words and symbol are subviews, so AppKit has no shape of its
    /// own for it.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: size.radius, yRadius: size.radius).fill()
    }

    /// The ring's bounds.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// A pill drawn again when it is enabled or disabled.
    override package var isEnabled: Bool {
        didSet { needsLayout = true }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

}

/// One tab of the sheet's tab row: 13 pt Semibold, `bodyText` when selected and `metaText` otherwise; Members carries
/// its count in 13 pt Regular and a 6 pt `accent` dot while requests wait, Settings its upgrade mark.
package final class DetailsTabButton: NSButton, PointerHoverable {
    /// The tab.
    package let tab: DetailsTab
    /// The hover: only where the pointer is over the tab and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand over the tab.
    package let pointerHand = PointerHand()
    /// Whether the pointer is over the tab: an unselected tab's name draws in `bodyText` then (C35's tab row).
    package private(set) var isHovered = false {
        didSet {
            if isHovered != oldValue {
                HoverWork.lookChanges += 1
                needsDisplay = true
            }
        }
    }

    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered
    }
    /// The count after Members.
    private let count: Int?
    /// Whether requests wait.
    private let requests: Int
    /// Whether the upgrade mark follows Settings.
    private let upgrade: Bool
    /// The requests dot.
    private let dot = CALayer()
    /// Whether the tab is the selected one.
    package var isSelected = false {
        didSet { needsLayout = true }
    }

    /// The tab `tab` of `content`.
    init(tab: DetailsTab, content: DetailsSheetContent) {
        self.tab = tab
        count = tab == .members ? content.members?.count : nil
        requests = tab == .members ? content.members?.requests ?? 0 : 0
        upgrade = tab == .settings && content.settings == .upgradeRecommended
        super.init(frame: .zero)
        isBordered = false
        title = tab.title
        setButtonType(.radio)
        imagePosition = .noImage
        wantsLayer = true
        layer?.addSublayer(dot)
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

    /// Tabs are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The tab's title in the appearance: the name, the count, and the upgrade mark.
    private func titleString(in appearance: DesignAppearance) -> NSAttributedString {
        let name = nameInk(in: appearance)
        let meta = FabricColor.resolved(.metaText, in: appearance).color
        let string = NSMutableAttributedString(string: tab.title, attributes: [.font: DetailsType.link, .foregroundColor: name])
        if let count {
            string.append(NSAttributedString(string: " \(count.formatted())", attributes: [.font: DetailsType.count, .foregroundColor: meta]))
        }
        if upgrade, let image = FabricSymbol.image(SymbolUse(.exclamationmarkCircle, 11)) {
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: -1, width: 12, height: 12)
            string.append(NSAttributedString(string: " "))
            string.append(NSAttributedString(attachment: attachment))
            string.addAttribute(.foregroundColor, value: meta, range: NSRange(location: string.length - 1, length: 1))
        }
        return string
    }

    /// The tab's width: its title and the dot.
    var fittingWidth: CGFloat {
        let width = titleString(in: DesignAppearance(effectiveAppearance)).size().width.rounded(.up)
        return width + (requests > 0 ? 10 : 0)
    }

    /// Draws the title and the dot.
    override package func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        attributedTitle = titleString(in: appearance)
        state = isSelected ? .on : .off
        setVoiceOverValue(isSelected)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dot.isHidden = requests == 0
        dot.frame = CGRect(x: bounds.width - 6, y: (bounds.height - 6) / 2, width: 6, height: 6)
        dot.cornerRadius = 3
        dot.backgroundColor = FabricColor.resolved(.accent, in: appearance).color.cgColor
        CATransaction.commit()
    }

    /// The title draws flush left in its frame, in its hover's ink.
    override package func draw(_ dirtyRect: NSRect) {
        let shown = titleString(in: DesignAppearance(effectiveAppearance))
        shown.draw(at: CGPoint(x: 0, y: (bounds.height - shown.size().height) / 2))
    }

    /// The name's ink as drawn now: `bodyText` while selected or hovered, `metaText` otherwise; for tests.
    package var drawnNameColour: NSColor? {
        nameInk(in: DesignAppearance(effectiveAppearance))
    }

    /// The name's ink: `bodyText` while selected or hovered, `metaText` otherwise.
    private func nameInk(in appearance: DesignAppearance) -> NSColor {
        FabricColor.resolved(isSelected || isHovered ? .bodyText : .metaText, in: appearance).color
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}
