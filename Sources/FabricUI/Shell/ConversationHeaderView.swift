package import AppKit
internal import FabricStrings
internal import FabricCore

/// What the conversation header shows (DESIGN.md C35, 3.7): the title row's parts and the tab row.
nonisolated package struct ConversationHeaderContent: Sendable, Hashable {
    /// The conversation's name, as the list shows it.
    package let name: String
    /// The kind mark before the name.
    package let kind: HeaderKind
    /// The presence dot on a one-to-one conversation's person (C29): none while offline, unknown, or for a guest.
    package let kindPresence: PresenceMark?
    /// The star, where Add to Favourites is offered.
    package let star: HeaderStar
    /// Whether the "Not encrypted" badge shows (3.14.3's settling rule: only where the room has no encryption).
    package let notEncrypted: Bool
    /// The topic, shown while the card is at least 600 pt wide: the room's topic, or a one-to-one conversation's
    /// person's status message (3.7.1 item 6).
    package let topic: String?
    /// The joined members' facepile and count; absent in a one-to-one conversation and a preview.
    package let members: HeaderMembers?
    /// Whether the bell shows, and which (absent for a guest and over a held conversation).
    package let alerts: HeaderAlerts
    /// The tabs: Messages alone for a preview or an invitation, all four otherwise.
    package let tabs: HeaderTabs
    /// Which conversation this is: showing another one selects its Messages tab (3.7.3).
    package let conversation: String
    /// Whether the kind, name and chevron are one button that opens the details (absent for a preview or an invite).
    package let details: HeaderDetails
    /// Whether Find in Conversation shows (absent for a preview or an invite).
    package let find: Bool
    /// The call split button's state [D26]: absent where no call can be placed.
    package let call: CallToolbarItem
    /// The person a one-to-one conversation's call segment names in its tooltip.
    package let callPeer: String?

    /// A header showing these parts.
    package init(
        name: String, kind: HeaderKind, star: HeaderStar, notEncrypted: Bool, topic: String?, members: HeaderMembers?, alerts: HeaderAlerts,
        tabs: HeaderTabs, conversation: String = "", details: HeaderDetails = .offered, find: Bool = true, call: CallToolbarItem = .hidden,
        callPeer: String? = nil, kindPresence: PresenceMark? = nil
    ) {
        self.name = name
        self.kind = kind
        self.kindPresence = kindPresence
        self.star = star
        self.notEncrypted = notEncrypted
        self.topic = topic
        self.members = members
        self.alerts = alerts
        self.tabs = tabs
        self.conversation = conversation
        self.details = details
        self.find = find
        self.call = call
        self.callPeer = callPeer
    }
}

/// Whether the header's title opens the conversation's details (3.7.1 item 4).
nonisolated package enum HeaderDetails: Sendable, Hashable {
    /// Kind, name and chevron are one button with the chevron.
    case offered
    /// Plain text, no chevron (a preview or an invite).
    case none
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
    /// The requests to join waiting.
    package let asked: Int

    /// Members shown as `faces`, `count` joined, `asked` waiting to join.
    package init(faces: [AvatarContent], count: Int, asked: Int = 0) {
        self.faces = faces
        self.count = count
        self.asked = asked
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
/// glass (the facepile, the call split button and the actions), in one `NSGlassEffectContainerView` with `spacing = 0`.
///
/// The star sends Add to Favourites' action and the bell Hide Alerts', and Find sends Find in Conversation's, each up
/// the responder chain to the window's menu router, so each does what its menu item does under the item's gate. The
/// title, the facepile and the call segments call the window's closures. Every capsule is a whole number of points
/// wide and placed on whole points, so the glass and its contents land on pixels.
///
/// ```swift
/// let header = ConversationHeaderView()
/// header.onDetails = { window.showDetails() }
/// header.show(ConversationHeaderContent(name: "design-review", kind: .privateRoom, star: .off, notEncrypted: false, ...))
/// ```
package final class ConversationHeaderView: NSView {
    /// The header's height.
    package static let height = MetricToken.headerHeight.numbers[0]
    /// The title row's height.
    package static let titleRow = MetricToken.headerHeight.numbers[1]
    /// The green in-call button's height, as Slack's huddle button (`huddles/038`: y 59 to 90).
    package static let inCallHeight: CGFloat = 32
    /// The green in-call button's width with its chevron (`huddles/038`: x 1347 to 1414).
    package static let inCallWidth: CGFloat = 68
    /// The in-call button's main segment, before its hairline (`huddles/038`: the hairline at x 1389).
    package static let inCallMain: CGFloat = 42
    /// The green button's corner radius.
    package static let inCallRadius: CGFloat = 8
    /// The headphones' point size: their ink 20 pt, as Slack's (`huddles/038`: x 1359 to 1378).
    package static let inCallGlyph: CGFloat = 20
    /// The green button's chevron point size: its ink 10 x 6 pt, as Slack's.
    package static let inCallChevron: CGFloat = 11

    /// What the header shows.
    package private(set) var content: ConversationHeaderContent?
    /// The width kept free at the trailing end of the title row, before the capsules: the close circle of the card
    /// beside the search results (3.6.5) sits there.
    package var trailingReserve: CGFloat = 0 {
        didSet { needsLayout = true }
    }
    /// The selected tab.
    package private(set) var selectedTab = HeaderTab.messages
    /// The star button.
    package let star = NSButton()
    /// The kind glyph.
    private let kindGlyph = NSImageView()
    /// A one-to-one conversation's avatar.
    private let kindAvatar = AvatarView(side: MetricToken.headerKindAvatar.numbers.first ?? 24, surface: .card)
    /// The name.
    private let name = NSTextField(labelWithString: "")
    /// The chevron after the name.
    private let chevron = NSImageView()
    /// The kind, name and chevron as one button that opens the details (3.7.1 item 4), drawn over them.
    package let titleButton = HeaderTitleButton()
    /// The title button's `rowHover` fill, behind the kind, the name and the chevron.
    private let titleHover = NSView()
    /// The "Not encrypted" badge.
    private let badge = NotEncryptedBadge()
    /// The topic.
    private let topic = NSTextField(labelWithString: "")
    /// The capsules' container.
    private let capsules = NSGlassEffectContainerView()
    /// The capsules' content.
    private let capsuleContent = NSView()
    /// The facepile capsule.
    package let facepileCapsule = NSGlassEffectView()
    /// The facepile, rebuilt per conversation.
    private var facepile: FacepileView?
    /// The facepile's size as built (its avatars laid side by side, each overlapping the one before).
    private var facepileSize = CGSize.zero
    /// The member count on the facepile capsule.
    private let memberCount = NSTextField(labelWithString: "")
    /// The facepile capsule's transparent full-size button, which opens the members (3.7.2).
    package let facepileButton = NSButton()
    /// The call split button's capsule [D26].
    package let callCapsule = NSGlassEffectView()
    /// The call segment: Voice Call, Join, or the call under way.
    package let callButton = NSButton()
    /// The chevron segment, which opens the call menu.
    package let callChevron = NSButton()
    /// Slack's green fill of the call button while the conversation's call rings for the user or is under way
    /// (`huddles/038`): the glyph, the words and the chevron draw white on it.
    package let callFill = NSView()
    /// The hairline between the in-call button's headphones and its chevron, as Slack's green button draws one.
    package let callDivider = NSView()
    /// The actions capsule.
    package let actionsCapsule = NSGlassEffectView()
    /// The actions capsule's buttons: the bell, Find and More.
    package let bell = NSButton()
    /// Find in Conversation.
    package let find = NSButton()
    /// The header menu.
    package let more = NSButton()
    /// The tab buttons, in `HeaderTab`'s order.
    package let tabs: [NSButton] = HeaderTab.allCases.map { _ in NSButton() }
    /// The selected tab's underline.
    package let underline = CALayer()
    /// The hairline.
    private let hairline = NSView()
    /// The header menu `more` opens: the window gives it, mirroring the Conversation menu ([D54]).
    package var headerMenu: () -> NSMenu? = { nil }
    /// The call menu the chevron opens: Video Call, Voice Call, a separator and Share My Screen….
    package var callMenu: () -> NSMenu? = { nil }
    /// Opens the conversation's details (the title button).
    package var onDetails: () -> Void = {}
    /// Opens the members (the facepile).
    package var onMembers: () -> Void = {}
    /// The call segment's press: places a voice call, answers, or shows the call window, by the button's state.
    package var onCall: () -> Void = {}
    /// A tab was chosen.
    package var onTab: (HeaderTab) -> Void = { _ in }

    /// An empty header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: Self.height))
        identifier = ShellIdentifier.conversationHeader
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.headerLabel())
        for button in [star, bell, find, more, callButton, callChevron] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
        }
        star.action = FabricMenuAction.togglePin.selector
        name.font = FabricFont.font(.headerTitle)
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        topic.font = FabricFont.font(.headerTopic)
        topic.lineBreakMode = .byTruncatingTail
        topic.maximumNumberOfLines = 1
        chevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 10.5, .bold))
        titleButton.toolTip = L10n.headerDetailsTooltip()
        titleButton.target = self
        titleButton.action = #selector(titleClicked(_:))
        memberCount.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        bell.toolTip = L10n.headerAlerts()
        bell.setAccessibilityLabel(L10n.headerAlerts())
        bell.action = FabricMenuAction.toggleAlerts.selector
        facepileButton.isBordered = false
        facepileButton.isTransparent = true
        facepileButton.title = ""
        facepileButton.target = self
        facepileButton.action = #selector(facepileClicked(_:))
        find.image = FabricSymbol.image(SymbolUse(.magnifyingglass, 14.5))
        find.toolTip = L10n.headerFind()
        find.setAccessibilityLabel(L10n.headerFind())
        find.action = FabricMenuAction.findInConversation.selector
        more.image = FabricSymbol.image(SymbolUse(.ellipsis, 14.5))
        more.toolTip = L10n.headerMore()
        more.setAccessibilityLabel(L10n.headerMore())
        more.target = self
        more.action = #selector(moreClicked(_:))
        callButton.target = self
        callButton.action = #selector(callClicked(_:))
        callButton.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        callChevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 10.5, .bold))
        callChevron.toolTip = L10n.headerCallOptions()
        callChevron.setAccessibilityLabel(L10n.headerCallOptions())
        callChevron.target = self
        callChevron.action = #selector(callMenuClicked(_:))
        titleHover.wantsLayer = true
        titleHover.layer?.cornerRadius = 6
        titleHover.isHidden = true
        titleButton.hovered = { [weak self] over in
            self?.titleHover.isHidden = !over
        }
        for view in [star, titleHover, kindGlyph, kindAvatar, name, chevron, titleButton, badge, topic] as [NSView] {
            addSubview(view)
        }
        for capsule in [facepileCapsule, callCapsule, actionsCapsule] {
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
        let callInner = NSView()
        callFill.wantsLayer = true
        callFill.layer?.cornerCurve = .continuous
        callFill.isHidden = true
        callInner.addSubview(callFill)
        callDivider.wantsLayer = true
        callDivider.isHidden = true
        callDivider.setAccessibilityElement(false)
        callInner.addSubview(callDivider)
        callInner.addSubview(callButton)
        callInner.addSubview(callChevron)
        callCapsule.contentView = callInner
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

    /// Shows `content`; another conversation than the one shown, or a header offering only Messages, selects the
    /// Messages tab (3.7.3).
    package func show(_ content: ConversationHeaderContent) {
        let previous = self.content
        self.content = content
        if previous?.conversation != content.conversation || content.tabs == .messagesOnly {
            selectedTab = .messages
        }
        name.stringValue = content.name
        setAccessibilityValue(content.name)
        titleButton.setAccessibilityLabel(content.name)
        topic.stringValue = content.topic ?? ""
        topic.toolTip = content.topic
        switch content.kind {
        case .publicRoom:
            kindGlyph.image = FabricSymbol.image(SymbolUse(.number, 16, .semibold))
        case .privateRoom:
            kindGlyph.image = FabricSymbol.image(SymbolUse(.lock, 16, .semibold))
        case .person(let avatar):
            kindAvatar.mark = content.kindPresence.map(AvatarMark.presence) ?? .none
            kindAvatar.show(avatar)
        }
        switch content.star {
        case .absent:
            star.image = nil
        case .off:
            star.image = FabricSymbol.image(SymbolUse(.star, 14.5))
            star.toolTip = L10n.headerAddToFavourites()
        case .on:
            star.image = FabricSymbol.image(SymbolUse(.starFill, 14.5))
            star.toolTip = L10n.headerRemoveFromFavourites()
        }
        star.setAccessibilityLabel(star.toolTip)
        switch content.alerts {
        case .absent: bell.image = nil
        case .alerting: bell.image = FabricSymbol.image(SymbolUse(.bell, 14.5))
        case .hidden: bell.image = FabricSymbol.image(SymbolUse(.bellSlash, 14.5))
        }
        if previous?.members != content.members {
            facepile?.removeFromSuperview()
            facepile = nil
            if let members = content.members {
                let pile = FacepileView(members: Array(members.faces.prefix(FacepileView.maximum)))
                facepileSize = pile.frame.size
                facepileCapsule.contentView?.addSubview(pile)
                facepileCapsule.contentView?.addSubview(facepileButton, positioned: .above, relativeTo: nil)
                facepile = pile
                memberCount.stringValue = members.count.formatted(.number.notation(members.count > 9_999 ? .compactName : .automatic))
                let label = members.asked > 0
                    ? L10n.headerMemberCountWithRequests(count: members.count, asked: members.asked) : L10n.headerMemberCount(count: members.count)
                facepileCapsule.setAccessibilityLabel(label)
                facepileButton.setAccessibilityLabel(label)
                facepileButton.toolTip = label
            }
        }
        showCall(content)
        needsLayout = true
        refreshColours()
    }

    /// The call split button's segments for the content's call state (3.25.1).
    private func showCall(_ content: ConversationHeaderContent) {
        callButton.title = ""
        callButton.imagePosition = .imageOnly
        switch content.call {
        case .hidden:
            break
        case .menu(let enablement):
            callButton.image = FabricSymbol.image(SymbolUse(.phone, 14.5))
            let tooltip = content.callPeer.map { L10n.headerStartVoiceCall(person: UserText($0)) } ?? L10n.toolbarVoiceCall()
            callButton.toolTip = tooltip
            callButton.setAccessibilityLabel(tooltip)
            callButton.isEnabled = enablement == .enabled
            callChevron.isEnabled = enablement == .enabled
        case .join(let join):
            // Slack's huddle button draws its headphones while the call rings or runs (`huddles/038`): the glyph the call
            // window's title, the docked bar and Accept carry, its ink 20 pt.
            callButton.image = FabricSymbol.image(SymbolUse(.headphones, Self.inCallGlyph))
            switch join.purpose {
            case .answer:
                callButton.title = L10n.headerJoinCall()
                callButton.imagePosition = .imageLeading
                callButton.imageHugsTitle = true
                callButton.toolTip = L10n.headerJoinCall()
                callButton.setAccessibilityLabel(L10n.headerJoinCall())
            case .showCall:
                callButton.toolTip = L10n.headerShowCall()
                callButton.setAccessibilityLabel(L10n.headerShowCall())
            }
            callButton.isEnabled = join.enablement == .enabled
            callChevron.isEnabled = join.purpose == .showCall
        }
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
        kindView.frame = CGRect(x: x, y: (centre - kindSide / 2).rounded(), width: kindSide, height: kindSide)
        let titleStart = kindView.frame.minX
        x = kindView.frame.maxX + FabricMetric[.headerNameGap]
        let capsulesWidth = layoutCapsules(width: width, centre: centre)
        let capsulesLeading = width - FabricMetric[.headerTrailing] - trailingReserve - capsulesWidth
        let showsTopic = width >= 600 && !(content.topic ?? "").isEmpty
        let offersDetails = content.details == .offered
        name.sizeToFit()
        let chevronWidth: CGFloat = offersDetails ? 12 : 0
        let chevronGap = offersDetails ? FabricMetric[.headerChevronGap] : 0
        let room = capsulesLeading - x - chevronGap - chevronWidth - 12
        let badgeWidth = badge.fittingWidth + FabricMetric[.headerBadgeGap]
        // The badge is decided before the name takes its room: it shows only where it leaves the name its whole width or
        // at least 120 pt, so a narrow header (the thread card open, a result beside the search results) drops the badge
        // rather than truncating the name for a badge it would then hide.
        badge.isHidden = !content.notEncrypted || room - badgeWidth < min(name.frame.width, 120)
        let nameRoom = badge.isHidden ? room : room - badgeWidth
        let nameWidth = max(min(name.frame.width, nameRoom), min(name.frame.width, 120))
        name.frame = CGRect(x: x, y: (centre - name.frame.height / 2).rounded(), width: nameWidth, height: name.frame.height)
        x = name.frame.maxX + chevronGap
        chevron.isHidden = !offersDetails
        chevron.frame = CGRect(x: x, y: centre - 6, width: chevronWidth, height: 12)
        x = offersDetails ? chevron.frame.maxX : name.frame.maxX
        titleButton.isHidden = !offersDetails
        titleButton.frame = CGRect(x: titleStart - 4, y: centre - 15, width: x - titleStart + 8, height: 30)
        titleHover.frame = titleButton.frame
        if !offersDetails {
            titleHover.isHidden = true
        }
        if !badge.isHidden {
            x += FabricMetric[.headerBadgeGap]
            badge.frame = CGRect(x: x, y: centre - 10, width: badge.fittingWidth, height: 20)
            x = badge.frame.maxX
        }
        topic.isHidden = !showsTopic
        if showsTopic {
            topic.sizeToFit()
            let start = x + FabricMetric[.headerTopicGap]
            topic.frame = CGRect(
                x: start, y: (centre - topic.frame.height / 2).rounded(), width: max(capsulesLeading - 12 - start, 0), height: topic.frame.height)
        }
        layoutTabs(content: content, width: width)
        hairline.frame = CGRect(x: 0, y: Self.height - 1, width: width, height: 1)
    }

    /// Lays the capsules out, 8 pt apart, ending 12 pt before the trailing edge and centred on the title row; returns
    /// their width. Every capsule is a whole number of points wide at a whole point.
    private func layoutCapsules(width: CGFloat, centre: CGFloat) -> CGFloat {
        let height = FabricMetric[.headerCapsule]
        let gap = FabricMetric[.headerCapsuleGap]
        var x: CGFloat = 0
        facepileCapsule.isHidden = facepile == nil
        if let facepile {
            memberCount.sizeToFit()
            let pile = facepileSize
            let countWidth = memberCount.frame.width.rounded(.up)
            let capsuleWidth = (5 + pile.width + 6 + countWidth + 10).rounded(.up)
            facepileCapsule.frame = CGRect(x: x, y: 0, width: capsuleWidth, height: height)
            facepile.frame = CGRect(x: 5, y: ((height - pile.height) / 2).rounded(), width: pile.width, height: pile.height)
            memberCount.frame = CGRect(
                x: 5 + pile.width + 6, y: ((height - memberCount.frame.height) / 2).rounded(), width: countWidth, height: memberCount.frame.height)
            facepileButton.frame = CGRect(x: 0, y: 0, width: capsuleWidth, height: height)
            x = facepileCapsule.frame.maxX + gap
        }
        let call = content?.call ?? .hidden
        callCapsule.isHidden = call == .hidden
        callDivider.isHidden = true
        if !callCapsule.isHidden {
            switch call {
            case .join(let join):
                // Slack's green huddle button (`huddles/038`): a 32 pt rounded rectangle of radius 8, standing 2 pt past
                // the 28 pt capsules above and below on their centre line. In call it is 68 pt wide: the headphones in its
                // 42 pt main segment, a hairline, the chevron in the 25 pt after it; Join is the headphones and the word.
                let tall = Self.inCallHeight
                let width: CGFloat
                if join.purpose == .answer {
                    callButton.sizeToFit()
                    width = (callButton.frame.width + 24).rounded(.up)
                    callButton.frame = CGRect(x: 0, y: 0, width: width, height: tall)
                    callChevron.isHidden = true
                } else {
                    width = Self.inCallWidth
                    callButton.frame = CGRect(x: 0, y: 0, width: Self.inCallMain, height: tall)
                    callDivider.frame = CGRect(x: Self.inCallMain, y: 4, width: 1, height: tall - 8)
                    callDivider.isHidden = false
                    callChevron.frame = CGRect(x: Self.inCallMain + 1, y: 0, width: width - Self.inCallMain - 1, height: tall)
                    callChevron.isHidden = false
                }
                callCapsule.cornerRadius = Self.inCallRadius
                callCapsule.frame = CGRect(x: x, y: ((height - tall) / 2).rounded(), width: width, height: tall)
                callFill.frame = CGRect(x: 0, y: 0, width: width, height: tall)
                callFill.layer?.cornerRadius = Self.inCallRadius
            case .menu, .hidden:
                callButton.frame = CGRect(x: 3, y: 0, width: 30, height: height)
                callChevron.isHidden = false
                callChevron.frame = CGRect(x: callButton.frame.maxX, y: 0, width: 16, height: height)
                let capsuleWidth = callChevron.frame.maxX + 3
                callCapsule.cornerRadius = height / 2
                callCapsule.frame = CGRect(x: x, y: 0, width: capsuleWidth, height: height)
                callFill.frame = CGRect(x: 0, y: 0, width: capsuleWidth, height: height)
                callFill.layer?.cornerRadius = height / 2
            }
            x = callCapsule.frame.maxX + gap
        }
        bell.isHidden = bell.image == nil
        find.isHidden = !(content?.find ?? true)
        let cells = [bell, find, more].filter { !$0.isHidden }
        let actionsWidth = 3 + CGFloat(cells.count) * 30 + 3
        actionsCapsule.frame = CGRect(x: x, y: 0, width: actionsWidth, height: height)
        for (index, cell) in cells.enumerated() {
            cell.frame = CGRect(x: 3 + CGFloat(index) * 30, y: 0, width: 30, height: height)
        }
        let total = actionsCapsule.frame.maxX
        capsuleContent.frame = CGRect(x: 0, y: 0, width: total, height: height)
        capsules.frame = CGRect(
            x: width - FabricMetric[.headerTrailing] - trailingReserve - total, y: (centre - height / 2).rounded(), width: total, height: height)
        return total
    }

    /// Lays the tab row out: 14 pt leading, tabs 20 pt apart, centred in the 33 pt above the hairline, the selected
    /// tab's underline sitting on the hairline.
    private func layoutTabs(content: ConversationHeaderContent, width: CGFloat) {
        var x = FabricMetric[.headerLeading]
        let rowTop = Self.titleRow
        let rowHeight = Self.height - Self.titleRow - 1
        var underlined = false
        for (button, tab) in zip(tabs, HeaderTab.allCases) {
            let shown = tab == .messages || content.tabs == .all
            button.isHidden = !shown
            guard shown else {
                continue
            }
            let selected = tab == selectedTab
            button.image = FabricSymbol.image(tab.symbol(selected: selected))
            button.sizeToFit()
            button.frame = CGRect(
                x: x, y: (rowTop + (rowHeight - button.frame.height) / 2).rounded(), width: button.frame.width.rounded(.up), height: button.frame.height)
            button.setAccessibilityValue(selected)
            if selected {
                underlined = true
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                underline.frame = CGRect(x: button.frame.minX, y: Self.height - 1 - 2, width: button.frame.width, height: 2)
                CATransaction.commit()
            }
            x = button.frame.maxX + FabricMetric[.tabGap]
        }
        underline.isHidden = !underlined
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
            for button in [bell, find, more, callChevron] {
                button.contentTintColor = FabricColor.color(.glassLabel)
            }
            switch content?.call {
            case .join:
                // Slack fills its huddle button green with a white glyph and chevron while the call rings or runs, and
                // parts the two with a darker hairline.
                callFill.isHidden = false
                let green = FabricColor.color(.callActive)
                callFill.layer?.backgroundColor = green.cgColor
                callDivider.layer?.backgroundColor = (green.blended(withFraction: 0.12, of: .black) ?? green).cgColor
                callButton.contentTintColor = FabricColor.color(.onPrimary)
                callChevron.contentTintColor = FabricColor.color(.onPrimary)
                callChevron.image = FabricSymbol.image(SymbolUse(.chevronDown, Self.inCallChevron, .semibold))
                callButton.attributedTitle = NSAttributedString(
                    string: callButton.title,
                    attributes: [.font: FabricFont.font(size: 13, weight: .semibold, design: .standard), .foregroundColor: FabricColor.color(.onPrimary)])
            case .menu, .hidden, .none:
                callFill.isHidden = true
                callButton.contentTintColor = FabricColor.color(.glassLabel)
                callChevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 10.5, .bold))
            }
            for (button, tab) in zip(tabs, HeaderTab.allCases) {
                let colour = tab == selectedTab ? FabricColor.color(.bodyText) : FabricColor.color(.metaText)
                button.contentTintColor = colour
                button.attributedTitle = NSAttributedString(string: tab.label, attributes: [.font: FabricFont.font(.headerTab), .foregroundColor: colour])
            }
            underline.backgroundColor = FabricColor.color(.tabUnderline).cgColor
            hairline.layer?.backgroundColor = FabricColor.color(.hairline).cgColor
            titleHover.layer?.backgroundColor = FabricColor.color(.rowHover).cgColor
        }
        badge.needsDisplay = true
    }

    /// Opens the header menu under `more`.
    @objc private func moreClicked(_ sender: NSButton) {
        headerMenu()?.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// Opens the call menu under the chevron.
    @objc private func callMenuClicked(_ sender: NSButton) {
        callMenu()?.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// The call segment was pressed.
    @objc private func callClicked(_ sender: NSButton) {
        onCall()
    }

    /// The title was clicked: the details open.
    @objc private func titleClicked(_ sender: NSButton) {
        onDetails()
    }

    /// The facepile was clicked: the members open.
    @objc private func facepileClicked(_ sender: NSButton) {
        onMembers()
    }

    /// A tab was clicked: it becomes the selected tab (its content is W14.6's and W14.8's).
    @objc private func tabClicked(_ sender: NSButton) {
        guard let index = tabs.firstIndex(of: sender) else {
            return
        }
        select(HeaderTab.allCases[index])
    }

    /// Selects `tab` where the header shows it.
    package func select(_ tab: HeaderTab) {
        guard tab == .messages || content?.tabs == .all else {
            return
        }
        selectedTab = tab
        refreshColours()
        needsLayout = true
        onTab(tab)
    }

    /// The glass shapes of the header: its capsules, each its own `NSGlassEffectView`, in their one container.
    package var glassShapes: [NSGlassEffectView] {
        [facepileCapsule, callCapsule, actionsCapsule].filter { !$0.isHidden }
    }

    /// The name's frame and the width its whole text takes, as last laid out.
    package var nameFrame: (frame: CGRect, whole: CGFloat) {
        (name.frame, name.fittingSize.width)
    }

    /// The "Not encrypted" badge's frame while it shows; nil while it is left out.
    package var notEncryptedBadgeFrame: CGRect? {
        badge.isHidden ? nil : badge.frame
    }
}

/// The header's title button (3.7.1 item 4): transparent over the kind, the name and the chevron; it tells the header
/// while the pointer is over it, so the header shows `rowHover` behind them (radius 6).
package final class HeaderTitleButton: NSButton {
    /// Called with true when the pointer comes over the button and false when it leaves.
    var hovered: (Bool) -> Void = { _ in }
    /// The tracking area.
    private var tracking: NSTrackingArea?

    /// A transparent button.
    init() {
        super.init(frame: .zero)
        isBordered = false
        isTransparent = true
        title = ""
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Follows the pointer over the button's bounds.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer came over the button.
    override package func mouseEntered(with event: NSEvent) {
        hovered(true)
    }

    /// The pointer left the button.
    override package func mouseExited(with event: NSEvent) {
        hovered(false)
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
