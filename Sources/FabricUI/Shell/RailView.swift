package import AppKit
package import FabricCore
internal import FabricPresentation
internal import FabricStrings

/// The rail's three views of the list (DESIGN.md 3.3.4, 3.5.1).
nonisolated package enum RailTab: Sendable, Hashable, CaseIterable {
    /// Every conversation of the scope.
    case home
    /// Direct messages.
    case directMessages
    /// The rooms that mention the user.
    case mentions

    /// The tile's glyph, outline at rest and filled while selected (C31): Slack's own 17 x 17 pt house and bubbles
    /// (shell/002), which SF Symbols has no match for, and `at` at 16.5 pt, as large.
    @MainActor
    func glyph(selected: Bool) -> NSImage? {
        switch (self, selected) {
        case (.home, false): SlackGlyph.home.image(label: label)
        case (.home, true): SlackGlyph.homeFilled.image(label: label)
        case (.directMessages, false): SlackGlyph.directMessages.image(label: label)
        case (.directMessages, true): SlackGlyph.directMessagesFilled.image(label: label)
        case (.mentions, false): FabricSymbol.image(SymbolUse(.at, 16.5))
        case (.mentions, true): FabricSymbol.image(SymbolUse(.at, 16.5, .semibold))
        }
    }

    /// The label under the tile.
    var label: String {
        switch self {
        case .home: L10n.railHome()
        case .directMessages: L10n.railDirectMessages()
        case .mentions: L10n.railMentions()
        }
    }
}

/// What a rail tile is (C31's five kinds).
nonisolated package enum RailTileKind: Sendable, Hashable {
    /// Home, DMs or Mentions.
    case tab(RailTab)
    /// The window's account.
    case account
    /// A top-level space.
    case space(RoomId)
    /// The + circle.
    case create
    /// The own avatar.
    case profile
}

/// What the rail shows of the window's account: the account tile's letter and tooltip, and the own avatar.
nonisolated package struct RailAccount: Sendable, Hashable {
    /// The user ID, the account tile's tooltip.
    package let user: String
    /// The first letter of the account's server name, uppercased.
    package let serverInitial: String
    /// The display name, for the own avatar's monogram and label.
    package let displayName: String?

    /// The account of `user` on `server`, named `displayName`.
    package init(user: String, server: String, displayName: String?, locale: Locale) {
        self.user = user
        serverInitial = server.first.map { String($0).uppercased(with: locale) } ?? ""
        self.displayName = displayName
    }
}

/// One rail tile (DESIGN.md C31): a borderless, layer-drawn button 36 pt square with `railTileRadius` continuous corners,
/// whose fill and glyph follow its kind and state. Colours resolve from roles at draw time.
package final class RailTileButton: NSButton {
    /// What the tile is.
    package let kind: RailTileKind
    /// Whether the tile shows the chosen view or space.
    package var isChosen = false {
        didSet {
            guard isChosen != oldValue else {
                return
            }
            refresh()
        }
    }
    /// The monogram or avatar a space or the own avatar draws.
    private let avatar: AvatarView?
    /// The account tile's letter.
    private let letter = NSTextField(labelWithString: "")
    /// The chosen space's ring, its inner edge 2 pt outside the tile.
    private let ring = CAShapeLayer()

    /// A tile of `kind`.
    package init(kind: RailTileKind) {
        self.kind = kind
        switch kind {
        case .space: avatar = AvatarView(side: FabricMetric[.railTile], surface: .field)
        case .profile: avatar = AvatarView(side: FabricMetric[.railTile], surface: .field)
        case .tab, .account, .create: avatar = nil
        }
        let side = FabricMetric[.railTile]
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = kind == .create ? side / 2 : FabricMetric[.railTileRadius]
        layer?.cornerCurve = kind == .create ? .circular : .continuous
        layer?.masksToBounds = false
        if let avatar {
            avatar.frame = bounds
            addSubview(avatar)
        }
        if case .account = kind {
            letter.font = FabricFont.font(.accountTileInitial)
            letter.alignment = .center
            letter.textColor = FabricColor.color(.accountTileText)
            addSubview(letter)
        }
        ring.fillColor = nil
        ring.lineWidth = 2
        layer?.addSublayer(ring)
        switch kind {
        case .tab: identifier = ShellIdentifier.railTab
        case .space: identifier = ShellIdentifier.railSpace
        case .account, .profile: identifier = ShellIdentifier.railTile
        case .create: identifier = ShellIdentifier.railCreate
        }
        refresh()
    }

    /// Tiles are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The tile's label, given to its cell too: VoiceOver reaches a borderless button through its cell, which otherwise
    /// reads as an unlabelled button.
    override package func setAccessibilityLabel(_ accessibilityLabel: String?) {
        super.setAccessibilityLabel(accessibilityLabel)
        cell?.setAccessibilityLabel(accessibilityLabel)
    }

    /// Shows the account's letter and tooltip.
    package func show(account: RailAccount) {
        letter.stringValue = account.serverInitial
        toolTip = account.user
        setAccessibilityLabel(account.user)
        needsLayout = true
    }

    /// Shows a space's or the user's monogram.
    package func show(avatar content: AvatarContent, label: String) {
        avatar?.show(content)
        toolTip = label
        setAccessibilityLabel(label)
    }

    /// Shows the own avatar's presence dot (C29), or none.
    package func show(presence: PresenceMark?) {
        avatar?.mark = presence.map(AvatarMark.presence) ?? .none
    }

    /// The presence dot the own avatar shows.
    package var presence: PresenceMark? {
        if case .presence(let mark) = avatar?.mark {
            return mark
        }
        return nil
    }

    /// Lays out the letter and the ring.
    override package func layout() {
        super.layout()
        letter.sizeToFit()
        letter.frame = CGRect(x: 0, y: (bounds.height - letter.frame.height) / 2, width: bounds.width, height: letter.frame.height)
        let outset: CGFloat = 4
        let ringRect = bounds.insetBy(dx: -outset + 1, dy: -outset + 1)
        ring.path = Shapes.roundedRect(ringRect, radius: FabricMetric[.railRingRadius] - 1)
    }

    /// Colours follow the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    /// The fill, glyph and ring of the tile's kind and state, resolved in the tile's appearance.
    private func refresh() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch kind {
            case .tab(let tab):
                image = tab.glyph(selected: isChosen)
                contentTintColor = FabricColor.color(.railGlyph)
                layer?.backgroundColor = isChosen ? FabricColor.color(.railTileSelected).cgColor : nil
                ring.strokeColor = nil
            case .account:
                image = nil
                layer?.backgroundColor = FabricColor.color(.accountTile).cgColor
                letter.textColor = FabricColor.color(.accountTileText)
                ring.strokeColor = nil
            case .space:
                image = nil
                layer?.backgroundColor = nil
                ring.strokeColor = isChosen ? FabricColor.color(.railRing).cgColor : nil
            case .create:
                image = FabricSymbol.image(SymbolUse(.plus, 16))
                contentTintColor = FabricColor.color(.railGlyph)
                layer?.backgroundColor = FabricColor.color(.railCreateFill).cgColor
                ring.strokeColor = nil
            case .profile:
                image = nil
                layer?.backgroundColor = nil
                ring.strokeColor = nil
            }
        }
    }
}

/// The rail (DESIGN.md 3.3.4, C31): the 72 pt column on the field from the band to the window's bottom, with no
/// background of its own: the account tile, the Home, DMs and Mentions tabs with their labels, the hairline, the
/// space region, the + circle and the own avatar, every tile centred on x 36.
///
/// ```swift
/// let rail = RailView()
/// rail.show(account: RailAccount(user: "@noor:example.org", server: "example.org", displayName: "Noor", locale: .current))
/// rail.showSpaces(region.view)
/// rail.onTab = { tab in list.show(tab) }
/// ```
package final class RailView: NSView {
    /// The account tile.
    package let accountTile = RailTileButton(kind: .account)
    /// The tab tiles, in order.
    package let tabTiles: [RailTileButton] = RailTab.allCases.map { RailTileButton(kind: .tab($0)) }
    /// The tab labels, in the tiles' order.
    private let tabLabels: [NSTextField] = RailTab.allCases.map { NSTextField(labelWithString: $0.label) }
    /// The hairline under the tabs.
    private let hairline = NSView()
    /// The + circle.
    package let createTile = RailTileButton(kind: .create)
    /// The own avatar.
    package let profileTile = RailTileButton(kind: .profile)
    /// The space region, once a session shows its spaces.
    private var spaceRegion: NSView?
    /// The field drawn over the space region's top edge while tiles are scrolled past it.
    package let topFade = RailEdgeFade(edge: .top)
    /// The field drawn over the space region's bottom edge while tiles overflow it.
    package let bottomFade = RailEdgeFade(edge: .bottom)
    /// The observation of the space region's scrolling.
    private var scrolls: NotificationObservation?
    /// Whether the account has spaces, which decides the hairline.
    package var hasSpaces = false {
        didSet {
            needsLayout = true
        }
    }
    /// The chosen tab: the list's view, or none while a space is the list's scope.
    package private(set) var chosenTab: RailTab? = .home
    /// Called when a tab is clicked; the window chooses the list's view and marks the tab that shows it.
    package var onTab: (RailTab) -> Void = { _ in }
    /// The account menu, opened from the account tile (3.19).
    package var accountMenu: () -> NSMenu? = { nil }
    /// The create menu, opened from the + circle.
    package var createMenu: () -> NSMenu? = { nil }
    /// The profile menu, opened from the own avatar.
    package var profileMenu: () -> NSMenu? = { nil }

    /// An empty rail.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: FabricMetric[.railWidth], height: 600))
        identifier = ShellIdentifier.rail
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.railNavigation())
        accountTile.target = self
        accountTile.action = #selector(accountClicked(_:))
        addSubview(accountTile)
        for (tile, label) in zip(tabTiles, tabLabels) {
            tile.target = self
            tile.action = #selector(tabClicked(_:))
            tile.toolTip = label.stringValue
            tile.setAccessibilityLabel(label.stringValue)
            tile.setAccessibilityRole(.radioButton)
            label.font = FabricFont.font(.railLabel)
            label.alignment = .center
            label.textColor = FabricColor.color(.railLabel)
            label.setAccessibilityElement(false)
            addSubview(tile)
            addSubview(label)
        }
        hairline.wantsLayer = true
        addSubview(hairline)
        createTile.target = self
        createTile.action = #selector(createClicked(_:))
        createTile.toolTip = L10n.railCreate()
        createTile.setAccessibilityLabel(L10n.railCreate())
        addSubview(createTile)
        profileTile.target = self
        profileTile.action = #selector(profileClicked(_:))
        addSubview(profileTile)
        for fade in [topFade, bottomFade] {
            fade.isHidden = true
            addSubview(fade)
        }
        choose(.home)
    }

    /// Draws the region's fades from `field`'s painter, redrawn when `options` change.
    package func attach(field: FieldView, options: DisplayOptionsSource) {
        for fade in [topFade, bottomFade] {
            fade.attach(field: field, options: options)
        }
    }

    /// Rails are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The rail's coordinates run from its top, as 3.3.4 states its places.
    override package var isFlipped: Bool {
        true
    }

    /// Shows the window's account on the account tile and the own avatar.
    package func show(account: RailAccount) {
        accountTile.show(account: account)
        profileTile.show(avatar: .defaultAvatar(userID: account.user), label: account.displayName ?? account.user)
    }

    /// Shows the account's presence on the own avatar, as Slack's rail does: filled while online, a ring while away,
    /// none while offline or while the account hides its presence (3.3.4).
    package func showOwnPresence(_ mark: PresenceMark?) {
        profileTile.show(presence: mark)
    }

    /// Hosts `region`, the session's space tiles, between the hairline and the + circle. A scrolling region fades its
    /// clipped edges over 12 pt (3.3.4).
    package func showSpaces(_ region: NSView?) {
        scrolls = nil
        spaceRegion?.removeFromSuperview()
        spaceRegion = region
        if let region {
            addSubview(region, positioned: .below, relativeTo: topFade)
        }
        if let scroll = region as? NSScrollView {
            scroll.contentView.postsBoundsChangedNotifications = true
            scrolls = NotificationObservation(
                center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
            ) { [weak self] in
                self?.placeFades()
            }
        }
        needsLayout = true
    }

    /// Shows a fade over each edge of the space region that clips tiles: the top once the tiles are scrolled, the
    /// bottom while tiles lie below the visible part.
    package func placeFades() {
        guard let region = spaceRegion, let scroll = region as? NSScrollView, let document = scroll.documentView, !region.isHidden else {
            topFade.isHidden = true
            bottomFade.isHidden = true
            return
        }
        let reach = FabricMetric[.railSpaceFade]
        let visible = scroll.contentView.bounds
        topFade.frame = CGRect(x: region.frame.minX, y: region.frame.minY, width: region.frame.width, height: reach)
        bottomFade.frame = CGRect(x: region.frame.minX, y: region.frame.maxY - reach, width: region.frame.width, height: reach)
        topFade.isHidden = visible.minY <= 0.5
        bottomFade.isHidden = visible.maxY >= document.frame.height - 0.5
    }


    /// Marks `tab` chosen, or no tab.
    package func choose(_ tab: RailTab?) {
        chosenTab = tab
        for (tile, candidate) in zip(tabTiles, RailTab.allCases) {
            tile.isChosen = candidate == tab
            tile.setAccessibilityValue(candidate == tab)
        }
    }

    /// Places every tile by 3.3.4's table, in the rail's coordinates (the band's foot is y 0).
    override package func layout() {
        super.layout()
        let tile = FabricMetric[.railTile]
        let x = (bounds.width - tile) / 2
        let accountTop = FabricMetric[.railAccountTop]
        accountTile.frame = CGRect(x: x, y: accountTop, width: tile, height: tile)
        let firstTab = accountTop + tile + FabricMetric[.railTabTop]
        for (index, (button, label)) in zip(tabTiles, tabLabels).enumerated() {
            let top = firstTab + CGFloat(index) * FabricMetric[.railTabPitch]
            button.frame = CGRect(x: x, y: top, width: tile, height: tile)
            label.sizeToFit()
            label.frame = CGRect(x: 0, y: top + tile + FabricMetric[.railLabelGap], width: bounds.width, height: label.frame.height)
        }
        let hairlineNumbers = MetricToken.railHairline.numbers
        let hairlineTop = hairlineNumbers[2] - FabricMetric[.toolbarBand]
        hairline.frame = CGRect(x: (bounds.width - hairlineNumbers[0]) / 2, y: hairlineTop, width: hairlineNumbers[0], height: hairlineNumbers[1])
        hairline.isHidden = !hasSpaces || showsOnlyTheAccount
        let createTop = bounds.height - FabricMetric[.railCreateFromBottom]
        createTile.frame = CGRect(x: x, y: createTop, width: tile, height: tile)
        let avatarTop = bounds.height - FabricMetric[.railAvatarFromBottom]
        profileTile.frame = CGRect(x: x, y: avatarTop, width: tile, height: tile)
        let regionTop = hairlineTop + hairlineNumbers[1] + FabricMetric[.railSpaceTop] / 2
        let regionBottom = createTop - FabricMetric[.railSpaceFade]
        spaceRegion?.frame = CGRect(x: 0, y: regionTop, width: bounds.width, height: max(regionBottom - regionTop, 0))
        spaceRegion?.layoutSubtreeIfNeeded()
        placeFades()
        refreshColours()
    }

    /// Colours follow the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The hairline's and the labels' colours in the rail's appearance.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            hairline.layer?.backgroundColor = FabricColor.color(.railHairline).cgColor
            for label in tabLabels {
                label.textColor = FabricColor.color(.railLabel)
            }
        }
    }

    /// While the window shows the page of a store that cannot open, the rail shows only the account tile, so another
    /// account can be chosen ([S31], DESIGN.md 3.3.5).
    package var showsOnlyTheAccount = false {
        didSet {
            applyAccountOnly()
        }
    }

    /// Hides every tile but the account's, with the labels, the hairline, the fades and the space region, while the rail
    /// shows only the account.
    private func applyAccountOnly() {
        for part in tabTiles + tabLabels + [createTile, profileTile, hairline, topFade, bottomFade] as [NSView] {
            part.isHidden = showsOnlyTheAccount
        }
        spaceRegion?.isHidden = showsOnlyTheAccount
        needsLayout = true
    }

    /// While the account is locked the tabs and + take no clicks; the account tile still switches accounts (3.3.4).
    package var isLocked = false {
        didSet {
            applyLock()
        }
    }

    /// Enables the tabs and + unless the account is locked.
    private func applyLock() {
        (tabTiles + [createTile]).forEach { $0.isEnabled = !isLocked }
    }

    /// A tab tile was clicked.
    @objc private func tabClicked(_ sender: RailTileButton) {
        guard case .tab(let tab) = sender.kind else {
            return
        }
        onTab(tab)
    }

    /// Opens the account menu under the account tile, leading edges aligned.
    @objc private func accountClicked(_ sender: RailTileButton) {
        accountMenu()?.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// Opens the create menu beside the + circle, top edges aligned.
    @objc private func createClicked(_ sender: RailTileButton) {
        createMenu()?.popUp(positioning: nil, at: CGPoint(x: sender.bounds.maxX + 4, y: 0), in: sender)
    }

    /// Opens the profile menu beside the own avatar, bottom edges aligned.
    @objc private func profileClicked(_ sender: RailTileButton) {
        profileMenu()?.popUp(positioning: nil, at: CGPoint(x: sender.bounds.maxX + 4, y: sender.bounds.maxY), in: sender)
    }
}

/// Which edge of the rail's space region a fade covers.
nonisolated package enum RailFadeEdge: Sendable, Hashable {
    /// The top edge: the field at full strength at the top, clear 12 pt below.
    case top
    /// The bottom edge: clear at the top, the field at full strength at the region's foot.
    case bottom
}

/// The field drawn over one clipped edge of the rail's space region (DESIGN.md 3.3.4), faded from clear to full over
/// 12 pt, so a tile cut by the edge dissolves into the field rather than ending in a hard line. It draws the field from
/// the window's `FieldView` painter at its own place in the window, so it matches the field it lies on exactly; it is
/// no accessibility element and takes no clicks.
package final class RailEdgeFade: NSView {
    /// The edge covered.
    package let edge: RailFadeEdge
    /// The field whose painter draws.
    private weak var field: FieldView?
    /// The display-options registration.
    private var registration: DisplayOptionsRegistration?

    /// A fade over `edge`.
    package init(edge: RailFadeEdge) {
        self.edge = edge
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }

    /// Fades are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Cancels the observation.
    isolated deinit {
        registration?.cancel()
    }

    /// Top-left coordinates, as the field's.
    override package var isFlipped: Bool {
        true
    }

    /// Clicks go to the tiles under the fade.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// Draws from `field`, again whenever `options` change.
    func attach(field: FieldView, options: DisplayOptionsSource) {
        self.field = field
        registration?.cancel()
        registration = options.observe { [weak self] _ in
            self?.needsDisplay = true
        }
        needsDisplay = true
    }

    /// A move or a size change redraws: the field under it is another part of the window.
    override package func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsDisplay = true
        }
    }

    /// A move redraws too.
    override package func setFrameOrigin(_ newOrigin: NSPoint) {
        let changed = newOrigin != frame.origin
        super.setFrameOrigin(newOrigin)
        if changed {
            needsDisplay = true
        }
    }

    /// An appearance change redraws.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The field at this place, kept by a gradient from clear at the inner side to full at the edge.
    override package func draw(_ dirtyRect: NSRect) {
        guard let field, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let place = convert(bounds, to: field)
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.translateBy(x: -place.minX, y: -place.minY)
        field.painter.draw(in: context, rect: place)
        context.translateBy(x: place.minX, y: place.minY)
        context.setBlendMode(.destinationIn)
        let full = edge == .top ? CGPoint(x: 0, y: 0) : CGPoint(x: 0, y: bounds.height)
        let clear = edge == .top ? CGPoint(x: 0, y: bounds.height) : CGPoint(x: 0, y: 0)
        NSGradient(starting: .black, ending: .black.withAlphaComponent(0))?.draw(from: full, to: clear, options: [])
        context.endTransparencyLayer()
        context.restoreGState()
    }
}
