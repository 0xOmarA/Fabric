package import AppKit
internal import FabricStrings

/// What the conversation header shows (DESIGN.md C35, 3.7): the title row's parts and the tab row.
nonisolated package struct ConversationHeaderContent: Sendable, Hashable {
    /// The conversation's name, as the list shows it.
    package let name: String
    /// The kind mark before the name.
    package let kind: HeaderKind
    /// The star, where Add to Favourites is offered.
    package let star: HeaderStar
    /// Whether the "Not encrypted" badge shows (3.14.3's settling rule: only where the room has no encryption).
    package let notEncrypted: Bool
    /// The topic, shown while the card is at least 600 pt wide.
    package let topic: String?
    /// The joined members' facepile and count; absent in a one-to-one conversation and a preview.
    package let members: HeaderMembers?
    /// Whether the bell shows, and which (absent for a guest and over a held conversation).
    package let alerts: HeaderAlerts
    /// The tabs: Messages alone for a preview or an invitation, all four otherwise.
    package let tabs: HeaderTabs

    /// A header showing these parts.
    package init(
        name: String, kind: HeaderKind, star: HeaderStar, notEncrypted: Bool, topic: String?, members: HeaderMembers?, alerts: HeaderAlerts,
        tabs: HeaderTabs
    ) {
        self.name = name
        self.kind = kind
        self.star = star
        self.notEncrypted = notEncrypted
        self.topic = topic
        self.members = members
        self.alerts = alerts
        self.tabs = tabs
    }
}

/// The kind mark (C35's Kind row, [D40]): by the join rule, never by encryption.
nonisolated package enum HeaderKind: Sendable, Hashable {
    /// A room anyone may join: `number`.
    case publicRoom
    /// A room joined by invitation, knock or restriction: `lock`.
    case privateRoom
    /// A one-to-one conversation: the person's 24 pt avatar.
    case person(AvatarContent)
}

/// The header's star.
nonisolated package enum HeaderStar: Sendable, Hashable {
    /// Not offered: the kind moves to x 14.
    case absent
    /// `star`: the conversation is not a favourite.
    case off
    /// `star.fill`: the conversation carries `m.favourite`.
    case on
}

/// The facepile capsule's members.
nonisolated package struct HeaderMembers: Sendable, Hashable {
    /// The first three members' avatars, in 3.7.2's order.
    package let faces: [AvatarContent]
    /// The joined member count.
    package let count: Int

    /// Members shown as `faces`, `count` joined.
    package init(faces: [AvatarContent], count: Int) {
        self.faces = faces
        self.count = count
    }
}

/// The actions capsule's bell.
nonisolated package enum HeaderAlerts: Sendable, Hashable {
    /// No bell (a guest, a held conversation, a preview).
    case absent
    /// `bell`: the conversation alerts.
    case alerting
    /// `bell.slash`: its alerts are hidden.
    case hidden
}

/// Which tabs the header's second row shows.
nonisolated package enum HeaderTabs: Sendable, Hashable {
    /// Messages alone (a preview or an invitation).
    case messagesOnly
    /// Messages, Threads, Pins and Files.
    case all
}

/// One tab of the header's tab row.
nonisolated package enum HeaderTab: Sendable, Hashable, CaseIterable {
    /// The transcript.
    case messages
    /// The conversation's threads.
    case threads
    /// The pinned messages.
    case pins
    /// The shared files.
    case files

    /// The tab's symbol, filled when selected.
    func symbol(selected: Bool) -> SymbolUse {
        switch (self, selected) {
        case (.messages, false): SymbolUse(.textBubble, 12.5)
        case (.messages, true): SymbolUse(.textBubbleFill, 12.5)
        case (.threads, false): SymbolUse(.bubbleLeftAndTextBubbleRight, 12.5)
        case (.threads, true): SymbolUse(.bubbleLeftAndTextBubbleRightFill, 12.5)
        case (.pins, false): SymbolUse(.pin, 12.5)
        case (.pins, true): SymbolUse(.pinFill, 12.5)
        case (.files, false): SymbolUse(.photoOnRectangle, 12.5)
        case (.files, true): SymbolUse(.photoOnRectangleFill, 12.5)
        }
    }

    /// The tab's label.
    var label: String {
        switch self {
        case .messages: L10n.headerTabMessages()
        case .threads: L10n.headerTabThreads()
        case .pins: L10n.headerTabPins()
        case .files: L10n.headerTabFiles()
        }
    }
}

/// The conversation header (DESIGN.md C35): the card's 78 pt header, a 44 pt title row (star, kind, name, chevron,
/// badge slot, topic, capsules) and a 34 pt tab row whose last point is the 1 pt `hairline`. Only the capsules are
/// glass, in one `NSGlassEffectContainerView` with `spacing = 0`.
///
/// ```swift
/// let header = ConversationHeaderView()
/// header.show(ConversationHeaderContent(name: "design-review", kind: .privateRoom, star: .off, notEncrypted: false, ...))
/// ```
package final class ConversationHeaderView: NSView {
    /// The header's height.
    package static let height = MetricToken.headerHeight.numbers[0]
    /// The title row's height.
    package static let titleRow = MetricToken.headerHeight.numbers[1]

    /// What the header shows.
    package private(set) var content: ConversationHeaderContent?
    /// The selected tab.
    package private(set) var selectedTab = HeaderTab.messages
    /// The star button.
    private let star = NSButton()
    /// The kind glyph.
    private let kindGlyph = NSImageView()
    /// A one-to-one conversation's avatar.
    private let kindAvatar = AvatarView(side: MetricToken.headerKindAvatar.numbers.first ?? 24, surface: .card)
    /// The name.
    private let name = NSTextField(labelWithString: "")
    /// The chevron after the name.
    private let chevron = NSImageView()
    /// The "Not encrypted" badge.
    private let badge = NotEncryptedBadge()
    /// The topic.
    private let topic = NSTextField(labelWithString: "")
    /// The capsules' container.
    private let capsules = NSGlassEffectContainerView()
    /// The capsules' content.
    private let capsuleContent = NSView()
    /// The facepile capsule.
    private let facepileCapsule = NSGlassEffectView()
    /// The facepile, rebuilt per conversation.
    private var facepile: FacepileView?
    /// The facepile's size as built (its avatars laid side by side, each overlapping the one before).
    private var facepileSize = CGSize.zero
    /// The member count on the facepile capsule.
    private let memberCount = NSTextField(labelWithString: "")
    /// The facepile capsule's transparent full-size button, which opens the members (3.7.2).
    private let facepileButton = NSButton()
    /// The header menu `more` opens: the window gives it, mirroring the Conversation menu ([D54]).
    package var headerMenu: () -> NSMenu? = { nil }
    /// The actions capsule.
    private let actionsCapsule = NSGlassEffectView()
    /// The actions capsule's buttons: the bell, Find and More.
    private let bell = NSButton()
    /// Find in Conversation.
    private let find = NSButton()
    /// The header menu.
    private let more = NSButton()
    /// The tab buttons, in `HeaderTab`'s order.
    private let tabs: [NSButton] = HeaderTab.allCases.map { _ in NSButton() }
    /// The selected tab's underline.
    private let underline = CALayer()
    /// The hairline.
    private let hairline = NSView()

    /// An empty header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: Self.height))
        identifier = ShellIdentifier.conversationHeader
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.headerLabel())
        for button in [star, bell, find, more] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
        }
        name.font = FabricFont.font(.headerTitle)
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        topic.font = FabricFont.font(.headerTopic)
        topic.lineBreakMode = .byTruncatingTail
        topic.maximumNumberOfLines = 1
        chevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 10.5, .bold))
        chevron.toolTip = L10n.headerDetailsTooltip()
        memberCount.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        bell.toolTip = L10n.headerAlerts()
        bell.setAccessibilityLabel(L10n.headerAlerts())
        bell.action = FabricMenuAction.toggleAlerts.selector
        facepileButton.isBordered = false
        facepileButton.isTransparent = true
        facepileButton.title = ""
        facepileButton.action = FabricMenuAction.toggleDetails.selector
        find.image = FabricSymbol.image(SymbolUse(.magnifyingglass, 14.5))
        find.toolTip = L10n.headerFind()
        find.setAccessibilityLabel(L10n.headerFind())
        find.action = FabricMenuAction.findInConversation.selector
        more.image = FabricSymbol.image(SymbolUse(.ellipsis, 14.5))
        more.toolTip = L10n.headerMore()
        more.setAccessibilityLabel(L10n.headerMore())
        more.target = self
        more.action = #selector(moreClicked(_:))
        for view in [star, kindGlyph, kindAvatar, name, chevron, badge, topic] as [NSView] {
            addSubview(view)
        }
        for capsule in [facepileCapsule, actionsCapsule] {
            capsule.cornerRadius = FabricMetric[.headerCapsule] / 2
            if #available(macOS 27.0, *) {
                capsule.effectIsInteractive = true
            }
            capsuleContent.addSubview(capsule)
        }
        let facepileInner = NSView()
        facepileInner.addSubview(memberCount)
        facepileInner.addSubview(facepileButton)
        facepileCapsule.contentView = facepileInner
        let actionsInner = NSView()
        for button in [bell, find, more] {
            actionsInner.addSubview(button)
        }
        actionsCapsule.contentView = actionsInner
        capsules.spacing = 0
        capsules.contentView = capsuleContent
        capsules.identifier = ShellIdentifier.headerCapsules
        addSubview(capsules)
        for (button, tab) in zip(tabs, HeaderTab.allCases) {
            button.isBordered = false
            button.title = tab.label
            button.font = FabricFont.font(.headerTab)
            button.imagePosition = .imageLeading
            button.imageHugsTitle = true
            button.setAccessibilityRole(.radioButton)
            button.target = self
            button.action = #selector(tabClicked(_:))
            addSubview(button)
        }
        underline.cornerRadius = 1
        layer?.addSublayer(underline)
        hairline.wantsLayer = true
        hairline.identifier = ShellIdentifier.headerHairline
        addSubview(hairline)
    }

    /// Headers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates, as C35 states its places.
    override package var isFlipped: Bool {
        true
    }

    /// Shows `content`.
    package func show(_ content: ConversationHeaderContent) {
        self.content = content
        name.stringValue = content.name
        setAccessibilityValue(content.name)
        topic.stringValue = content.topic ?? ""
        topic.toolTip = content.topic
        switch content.kind {
        case .publicRoom:
            kindGlyph.image = FabricSymbol.image(SymbolUse(.number, 16, .semibold))
        case .privateRoom:
            kindGlyph.image = FabricSymbol.image(SymbolUse(.lock, 16, .semibold))
        case .person(let avatar):
            kindAvatar.show(avatar)
        }
        switch content.star {
        case .absent: star.image = nil
        case .off: star.image = FabricSymbol.image(SymbolUse(.star, 14.5))
        case .on: star.image = FabricSymbol.image(SymbolUse(.starFill, 14.5))
        }
        switch content.alerts {
        case .absent: bell.image = nil
        case .alerting: bell.image = FabricSymbol.image(SymbolUse(.bell, 14.5))
        case .hidden: bell.image = FabricSymbol.image(SymbolUse(.bellSlash, 14.5))
        }
        facepile?.removeFromSuperview()
        facepile = nil
        if let members = content.members {
            let pile = FacepileView(members: Array(members.faces.prefix(FacepileView.maximum)))
            facepileSize = pile.frame.size
            facepileCapsule.contentView?.addSubview(pile)
            facepileCapsule.contentView?.addSubview(facepileButton, positioned: .above, relativeTo: nil)
            facepile = pile
            memberCount.stringValue = members.count.formatted(.number.notation(members.count > 9_999 ? .compactName : .automatic))
            facepileCapsule.setAccessibilityLabel(L10n.headerMemberCount(count: members.count))
        }
        needsLayout = true
        refreshColours()
    }

    /// Places every part by C35's geometry.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let row = Self.titleRow
        let centre = row / 2
        guard let content else {
            return
        }
        var x = FabricMetric[.headerLeading]
        star.isHidden = content.star == .absent
        if !star.isHidden {
            star.frame = CGRect(x: x, y: centre - 14, width: 28, height: 28)
            x = star.frame.maxX + FabricMetric[.headerKindGap]
        }
        let isPerson: Bool
        if case .person = content.kind { isPerson = true } else { isPerson = false }
        kindGlyph.isHidden = isPerson
        kindAvatar.isHidden = !isPerson
        let kindView: NSView = isPerson ? kindAvatar : kindGlyph
        let kindSide: CGFloat = isPerson ? kindAvatar.side : 18
        kindView.frame = CGRect(x: x, y: centre - kindSide / 2, width: kindSide, height: kindSide)
        x = kindView.frame.maxX + FabricMetric[.headerNameGap]
        let capsulesWidth = layoutCapsules(width: width, centre: centre)
        let capsulesLeading = width - FabricMetric[.headerTrailing] - capsulesWidth
        badge.isHidden = !content.notEncrypted
        let badgeWidth = badge.isHidden ? 0 : badge.fittingWidth + FabricMetric[.headerBadgeGap]
        let showsTopic = width >= 600 && !(content.topic ?? "").isEmpty
        name.sizeToFit()
        let chevronWidth: CGFloat = 12
        let nameRoom = capsulesLeading - x - FabricMetric[.headerChevronGap] - chevronWidth - badgeWidth - 12
        let nameWidth = max(min(name.frame.width, nameRoom), min(name.frame.width, 120))
        name.frame = CGRect(x: x, y: centre - name.frame.height / 2, width: nameWidth, height: name.frame.height)
        x = name.frame.maxX + FabricMetric[.headerChevronGap]
        chevron.frame = CGRect(x: x, y: centre - 6, width: chevronWidth, height: 12)
        x = chevron.frame.maxX
        if !badge.isHidden {
            x += FabricMetric[.headerBadgeGap]
            badge.frame = CGRect(x: x, y: centre - 10, width: badge.fittingWidth, height: 20)
            x = badge.frame.maxX
        }
        topic.isHidden = !showsTopic
        if showsTopic {
            topic.sizeToFit()
            let start = x + FabricMetric[.headerTopicGap]
            topic.frame = CGRect(x: start, y: centre - topic.frame.height / 2, width: max(capsulesLeading - 12 - start, 0), height: topic.frame.height)
        }
        layoutTabs(content: content, width: width)
        hairline.frame = CGRect(x: 0, y: Self.height - 1, width: width, height: 1)
    }

    /// Lays the capsules out, ending 12 pt before the trailing edge and centred on the title row; returns their width.
    private func layoutCapsules(width: CGFloat, centre: CGFloat) -> CGFloat {
        let height = FabricMetric[.headerCapsule]
        let gap: CGFloat = 8
        var x: CGFloat = 0
        facepileCapsule.isHidden = facepile == nil
        if let facepile {
            memberCount.sizeToFit()
            let pile = facepileSize
            let capsuleWidth = 5 + pile.width + 6 + memberCount.frame.width + 10
            facepileCapsule.frame = CGRect(x: x, y: 0, width: capsuleWidth, height: height)
            facepile.frame = CGRect(x: 5, y: (height - pile.height) / 2, width: pile.width, height: pile.height)
            let pileWidth = pile.width
            memberCount.frame = CGRect(
                x: 5 + pileWidth + 6, y: (height - memberCount.frame.height) / 2, width: memberCount.frame.width, height: memberCount.frame.height)
            facepileButton.frame = CGRect(x: 0, y: 0, width: capsuleWidth, height: height)
            facepileButton.setAccessibilityLabel(facepileCapsule.accessibilityLabel())
            x = facepileCapsule.frame.maxX + gap
        }
        let cells = [bell, find, more].filter { $0.image != nil }
        bell.isHidden = bell.image == nil
        let actionsWidth = 3 + CGFloat(cells.count) * 30 + 3
        actionsCapsule.frame = CGRect(x: x, y: 0, width: actionsWidth, height: height)
        for (index, cell) in cells.enumerated() {
            cell.frame = CGRect(x: 3 + CGFloat(index) * 30, y: 0, width: 30, height: height)
        }
        let total = actionsCapsule.frame.maxX
        capsuleContent.frame = CGRect(x: 0, y: 0, width: total, height: height)
        capsules.frame = CGRect(x: width - FabricMetric[.headerTrailing] - total, y: centre - height / 2, width: total, height: height)
        return total
    }

    /// Lays the tab row out: 14 pt leading, tabs 20 pt apart, centred in the 33 pt above the hairline, the selected
    /// tab's underline sitting on the hairline.
    private func layoutTabs(content: ConversationHeaderContent, width: CGFloat) {
        var x = FabricMetric[.headerLeading]
        let rowTop = Self.titleRow
        let rowHeight = Self.height - Self.titleRow - 1
        for (button, tab) in zip(tabs, HeaderTab.allCases) {
            let shown = tab == .messages || content.tabs == .all
            button.isHidden = !shown
            guard shown else {
                continue
            }
            let selected = tab == selectedTab
            button.image = FabricSymbol.image(tab.symbol(selected: selected))
            button.sizeToFit()
            button.frame = CGRect(x: x, y: rowTop + (rowHeight - button.frame.height) / 2, width: button.frame.width, height: button.frame.height)
            button.setAccessibilityValue(selected)
            if selected {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                underline.frame = CGRect(x: button.frame.minX, y: Self.height - 1 - 2, width: button.frame.width, height: 2)
                CATransaction.commit()
            }
            x = button.frame.maxX + FabricMetric[.tabGap]
        }
    }

    /// Colours follow the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// Every colour in the header's appearance, resolved now.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            name.textColor = FabricColor.color(.nameText)
            topic.textColor = FabricColor.color(.metaText)
            kindGlyph.contentTintColor = FabricColor.color(.bodyText)
            chevron.contentTintColor = FabricColor.color(.metaText)
            star.contentTintColor = content?.star == .on ? FabricColor.color(.favouriteStar) : FabricColor.color(.metaText)
            memberCount.textColor = FabricColor.color(.glassLabel)
            for button in [bell, find, more] {
                button.contentTintColor = FabricColor.color(.glassLabel)
            }
            for (button, tab) in zip(tabs, HeaderTab.allCases) {
                let colour = tab == selectedTab ? FabricColor.color(.bodyText) : FabricColor.color(.metaText)
                button.contentTintColor = colour
                button.attributedTitle = NSAttributedString(string: tab.label, attributes: [.font: FabricFont.font(.headerTab), .foregroundColor: colour])
            }
            underline.backgroundColor = FabricColor.color(.tabUnderline).cgColor
            hairline.layer?.backgroundColor = FabricColor.color(.hairline).cgColor
        }
        badge.needsDisplay = true
    }

    /// Opens the header menu under `more`.
    @objc private func moreClicked(_ sender: NSButton) {
        headerMenu()?.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// A tab was clicked: it becomes the selected tab (its content is W14.6's and W14.8's).
    @objc private func tabClicked(_ sender: NSButton) {
        guard let index = tabs.firstIndex(of: sender) else {
            return
        }
        selectedTab = HeaderTab.allCases[index]
        refreshColours()
        needsLayout = true
    }
}

/// The "Not encrypted" badge (C35): a 20 pt capsule in `notEncryptedBadge` with `shield.slash` and the words. Not a
/// button; it never truncates.
final class NotEncryptedBadge: NSView {
    /// The words.
    private let words = NSTextField(labelWithString: L10n.headerNotEncrypted())
    /// The shield.
    private let shield = NSImageView()

    /// The badge.
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 100, height: 20))
        wantsLayer = true
        layer?.cornerRadius = 10
        words.font = FabricFont.font(size: 11.5, weight: .semibold, design: .standard)
        shield.image = FabricSymbol.image(SymbolUse(.shieldSlash, 10.5))
        addSubview(shield)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(L10n.headerNotEncrypted())
        toolTip = L10n.headerNotEncrypted()
    }

    /// Badges are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The badge's width: 6 pt, the shield, 3 pt, the words, 8 pt.
    var fittingWidth: CGFloat {
        words.sizeToFit()
        return 6 + 12 + 3 + words.frame.width + 8
    }

    /// Places the shield and the words.
    override func layout() {
        super.layout()
        words.sizeToFit()
        shield.frame = CGRect(x: 6, y: (bounds.height - 12) / 2, width: 12, height: 12)
        words.frame = CGRect(x: 21, y: (bounds.height - words.frame.height) / 2, width: words.frame.width, height: words.frame.height)
    }

    /// Colours in the badge's appearance.
    override func updateLayer() {
        layer?.backgroundColor = FabricColor.color(.notEncryptedBadge).cgColor
        words.textColor = FabricColor.color(.metaText)
        shield.contentTintColor = FabricColor.color(.metaText)
    }

    /// The badge draws through its layer.
    override var wantsUpdateLayer: Bool {
        true
    }
}
