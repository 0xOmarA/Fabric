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
    /// The verified seal after the name (3.14.5): in a one-to-one conversation with a person the account verified, their
    /// name for its tooltip and VoiceOver label; nil everywhere else.
    package let verifiedPerson: String?
    /// The topic, shown on one line while the card is at least 600 pt wide: the room's topic; none in a one-to-one
    /// conversation, as Slack's DM header (3.7.1 item 6).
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
    /// The call split button's state [D26]: absent where no call can be placed. Settable, so a header still showing the
    /// conversation shown before can take the call rule as it reads now (`MainWindowController.refreshShell()`).
    package var call: CallToolbarItem
    /// The person a one-to-one conversation's call segment names in its tooltip.
    package let callPeer: String?
    /// The face of the conversation's other member, whom a call there rings from: the Join pill's avatar. A call can
    /// ring in any conversation of two joined members, a room as well as a one-to-one conversation.
    package let callPeerFace: AvatarContent?
    /// The places kept empty for the parts the conversation's facts will bring, while they are read: nothing is drawn
    /// there and nothing can be pressed, and nothing moves when the parts arrive (3.7.1).
    package let held: HeaderHeldPlaces

    /// A header showing these parts.
    package init(
        name: String, kind: HeaderKind, star: HeaderStar, notEncrypted: Bool, topic: String?, members: HeaderMembers?, alerts: HeaderAlerts,
        tabs: HeaderTabs, conversation: String = "", details: HeaderDetails = .offered, find: Bool = true, call: CallToolbarItem = .hidden,
        callPeer: String? = nil, callPeerFace: AvatarContent? = nil, kindPresence: PresenceMark? = nil, verifiedPerson: String? = nil,
        held: HeaderHeldPlaces = .none
    ) {
        self.held = held
        self.name = name
        self.verifiedPerson = verifiedPerson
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
        self.callPeerFace = callPeerFace
    }
}

/// The places a header shown while its conversation's facts are read keeps for the parts the facts will bring (3.7.1):
/// the star's before the kind, so the title does not shift when it arrives, and the bell's before Find, so the call
/// button does not.
nonisolated package struct HeaderHeldPlaces: Sendable, Hashable {
    /// The star's place, empty.
    package let star: Bool
    /// The bell's place, empty.
    package let bell: Bool

    /// No place held: a header drawn from the facts.
    package static let none = HeaderHeldPlaces(star: false, bell: false)

    /// The places for `star` and `bell`.
    package init(star: Bool, bell: Bool) {
        self.star = star
        self.bell = bell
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

/// The facepile's members.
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

/// The header's bell.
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

    /// The tab's glyph, filled when selected where a filled form exists: Slack's own round Messages bubble and tilted
    /// push-pin (channel-header/001), which SF Symbols has no match for, and SF's threads bubbles and stacked Files.
    package func glyph(selected: Bool) -> TabGlyph {
        switch (self, selected) {
        case (.messages, false): .slack(.messages)
        case (.messages, true): .slack(.messagesFilled)
        case (.threads, false): .symbol(SymbolUse(.bubbleLeftAndTextBubbleRight, 12.5))
        case (.threads, true): .symbol(SymbolUse(.bubbleLeftAndTextBubbleRightFill, 12.5))
        case (.pins, false): .slack(.pin)
        case (.pins, true): .slack(.pinFilled)
        case (.files, _): .symbol(SymbolUse(.square3Layers3d, 14))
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

/// A header tab's glyph: an SF symbol, or Slack's own where SF Symbols has none like it.
nonisolated package enum TabGlyph: Sendable, Hashable {
    /// An SF symbol.
    case symbol(SymbolUse)
    /// One of Slack's glyphs, drawn as a vector.
    case slack(SlackGlyph)
}

/// The conversation header (DESIGN.md C35) as Slack's channel header draws it: the card's 88 pt header, a 50 pt title
/// row and a 37 pt tab row whose last point is the 1 pt `hairline`.
///
/// The title row holds, from the leading edge, the star (rooms only) as a bare 28 pt button, the kind (a room's "#" in
/// the title's face or Slack's filled 13 x 15 pt padlock 5 pt before the name's ink, a person's 24 pt avatar with
/// presence 6 pt before it, as owner/01), the name in 18 pt Black, Slack's 6.5 x 4 pt chevron 6 pt after the name's ink, the
/// badge slot, and a room's topic on one line in 13 pt `headerSecondary` 12 pt after them on the
/// name's baseline, truncated 12 pt before the buttons (channel-header/004, /005). Trailing, Slack's buttons: the facepile
/// (rooms) and the call split button (where a call can be placed), Slack's two outlined buttons, 28 pt tall with 8 pt
/// corners and a 1 pt `headerButtonEdge` edge round the card's own colour (owner/02, channel-header/011); then the bell
/// and Find as bare 28 pt glyph buttons, 9 pt apart, and More as a bare vertical ellipsis whose glyph is centred 25 pt
/// from the trailing edge, as Slack's current header draws them (gallery 2026 `slack-product-channel-thread`). The
/// buttons' glyphs are Slack's 17 pt (the bell, Find and Slack's outlined headphones) in `headerGlyph`, Slack's grey, as
/// are the member count, More and the unselected tabs. Nothing in the header is glass, as nothing in Slack's header is
/// filled: a hovered button shows `rowHover` behind it.
///
/// The star sends Add to Favourites' action and the bell Hide Alerts', and Find sends Find in Conversation's, each up
/// the responder chain to the window's menu router, so each does what its menu item does under the item's gate. The
/// title, the facepile and the call segments call the window's closures. Every button is a whole number of points wide
/// and placed on whole points, so its edge and contents land on pixels.
/// In a right-to-left language the header mirrors (DESIGN.md 3.0): the star, the kind and the title from the right
/// edge, the tabs from the right with each tab's symbol to the right of its label, and the buttons and More at the left
/// end in mirrored order.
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
    /// The height of a header with only its title row and hairline: the right card's, as Slack's side pane's.
    package static let titleOnlyHeight = MetricToken.headerHeight.numbers[1] + MetricToken.headerHeight.numbers[3]
    /// A header button's side and the outlined buttons' height.
    package static let buttonSide = MetricToken.headerCapsule.numbers[0]
    /// The outlined buttons' corner radius.
    package static let buttonRadius = MetricToken.headerCapsule.numbers[2]
    /// The call split button's main segment, before its rule (owner/02: the rule 37 pt from the button's leading edge).
    package static let callMain: CGFloat = 37
    /// The call split button's chevron segment, after its rule (owner/02: 20 pt).
    package static let callChevronWidth: CGFloat = 20
    /// A tab's underline reaches this far past its symbol's ink and its label's, as Slack's does (channel-header/009).
    package static let underlineOverhang: CGFloat = 8.5
    /// The first tab's symbol ink from the leading edge.
    package static let firstTabInk: CGFloat = 25
    /// One tab's label ink to the next tab's symbol ink.
    package static let tabPitchGap: CGFloat = 22
    /// The padlock's trailing edge to the name's ink.
    package static let padlockToName: CGFloat = 5
    /// The tab labels' centre above the hairline: their baseline 12 pt above the underline's top, as Slack's (owner/02,
    /// channel-header/001).
    package static let tabCentreAboveHairline: CGFloat = 18
    /// The selected tab's underline: 2 pt, drawn over the hairline so their bottom edges meet, as Slack's.
    package static let underlineHeight = FabricMetric[.tabUnderline]
    /// A person's avatar to the name's ink (owner/01 5.8 pt, channel-header/008 7 pt).
    package static let avatarToName: CGFloat = 6
    /// The name's ink to the chevron's (owner/01).
    package static let nameToChevron: CGFloat = 6
    /// The narrowest topic worth showing; a narrower room leaves it out.
    package static let topicMinimum: CGFloat = 40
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
    /// The Join pill's padding before the caller's avatar (`huddles/039`: 12 pt).
    package static let joinPadding: CGFloat = 12
    /// The caller's avatar in the Join pill (`huddles/039`: 24 pt).
    package static let joinAvatar: CGFloat = 24
    /// The avatar to the headphones' ink (`huddles/039`: 11 pt).
    package static let joinAvatarGap: CGFloat = 11
    /// The headphones' ink to the count's ink (`huddles/039`: 8 pt, x 1363 to 1372 at 1x).
    package static let joinGlyphToCount: CGFloat = 8
    /// The count's ink to the Join pill's hairline (`huddles/039`: 11 pt).
    package static let joinCountGap: CGFloat = 11
    /// The Join pill's chevron segment after its hairline (`huddles/039`: 24 pt).
    package static let joinChevron: CGFloat = 24

    /// What the header shows.
    package private(set) var content: ConversationHeaderContent?
    /// The display options the header's colours follow: under Increase Contrast every role it draws takes its
    /// increased-contrast value and the badge gains its edge (3.7.4), which no offscreen appearance reports (2.6, 5.4).
    /// The window gives the header its parts' options.
    package var options: DisplayOptionsSource = .shared {
        didSet {
            guard options !== oldValue else {
                return
            }
            observeOptions()
        }
    }
    /// The registration with `options`.
    private var optionsRegistration: DisplayOptionsRegistration?
    /// The title and tab rows' parts, mirrored in a right-to-left language.
    private var mirrored = MirroredParts()
    /// The width kept free at the trailing end of the title row, before the buttons: the close circle of the card beside
    /// the search results (3.6.5) sits there.
    package var trailingReserve: CGFloat = 0 {
        didSet { needsLayout = true }
    }
    /// The tabs beyond Messages the window can show content for: a tab whose content is not connected is not shown, so
    /// no tab only changes its highlight (the window gives the set; every tab by default).
    package var servedTabs = Set(HeaderTab.allCases) {
        didSet {
            guard servedTabs != oldValue else {
                return
            }
            if !shows(selectedTab) {
                selectedTab = .messages
                onTab(.messages)
            }
            needsLayout = true
        }
    }
    /// The Pins tab's count of displayable pins (3.7.3): drawn after its label in 13 pt Medium `metaText` and read after
    /// its name; nil (no count) while it is zero or the pins still resolve. The window gives it.
    package var pinCount: Int? {
        didSet {
            guard pinCount != oldValue else {
                return
            }
            refreshColours()
            needsLayout = true
        }
    }
    /// The selected tab.
    package private(set) var selectedTab = HeaderTab.messages {
        didSet {
            readSelection()
        }
    }
    /// The star button: a bare glyph, as Slack's.
    package let star = HeaderGlyphButton()
    /// A room's kind glyph: `lock` for a room people must be invited to.
    private let kindGlyph = NSImageView()
    /// A room's "#", in the title's face.
    private let kindMark = NSTextField(labelWithString: "#")
    /// A one-to-one conversation's avatar.
    private let kindAvatar = AvatarView(side: MetricToken.headerKindAvatar.numbers.first ?? 24, surface: .card)
    /// The name.
    private let name = NSTextField(labelWithString: "")
    /// The chevron after the name.
    private let chevron = NSImageView()
    /// The chevron's ink: Slack's glyph is exactly its ink.
    private let chevronInk = CGRect(origin: .zero, size: SlackGlyph.chevron.size)
    /// The topic after the title.
    package let topic = NSTextField(labelWithString: "")
    /// The kind, name and chevron as one button that opens the details (3.7.1 item 4), drawn over them.
    package let titleButton = HeaderTitleButton()
    /// The title button's `rowHover` fill, behind the kind, the name and the chevron.
    private let titleHover = NSView()
    /// The "Not encrypted" badge.
    private let badge = NotEncryptedBadge()
    /// The verified seal of a one-to-one conversation's person, first in the badge slot (3.14.5): a picture, so it carries
    /// its words for VoiceOver and as its tooltip.
    package let seal = NSImageView()
    /// The facepile's outlined button.
    package let facepileBox = HeaderButtonBox()
    /// The facepile, rebuilt per conversation.
    private var facepile: FacepileView?
    /// The facepile's size as built (its avatars laid side by side, each overlapping the one before).
    private var facepileSize = CGSize.zero
    /// The member count on the facepile.
    private let memberCount = NSTextField(labelWithString: "")
    /// The facepile's transparent full-size button, which opens the members (3.7.2).
    package let facepileButton = HeaderShapedButton()
    /// The call split button's outlined box [D26]; the in-call button and the Join pill fill it with their own colour.
    package let callBox = HeaderButtonBox()
    /// The call segment: Voice Call, Join, or the call under way.
    package let callButton = HeaderShapedButton()
    /// The call button's fill: Slack's green while the conversation's call is under way (`huddles/038`), the glyph and the
    /// chevron white on it; Slack's mint Join pill with its green edge while the call rings for the user (`huddles/039`).
    package let callFill = NSView()
    /// `rowHover` over the call fill while the pointer is over the call box (`refreshCallFillHover()`).
    private let callFillHover = CALayer()
    /// Whether `rowHover` shows over the Join pill's or the in-call button's fill now (tests read it).
    package var callFillHoverShown: Bool {
        !callFillHover.isHidden
    }
    /// The caller's avatar at the Join pill's leading end while the call rings for the user (`huddles/039`).
    package let callAvatar = AvatarView(side: ConversationHeaderView.joinAvatar, surface: .card)
    /// The Join pill's headphones, 20 pt, in the pill's green ink (`huddles/039`); under the call segment, which takes
    /// the clicks.
    package let joinGlyph = NSImageView()
    /// The Join pill's count of people in the call, the caller: "1" in 15 pt, in the pill's green ink.
    package let joinCount = NSTextField(labelWithString: "")
    /// The 1 pt rule between the call segments, in the box's edge colour as Slack's split button draws it, and the
    /// hairline between the in-call button's headphones and its chevron.
    package let callDivider = NSView()
    /// The chevron segment, which opens the call menu.
    package let callChevron = HeaderShapedButton()
    /// The notification level's button: a bare glyph, as Slack's.
    package let bell = HeaderGlyphButton()
    /// Find in Conversation: a bare glyph, as Slack's.
    package let find = HeaderGlyphButton()
    /// The header menu: a bare vertical ellipsis.
    package let more = HeaderGlyphButton()
    /// The tab buttons, in `HeaderTab`'s order.
    package let tabs: [NSButton] = HeaderTab.allCases.map { _ in HeaderTabButton() }
    /// The selected tab's underline: a view, so it draws over the hairline in every rendering, offscreen included.
    package let underline = HeaderUnderline()
    /// The hairline.
    private let hairline = NSView()
    /// The header menu `more` opens: the window gives it, mirroring the Conversation menu ([D54]).
    package var headerMenu: () -> NSMenu? = { nil }
    /// The call menu the chevron opens: Video Call, Voice Call, a separator and Share My Screen….
    package var callMenu: () -> NSMenu? = { nil }
    /// The notification level menu the bell opens (3.7.2, 3.13.4): the window gives it, the current level checked.
    package var notificationMenu: () -> NSMenu? = { nil }
    /// Shows a menu a header button opens, under the button: AppKit's pop-up in the app; a test replaces it to read the
    /// menu a press routes to without popping it.
    package var presentMenu: @MainActor (NSMenu, NSView) -> Void = { menu, button in
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }
    /// Opens the conversation's details (the title button).
    package var onDetails: () -> Void = {}
    /// Opens the members (the facepile).
    package var onMembers: () -> Void = {}
    /// The call segment's press: places a voice call, answers, or shows the call window, by the button's state.
    package var onCall: () -> Void = {}
    /// A tab was chosen, or the selection went back to Messages because another conversation is shown: the window shows
    /// the tab's content in place of the message list (3.7.3).
    package var onTab: (HeaderTab) -> Void = { _ in }

    /// Gives each tab its selection for VoiceOver as soon as the selection changes, before the next layout draws it.
    private func readSelection() {
        for (button, tab) in zip(tabs, HeaderTab.allCases) {
            button.setVoiceOverValue(tab == selectedTab)
            // The chosen tab is the tab row's one stop in the key-view loop (3.7.3).
            (button as? HeaderTabButton)?.isChosenTab = tab == selectedTab
        }
    }

    /// Shows `rowHover` over the Join pill's or the in-call button's fill while the pointer is over the call box.
    private func refreshCallFillHover() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            callFillHover.backgroundColor = roleColour(.rowHover).cgColor
        }
        callFillHover.isHidden = !callBox.isHovered || callFill.isHidden
    }

    /// The tab group VoiceOver reads the tabs in, named "Conversation Views" (DESIGN.md 3.32.2).
    private lazy var tabGroup = VoiceOverGroup(role: .tabGroup, label: L10n.a11yHeaderTabs(), host: self, members: tabs)
    /// The title row's group keeps controls that appear as room facts arrive ahead of the tabs, in their own group.
    private var titleGroup: DrawnGroupElement?
    /// The conversation's name as a heading (3.32.4) around the name button that opens the details; where no details
    /// open (a preview, an invitation) the plain title is the heading itself (`readTitle(asHeading:)`).
    private lazy var nameHeading = makeNameHeading()

    /// The heading around the name button while it shows; none while it is hidden.
    private func makeNameHeading() -> VoiceOverGroup {
        VoiceOverGroup(role: VoiceOverHeading.role, label: "", host: self) { [unowned self] in
            titleButton.isHidden ? [] : [titleButton]
        }
    }

    /// The group around the title row, framed where it draws now.
    private func makeTitleGroup() -> DrawnGroupElement {
        let group = DrawnGroupElement(view: self) { view in
            NSRect(x: 0, y: 0, width: view.bounds.width, height: Self.titleRow)
        }
        group.setAccessibilityParent(self)
        return group
    }

    /// The header's two rows in reading order, each in a stable position in the accessibility tree.
    override package func accessibilityChildren() -> [Any]? {
        let grouped = nameHeading.gather(tabGroup.gather(super.accessibilityChildren()))
        guard let grouped, grouped.contains(where: { ($0 as AnyObject) === tabGroup }) else {
            return grouped
        }
        let title = titleGroup ?? makeTitleGroup()
        titleGroup = title
        let children = grouped.filter { ($0 as AnyObject) !== tabGroup }
        for case let child as any NSAccessibilityProtocol in children {
            child.setAccessibilityParent(title)
        }
        title.setAccessibilityChildren(children)
        return [title, tabGroup]
    }

    /// Keeps the header's tooltips on the current key assignments.
    private func updateShortcutHints() {
        titleButton.toolTip = ShortcutCatalog.hint(for: NavigationShortcuts.details, title: L10n.headerDetailsTooltip())
        find.toolTip = ShortcutCatalog.hint(for: SearchCallFileShortcuts.findInConversation, title: L10n.headerFind())
    }

    /// An empty header.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: Self.height))
        identifier = ShellIdentifier.conversationHeader
        updateShortcutHints()
        ShortcutBindings.shared.observe(self) { [weak self] in self?.updateShortcutHints() }
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.headerLabel())
        for button in [callButton, callChevron] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
        }
        star.action = FabricMenuAction.togglePin.selector
        name.font = FabricFont.font(.headerTitle)
        name.lineBreakMode = .byTruncatingTail
        name.maximumNumberOfLines = 1
        kindMark.font = FabricFont.font(.headerTitle)
        kindMark.hideFromVoiceOver()
        kindGlyph.hideFromVoiceOver()
        chevron.image = SlackGlyph.chevron.image(label: "")
        chevron.imageScaling = .scaleNone
        topic.font = FabricFont.font(.headerTopic)
        topic.lineBreakMode = .byTruncatingTail
        topic.maximumNumberOfLines = 1
        topic.cell?.truncatesLastVisibleLine = true
        titleButton.target = self
        titleButton.action = #selector(titleClicked(_:))
        memberCount.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        memberCount.hideFromVoiceOver()
        chevron.hideFromVoiceOver()
        // The bell opens the notification level menu (3.7.2); Hide Alerts is one of its levels, never a press of its own.
        bell.toolTip = L10n.headerAlerts()
        bell.setVoiceOverLabel(L10n.headerAlerts())
        bell.target = self
        bell.action = #selector(bellClicked(_:))
        facepileButton.isBordered = false
        facepileButton.isTransparent = true
        facepileButton.title = ""
        facepileButton.target = self
        facepileButton.action = #selector(facepileClicked(_:))
        find.image = FabricSymbol.image(SymbolUse(.magnifyingglass, 17.5))
        find.setVoiceOverLabel(L10n.menuFindInConversation())
        find.action = FabricMenuAction.findInConversation.selector
        more.image = Self.verticalEllipsis()
        more.toolTip = L10n.headerMore()
        more.setVoiceOverLabel(L10n.headerMore())
        more.target = self
        more.action = #selector(moreClicked(_:))
        callButton.target = self
        callButton.action = #selector(callClicked(_:))
        callButton.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        callChevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 10.5, .semibold))
        callChevron.toolTip = L10n.headerCallOptions()
        callChevron.setVoiceOverLabel(L10n.headerCallOptions())
        callChevron.target = self
        callChevron.action = #selector(callMenuClicked(_:))
        callDivider.wantsLayer = true
        callDivider.isHidden = true
        callDivider.setAccessibilityElement(false)
        callFill.wantsLayer = true
        callFill.layer?.cornerCurve = .continuous
        callFill.isHidden = true
        // C35: a hovered button shows `rowHover`; over the Join pill and the green in-call button the box's own hover is
        // under their fill, so the fill carries it, under the glyphs.
        callFillHover.isHidden = true
        callFillHover.cornerCurve = .continuous
        callFill.layer?.addSublayer(callFillHover)
        callBox.onHoverChanged = { [weak self] _ in
            self?.refreshCallFillHover()
        }
        titleHover.wantsLayer = true
        titleHover.layer?.cornerRadius = 6
        titleHover.isHidden = true
        titleButton.hovered = { [weak self] over in
            self?.titleHover.isHidden = !over
        }
        for box in [facepileBox, callBox] {
            box.cornerRadius = Self.buttonRadius
        }
        seal.image = FabricSymbol.image(SymbolUse(.checkmarkSealFill, 13))
        seal.imageScaling = .scaleNone
        seal.setVoiceOverRole(.image)
        seal.isHidden = true
        for view in [star, titleHover, kindGlyph, kindMark, kindAvatar, name, chevron, titleButton, seal, badge, topic, facepileBox, callBox, bell, find, more]
            as [NSView]
        {
            addSubview(view)
        }
        let facepileInner = NSView()
        facepileInner.addSubview(memberCount)
        facepileInner.addSubview(facepileButton)
        facepileBox.contentView = facepileInner
        let callInner = NSView()
        callInner.addSubview(callFill)
        callAvatar.isHidden = true
        callAvatar.setAccessibilityElement(false)
        callAvatar.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(callAvatarClicked(_:))))
        callInner.addSubview(callAvatar)
        joinGlyph.image = SlackGlyph.headphones.image(width: Self.inCallGlyph, label: "")
        joinGlyph.imageScaling = .scaleNone
        joinCount.font = FabricFont.font(size: 15, weight: .regular, design: .standard)
        for part in [joinGlyph, joinCount] as [NSView] {
            part.isHidden = true
            part.hideFromVoiceOver()
            callInner.addSubview(part)
        }
        callInner.addSubview(callButton)
        callInner.addSubview(callDivider)
        callInner.addSubview(callChevron)
        callBox.contentView = callInner
        for (button, tab) in zip(tabs, HeaderTab.allCases) {
            button.isBordered = false
            button.title = tab.label
            button.font = FabricFont.font(.headerTab)
            button.imagePosition = .imageLeading
            button.setVoiceOverRole(.radioButton)
            button.setVoiceOverLabel(tab.label)
            button.target = self
            button.action = #selector(tabClicked(_:))
            addSubview(button)
        }
        hairline.wantsLayer = true
        hairline.identifier = ShellIdentifier.headerHairline
        addSubview(hairline)
        // Over the hairline, which it covers where the tab is selected.
        addSubview(underline)
        observeOptions()
    }

    /// Headers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Cancels the display options' observation.
    isolated deinit {
        optionsRegistration?.cancel()
    }

    /// Follows `options`: every colour again at each change.
    private func observeOptions() {
        optionsRegistration?.cancel()
        optionsRegistration = options.observe { [weak self] _ in
            self?.refreshColours()
        }
        refreshColours()
    }

    /// The contrast the header's colours resolve at.
    private var contrast: ContrastSetting {
        options.options.contrast
    }

    /// The colour of `role` at the header's contrast.
    private func roleColour(_ role: ColourRole) -> NSColor {
        FabricColor.color(.fixed(role), contrast: contrast)
    }

    /// The colour of the theme's `role` at the header's contrast.
    private func roleColour(_ role: ThemeColourRole) -> NSColor {
        FabricColor.color(.theme(role), contrast: contrast)
    }

    /// Top-left coordinates, as C35 states its places.
    override package var isFlipped: Bool {
        true
    }

    /// The direction changed: every part takes the mirrored place, each tab drawing its symbol at its leading end.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            tabs.forEach { $0.userInterfaceLayoutDirection = self.userInterfaceLayoutDirection }
            needsLayout = true
        }
    }

    /// The parts the header places on its title and tab rows, each measured from its leading edge.
    private var parts: [NSView] {
        [star, titleHover, kindGlyph, kindMark, kindAvatar, name, chevron, titleButton, seal, badge, topic, facepileBox, callBox, bell, find, more, underline] + tabs
    }

    /// The verified seal's box: the 13 pt `checkmark.seal.fill` (3.14.1) with its stroke.
    static let sealSide: CGFloat = 15

    /// Slack's kebab: `ellipsis` at 16 pt, turned upright (SF Symbols has no vertical ellipsis).
    package static func verticalEllipsis() -> NSImage? {
        guard let dots = FabricSymbol.image(SymbolUse(.ellipsis, 16, .bold)) else {
            return nil
        }
        let size = NSSize(width: dots.size.height, height: dots.size.width)
        let upright = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: .pi / 2)
            dots.draw(in: CGRect(x: -dots.size.width / 2, y: -dots.size.height / 2, width: dots.size.width, height: dots.size.height))
            return true
        }
        upright.isTemplate = true
        return upright
    }

    /// Shows `content`; another conversation than the one shown, or a header offering only Messages, selects the
    /// Messages tab (3.7.3).
    package func show(_ content: ConversationHeaderContent) {
        let previous = self.content
        self.content = content
        if (previous?.conversation != content.conversation || content.tabs == .messagesOnly), selectedTab != .messages {
            selectedTab = .messages
            onTab(.messages)
        }
        name.stringValue = content.name
        topic.stringValue = content.topic.map(Self.oneLine) ?? ""
        topic.toolTip = content.topic
        setAccessibilityValue(content.name)
        titleButton.setVoiceOverLabel(content.name)
        nameHeading.setAccessibilityLabel(content.name)
        readTitle(asHeading: content.details != .offered)
        seal.isHidden = content.verifiedPerson == nil
        seal.toolTip = content.verifiedPerson.map { L10n.trustPersonVerified(name: UserText($0)) }
        seal.setVoiceOverLabel(seal.toolTip)
        needsLayout = true
        switch content.kind {
        case .publicRoom:
            kindGlyph.image = nil
        case .privateRoom:
            kindGlyph.image = SlackGlyph.padlock.image(label: "")
        case .person(let avatar):
            kindAvatar.mark = content.kindPresence.map(AvatarMark.presence) ?? .none
            kindAvatar.show(avatar)
        }
        switch content.star {
        case .absent:
            star.image = nil
        case .off:
            star.image = FabricSymbol.image(SymbolUse(.star, 16))
            star.toolTip = L10n.headerAddToFavourites()
        case .on:
            star.image = FabricSymbol.image(SymbolUse(.starFill, 16))
            star.toolTip = L10n.headerRemoveFromFavourites()
        }
        star.setVoiceOverLabel(star.toolTip)
        switch content.alerts {
        case .absent: bell.image = nil
        case .alerting: bell.image = FabricSymbol.image(SymbolUse(.bell, 17))
        case .hidden: bell.image = FabricSymbol.image(SymbolUse(.bellSlash, 17))
        }
        if previous?.members != content.members {
            facepile?.removeFromSuperview()
            facepile = nil
            if let members = content.members {
                let pile = FacepileView(members: Array(members.faces.prefix(FacepileView.maximum)))
                facepileSize = pile.frame.size
                facepileBox.contentView?.addSubview(pile)
                facepileBox.contentView?.addSubview(facepileButton, positioned: .above, relativeTo: nil)
                facepile = pile
                memberCount.stringValue = members.count.formatted(.number.notation(members.count > 9_999 ? .compactName : .automatic))
                let label = members.asked > 0
                    ? L10n.headerMemberCountWithRequests(count: members.count, asked: members.asked) : L10n.headerMemberCount(count: members.count)
                facepileBox.setAccessibilityLabel(label)
                facepileButton.setVoiceOverLabel(label)
                facepileButton.toolTip = label
            }
        }
        showCall(content)
        needsLayout = true
        refreshColours()
    }

    /// The call split button's segments for the content's call state (3.25.1): Slack's headphones, as its huddle
    /// button starts a call with audio.
    private func showCall(_ content: ConversationHeaderContent) {
        callButton.title = ""
        callButton.imagePosition = .imageOnly
        switch content.call {
        case .hidden:
            break
        case .menu(let enablement):
            callButton.image = SlackGlyph.headphones.image(label: L10n.toolbarVoiceCall())
            let tooltip = content.callPeer.map { L10n.headerStartVoiceCall(person: UserText($0)) } ?? L10n.toolbarVoiceCall()
            callButton.toolTip = tooltip
            callButton.setVoiceOverLabel(tooltip)
            callButton.isEnabled = enablement == .enabled
            callChevron.isEnabled = enablement == .enabled
        case .join(let join):
            switch join.purpose {
            case .answer:
                // Slack's Join pill: the caller's avatar, the headphones and how many are in the call (the caller),
                // drawn by the pill's own views under the call segment, which takes the clicks.
                callButton.image = nil
                joinCount.stringValue = 1.formatted()
                callButton.toolTip = L10n.headerJoinCall()
                callButton.setVoiceOverLabel(L10n.headerJoinCall())
                callAvatar.show(Self.callerFace(of: content))
            case .showCall:
                // Slack's huddle button draws its outlined headphones while the call runs (`huddles/038`), as every
                // call surface does, their ink 20 pt.
                callButton.image = SlackGlyph.headphones.image(width: Self.inCallGlyph, label: "")
                callButton.toolTip = L10n.headerShowCall()
                callButton.setVoiceOverLabel(L10n.headerShowCall())
            }
            callButton.isEnabled = join.enablement == .enabled
            // The Join pill draws Slack's chevron (`huddles/039`), but it opens nothing: the call menu holds only the
            // placing items, each disabled while a call rings (3.25.1's table), and answering is the pill's one action.
            // So the chevron is disabled while the call rings, online and offline, and draws as a disabled control.
            callChevron.isEnabled = join.purpose == .showCall
        }
        let pill = Self.isJoinPill(content.call)
        for part in [callAvatar, joinGlyph, joinCount] as [NSView] {
            part.isHidden = !pill
        }
    }

    /// The Join pill's avatar: the face of the person the call rings from, the conversation's other member; in a
    /// one-to-one conversation without that fact, the person the header shows; otherwise a default avatar, never the
    /// face a previous conversation's pill drew.
    static func callerFace(of content: ConversationHeaderContent) -> AvatarContent {
        if let face = content.callPeerFace {
            return face
        }
        if case .person(let avatar) = content.kind {
            return avatar
        }
        // The person is not known yet: the neutral tile, never a colour from the conversation that would change.
        return content.callPeer.flatMap { try? UserId($0) }.map { .defaultAvatar(userID: $0) } ?? .personNotKnown
    }

    /// The ink of `label`'s text, from its leading to its trailing edge, in the label's coordinates: the glyphs' image
    /// bounds from where the label's cell draws the text, its inset the half of the cell's padding round the text, so
    /// the Join pill spaces its count by ink, as Slack's was measured.
    package static func countInk(of label: NSTextField) -> (minX: CGFloat, maxX: CGFloat) {
        let text = label.attributedStringValue
        let line = CTLineCreateWithAttributedString(text)
        let origin = ((label.cell?.cellSize.width ?? 0) - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))) / 2
        let ink = CTLineGetImageBounds(line, nil)
        return (origin + ink.minX, origin + ink.maxX)
    }

    /// Whether `call` draws Slack's Join pill: the call rings for the user.
    static func isJoinPill(_ call: CallToolbarItem) -> Bool {
        if case .join(let join) = call, join.purpose == .answer {
            return true
        }
        return false
    }

    /// Places every part by Slack's channel header geometry (C35), left to right, then mirrors the parts in a
    /// right-to-left language.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let centre = Self.titleRow / 2
        guard let content else {
            return
        }
        mirrored.begin(parts)
        defer {
            mirrored.end(parts, LayoutMirror(self))
            // VoiceOver can revisit the title group directly after layout without asking the header for it again.
            if titleGroup != nil {
                _ = accessibilityChildren()
            }
        }
        let side = Self.buttonSide
        var x = FabricMetric[.headerLeading]
        let isPerson: Bool
        if case .person = content.kind { isPerson = true } else { isPerson = false }
        star.isHidden = content.star == .absent || isPerson
        // A held place lays the star out without drawing it, so the kind and the name stand where they will.
        if !isPerson, !star.isHidden || content.held.star {
            star.frame = CGRect(x: x, y: centre - side / 2, width: side, height: side)
            x = star.frame.maxX + FabricMetric[.headerKindGap]
        } else if isPerson {
            x += 2
        }
        kindGlyph.isHidden = content.kind != .privateRoom
        kindMark.isHidden = content.kind != .publicRoom
        kindAvatar.isHidden = !isPerson
        if content.name.isEmpty {
            // A conversation not named yet (its facts are being read and the list does not show it) shows no kind either.
            for part in [kindGlyph, kindMark, kindAvatar] as [NSView] {
                part.isHidden = true
            }
        }
        let kindView: NSView
        let nameGap: CGFloat
        switch content.kind {
        case .publicRoom:
            kindMark.sizeToFit()
            kindView = kindMark
            kindMark.frame = CGRect(x: x, y: (centre - kindMark.frame.height / 2).rounded(), width: kindMark.frame.width, height: kindMark.frame.height)
            nameGap = FabricMetric[.headerNameGap] - 4
        case .privateRoom:
            kindView = kindGlyph
            let padlock = SlackGlyph.padlock.size
            kindGlyph.frame = CGRect(x: x, y: centre - padlock.height / 2, width: padlock.width, height: padlock.height)
            nameGap = Self.padlockToName - nameInk()
        case .person:
            kindView = kindAvatar
            kindAvatar.frame = CGRect(x: x, y: (centre - kindAvatar.side / 2).rounded(), width: kindAvatar.side, height: kindAvatar.side)
            nameGap = Self.avatarToName - nameInk()
        }
        let titleStart = kindView.frame.minX
        x = kindView.frame.maxX + nameGap
        let trailingStart = layoutTrailing(width: width, centre: centre)
        let offersDetails = content.details == .offered
        name.sizeToFit()
        let chevronRoom = offersDetails ? Self.nameToChevron + chevronInk.width : 0
        let room = trailingStart - x - chevronRoom - 12
        let badgeWidth = badge.fittingWidth + FabricMetric[.headerBadgeGap]
        // The seal never hides while it applies (3.14.5): the name gives up its room first.
        seal.isHidden = content.verifiedPerson == nil
        let sealWidth = seal.isHidden ? 0 : Self.sealSide + FabricMetric[.headerBadgeGap]
        // The badge is decided before the name takes its room: it shows only where it leaves the name its whole width or
        // at least 120 pt, so a narrow header (the thread card open, a result beside the search results) drops the badge
        // rather than truncating the name for a badge it would then hide.
        badge.isHidden = !content.notEncrypted || room - sealWidth - badgeWidth < min(name.frame.width, 120)
        let nameRoom = (badge.isHidden ? room : room - badgeWidth) - sealWidth
        let nameWidth = max(min(name.frame.width, nameRoom), min(name.frame.width, 120))
        name.frame = CGRect(x: x, y: (centre - name.frame.height / 2).rounded(), width: nameWidth, height: name.frame.height)
        let nameInkEnd = nameInkEnd()
        chevron.isHidden = !offersDetails
        if let image = chevron.image {
            // The ink's left edge `nameToChevron` after the name's ink (on a pixel), its middle 1 pt under the title row's.
            let inkTop = image.size.height - chevronInk.maxY
            chevron.frame = CGRect(
                x: ((nameInkEnd + Self.nameToChevron - chevronInk.minX) * 2).rounded() / 2, y: (centre + 0.75 - chevronInk.height / 2 - inkTop).rounded(),
                width: image.size.width, height: image.size.height)
        }
        x = offersDetails ? chevron.frame.minX + chevronInk.maxX : nameInkEnd
        titleButton.isHidden = !offersDetails
        readTitle(asHeading: !offersDetails)
        titleButton.frame = CGRect(x: titleStart - 4, y: centre - 15, width: x - titleStart + 8, height: 30)
        titleHover.frame = titleButton.frame
        if !offersDetails {
            titleHover.isHidden = true
        }
        if !seal.isHidden {
            x += FabricMetric[.headerBadgeGap]
            seal.frame = CGRect(x: x, y: (centre - Self.sealSide / 2).rounded(), width: Self.sealSide, height: Self.sealSide)
            x = seal.frame.maxX
        }
        if !badge.isHidden {
            x += FabricMetric[.headerBadgeGap]
            badge.frame = CGRect(x: x, y: centre - 10, width: badge.fittingWidth, height: 20)
            x = badge.frame.maxX
        }
        layoutTopic(after: x, before: trailingStart, cardWidth: width)
        layoutTabs(content: content, width: width)
        hairline.frame = CGRect(x: 0, y: Self.height - 1, width: width, height: 1)
    }

    /// How far the name's ink starts after its field's leading edge: the 2 pt a label's cell lays its text in by (its
    /// line fragment padding, which no cell rectangle reports) and the first letter's side bearing.
    private func nameInk() -> CGFloat {
        Self.inkStart(of: name)
    }

    /// How far `field`'s ink starts after its leading edge, as `nameInk()` measures the name's: the first letter's ink
    /// alone (a string with spaces reports its device bounds from the line's origin).
    private static func inkStart(of field: NSTextField) -> CGFloat {
        let text = field.attributedStringValue
        guard text.length > 0 else {
            return 0
        }
        let first = (text.string as NSString).rangeOfComposedCharacterSequence(at: 0)
        return 2 + max(HeaderTabCell.ink(of: text.attributedSubstring(from: first)).start, 0)
    }

    /// Where the name's ink ends in the header: its last letter's, or the field's text end when the name is truncated.
    private func nameInkEnd() -> CGFloat {
        let text = name.attributedStringValue
        guard text.length > 0 else {
            return name.frame.minX
        }
        let ink = HeaderTabCell.ink(of: text)
        return min(name.frame.minX + 2 + ink.start + ink.width, name.frame.maxX - 2)
    }

    /// `text` on one line, as Slack's header shows a topic: each run of line breaks and the spaces around it becomes one
    /// space (a topic's text may hold line breaks, `m.room.topic`); the tooltip keeps the text as written.
    package static func oneLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else {
            return text
        }
        return text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The topic (3.7.1 item 6) as Slack's channel-header/004 and /005 place it: its ink `headerTopicGap` after `start`
    /// (the chevron's ink or the badge), on the name's baseline, truncated `headerTopicGap` before `end` (the trailing
    /// buttons); left out while the card is under 600 pt, the conversation has no topic, or less than `topicMinimum`
    /// is left for it.
    private func layoutTopic(after start: CGFloat, before end: CGFloat, cardWidth: CGFloat) {
        let gap = FabricMetric[.headerTopicGap]
        topic.sizeToFit()
        let leading = start + gap - Self.inkStart(of: topic)
        let room = end - gap - leading
        topic.isHidden = cardWidth < 600 || topic.stringValue.isEmpty || room < Self.topicMinimum
        guard !topic.isHidden else {
            return
        }
        let baseline = name.frame.minY + name.firstBaselineOffsetFromTop
        topic.frame = CGRect(
            x: (leading * 2).rounded() / 2, y: (baseline - topic.firstBaselineOffsetFromTop).rounded(), width: min(topic.frame.width, room).rounded(.down),
            height: topic.frame.height)
    }

    /// Lays the trailing buttons out from the trailing edge: More's glyph centred 25 pt from it, Find 9 pt before More,
    /// then the bell, the call split button and the facepile 9 pt apart, each centred on the title row; returns the
    /// leading edge of the first one. Every button is a whole number of points wide at a whole point.
    private func layoutTrailing(width: CGFloat, centre: CGFloat) -> CGFloat {
        let side = Self.buttonSide
        let gap = FabricMetric[.headerCapsuleGap]
        let top = (centre - side / 2).rounded()
        more.frame = CGRect(x: width - FabricMetric[.headerTrailing] - trailingReserve - side, y: top, width: side, height: side)
        bell.isHidden = bell.image == nil
        find.isHidden = !(content?.find ?? true)
        let call = content?.call ?? .hidden
        callBox.isHidden = call == .hidden
        facepileBox.isHidden = facepile == nil
        var buttons: [(NSView, CGFloat, CGFloat)] = []
        if let facepile {
            memberCount.sizeToFit()
            let pile = facepileSize
            let countWidth = memberCount.frame.width.rounded(.up)
            let boxWidth = (5 + pile.width + 6 + countWidth + 9).rounded(.up)
            facepile.frame = CGRect(x: 5, y: ((side - pile.height) / 2).rounded(), width: pile.width, height: pile.height)
            memberCount.frame = CGRect(x: 5 + pile.width + 6, y: ((side - memberCount.frame.height) / 2).rounded(), width: countWidth, height: memberCount.frame.height)
            facepileButton.frame = CGRect(x: 0, y: 0, width: boxWidth, height: side)
            LayoutMirror(width: boxWidth, direction: userInterfaceLayoutDirection).apply(to: [facepile, memberCount, facepileButton])
            buttons.append((facepileBox, boxWidth, side))
        }
        callFill.isHidden = true
        callDivider.isHidden = true
        if !callBox.isHidden {
            buttons.append(layoutCall(call))
        }
        if !bell.isHidden || content?.held.bell == true {
            buttons.append((bell, side, side))
        }
        if !find.isHidden {
            buttons.append((find, side, side))
        }
        let total = buttons.reduce(0) { $0 + $1.1 } + gap * CGFloat(max(buttons.count - 1, 0))
        var x = (buttons.isEmpty ? more.frame.minX : more.frame.minX - 9) - total
        let start = x
        for (button, buttonWidth, buttonHeight) in buttons {
            button.frame = CGRect(x: x, y: top + ((side - buttonHeight) / 2).rounded(), width: buttonWidth, height: buttonHeight)
            x += buttonWidth + gap
        }
        return buttons.isEmpty ? more.frame.minX : start
    }

    /// Lays the call split button's segments out for `call` and returns its box with the box's size.
    private func layoutCall(_ call: CallToolbarItem) -> (NSView, CGFloat, CGFloat) {
        let side = Self.buttonSide
        switch call {
        case .join(let join):
            // Slack's green huddle button (`huddles/038`): a 32 pt rounded rectangle of radius 8, standing 2 pt past
            // the outlined buttons above and below on their centre line. In call it is 68 pt wide: the headphones in its
            // 42 pt main segment, a hairline, the chevron in the 25 pt after it; Join is the headphones and the word.
            let tall = Self.inCallHeight
            let buttonWidth: CGFloat
            if join.purpose == .answer {
                // Slack's Join pill (`huddles/039`), measured ink to ink: 12 pt in, the caller's 24 pt avatar, 11 pt,
                // the 20 pt headphones, 8 pt, the count, 11 pt, a hairline, then the chevron's 24 pt segment.
                let avatarX = Self.joinPadding
                callAvatar.frame = CGRect(x: avatarX, y: ((tall - Self.joinAvatar) / 2).rounded(), width: Self.joinAvatar, height: Self.joinAvatar)
                let glyph = joinGlyph.image?.size ?? .zero
                joinGlyph.frame = CGRect(
                    x: avatarX + Self.joinAvatar + Self.joinAvatarGap, y: ((tall - glyph.height) / 2).rounded(), width: glyph.width, height: glyph.height)
                joinCount.sizeToFit()
                let count = Self.countInk(of: joinCount)
                let countX = (joinGlyph.frame.maxX + Self.joinGlyphToCount - count.minX).rounded()
                joinCount.frame = CGRect(x: countX, y: ((tall - joinCount.frame.height) / 2).rounded(), width: joinCount.frame.width, height: joinCount.frame.height)
                let mainEnd = (countX + count.maxX + Self.joinCountGap).rounded()
                // The call segment spans the pill up to its hairline, over the avatar, the headphones and the count,
                // so a click anywhere on them answers.
                callButton.frame = CGRect(x: 0, y: 0, width: mainEnd, height: tall)
                callDivider.frame = CGRect(x: mainEnd, y: 5, width: 1, height: tall - 10)
                callDivider.isHidden = false
                buttonWidth = mainEnd + 1 + Self.joinChevron
                callChevron.frame = CGRect(x: mainEnd + 1, y: 0, width: Self.joinChevron, height: tall)
                callChevron.isHidden = false
            } else {
                buttonWidth = Self.inCallWidth
                callButton.frame = CGRect(x: 0, y: 0, width: Self.inCallMain, height: tall)
                callDivider.frame = CGRect(x: Self.inCallMain, y: 4, width: 1, height: tall - 8)
                callDivider.isHidden = false
                callChevron.frame = CGRect(x: Self.inCallMain + 1, y: 0, width: buttonWidth - Self.inCallMain - 1, height: tall)
                callChevron.isHidden = false
            }
            // The fill draws the button, edge included: the box draws no edge of its own round it.
            callBox.cornerRadius = Self.inCallRadius
            callBox.drawsEdge = false
            callFill.isHidden = false
            callFill.frame = CGRect(x: 0, y: 0, width: buttonWidth, height: tall)
            callFill.layer?.cornerRadius = Self.inCallRadius
            callFillHover.frame = callFill.bounds
            callFillHover.cornerRadius = Self.inCallRadius
            callButton.ringRadius = Self.inCallRadius
            let pill: [NSView] = join.purpose == .answer ? [callAvatar, joinGlyph, joinCount] : []
            LayoutMirror(width: buttonWidth, direction: userInterfaceLayoutDirection).apply(to: pill + [callButton, callDivider, callChevron, callFill])
            return (callBox, buttonWidth, tall)
        case .menu, .hidden:
            // Slack's outlined huddle button (owner/02): the headphones in the 37 pt main segment, a 1 pt rule in the
            // edge's colour 5 pt from the top and bottom, the chevron in the 20 pt after it.
            callChevron.isHidden = false
            callBox.cornerRadius = Self.buttonRadius
            callBox.drawsEdge = true
            callButton.ringRadius = Self.buttonRadius
            callButton.frame = CGRect(x: 0, y: 0, width: Self.callMain, height: side)
            callDivider.isHidden = false
            callDivider.frame = CGRect(x: Self.callMain, y: 5, width: 1, height: side - 10)
            callChevron.frame = CGRect(x: Self.callMain + 1, y: 0, width: Self.callChevronWidth, height: side)
            let buttonWidth = callChevron.frame.maxX
            LayoutMirror(width: buttonWidth, direction: userInterfaceLayoutDirection).apply(to: [callButton, callDivider, callChevron])
            return (callBox, buttonWidth, side)
        }
    }

    /// Lays the tab row out as Slack's (channel-header/009): the first symbol's ink 25 pt from the leading edge, its
    /// label's ink 6 pt after it, 22 pt from one label's ink to the next symbol's, the labels centred 18 pt above the
    /// hairline, and the selected tab's 2 pt underline over the hairline, their bottom edges meeting, its top 12 pt
    /// under the labels' baseline (owner/02), reaching 8.5 pt past its symbol's ink and its label's. Each tab button is
    /// exactly as wide as its ink.
    private func layoutTabs(content: ConversationHeaderContent, width: CGFloat) {
        var x = Self.firstTabInk
        let labelCentre = Self.height - 1 - Self.tabCentreAboveHairline
        var underlined = false
        for (button, tab) in zip(tabs, HeaderTab.allCases) {
            let shown = shows(tab)
            button.isHidden = !shown
            guard shown else {
                continue
            }
            let selected = tab == selectedTab
            (button as? HeaderTabButton)?.glyph = tab.glyph(selected: selected)
            button.sizeToFit()
            button.frame = CGRect(x: x, y: (labelCentre - button.frame.height / 2).rounded(), width: button.frame.width, height: button.frame.height)
            button.setVoiceOverValue(selected)
            if selected {
                underlined = true
                underline.frame = CGRect(
                    x: button.frame.minX - Self.underlineOverhang, y: Self.height - Self.underlineHeight, width: button.frame.width + Self.underlineOverhang * 2,
                    height: Self.underlineHeight)
            }
            x = button.frame.maxX + Self.tabPitchGap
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
            name.textColor = roleColour(.nameText)
            topic.textColor = roleColour(.headerSecondary)
            kindMark.textColor = roleColour(.nameText)
            kindGlyph.contentTintColor = roleColour(.nameText)
            chevron.contentTintColor = roleColour(.nameText)
            star.contentTintColor = content?.star == .on ? roleColour(.favouriteStar) : roleColour(.bodyText)
            memberCount.textColor = roleColour(.headerGlyph)
            for button in [bell, find, callChevron, more] {
                button.contentTintColor = roleColour(.headerGlyph)
            }
            callDivider.layer?.backgroundColor = roleColour(.headerButtonEdge).cgColor
            callFill.layer?.borderWidth = 0
            switch content?.call {
            case .join(let join) where join.purpose == .answer:
                // Slack's Join pill while the call rings for the user (`huddles/039`): mint with a 1 pt green edge and a
                // green hairline, the headphones, the count and the chevron in its dark green ink, the chevron at full
                // ink although it offers nothing while the call rings.
                let ink = roleColour(.callRingPillInk)
                let edge = roleColour(.callRingPillEdge)
                callFill.layer?.backgroundColor = roleColour(.callRingPill).cgColor
                callFill.layer?.borderColor = edge.cgColor
                callFill.layer?.borderWidth = 1
                callDivider.layer?.backgroundColor = edge.cgColor
                joinGlyph.contentTintColor = ink
                joinCount.textColor = ink
                callChevron.contentTintColor = ink
                (callChevron.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
                callChevron.image = FabricSymbol.image(SymbolUse(.chevronDown, Self.inCallChevron, .semibold))
            case .join:
                (callChevron.cell as? NSButtonCell)?.imageDimsWhenDisabled = true
                // Slack fills its huddle button green with a white glyph and chevron while the call runs, and parts the
                // two with a darker hairline.
                let green = roleColour(.callActive)
                callFill.layer?.backgroundColor = green.cgColor
                callDivider.layer?.backgroundColor = (green.blended(withFraction: 0.12, of: .black) ?? green).cgColor
                callButton.contentTintColor = roleColour(.onPrimary)
                callChevron.contentTintColor = roleColour(.onPrimary)
                callChevron.image = FabricSymbol.image(SymbolUse(.chevronDown, Self.inCallChevron, .semibold))
                callButton.attributedTitle = NSAttributedString(
                    string: callButton.title,
                    attributes: [.font: FabricFont.font(size: 13, weight: .semibold, design: .standard), .foregroundColor: roleColour(.onPrimary)])
            case .menu, .hidden, .none:
                (callChevron.cell as? NSButtonCell)?.imageDimsWhenDisabled = true
                callButton.contentTintColor = roleColour(.headerGlyph)
                callChevron.image = FabricSymbol.image(SymbolUse(.chevronDown, 10.5, .semibold))
            }
            // An unselected tab draws in the selected ink while hovered (C35: `metaText`, `bodyText` on hover).
            for button in tabs {
                (button as? HeaderTabButton)?.hoverInk = roleColour(.nameText)
            }
            for (button, tab) in zip(tabs, HeaderTab.allCases) {
                let selected = tab == selectedTab
                let colour = selected ? roleColour(.nameText) : roleColour(.headerGlyph)
                let font = FabricFont.font(.headerTab)
                button.contentTintColor = colour
                let title = NSMutableAttributedString(string: tab.label, attributes: [.font: font, .foregroundColor: colour])
                let count = tab == .pins ? pinCount.flatMap { $0 > 0 ? $0 : nil } : nil
                if let count {
                    // The count after the label, 4 pt from it, in its own face (3.7.3).
                    title.append(
                        NSAttributedString(
                            string: "\u{2009}\(count.formatted(.number.locale(.autoupdatingCurrent)))",
                            attributes: [.font: FabricFont.font(.headerTabCount), .foregroundColor: roleColour(.metaText)]))
                }
                button.attributedTitle = title
                button.setVoiceOverHelp(count.map { $0.formatted(.number.locale(.autoupdatingCurrent)) })
            }
            underline.layer?.backgroundColor = roleColour(.tabUnderline).cgColor
            hairline.layer?.backgroundColor = roleColour(.hairline).cgColor
            titleHover.layer?.backgroundColor = roleColour(.rowHover).cgColor
        }
        for part in [star, bell, find, more] {
            part.contrast = contrast
        }
        facepileBox.contrast = contrast
        callBox.contrast = contrast
        badge.contrast = contrast
        badge.needsDisplay = true
        seal.contentTintColor = roleColour(.accent)
    }

    /// Where no title button reads the name (a preview or an invite), the plain title is the conversation's heading
    /// (3.32.4): one element of the heading role named for the conversation, the field itself, with its cell out of the
    /// tree so VoiceOver reads the name once. Where the title button reads it, the field is not an element.
    private func readTitle(asHeading heading: Bool) {
        name.setVoiceOverRole(heading ? .headingRole : nil)
        name.setVoiceOverLabel(heading ? content?.name : nil)
        name.setAccessibilityElement(heading)
        name.cell?.setAccessibilityElement(false)
        // A click from another app on the call controls only brings Fabric forward; the next one acts, so a click meant
        // to bring the window forward never places, joins or answers a call that everyone in the room sees.
        callButton.refusesFirstClick = true
        callChevron.refusesFirstClick = true
        callChevron.drawsShapedRing = false
        for tab in tabs {
            (tab as? HeaderTabButton)?.row = { [weak self] in
                self?.tabs.compactMap { $0 as? HeaderTabButton } ?? []
            }
        }
        readSelection()
    }

    /// Opens the header menu under `more`.
    @objc private func moreClicked(_ sender: NSButton) {
        headerMenu()?.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// Opens the notification level menu under the bell.
    @objc private func bellClicked(_ sender: NSButton) {
        guard let menu = notificationMenu() else {
            return
        }
        presentMenu(menu, sender)
    }

    /// Opens the call menu under the chevron.
    @objc private func callMenuClicked(_ sender: NSButton) {
        callMenu()?.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    /// The call segment was pressed.
    @objc private func callClicked(_ sender: NSButton) {
        onCall()
    }

    /// The Join pill's avatar was clicked: the call segment's press, while it can be pressed.
    @objc private func callAvatarClicked(_ sender: NSClickGestureRecognizer) {
        guard callButton.isEnabled else {
            return
        }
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

    /// A tab was clicked: it becomes the selected tab, and the window shows its content (`onTab`).
    @objc private func tabClicked(_ sender: NSButton) {
        guard let index = tabs.firstIndex(of: sender) else {
            return
        }
        select(HeaderTab.allCases[index])
    }

    /// Whether the header shows `tab`: Messages always; the others in a joined or held conversation, where the window
    /// serves them.
    package func shows(_ tab: HeaderTab) -> Bool {
        tab == .messages || (content?.tabs == .all && servedTabs.contains(tab))
    }

    /// Selects `tab` where the header shows it.
    package func select(_ tab: HeaderTab) {
        guard shows(tab) else {
            return
        }
        selectedTab = tab
        refreshColours()
        needsLayout = true
        onTab(tab)
    }

    /// The trailing buttons that show, leading to trailing: the facepile and the call split button (Slack's outlined
    /// boxes), the bell and Find; More, after them, is not among them.
    package var trailingButtons: [NSView] {
        [facepileBox, callBox, bell, find].filter { !$0.isHidden }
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

/// One of Slack's two outlined header buttons (C35): the facepile and the call split button. It draws a 1 pt
/// `headerButtonEdge` edge inside its bounds at `cornerRadius` and nothing inside it, so the card's own colour shows
/// through (owner/02: the huddle button's interior is the background's #1A1E24 inside a #2F3234 edge); `rowHover`
/// fills it while the pointer is over it. Its content view fills it.
package final class HeaderButtonBox: NSView, PointerHoverable {
    /// The corner radius of the edge and the hover fill.
    package var cornerRadius: CGFloat = 8 {
        didSet { needsDisplay = true }
    }
    /// Whether the box draws its edge: off while a fill of its content draws the button (the in-call button, the Join
    /// pill).
    package var drawsEdge = true {
        didSet { needsDisplay = true }
    }
    /// The view inside the box, sized to it.
    package var contentView: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            contentView.map(fill)
        }
    }
    /// Whether the pointer is over the box.
    package private(set) var isHovered = false {
        didSet { needsDisplay = true }
    }
    /// The display options' contrast the fill and the edge resolve at (`headerButtonEdge`'s increased-contrast value
    /// under Increase Contrast, 3.7.4).
    package var contrast = ContrastSetting.standard {
        didSet { needsDisplay = true }
    }
    /// The hover: only where the pointer is over the view and a click there would reach it.
    private let pointerHover = PointerHover()
    /// Hears each change of the hover: the header shows it over the call fill, which covers the box's own.
    package var onHoverChanged: (Bool) -> Void = { _ in }
    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        self.isHovered = hovered
        onHoverChanged(hovered)
    }

    /// An empty box.
    init() {
        super.init(frame: .zero)
    }

    /// Boxes are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Puts `view` in the box, filling it as the box resizes.
    private func fill(_ view: NSView) {
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }

    /// Top-left coordinates, as the header's.
    override package var isFlipped: Bool {
        true
    }

    /// The hover fill and the edge, in the box's appearance.
    override package func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: inset, xRadius: max(cornerRadius - 0.5, 0), yRadius: max(cornerRadius - 0.5, 0))
        if isHovered {
            FabricColor.color(.fixed(.rowHover), contrast: contrast).setFill()
            shape.fill()
        }
        if drawsEdge {
            FabricColor.color(.fixed(.headerButtonEdge), contrast: contrast).setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
    }

    /// Follows the pointer over the box's bounds.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerHover.install(on: self)
    }

    /// The edge follows the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A header button drawn as Slack's bare glyph (C35): the star, the bell, Find and More. No bezel, no box and no fill at
/// rest; `rowHover` with 6 pt corners behind the glyph while the pointer is over it.
package final class HeaderGlyphButton: KeyStopButton, PointerHoverable {
    /// Whether the pointer is over the button.
    package private(set) var isHovered = false {
        didSet { refreshHover() }
    }
    /// The display options' contrast the hover fill resolves at.
    package var contrast = ContrastSetting.standard {
        didSet { refreshHover() }
    }
    /// The hover: only where the pointer is over the view and a click there would reach it.
    private let pointerHover = PointerHover()
    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        self.isHovered = hovered
    }

    /// A bare button with no image yet.
    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        title = ""
        wantsLayer = true
        layer?.cornerRadius = FabricMetric[.headerButtonRadius]
        layer?.cornerCurve = .continuous
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The hover fill behind the glyph, in the button's appearance; none at rest or while disabled.
    private func refreshHover() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isHovered && isEnabled ? FabricColor.color(.fixed(.rowHover), contrast: contrast).cgColor : nil
        }
    }

    /// The hover fill follows the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshHover()
    }

    /// Follows the pointer over the button's bounds.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerHover.install(on: self)
    }

}

/// The header's title button (3.7.1 item 4): transparent over the kind, the name and the chevron; it tells the header
/// while the pointer is over it, so the header shows `rowHover` behind them (radius 6).
package final class HeaderTitleButton: KeyStopButton, PointerHoverable {
    /// Called with true when the pointer comes over the button and false when it leaves.
    var hovered: (Bool) -> Void = { _ in }
    /// The hover: only where the pointer is over the view and a click there would reach it.
    private let pointerHover = PointerHover()
    /// Shows or drops the hover look as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        self.hovered(hovered)
    }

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
        pointerHover.install(on: self)
    }

    /// The keyboard focus ring's shape: the button's bounds, which its 6 pt hover fills. A transparent button draws
    /// nothing, so without it the ring has no shape and Full Keyboard Access shows none (3.32.5).
    override package var focusRingMaskBounds: NSRect {
        bounds
    }

    /// Fills the ring's mask: the button's rounded rectangle at the hover's 6 pt corners.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

/// A header button over a drawn shape (the facepile's and the call split button's box, the Join pill, the in-call
/// button): its keyboard focus ring follows that shape, `ringRadius` at the corners, since a transparent button, or one
/// with neither image nor title, gives AppKit no shape to ring (3.32.5). The call controls refuse the first click from
/// another app (`refusesFirstClick`).
package final class HeaderShapedButton: KeyStopButton {
    /// The corner radius of the shape the ring follows.
    package var ringRadius: CGFloat = 8 {
        didSet { noteFocusRingMaskChanged() }
    }
    /// Whether the ring follows the shape; off, AppKit's own ring of the button's image draws (the call chevron).
    package var drawsShapedRing = true {
        didSet { noteFocusRingMaskChanged() }
    }
    /// Whether a click from another app only brings the window forward instead of acting: the call controls (the lead's
    /// decision of 2026-11-13), whose press everyone in the room sees.
    package var refusesFirstClick = false

    /// The keyboard focus ring's shape: the button's bounds.
    override package var focusRingMaskBounds: NSRect {
        drawsShapedRing ? bounds : super.focusRingMaskBounds
    }

    /// Fills the ring's mask: the button's rounded rectangle at `ringRadius`.
    override package func drawFocusRingMask() {
        guard drawsShapedRing else {
            super.drawFocusRingMask()
            return
        }
        NSBezierPath(roundedRect: bounds, xRadius: ringRadius, yRadius: ringRadius).fill()
    }

    /// A call control takes no first click from another app; every other header control keeps AppKit's.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        refusesFirstClick ? false : super.acceptsFirstMouse(for: event)
    }
}

/// The "Not encrypted" badge (C35): a 20 pt capsule in `notEncryptedBadge` with `shield.slash` and the words, and under
/// Increase Contrast a 1 pt `notEncryptedBadgeEdge` inside its outline (3.7.4). Not a button; it never truncates.
final class NotEncryptedBadge: NSView {
    /// The display options' contrast the badge's colours resolve at; Increase Contrast adds the edge.
    var contrast = ContrastSetting.standard {
        didSet { needsDisplay = true }
    }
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
        shield.hideFromVoiceOver()
        words.hideFromVoiceOver()
        addSubview(shield)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(L10n.headerNotEncrypted())
        // C35: the words say what the badge means; VoiceOver reads the badge's own words.
        toolTip = L10n.headerNotEncryptedTooltip()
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

    /// Places the shield and the words from the leading edge (the right one in a right-to-left language).
    override func layout() {
        super.layout()
        words.sizeToFit()
        shield.frame = CGRect(x: 6, y: (bounds.height - 12) / 2, width: 12, height: 12)
        words.frame = CGRect(x: 21, y: (bounds.height - words.frame.height) / 2, width: words.frame.width, height: words.frame.height)
        LayoutMirror(self).apply(to: [shield, words])
    }

    /// Colours in the badge's appearance and contrast, with the Increase Contrast edge.
    override func updateLayer() {
        let appearance = DesignAppearance(effectiveAppearance, contrast: contrast)
        layer?.backgroundColor = FabricColor.resolved(.notEncryptedBadge, in: appearance).color.cgColor
        words.textColor = FabricColor.color(.fixed(.metaText), contrast: contrast)
        shield.contentTintColor = FabricColor.color(.fixed(.metaText), contrast: contrast)
        let edged = FabricColor.draws(.notEncryptedBadgeEdge, in: appearance)
        layer?.borderWidth = edged ? ColourRole.notEncryptedBadgeEdge.strokeWidth(in: appearance) ?? 1 : 0
        layer?.borderColor = edged ? FabricColor.resolved(.notEncryptedBadgeEdge, in: appearance).color.cgColor : nil
    }

    /// The badge draws through its layer.
    override var wantsUpdateLayer: Bool {
        true
    }
}

/// A header tab as Slack draws it: the glyph, 6 pt, then the label, the button exactly as wide as their ink, so the
/// header places each tab's ink where Slack's is. The cell draws the glyph in the tab's tint and the title through
/// AppKit, so the title stays the button's own text.
package final class HeaderTabButton: KeyStopButton, PointerHoverable {
    /// The ink of each glyph a tab has shown, measured once.
    private static var inks: [TabGlyph: InkSpan] = [:]
    /// The hover, by the rule of `receivesClick(at:)` (C35: an unselected tab's ink brightens on hover).
    private let pointerHover = PointerHover()
    /// Whether the pointer is over the tab where a click would reach it.
    package private(set) var isHovered = false {
        didSet {
            if isHovered != oldValue {
                needsDisplay = true
            }
        }
    }
    /// The ink the tab draws in while hovered: the selected tab's, which the header gives.
    package var hoverInk: NSColor? {
        didSet { needsDisplay = true }
    }
    /// Whether this is the selected tab, the tab row's one stop in the key-view loop (3.7.3); the header sets it.
    package var isChosenTab = false

    /// The ink the tab draws its symbol and label in now: the hover ink while hovered, its own tint otherwise.
    package var drawnInk: NSColor? {
        isHovered ? hoverInk ?? contentTintColor : contentTintColor
    }

    /// The pointer came over the tab where a click would reach it, or left it.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// Follows the pointer over the tab's bounds.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerHover.install(on: self)
    }

    /// The tabs are one stop of the key-view loop (3.7.3): only the selected tab takes the focus from Tab and ⇧Tab; ← and
    /// → move it along the row.
    override package var canBecomeKeyView: Bool {
        super.canBecomeKeyView && isChosenTab
    }

    /// ← and → move the focus to the tab beside this one as the row reads on screen; Return and Enter choose the tab, as
    /// Space does.
    override package func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow?: focusNeighbour(towardsLeft: true)
        case .rightArrow?: focusNeighbour(towardsLeft: false)
        case .carriageReturn?, .enter?: performClick(nil)
        default: super.keyDown(with: event)
        }
    }

    /// The tabs of this tab's row, which the header gives.
    package var row: () -> [HeaderTabButton] = { [] }

    /// The tabs of the row that show, left to right on screen.
    package var rowTabs: [HeaderTabButton] {
        row().filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }
    }

    /// The tab beside this one on screen, towards the left or the right; nil at the row's end.
    package func neighbour(towardsLeft left: Bool) -> HeaderTabButton? {
        let row = rowTabs
        guard let index = row.firstIndex(where: { $0 === self }) else {
            return nil
        }
        let next = left ? index - 1 : index + 1
        return row.indices.contains(next) ? row[next] : nil
    }

    /// Moves the keyboard focus to the tab beside this one, if any.
    private func focusNeighbour(towardsLeft left: Bool) {
        guard let next = neighbour(towardsLeft: left), let window = FormKit.window(of: self) else {
            return
        }
        window.makeFirstResponder(next)
    }

    /// The tab's glyph: setting it sets the image and the ink the cell lays out by.
    package internal(set) var glyph: TabGlyph? {
        didSet {
            show(glyph, after: oldValue)
        }
    }

    /// Shows `glyph`, when it is another than `previous`, and gives the cell its ink, measured the first time a tab
    /// shows it (Slack's glyphs are exactly their ink).
    private func show(_ glyph: TabGlyph?, after previous: TabGlyph?) {
        guard let glyph, glyph != previous else {
            return
        }
        let picture: NSImage? =
            switch glyph {
            case .symbol(let symbol): FabricSymbol.image(symbol)
            case .slack(let slack): slack.image(label: "")
            }
        let ink = Self.inks[glyph] ?? picture.flatMap(SymbolInk.bounds(of:)).map { InkSpan(start: $0.minX, width: $0.width) }
            ?? InkSpan(start: 0, width: picture?.size.width ?? 0)
        Self.inks[glyph] = ink
        (cell as? HeaderTabCell)?.ink = ink
        image = picture
    }

    /// A tab with no glyph or title yet.
    init() {
        super.init(frame: .zero)
        cell = HeaderTabCell(textCell: "")
        cell?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        isBordered = false
    }

    /// The direction changed: the cell draws the symbol at the other end.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            cell?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            needsDisplay = true
        }
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// The horizontal extent of an image's ink: where it starts after the image's leading edge, and how wide it is.
struct InkSpan: Equatable {
    /// The ink's start.
    let start: CGFloat
    /// The ink's width.
    let width: CGFloat
}

/// The cell of a header tab: its size is the symbol's ink, the 6 pt gap and the label's ink; it draws the symbol with
/// its ink at the leading edge and the title after the gap, the symbol at the right in a right-to-left language.
final class HeaderTabCell: NSButtonCell {
    /// The symbol's ink to the label's ink.
    static let gap = MetricToken.tabSymbolGap.numbers[0]

    /// The symbol's ink, which the button sets with the symbol.
    var ink = InkSpan(start: 0, width: 0)

    /// The ink of `text` drawn on one line: where its first letter's ink starts after the text origin, and its width.
    /// The text is measured aligned left whatever its paragraph style says: in a right-to-left language a natural
    /// alignment is a right one, which would place the ink at the far end of the measuring box and every frame measured
    /// from it off the header.
    static func ink(of text: NSAttributedString) -> InkSpan {
        let measured = NSMutableAttributedString(attributedString: text)
        let left = NSMutableParagraphStyle()
        left.alignment = .left
        measured.addAttribute(.paragraphStyle, value: left, range: NSRange(location: 0, length: measured.length))
        let bounds = measured.boundingRect(with: CGSize(width: 10_000, height: 100), options: [.usesLineFragmentOrigin, .usesDeviceMetrics])
        return InkSpan(start: bounds.minX, width: bounds.width)
    }

    /// The label's ink.
    private var labelInk: InkSpan {
        Self.ink(of: attributedTitle)
    }

    /// The symbol's ink, the gap and the label's ink, and the taller of the symbol and the label.
    override var cellSize: NSSize {
        NSSize(width: ink.width + Self.gap + labelInk.width, height: max(image?.size.height ?? 0, attributedTitle.size().height).rounded(.up))
    }

    /// The left edge of a box whose ink, starting `ink.start` into it and `ink.width` wide, sits `offset` from `rect`'s
    /// leading edge: from its left edge, or from its right edge in a right-to-left language.
    private func boxX(inkAt offset: CGFloat, _ ink: InkSpan, in rect: NSRect) -> CGFloat {
        let mirror = LayoutMirror(minX: rect.minX, maxX: rect.maxX, direction: userInterfaceLayoutDirection)
        return mirror.x(rect.minX + offset, width: ink.width) - ink.start
    }

    /// The symbol, its ink at the leading edge, centred on the height.
    override func imageRect(forBounds rect: NSRect) -> NSRect {
        guard let image else {
            return .zero
        }
        return NSRect(
            x: boxX(inkAt: 0, ink, in: rect), y: rect.minY + ((rect.height - image.size.height) / 2).rounded(), width: image.size.width,
            height: image.size.height)
    }

    /// The label, its ink the gap after the symbol's ink, centred on the height.
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        let size = attributedTitle.size()
        return NSRect(
            x: boxX(inkAt: ink.width + Self.gap, labelInk, in: rect), y: rect.minY + ((rect.height - size.height) / 2).rounded(), width: size.width,
            height: size.height)
    }

    /// The symbol and the title in the tab's ink: its tint, or the hover ink while the pointer is over it.
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let tab = controlView as? HeaderTabButton
        if let image {
            let tint = tab?.drawnInk ?? (controlView as? NSButton)?.contentTintColor ?? FabricColor.color(.nameText)
            BandSearchField.tinted(image, tint).draw(in: imageRect(forBounds: cellFrame), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        var title = attributedTitle
        if let tab, tab.isHovered, let ink = tab.hoverInk {
            let recoloured = NSMutableAttributedString(attributedString: title)
            recoloured.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: recoloured.length))
            title = recoloured
        }
        title.draw(in: titleRect(forBounds: cellFrame))
    }
}

/// The selected tab's underline: a 2 pt bar with 1 pt corners in `tabUnderline` that takes no clicks, so a click on it
/// reaches what lies under it.
package final class HeaderUnderline: NSView {
    /// An underline.
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = MetricToken.tabUnderlineRadius.numbers[0]
        setAccessibilityElement(false)
    }

    /// Underlines are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Clicks pass through.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
