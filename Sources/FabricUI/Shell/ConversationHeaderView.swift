package import AppKit
package import FabricComponents
package import FabricPresentation
internal import FabricStrings
internal import FabricCore
internal import FabricTextLayout

/// The same destination in the header, text box and file drop target.
/// A namesake's distinguishing address takes priority over the end of the shared name.
nonisolated struct ConversationTitle: Sendable, Hashable {
    let name: String
    let address: RoomListItem.AddressLabel?
    var tail: String?
    /// A group draft must not look like a message to the first name alone.
    var groupSummary: String?

    var visible: String { address.map { name + " · " + $0.text } ?? name }
    var spoken: String { address.map { name + " · " + $0.full } ?? name }
    var distinction: String? { address?.compact ?? tail }

    func fitted(where fits: (String) -> Bool) -> String? {
        if fits(visible) { return visible }
        if let groupSummary { return fits(groupSummary) ? groupSummary : nil }
        if address == nil, let tail, let end = name.range(of: tail, options: .backwards)?.upperBound {
            let lead = String(name.prefix { !$0.isWhitespace })
            let options = [String(name[..<end]) + "…", lead + "… " + tail, String(lead.prefix(3)) + "… " + tail, "…" + tail, tail]
            return options.first(where: fits)
        }
        let suffix = address.map { " · " + $0.compact } ?? ""
        if let address, address.compact != address.text, fits(name + suffix) { return name + suffix }
        let letters = Array(name)
        var low = 1
        var high = letters.count - 1
        var best = 0
        while low <= high {
            let count = (low + high) / 2
            let text = String(letters.prefix(count)).trimmingCharacters(in: .whitespaces) + "…" + suffix
            if fits(text) {
                best = count
                low = count + 1
            } else {
                high = count - 1
            }
        }
        if best > 0 {
            var prefix = letters.prefix(best)
            if address != nil, !letters[best].isWhitespace, let space = prefix.lastIndex(where: \.isWhitespace) {
                prefix = prefix[..<space]
            }
            if address != nil {
                while let last = prefix.last, last.isWhitespace || "·•–—".contains(last) {
                    prefix = prefix.dropLast()
                }
            }
            // A few letters of a shared name say less than the address alone.
            if address == nil || prefix.count >= 4 {
                return String(prefix).trimmingCharacters(in: .whitespaces) + "…" + suffix
            }
        }
        guard let address else { return nil }
        return [address.text, address.compact].first(where: fits)
    }
}

/// What the conversation header shows (DESIGN.md C35, 3.7): the title row's parts and the tab row.
nonisolated package struct ConversationHeaderContent: Sendable, Hashable {
    /// The conversation's name, as the list shows it.
    let title: ConversationTitle
    package var name: String { title.visible }
    /// For two destinations with the same name, keep the distinguishing address
    /// visible when a narrow title cannot fit both pieces.
    package var addressLabel: RoomListItem.AddressLabel? { title.address }
    /// A list of people stays distinguishable at narrow widths by keeping its last name in view.
    package let listsPeople: Bool
    /// The kind mark before the name.
    package let kind: HeaderKind
    /// Who else can join a room that requires membership or approval.
    package let audience: String?
    /// The presence dot on a one-to-one conversation's person (C29): none while offline, unknown, or for a guest.
    package let kindPresence: PresenceMark?
    /// The star, where Add to Favourites is offered.
    package let star: HeaderStar
    /// Whether the "Not encrypted" badge shows (3.14.3's settling rule: only where the room has no encryption).
    package let notEncrypted: Bool
    /// Whether the encryption event is known to be present.
    package let encrypted: Bool
    /// The verified seal after the name (3.14.5): in a one-to-one conversation with a person the account verified, their
    /// name for its tooltip and VoiceOver label; nil everywhere else.
    package let verifiedPerson: String?
    /// The joined members' facepile and count; absent in a one-to-one conversation and a preview.
    package let members: HeaderMembers?
    /// Whether the bell shows, and which (absent for a guest and over a held conversation).
    package let alerts: HeaderAlerts
    /// The tabs: Messages alone for a preview or an invitation, all four otherwise.
    package let tabs: HeaderTabs
    /// Which conversation this is: showing another one selects its Messages tab (3.7.3).
    package let conversation: String
    /// Whether the kind and name form one button that opens the details (absent for a preview or an invite).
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
        name: String, kind: HeaderKind, star: HeaderStar, notEncrypted: Bool, members: HeaderMembers?, alerts: HeaderAlerts,
        tabs: HeaderTabs, conversation: String = "", details: HeaderDetails = .offered, find: Bool = true, call: CallToolbarItem = .hidden,
        callPeer: String? = nil, callPeerFace: AvatarContent? = nil, kindPresence: PresenceMark? = nil, verifiedPerson: String? = nil,
        held: HeaderHeldPlaces = .none, encrypted: Bool = false, audience: String? = nil, listsPeople: Bool = false,
        addressLabel: RoomListItem.AddressLabel? = nil, titleTail: String? = nil
    ) {
        self.held = held
        self.title = ConversationTitle(name: name, address: addressLabel, tail: titleTail.flatMap { name.contains($0) ? $0 : nil })
        self.listsPeople = listsPeople
        self.verifiedPerson = verifiedPerson
        self.kind = kind
        self.audience = audience
        self.kindPresence = kindPresence
        self.star = star
        self.notEncrypted = notEncrypted
        self.encrypted = encrypted
        self.members = members
        self.alerts = alerts
        self.tabs = tabs
        self.conversation = conversation
        self.details = details
        self.find = find
        self.call = call
        self.callPeer = callPeer == name ? title.visible : callPeer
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
    /// The kind and name open details together.
    case offered
    /// Plain text (a preview or an invite).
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
    /// The level is reading and the bell location is reserved.
    case loading
    /// Slack's ringing bell, two short arcs at its shoulders: every message alerts (Slack's "All new posts").
    case ringing
    /// `bell`: the conversation alerts for mentions and keywords (Slack's "Just mentions"), or for a level not read.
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
    /// push-pin (channel-header/001), which SF Symbols has no match for, SF's threads bubbles, and Slack's Files & links.
    package func glyph(selected: Bool) -> TabGlyph {
        switch (self, selected) {
        case (.messages, false): .slack(.messages)
        case (.messages, true): .slack(.messagesFilled)
        case (.threads, false): .symbol(SymbolUse(.bubbleLeftAndTextBubbleRight, 12.5))
        case (.threads, true): .symbol(SymbolUse(.bubbleLeftAndTextBubbleRightFill, 12.5))
        case (.pins, false): .slack(.pin)
        case (.pins, true): .slack(.pinFilled)
        case (.files, false): .outline(.canvasBrowser, side: 16)
        case (.files, true): .outline(.canvasBrowserFilled, side: 16)
        }
    }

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
    /// One of Slack's converted outlines, `side` points square.
    case outline(IconOutline, side: CGFloat)
}

/// The conversation header (DESIGN.md C35) as Slack's channel header draws it: the card's 87 pt header, a 50 pt title
/// row and a 37 pt tab row whose last point is the 1 pt `hairline`.
///
/// The title row holds, from the leading edge, the star as a bare 28 pt button, the kind (a room's "#" in
/// the title's face or Slack's filled 13 x 15 pt padlock 5 pt before the name's ink, a person's 24 pt avatar with
/// presence), the name in 18 pt Black and the privacy badge. The room topic belongs in the introduction.
/// The trailing controls are 6 pt apart
/// (`p-view_header__actions--gap-6px`): the facepile (rooms) and the call split button (where a call can be placed),
/// 28 pt tall with no edge, as Slack's current header draws them (`p-avatar_stack--no-outline`,
/// `p-huddle_channel_header_button__container--polish`), each filling 8 pt corners while hovered and keeping a 1 pt
/// `headerButtonEdge` edge only under Increase Contrast; then the bell and
/// Find as bare 28 pt glyph buttons, and More as a bare vertical ellipsis whose glyph is centred 26 pt from the trailing
/// edge. The
/// buttons' glyphs are Slack's 17 pt (the bell, Find and Slack's outlined headphones) in `headerGlyph`, Slack's grey, as
/// are the member count, More and the unselected tabs. The bell is the one Slack's header gives the level
/// (`notifications-all-new-posts`, `notifications`, `notifications-off`): its ringing bell while every message alerts,
/// the plain bell for mentions and keywords, and `bell.slash` while alerts are hidden. Nothing in the header is glass,
/// as nothing in Slack's header is filled: a hovered button shows `rowHover` behind it.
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
package final class ConversationHeaderView: FlippedProgrammaticView {
    package static let height: CGFloat = 87
    /// The title row's height.
    package static let titleRow: CGFloat = 50
    /// The height of a header with only its title row and hairline: the right card's, as Slack's side pane's.
    package static let titleOnlyHeight = titleRow + 1
    /// A header button's side and the facepile's and call button's height.
    package static let buttonSide: CGFloat = 28
    /// The facepile's and call button's corner radius, which their hover fill takes.
    package static let buttonRadius: CGFloat = 8
    /// The call split button's main segment: Slack's 28 pt Start huddle button.
    package static let callMain: CGFloat = 28
    /// The call split button's chevron segment: Slack's 20 pt More Huddles options button.
    package static let callChevronWidth: CGFloat = 20
    /// The canvas of the title row's Slack glyphs (search and the bell).
    package static let headerGlyph: CGFloat = 20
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
    package static let underlineHeight = FabricMetric.tabUnderline
    /// A person's avatar to the name's ink, as Slack's DM header.
    package static let avatarToName: CGFloat = 8.5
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
    private var optionsRegistration: DisplayOptionsRegistration?
    /// The title and tab rows' parts, mirrored in a right-to-left language.
    private var mirrored = MirroredParts()
    /// Closes a conversation opened from Activity or Search.
    package let closeControl = IconButton(image: nil, tint: .headerIconGlyph, label: "")
    /// Returns from the conversation to the feed that opened it.
    package var onClose: () -> Void = {}
    /// Whether this conversation can be dismissed back to its owning feed.
    package var showsClose: Bool {
        get { !closeControl.isHidden }
        set {
            guard showsClose != newValue else { return }
            closeControl.isHidden = !newValue
            needsLayout = true
        }
    }
    /// Space for the close control beyond the conversation actions.
    package var trailingReserve: CGFloat { showsClose ? Self.buttonSide + 4 : 0 }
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
            showPinCountUnlessHovered()
        }
    }
    /// The count the Pins tab draws now. A count that would widen or narrow Pins while the pointer rests on a tab waits
    /// until the pointer leaves the tabs, so Files never moves under a still pointer (B-21); the tabs stay evenly spaced
    /// by what they show.
    package private(set) var shownPinCount: Int?

    /// Puts Slack's hover cap behind the hovered tab, over the tab row down to the hairline, or hides it.
    private func showTabHover() {
        guard let hovered = tabs.first(where: { ($0 as? HeaderTabButton)?.isHovered == true && !$0.isHidden }) else {
            tabHover.isHidden = true
            return
        }
        let row = Self.height - 1 - 2 * Self.tabCentreAboveHairline - 1
        tabHover.frame = CGRect(
            x: hovered.frame.minX - Self.underlineOverhang, y: row, width: hovered.frame.width + 2 * Self.underlineOverhang,
            height: Self.height - 1 - row)
        tabHover.isHidden = false
    }

    /// Draws `pinCount` now, unless the pointer rests on a tab whose place it would move.
    private func showPinCountUnlessHovered() {
        guard shownPinCount != pinCount, !tabs.contains(where: { ($0 as? HeaderTabButton)?.isHovered == true }) else {
            return
        }
        shownPinCount = pinCount
        refreshColours()
        needsLayout = true
    }
    package private(set) var selectedTab = HeaderTab.messages {
        didSet {
            readSelection()
        }
    }
    /// The gap from the star's button to a person's picture, as Slack's DM header.
    private static let starToAvatar: CGFloat = 7

    /// The star button: a bare glyph, as Slack's.
    package let star = IconButton(image: nil, label: "")
    /// A room's kind glyph: `lock` for a room people must be invited to.
    private let kindGlyph = ConversationHeaderChrome.symbol()
    /// A room's "#", in the title's face.
    private let kindMark = ConversationHeaderChrome.label("#")
    /// A one-to-one conversation's avatar.
    private let kindAvatar = AvatarView(side: 24, surface: .card)
    /// The name.
    private let name = ConversationHeaderChrome.label()
    private let audience = ConversationHeaderChrome.label()
    /// The kind and name as one button that opens the details (3.7.1 item 4), drawn over them.
    package let titleButton = HeaderTitleButton()
    /// The title button's `rowHover` fill, behind the kind and name.
    private let titleHover = ButtonBackgroundView(frame: .zero)
    /// The "Not encrypted" badge.
    private let badge = PrivacyBadgeStyle.make()
    /// The verified seal of a one-to-one conversation's person, first in the badge slot (3.14.5): a picture, so it carries
    /// its words for VoiceOver and as its tooltip.
    package let seal = ConversationHeaderChrome.symbol()
    package let facepileBox = HeaderButtonBox()
    /// The facepile, rebuilt per conversation.
    private var facepile: FacepileView?
    /// The facepile's size as built (its avatars laid side by side, each overlapping the one before).
    private var facepileSize = CGSize.zero
    /// The member count on the facepile.
    private let memberCount = ConversationHeaderChrome.label()
    private let memberGlyph = ConversationHeaderChrome.symbol()
    /// The facepile's transparent full-size button, which opens the members (3.7.2).
    package let facepileButton = HeaderShapedButton()
    /// The call split button's box [D26]; the in-call button and the Join pill fill it with their own colour.
    package let callBox = HeaderButtonBox()
    /// The call segment: Voice Call, Join, or the call under way.
    package let callButton = HeaderShapedButton()
    /// The call button's fill: Slack's green while the conversation's call is under way (`huddles/038`), the glyph and the
    /// chevron white on it; Slack's mint Join pill with its green edge while the call rings for the user (`huddles/039`).
    package let callFill = ButtonBackgroundView(frame: .zero)
    /// Whether `rowHover` shows over the Join pill's or the in-call button's fill now (tests read it).
    package var callFillHoverShown: Bool {
        callBox.isHovered && !callFill.isHidden
    }
    /// The caller's avatar at the Join pill's leading end while the call rings for the user (`huddles/039`).
    package let callAvatar = AvatarView(side: ConversationHeaderView.joinAvatar, surface: .card)
    /// The Join pill's headphones, 20 pt, in the pill's green ink (`huddles/039`); under the call segment, which takes
    /// the clicks.
    package let joinGlyph = ConversationHeaderChrome.symbol()
    /// The Join pill's count of people in the call, the caller: "1" in 15 pt, in the pill's green ink.
    package let joinCount = ConversationHeaderChrome.label()
    /// The 1 pt rule between the call segments, in the box's edge colour as Slack's split button draws it, and the
    /// hairline between the in-call button's headphones and its chevron.
    package let callDivider = ConversationHeaderChrome()
    /// The chevron segment, which opens the call menu.
    package let callChevron = HeaderShapedButton()
    /// The notification level's button: a bare glyph, as Slack's.
    package let bell = IconButton(image: nil, tint: .headerIconGlyph, label: "")
    /// Find in Conversation: a bare glyph, as Slack's.
    package let find = IconButton(image: nil, tint: .headerIconGlyph, label: "")
    /// The header menu: a bare vertical ellipsis.
    package let more = IconButton(image: nil, tint: .headerIconGlyph, label: "")
    /// The tab buttons, in `HeaderTab`'s order.
    package let tabs: [NSButton] = HeaderTab.allCases.map { _ in HeaderTabButton() }
    /// An older page can end hundreds of messages short of the live edge. Give it a
    /// visible way back that never floats over the lines being read.
    private var latestCount: Int?
    private var offersLatest: Bool { latestCount != nil }
    package var onLatest: () -> Void = {}
    /// Only leftover space. The date must never displace a tab or compress a jump.
    private(set) var daySpace = CGRect.zero
    var daySpaceChanged: () -> Void = {}
    package var threadJump: ThreadReplyJump? {
        didSet {
            oldValue?.removeFromSuperview()
            if let threadJump { addSubview(threadJump) }
            needsLayout = true
        }
    }
    private let latest = FormButton(title: L10n.menuJumpToLatest(), style: .plain, font: FormKit.helpFont, ink: .link)
    private let latestIcon = FormButton(title: "", style: .plain, font: FormKit.helpFont, ink: .link)
    private let unread = FormButton(title: "", style: .plain, font: FormKit.helpFont, ink: .link)
    private let unreadIcon = FormButton(title: "", style: .plain, font: FormKit.helpFont, ink: .link)
    private let mention = FormButton(title: "", style: .plain, font: FormKit.helpFont, ink: .link)
    private var unreadCount: Int?
    private var mentionCount = 0
    package var onUnread: () -> Void = {}
    package var onMention: () -> Void = {}

    /// Keep the destination above the transcript, even when the first visible
    /// message is a photo or a sender line that takes the whole width.
    package func offerEarlier(unread count: Int?, mentions: Int) {
        guard count != unreadCount || mentions != mentionCount else { return }
        unreadCount = count
        mentionCount = mentions
        if let count {
            let kind = JumpPillKind.unreadAbove
            let label = kind.label(count)
            unread.title = L10n.a11yUnreadCount(count: count.formatted())
            if let arrow = FabricSymbol.image(kind.symbol) { unread.leadingGlyph = (arrow, 12, 3) }
            unread.setVoiceOverLabel(label)
            unread.setVoiceOverHelp(kind.destination)
            unread.toolTip = kind.destination
            Self.configureCompactJump(unreadIcon, kind: kind, count: count, label: label)
        }
        if mentions > 0 {
            Self.configureCompactJump(mention, kind: .mentionsAbove, count: mentions, label: JumpPillKind.mentionsAbove.label(mentions))
        }
        needsLayout = true
    }

    package func offerLatest(onEarlierPage earlier: Bool, newMessages count: Int) {
        let next = earlier || count > 0 ? count : nil
        guard next != latestCount else { return }
        latestCount = next
        let title = count > 0 ? FloatingJump.newMessages(count: count).label : L10n.menuJumpToLatest()
        latest.title = count > 0 ? L10n.unreadsGroupCount(count: count) : title
        if count > 0, let arrow = FabricSymbol.image(JumpPillKind.newBelow.symbol) {
            latest.leadingGlyph = (arrow, 12, 3)
        } else {
            latest.leadingGlyph = nil
        }
        latest.setVoiceOverLabel(title)
        latest.setVoiceOverHelp(count > 0 ? L10n.menuJumpToLatest() : nil)
        latest.toolTip = L10n.menuJumpToLatest()
        Self.configureCompactJump(latestIcon, kind: .newBelow, count: count, label: title)
        needsLayout = true
    }

    /// The compact jump in both the channel and thread headers keeps the exact count in its spoken label.
    static func configureCompactJump(_ button: FormButton, kind: JumpPillKind, count: Int, label: String) {
        button.title = count > 0 ? (count > 99 ? "99+" : String(count)) : ""
        if let arrow = FabricSymbol.image(kind.symbol) {
            button.leadingGlyph = (arrow, 12, count > 0 ? 3 : 0)
        }
        button.setVoiceOverLabel(label)
        button.setVoiceOverHelp(kind.destination)
        button.toolTip = kind.destination
    }

    /// The selected tab's underline: a view, so it draws over the hairline in every rendering, offscreen included.
    package let underline = HeaderUnderline(radius: FabricMetric.tabUnderlineRadius)
    /// Slack's hover cap behind a hovered tab: the tab row's height, its top corners round.
    private let tabHover = HeaderUnderline(radius: 8)
    private let hairline = ConversationHeaderChrome()
    /// The header menu `more` opens: the window gives it, mirroring the Conversation menu ([D54]).
    package var headerMenu: () -> NSMenu? = { nil }
    /// The call menu the chevron opens: Video Call, Voice Call, a separator and Share My Screen….
    package var callMenu: () -> NSMenu? = { nil }
    /// The notification level menu the bell opens (3.7.2, 3.13.4): the window gives it, the current level checked.
    package var notificationMenu: () -> NSMenu? = { nil }
    /// Shows a menu a header button opens, under the button: Slack's menu card in the app; a test replaces it to read the
    /// menu a press routes to without showing it.
    package var presentMenu: @MainActor (NSMenu, NSView) -> Void = { menu, button in
        MenuCard.show(menu, from: button, placement: .belowTrailing)
    }

    /// Where a header button's menu opens, in the button's coordinates: under it, its trailing edge on the button's
    /// trailing edge, so a menu of the header's trailing controls opens into the window and never hangs past its edge
    /// (A98: the bell's 225 pt menu opened from the bell's leading edge and hung 125 pt over the desktop).
    package static func menuOrigin(menuWidth: CGFloat, under button: NSView) -> CGPoint {
        // A right-to-left menu already opens from the point towards the leading side, into the window.
        let x = button.userInterfaceLayoutDirection == .rightToLeft ? 0 : button.bounds.maxX - menuWidth
        return CGPoint(x: x, y: button.bounds.maxY + 4)
    }
    /// Opens the conversation's details (the title button).
    package var onDetails: () -> Void = {}
    /// Opens the members (the facepile).
    package var onMembers: () -> Void = {}
    /// The call segment's press: places a voice call, answers, or shows the call window, by the button's state.
    package var onCall: () -> Void = {}
    package var onJoinWithCamera: () -> Void = {}
    /// A tab was chosen, or the selection went back to Messages because another conversation is shown: the window shows
    /// the tab's content in place of the message list (3.7.3).
    package var onTab: (HeaderTab) -> Void = { _ in }
    /// A person chose a tab (a click, VoiceOver's press): the window records the choice as a step of its history and
    /// selects it (`select(_:)`); nil selects it at once.
    package var onTabChosen: ((HeaderTab) -> Void)?
    /// The tab drawn and read as chosen.
    package var markedTab: HeaderTab { selectedTab }

    /// Gives each tab its selection for VoiceOver as soon as the selection changes, before the next layout draws it.
    private func readSelection() {
        for (button, tab) in zip(tabs, HeaderTab.allCases) {
            button.setVoiceOverValue(tab == markedTab)
            // The chosen tab is the tab row's one stop in the key-view loop (3.7.3).
            (button as? HeaderTabButton)?.isChosenTab = tab == markedTab
        }
    }

    /// Shows `rowHover` over the Join pill's or the in-call button's fill while the pointer is over the call box.
    private func refreshCallFillHover() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let geometry = InteractionGeometry(radius: Self.inCallRadius, continuous: true)
            let hover = callBox.isHovered ? roleColour(.rowHover) : nil
            switch content?.call {
            case .join(let join) where join.purpose == .answer:
                callFill.show(ButtonBackground(
                    geometry: geometry, fill: roleColour(.callRingPill), overlay: hover,
                    outline: roleColour(.callRingPillEdge), outlineWidth: ConversationHeaderChrome.line))
            case .join:
                callFill.show(ButtonBackground(geometry: geometry, fill: roleColour(.callActive), overlay: hover))
            default:
                break
            }
        }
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
        let keys = ShortcutBindings.shared.shownKeys(for: SearchCallFileShortcuts.findInConversation).first?.display
        find.slackTooltip = SlackTooltip(keys.map { L10n.tooltipSearchInRoom(keys: $0) } ?? L10n.sidebarMenuSearchInRoom())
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
        audience.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
        audience.hideFromVoiceOver()
        audience.isHidden = true
        name.maximumNumberOfLines = 1
        name.clipsToBounds = true
        kindMark.font = FabricFont.font(.headerTitle)
        kindMark.hideFromVoiceOver()
        kindGlyph.hideFromVoiceOver()
        titleButton.target = self
        titleButton.action = #selector(titleClicked(_:))
        memberCount.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        memberCount.hideFromVoiceOver()
        memberGlyph.image = FabricSymbol.image(SymbolUse(.person2, 14, .semibold))
        memberGlyph.hideFromVoiceOver()
        // The bell opens the notification level menu (3.7.2); Hide Alerts is one of its levels, never a press of its own.
        bell.setVoiceOverLabel(L10n.tooltipEditNotifications())
        // Slack's bell only brightens under the pointer, with no plate.
        bell.drawsPlate = false
        bell.target = self
        bell.action = #selector(bellClicked(_:))
        facepileButton.isBordered = false
        facepileButton.isTransparent = true
        facepileButton.title = ""
        facepileButton.target = self
        facepileButton.action = #selector(facepileClicked(_:))
        find.image = IconOutline.search.image(side: Self.headerGlyph)
        find.setVoiceOverLabel(L10n.sidebarMenuSearchInRoom())
        find.action = FabricMenuAction.findInConversation.selector
        more.image = Self.verticalEllipsis()
        more.slackTooltip = SlackTooltip(L10n.tooltipMoreActions())
        more.setVoiceOverLabel(L10n.headerMore())
        more.target = self
        more.action = #selector(moreClicked(_:))
        callButton.target = self
        callButton.action = #selector(callClicked(_:))
        callButton.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        callChevron.target = self
        callChevron.action = #selector(callMenuClicked(_:))
        callDivider.isHidden = true
        callDivider.setAccessibilityElement(false)
        callFill.isHidden = true
        // C35: a hovered button shows `rowHover`; over the Join pill and the green in-call button the box's own hover is
        // under their fill, so the fill carries it, under the glyphs.
        callBox.onHoverChanged = { [weak self] _ in
            self?.refreshCallFillHover()
        }
        closeControl.isHidden = true
        closeControl.image = FabricSymbol.image(SymbolUse(.xmark, Self.closeGlyph))
        closeControl.reach = .local
        closeControl.toolTip = L10n.searchCloseConversation()
        closeControl.setVoiceOverLabel(L10n.searchCloseConversation())
        closeControl.target = self
        closeControl.action = #selector(closeClicked(_:))
        titleHover.isHidden = true
        titleButton.hovered = { [weak self] over in
            self?.titleHover.isHidden = !over
        }
        for box in [facepileBox, callBox] {
            box.showOutline(radius: Self.buttonRadius, visible: false)
        }
        seal.image = FabricSymbol.image(SymbolUse(.checkmarkSealFill, 13))
        seal.imageScaling = .scaleNone
        seal.setVoiceOverRole(.image)
        seal.isHidden = true
        // The badge belongs to the title (B-119): its clicks reach the title's button, and the button speaks its words
        // ("Not encrypted" in its label), so it is not an element of its own that offers nothing.
        badge.passesClicks = true
        badge.setAccessibilityElement(false)
        for view in [star, titleHover, kindGlyph, kindMark, kindAvatar, name, audience, titleButton, seal, badge, facepileBox, callBox, bell, find, more, closeControl]
            as [NSView]
        {
            addSubview(view)
        }
        let facepileInner = NSView()
        facepileInner.addSubview(memberGlyph)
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
            (button as? HeaderTabButton)?.spokenLabel = tab.label
            button.target = self
            button.action = #selector(tabClicked(_:))
            (button as? HeaderTabButton)?.onHoverChange = { [weak self] in
                self?.showPinCountUnlessHovered()
                self?.showTabHover()
            }
            addSubview(button)
        }
        for (button, action) in [
            (latest, #selector(latestPressed)), (latestIcon, #selector(latestPressed)),
            (unread, #selector(unreadPressed)), (unreadIcon, #selector(unreadPressed)), (mention, #selector(mentionPressed)),
        ] {
            button.isHidden = true
            button.target = self
            button.action = action
            addSubview(button)
        }
        tabHover.isHidden = true
        tabHover.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        addSubview(tabHover, positioned: .below, relativeTo: tabs.first)
        hairline.identifier = ShellIdentifier.headerHairline
        addSubview(hairline)
        // Over the hairline, which it covers where the tab is selected.
        addSubview(underline)
        observeOptions()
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

    /// The direction changed: every part takes the mirrored place, each tab drawing its symbol at its leading end.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            tabs.forEach { $0.userInterfaceLayoutDirection = self.userInterfaceLayoutDirection }
            needsLayout = true
        }
    }

    /// The parts the header places on its title and tab rows, each measured from its leading edge.
    private var parts: [NSView] {
        [star, titleHover, kindGlyph, kindMark, kindAvatar, name, audience, titleButton, seal, badge, facepileBox, callBox, bell, find, more, closeControl,
         underline, latest, latestIcon, unread, unreadIcon, mention] + tabs + [threadJump].compactMap { $0 }
    }

    /// The close glyph's point size, whose ink matches Slack's 16 pt close box.
    static let closeGlyph: CGFloat = 14

    /// The verified seal's box: the 13 pt `checkmark.seal.fill` (3.14.1) with its stroke.
    static let sealSide: CGFloat = 15

    /// Slack's kebab, its own vertical ellipsis in a 16 pt box.
    package static func verticalEllipsis() -> NSImage? {
        IconOutline.ellipsisVertical.image(side: 16)
    }

    /// Shows `content`; another conversation than the one shown, or a header offering only Messages, selects the
    /// Messages tab (3.7.3).
    package func show(_ content: ConversationHeaderContent) {
        let previous = self.content
        self.content = content
        if previous?.conversation != content.conversation, shownPinCount != pinCount {
            // Another conversation's count is never held back: only a count arriving for the shown one waits.
            shownPinCount = pinCount
            refreshColours()
        }
        if (previous?.conversation != content.conversation || content.tabs == .messagesOnly), selectedTab != .messages {
            selectedTab = .messages
            onTab(.messages)
        }
        name.lineBreakMode = content.listsPeople || content.addressLabel != nil ? .byTruncatingMiddle : .byTruncatingTail
        name.font = FabricFont.font(.headerTitle)
        name.stringValue = content.name
        setAccessibilityValue(content.title.spoken)
        let kind: String
        switch content.kind {
        case .publicRoom: kind = L10n.headerPublicRoom()
        case .privateRoom: kind = content.audience ?? L10n.headerPrivateRoom()
        case .person: kind = L10n.searchIsDirect()
        }
        audience.stringValue = content.audience ?? ""
        var spoken = [content.title.spoken, kind]
        if content.notEncrypted {
            spoken.append(L10n.detailsNotEncrypted())
        } else if content.encrypted {
            spoken.append(L10n.detailsEncrypted())
        }
        let encryption = content.notEncrypted ? L10n.headerMessagesNotEncrypted() : (content.encrypted ? L10n.headerMessagesEncrypted() : nil)
        let privacy = [kind, encryption].compactMap { $0 }.joined(separator: " · ")
        titleButton.toolTip = content.addressLabel.map { $0.full + "\n" + privacy } ?? privacy
        kindGlyph.toolTip = privacy
        titleButton.setVoiceOverLabel(spoken.joined(separator: ", "))
        titleButton.setVoiceOverHelp(content.details == .offered ? L10n.detailsSheetLabel() : nil)
        nameHeading.setAccessibilityLabel(content.title.spoken)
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
            star.slackTooltip = nil
        case .off:
            star.image = IconOutline.star.image(side: 20)
            star.slackTooltip = SlackTooltip(L10n.tooltipStarRoom())
        case .on:
            star.image = FabricSymbol.image(SymbolUse(.starFill, 16))
            star.slackTooltip = SlackTooltip(L10n.tooltipUnstarRoom())
        }
        star.setVoiceOverLabel(content.star == .on ? L10n.tooltipUnstarRoom() : L10n.tooltipStarRoom())
        switch content.alerts {
        case .absent, .loading: bell.image = nil
        case .ringing: bell.image = IconOutline.allNewPosts.image(side: Self.headerGlyph)
        case .alerting: bell.image = IconOutline.prefsNotifications.image(side: Self.headerGlyph)
        case .hidden: bell.image = IconOutline.levelOff.image(side: Self.headerGlyph)
        }
        let level: String? =
            switch content.alerts {
            case .absent, .loading: nil
            case .ringing: L10n.detailsLevelEveryMessage()
            case .alerting: L10n.detailsLevelMentions()
            case .hidden: L10n.detailsLevelHidden()
            }
        bell.slackTooltip = SlackTooltip(L10n.tooltipEditNotifications(), subtitle: level.map { L10n.tooltipCurrentLevel(level: $0) })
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
                facepileButton.slackTooltip = SlackTooltip(L10n.tooltipViewMembers(), subtitle: L10n.tooltipIncludesYou())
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
        let offersCamera = if case .join(let join) = content.call { join.purpose == .answer && join.video } else { false }
        let secondary = offersCamera ? L10n.joinCallVideo() : L10n.headerCallOptions()
        callChevron.toolTip = secondary
        callChevron.setVoiceOverLabel(secondary)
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
                let title = offersCamera ? L10n.joinCallAudio() : L10n.headerJoinCall()
                callButton.toolTip = title
                callButton.setVoiceOverLabel(title)
                callAvatar.show(Self.callerFace(of: content))
            case .showCall:
                // Slack's huddle button draws its outlined headphones while the call runs (`huddles/038`), as every
                // call surface does, their ink 20 pt.
                callButton.image = SlackGlyph.headphones.image(width: Self.inCallGlyph, label: "")
                callButton.toolTip = L10n.headerShowCall()
                callButton.setVoiceOverLabel(L10n.headerShowCall())
            }
            callButton.isEnabled = join.enablement == .enabled
            callChevron.isEnabled = join.purpose == .showCall || (offersCamera && join.enablement == .enabled)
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
        var x = FabricMetric.headerLeading
        let isPerson: Bool
        if case .person = content.kind { isPerson = true } else { isPerson = false }
        star.isHidden = content.star == .absent
        // A held place lays the star out without drawing it, so the kind and the name stand where they will. Slack's DM
        // header leads with the star too, before the person's picture.
        if !star.isHidden || content.held.star {
            star.frame = CGRect(x: x, y: centre - side / 2, width: side, height: side)
            x = star.frame.maxX + (isPerson ? Self.starToAvatar : 10)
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
            nameGap = 2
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
        let offersDetails = content.details == .offered
        name.sizeToFit()
        // Keep the name and privacy wording together before spending room on
        // portraits. The count still opens Members. Keep Find while the
        // name and shield fit, even if the privacy wording has to give way.
        let sealWidth = seal.isHidden ? 0 : Self.sealSide + FabricMetric.headerBadgeGap
        let minimumBadge = content.notEncrypted ? HeaderPrivacyBadge.compactWidth + FabricMetric.headerBadgeGap : 0
        let badgeText = content.notEncrypted ? badge.fittingWidth - HeaderPrivacyBadge.compactWidth : 0
        let fullName = content.title.distinction == nil ? name.frame.width : titleWidth(content.name)
        let leading = x + ConversationHeaderChrome.titleGap
        let wanted = leading + min(fullName, ConversationHeaderChrome.nameFloor) + minimumBadge + sealWidth
        var trailingStart = layoutTrailing(width: width, centre: centre, dropping: 0)
        if trailingStart < wanted + badgeText, facepile?.isHidden == false {
            trailingStart = layoutTrailing(width: width, centre: centre, dropping: 1)
        }
        for level in 2...3 where trailingStart < wanted {
            trailingStart = layoutTrailing(width: width, centre: centre, dropping: level)
        }
        let room = trailingStart - leading
        if let distinction = content.title.distinction {
            let available = room - minimumBadge - sealWidth
            let fitted = content.title.fitted { titleWidth($0) <= available }
            let text = fitted ?? distinction
            let font = fitted == nil ? FabricFont.font(size: 14, weight: .bold, design: .standard) : FabricFont.font(.headerTitle)
            if name.stringValue != text || name.font != font {
                name.stringValue = text
                name.font = font
                name.sizeToFit()
            }
        }
        // Keep protection visible while typing, even when there is only room
        // for the shield. Its title still opens the explanation in Details.
        badge.isHidden = !content.notEncrypted
        let available = room - sealWidth - FabricMetric.headerBadgeGap - name.frame.width
        let badgeWidth = badge.isHidden ? 0 : badge.width(fitting: available)
        let ownRoom = room - sealWidth - (badge.isHidden ? 0 : badgeWidth + FabricMetric.headerBadgeGap)
        let nameWidth = min(name.frame.width, max(ownRoom, 0))
        name.frame = CGRect(x: x, y: (centre - name.frame.height / 2).rounded(), width: nameWidth, height: name.frame.height)
        x = nameInkEnd()
        titleButton.isHidden = !offersDetails
        readTitle(asHeading: !offersDetails)
        titleButton.frame = CGRect(x: titleStart - 4, y: centre - 15, width: x - titleStart + 8, height: 30)
        titleHover.frame = titleButton.frame
        if !offersDetails {
            titleHover.isHidden = true
        }
        if !seal.isHidden {
            x += FabricMetric.headerBadgeGap
            seal.frame = CGRect(x: x, y: (centre - Self.sealSide / 2).rounded(), width: Self.sealSide, height: Self.sealSide)
            x = seal.frame.maxX
        }
        if !badge.isHidden {
            x += FabricMetric.headerBadgeGap
            badge.frame = CGRect(x: x, y: centre - 10, width: badgeWidth, height: 20)
            // The badge is part of the title (B-119): the title's button, its hover and its pointer reach over it, so a
            // click on the words opens the details where they are explained, as a click on the name does.
            if offersDetails {
                titleButton.frame.size.width = badge.frame.maxX + 4 - titleButton.frame.minX
                titleHover.frame = titleButton.frame
            }
            // With no title button (a preview offers no details) the badge says its words itself.
            badge.setAccessibilityElement(!offersDetails)
        }
        // Leave the room name and encryption indication intact even in a
        // narrow split. The full audience is also in the title's help and label.
        audience.sizeToFit()
        let start = (badge.isHidden ? x : badge.frame.maxX) + FabricMetric.headerBadgeGap
        audience.isHidden = content.audience == nil || start + audience.frame.width > trailingStart - ConversationHeaderChrome.titleGap
        if !audience.isHidden {
            audience.frame.origin = CGPoint(x: start, y: (centre - audience.frame.height / 2).rounded())
            if offersDetails {
                titleButton.frame.size.width = audience.frame.maxX + 4 - titleButton.frame.minX
                titleHover.frame = titleButton.frame
            }
        }
        layoutTabs(content: content, width: width)
        hairline.frame = CGRect(x: 0, y: Self.height - 1, width: width, height: 1)
    }

    private func titleWidth(_ text: String) -> CGFloat {
        let font = FabricFont.font(.headerTitle)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width) + 4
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
        return max(name.frame.minX, min(name.frame.minX + 2 + ink.start + ink.width, name.frame.maxX - 2))
    }

    /// Make room first by replacing portraits with a people symbol, then
    /// by keeping just the count. Only then move Find into More.
    private func layoutTrailing(width: CGFloat, centre: CGFloat, dropping: Int) -> CGFloat {
        let side = Self.buttonSide
        let gap = FabricMetric.headerCapsuleGap
        let top = (centre - side / 2).rounded()
        closeControl.frame = CGRect(x: width - FabricMetric.headerTrailing - side, y: top, width: side, height: side)
        more.frame = CGRect(x: width - FabricMetric.headerTrailing - trailingReserve - side, y: top, width: side, height: side)
        bell.isHidden = bell.image == nil
        find.isHidden = !(content?.find ?? true) || dropping >= 3
        let call = content?.call ?? .hidden
        callBox.isHidden = call == .hidden
        facepileBox.isHidden = facepile == nil
        var buttons: [(NSView, CGFloat, CGFloat)] = []
        if let facepile {
            memberCount.sizeToFit()
            facepile.isHidden = width < ConversationHeaderChrome.peopleCountOnlyWidth || dropping >= 1
            memberGlyph.isHidden = !facepile.isHidden || dropping >= 2
            let compact = memberGlyph.isHidden ? CGSize.zero : CGSize(width: 18, height: 18)
            let pile = facepile.isHidden ? compact : facepileSize
            let pileGap = facepile.isHidden ? (memberGlyph.isHidden ? 0 : 2) : ConversationHeaderChrome.peopleGap
            let countWidth = memberCount.frame.width.rounded(.up)
            let leading = memberGlyph.isHidden ? ConversationHeaderChrome.peopleLeading : 5
            let trailing = memberGlyph.isHidden ? ConversationHeaderChrome.peopleTrailing : 5
            let boxWidth = (leading + pile.width + pileGap + countWidth + trailing).rounded(.up)
            facepile.frame = CGRect(x: leading, y: ((side - pile.height) / 2).rounded(), width: pile.width, height: pile.height)
            memberGlyph.frame = facepile.frame
            memberCount.frame = CGRect(x: facepile.frame.maxX + pileGap, y: ((side - memberCount.frame.height) / 2).rounded(), width: countWidth, height: memberCount.frame.height)
            facepileButton.frame = CGRect(x: 0, y: 0, width: boxWidth, height: side)
            LayoutMirror(width: boxWidth, direction: userInterfaceLayoutDirection).apply(to: [facepile, memberGlyph, memberCount, facepileButton])
            buttons.append((facepileBox, boxWidth, side))
        }
        callFill.isHidden = true
        callDivider.isHidden = true
        if !callBox.isHidden {
            buttons.append(layoutCall(call))
        }
        if !bell.isHidden || content?.held.bell == true || content?.alerts == .loading {
            buttons.append((bell, side, side))
        }
        if !find.isHidden {
            buttons.append((find, side, side))
        }
        // Slack's bell is an outline button with a point of margin after it.
        let bellMargin: CGFloat = buttons.contains { $0.0 === bell } && buttons.last?.0 !== bell ? 1 : 0
        let total = buttons.reduce(0) { $0 + $1.1 } + gap * CGFloat(max(buttons.count - 1, 0)) + bellMargin
        var x = (buttons.isEmpty ? more.frame.minX : more.frame.minX - gap) - total
        let start = x
        for (button, buttonWidth, buttonHeight) in buttons {
            button.frame = CGRect(x: x, y: top + ((side - buttonHeight) / 2).rounded(), width: buttonWidth, height: buttonHeight)
            x += buttonWidth + gap + (button === bell ? bellMargin : 0)
        }
        return buttons.isEmpty ? more.frame.minX : start
    }

    /// Lays the call split button's segments out for `call` and returns its box with the box's size.
    private func layoutCall(_ call: CallToolbarItem) -> (NSView, CGFloat, CGFloat) {
        let side = Self.buttonSide
        switch call {
        case .join(let join):
            // Slack's green huddle button (`huddles/038`): a 32 pt rounded rectangle of radius 8, standing 2 pt past
            // the 28 pt buttons above and below on their centre line. In call it is 68 pt wide: the headphones in its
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
                let secondaryWidth = join.video ? tall : Self.joinChevron
                buttonWidth = mainEnd + 1 + secondaryWidth
                callChevron.frame = CGRect(x: mainEnd + 1, y: 0, width: secondaryWidth, height: tall)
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
            callBox.showOutline(radius: Self.inCallRadius, visible: false)
            callFill.isHidden = false
            callFill.frame = CGRect(x: 0, y: 0, width: buttonWidth, height: tall)
            callButton.ringRadius = Self.inCallRadius
            let pill: [NSView] = join.purpose == .answer ? [callAvatar, joinGlyph, joinCount] : []
            LayoutMirror(width: buttonWidth, direction: userInterfaceLayoutDirection).apply(to: pill + [callButton, callDivider, callChevron, callFill])
            return (callBox, buttonWidth, tall)
        case .menu, .hidden:
            // Slack's huddle button (`--polish`): the headphones in a 28 pt segment and the chevron in the 20 pt after
            // it, with no edge round them and no rule between them.
            callChevron.isHidden = false
            callBox.showOutline(radius: Self.buttonRadius, visible: contrast == .increased)
            callButton.ringRadius = Self.buttonRadius
            callButton.frame = CGRect(x: 0, y: 0, width: Self.callMain, height: side)
            callDivider.isHidden = true
            callChevron.frame = CGRect(x: Self.callMain, y: 0, width: Self.callChevronWidth, height: side)
            let buttonWidth = callChevron.frame.maxX
            LayoutMirror(width: buttonWidth, direction: userInterfaceLayoutDirection).apply(to: [callButton, callChevron])
            return (callBox, buttonWidth, side)
        }
    }

    /// Lays the tab row out as Slack's (channel-header/009): the first symbol's ink 25 pt from the leading edge, its
    /// label's ink 6 pt after it, 22 pt from one label's ink to the next symbol's, the labels centred 18 pt above the
    /// hairline, and the selected tab's 2 pt underline over the hairline, their bottom edges meeting, its top 12 pt
    /// under the labels' baseline (owner/02), reaching 8.5 pt past its symbol's ink and its label's. Each tab button is
    /// exactly as wide as its ink.
    private func layoutTabs(content: ConversationHeaderContent, width: CGFloat) {
        let labelCentre = Self.height - 1 - Self.tabCentreAboveHairline
        var underlined = false
        var ink: CGFloat = 0
        var visible = 0
        for (button, tab) in zip(tabs, HeaderTab.allCases) {
            button.isHidden = !shows(tab)
            guard !button.isHidden else { continue }
            (button as? HeaderTabButton)?.glyph = tab.glyph(selected: tab == markedTab)
            (button.cell as? HeaderTabCell)?.style = .standard
            button.sizeToFit()
            ink += button.frame.width.rounded(.up)
            visible += 1
        }
        // Reserve the down arrow even before the first arrival so that it
        // cannot replace a tab the pointer is about to press.
        let jumps: [(icon: FormButton, full: FormButton?, offered: Bool)] = [
            (latestIcon, latest, offersLatest), (mention, nil, mentionCount > 0), (unreadIcon, unread, unreadCount != nil),
        ]
        func span(_ button: FormButton, compact: Bool) -> CGFloat {
            max(Self.buttonSide, button.intrinsicContentSize.width + (compact ? 4 : 12))
        }
        let offered = jumps.filter { $0.offered }
        let earlier = (unreadCount == nil ? 0 : 1) + (mentionCount > 0 ? 1 : 0)
        let reserve = content.tabs == .messagesOnly ? Self.underlineOverhang : 64 + CGFloat(earlier) * 48
        let end = width - reserve
        let spaces = CGFloat(max(0, visible - 1))
        if earlier > 0, 14 + ink + 10 * spaces > end {
            ink = 0
            for button in tabs where !button.isHidden {
                (button.cell as? HeaderTabCell)?.style = .words
                button.sizeToFit()
                ink += button.frame.width.rounded(.up)
            }
        }
        let tight = Self.firstTabInk + ink + Self.tabPitchGap * spaces > end
        var x = tight ? 14 : Self.firstTabInk
        let gap = min(Self.tabPitchGap, max(earlier > 0 ? 8 : 10, ((end - x - ink) / max(1, spaces)).rounded(.down)))
        var shortfall = x + ink + gap * spaces - end
        for button in tabs.reversed() where !button.isHidden && shortfall > 0 {
            let before = button.frame.width.rounded(.up)
            (button.cell as? HeaderTabCell)?.style = .symbol
            button.sizeToFit()
            shortfall -= before - button.frame.width.rounded(.up)
        }
        for (button, tab) in zip(tabs, HeaderTab.allCases) {
            guard !button.isHidden else {
                continue
            }
            let selected = tab == markedTab
            button.toolTip = (button.cell as? HeaderTabCell)?.style == .symbol ? tab.label : nil
            // The tab takes clicks over the row's whole height, its ink centred where it was (B-29, B-115: a click 6 pt
            // above or below the label chose nothing, the target being the ink's 16 to 18 pt).
            let tall = 2 * Self.tabCentreAboveHairline
            button.frame = CGRect(x: x, y: (labelCentre - tall / 2).rounded(), width: button.frame.width, height: tall)
            button.setVoiceOverValue(selected)
            if selected {
                underlined = true
                underline.frame = CGRect(
                    x: button.frame.minX - Self.underlineOverhang, y: Self.height - Self.underlineHeight, width: button.frame.width + Self.underlineOverhang * 2,
                    height: Self.underlineHeight)
            }
            // Tabs are spaced by what they show: the Pins tab's count widens its button only while it shows, and the tabs
            // after it move in the same layout pass. The next tab starts on a whole point.
            x = (button.frame.maxX + gap).rounded(.up)
        }
        underline.isHidden = !underlined
        threadJump?.isHidden = markedTab != .threads || content.tabs == .messagesOnly
        threadJump?.place(end: width - 12, centre: labelCentre, available: width - (x - gap) - 16)
        let expandedWidth = offered.reduce(CGFloat(16)) { $0 + span($1.full ?? $1.icon, compact: $1.full == nil) + 4 }
        let expanded = expandedWidth <= width - (x - gap)
        var trailing = width - 12
        for (icon, full, active) in jumps {
            let show = active && content.tabs != .messagesOnly && markedTab == .messages
            let compact = !expanded || full == nil
            full?.isHidden = !show || compact
            icon.isHidden = !show || !compact
            guard show else { continue }
            let button = compact ? icon : (full ?? icon)
            let size = span(button, compact: compact)
            trailing -= size
            button.frame = CGRect(x: trailing, y: labelCentre - 15, width: size, height: 30)
            trailing -= 4
        }
        // Leave the jump reservation and one button's width for its count
        // even before the first new message arrives.
        let start = x - gap + Self.tabPitchGap
        let dayEnd = min(trailing, end - Self.buttonSide)
        let space = markedTab == .messages && content.tabs == .all
            ? CGRect(x: start, y: labelCentre - 15, width: max(0, dayEnd - start), height: 30) : .zero
        let available = LayoutMirror(self)(space)
        if available != daySpace {
            daySpace = available
            daySpaceChanged()
        }
    }

    @objc private func unreadPressed() {
        if unreadCount != nil, markedTab == .messages { onUnread() }
    }

    @objc private func mentionPressed() {
        if mentionCount > 0, markedTab == .messages { onMention() }
    }

    @objc private func latestPressed() {
        if offersLatest, markedTab == .messages { onLatest() }
    }

    /// Colours follow the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// Every colour in the header's appearance, resolved now.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            name.textColor = roleColour(.bodyText)
            audience.textColor = roleColour(.metaText)
            tabHover.show(roleColour(.headerTabHover))
            kindMark.textColor = roleColour(.bodyText)
            kindGlyph.contentTintColor = roleColour(.bodyText)
            star.tint = content?.star == .on ? .favouriteStar : .bodyText
            memberCount.textColor = roleColour(.headerGlyph)
            memberGlyph.contentTintColor = roleColour(.headerGlyph)
            callChevron.contentTintColor = roleColour(.headerGlyph)
            callDivider.show(roleColour(.headerButtonEdge))
            switch content?.call {
            case .join(let join) where join.purpose == .answer:
                // For a video invitation the camera replaces the idle chevron. The headphones always join with audio.
                let ink = roleColour(.callRingPillInk)
                let edge = roleColour(.callRingPillEdge)
                callDivider.show(edge)
                joinGlyph.contentTintColor = ink
                joinCount.textColor = ink
                callChevron.contentTintColor = ink
                (callChevron.cell as? NSButtonCell)?.imageDimsWhenDisabled = false
                let symbol = join.video ? SymbolUse(.videoFill, 14, .semibold) : SymbolUse(.chevronDown, Self.inCallChevron, .semibold)
                callChevron.image = FabricSymbol.image(symbol)
            case .join:
                (callChevron.cell as? NSButtonCell)?.imageDimsWhenDisabled = true
                // Slack fills its huddle button green with a white glyph and chevron while the call runs, and parts the
                // two with a darker hairline.
                let green = roleColour(.callActive)
                callDivider.show(ConversationHeaderChrome.shadedDivider(green))
                callButton.contentTintColor = roleColour(.onPrimary)
                callChevron.contentTintColor = roleColour(.onPrimary)
                callChevron.image = FabricSymbol.image(SymbolUse(.chevronDown, Self.inCallChevron, .semibold))
                callButton.attributedTitle = ConversationHeaderChrome.text(
                    callButton.title, font: FabricFont.font(size: 13, weight: .semibold, design: .standard), colour: roleColour(.onPrimary))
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
                let selected = tab == markedTab
                let colour = selected ? roleColour(.nameText) : roleColour(.headerGlyph)
                let font = FabricFont.font(.headerTab)
                button.contentTintColor = colour
                let count = tab == .pins ? shownPinCount.flatMap { $0 > 0 ? $0 : nil } : nil
                let tally = count.map { $0.formatted(.number.locale(.autoupdatingCurrent)) }
                button.attributedTitle = ConversationHeaderChrome.tabTitle(
                    tab.label, font: font, colour: colour, count: tally, countFont: FabricFont.font(.headerTabCount), countColour: roleColour(.metaText))
                button.setVoiceOverHelp(tally)
            }
            underline.show(roleColour(.tabUnderline))
            hairline.show(roleColour(.hairline))
            titleHover.show(ButtonBackground(geometry: ConversationHeaderChrome.titleHover, fill: roleColour(.rowHover)))
        }
        for part in [star, bell, find, more, closeControl] {
            part.contrast = contrast
        }
        // Slack brightens a held header button past its hover.
        for part in [star, bell, find, more] {
            part.pressedFill = .headerButtonPressed
        }
        facepileBox.contrast = contrast
        callBox.contrast = contrast
        // Slack draws no edge round them; Increase Contrast keeps one so the two read as buttons. A call button with a
        // fill of its own (in call, Join) draws its edge with the fill.
        facepileBox.showOutline(radius: Self.buttonRadius, visible: contrast == .increased)
        if callFill.isHidden {
            callBox.showOutline(radius: Self.buttonRadius, visible: contrast == .increased)
        }
        badge.material = PrivacyBadgeStyle.palette(contrast: contrast)
        seal.contentTintColor = roleColour(.accent)
        refreshCallFillHover()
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

    /// Dismisses the conversation detail and returns to its feed.
    @objc private func closeClicked(_ sender: NSButton) {
        onClose()
    }

    /// Opens the header menu under `more`.
    @objc private func moreClicked(_ sender: NSButton) {
        if let menu = headerMenu() {
            presentMenu(menu, sender)
        }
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
        if case .join(let join) = content?.call, join.purpose == .answer {
            if join.video && join.enablement == .enabled { onJoinWithCamera() }
            return
        }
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
        let tab = HeaderTab.allCases[index]
        if let onTabChosen {
            onTabChosen(tab)
        } else {
            select(tab)
        }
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

    /// The trailing buttons that show, leading to trailing: the facepile and the call split button, the bell and Find;
    /// More, after them, is not among them.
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

/// Connects the header outline to the shell's pointer tracking and contrast setting.
package final class HeaderButtonBox: HeaderButtonOutline, PointerHoverable {
    /// The display-options contrast for the box.
    package var contrast = ContrastSetting.standard {
        didSet { colours = Self.palette(contrast: contrast) }
    }
    /// Tracks only the portion of the box where a click would reach it.
    private let pointerHover = PointerHover()

    /// An outline using the shell's current colour roles.
    init() { super.init(colours: Self.palette(contrast: .standard)) }

    /// Resolves edge and hover roles when AppKit draws the box.
    private static func palette(contrast: ContrastSetting) -> @MainActor (NSAppearance) -> HeaderOutlineColours {
        { appearance in
            let design = DesignAppearance(appearance, contrast: contrast)
            return HeaderOutlineColours(
                edge: FabricColor.resolved(.headerButtonEdge, in: design).color,
                hover: FabricColor.resolved(.iconButtonHover, in: design).color)
        }
    }

    /// Applies the pointer's current reach.
    package func pointerHoverChanged(_ hovered: Bool) { showHover(hovered) }

    /// Installs reach-aware tracking using the shell's overlays.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerHover.install(on: self)
    }
}

/// Connects the transparent title's focus mask and hover to the shell.
package final class HeaderTitleButton: HeaderFocusControl, PointerHoverable {
    /// Hears a change of pointer reach.
    var hovered: (Bool) -> Void = { _ in }
    /// Tracks only the button's reachable area.
    private let pointerHover = PointerHover()
    /// Supplies the shell's pointing-hand cursor.
    private let pointerHand = PointerHand()

    /// The native title action over the visible title parts.
    init() {
        super.init(transparentTitle: true)
        KeyStopButton.installShellInput(on: self, pointerHand: pointerHand)
    }

    /// Buttons are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Shows the title hover plate while a click can reach the title.
    package func pointerHoverChanged(_ hovered: Bool) { self.hovered(hovered) }

    /// Installs reach-aware tracking using the shell's overlays.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerHover.install(on: self)
    }
}

/// Connects a capsule's native action and focus mask to the shell.
package final class HeaderShapedButton: HeaderFocusControl {
    /// Supplies the shell's pointing-hand cursor.
    private let pointerHand = PointerHand()

    // AppKit pads an image button's accessibility frame past its bounds, putting the
    // two call actions on top of each other. Match each segment's actual hit area.
    override package func accessibilityFrame() -> NSRect {
        guard let window = FormKit.window(of: self) else { return super.accessibilityFrame() }
        return window.convertToScreen(convert(bounds, to: nil))
    }

    /// An action laid over the visible capsule.
    init() {
        super.init(transparentTitle: false)
        KeyStopButton.installShellInput(on: self, pointerHand: pointerHand)
    }

    /// Buttons are built in code.
    package required init?(coder: NSCoder) { nil }
}

/// Supplies the localized privacy badge used in the conversation header and details.
enum PrivacyBadgeStyle {
    /// Builds the shared badge using the app's copy, icon and type.
    static func make() -> HeaderPrivacyBadge {
        HeaderPrivacyBadge(
            title: L10n.headerNotEncrypted(), hint: L10n.headerNotEncryptedTooltip(),
            font: FabricFont.headerPrivacyBadge,
            image: FabricSymbol.image(SymbolUse(.shieldSlash, 10.5)), material: palette(contrast: .standard))
    }

    /// Resolves the pill and its increased-contrast outline.
    static func palette(contrast: ContrastSetting) -> @MainActor (NSAppearance) -> HeaderBadgeMaterial {
        { appearance in
            let design = DesignAppearance(appearance, contrast: contrast)
            let edged = FabricColor.draws(.notEncryptedBadgeEdge, in: design)
            return HeaderBadgeMaterial(
                fill: FabricColor.resolved(.notEncryptedBadge, in: design).color,
                ink: FabricColor.resolved(.metaText, in: design).color,
                edge: edged ? FabricColor.resolved(.notEncryptedBadgeEdge, in: design).color : nil,
                line: ColourRole.notEncryptedBadgeEdge.strokeWidth(in: design) ?? 1)
        }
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
    /// The tab's name for VoiceOver, kept whatever title, count or glyph the tab draws.
    package var spokenLabel: String? {
        didSet { setVoiceOverLabel(spokenLabel) }
    }

    /// The tab's name, never its count or its glyph's description.
    override package func accessibilityLabel() -> String? {
        spokenLabel ?? super.accessibilityLabel()
    }

    /// The ink the tab draws its symbol and label in now: the hover ink while hovered, its own tint otherwise.
    package var drawnInk: NSColor? {
        isHovered ? hoverInk ?? contentTintColor : contentTintColor
    }

    /// Hears the tab's hover change, after `isHovered` changed (the header shows a waiting Pins count once no tab is
    /// hovered).
    package var onHoverChange: (() -> Void)?

    /// The pointer came over the tab where a click would reach it, or left it.
    package func pointerHoverChanged(_ hovered: Bool) {
        let was = isHovered
        isHovered = hovered && isEnabled
        if was != isHovered {
            onHoverChange?()
        }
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
            case .outline(let outline, let side): outline.image(side: side)
            }
        let ink = Self.inks[glyph] ?? picture.flatMap(SymbolInk.bounds(of:)).map { InkSpan(start: $0.minX, width: $0.width) }
            ?? InkSpan(start: 0, width: picture?.size.width ?? 0)
        Self.inks[glyph] = ink
        (cell as? HeaderTabCell)?.ink = ink
        // The tab's name speaks for it; a system symbol would add its own description.
        picture?.accessibilityDescription = ""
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
    let start: CGFloat
    let width: CGFloat
}

/// The cell of a header tab: its size is the symbol's ink, the 6 pt gap and the label's ink; it draws the symbol with
/// its ink at the leading edge and the title after the gap, the symbol at the right in a right-to-left language.
final class HeaderTabCell: NSButtonCell {
    /// The symbol's ink to the label's ink.
    static let gap: CGFloat = 6

    /// Keep labels in a compact row when several jump actions share it.
    enum Style { case standard, words, symbol }
    var style = Style.standard

    /// The symbol's ink, which the button sets with the symbol.
    var ink = InkSpan(start: 0, width: 0)

    /// The tab's name, which VoiceOver reads from the cell.
    override func accessibilityLabel() -> String? {
        (unsafe controlView as? HeaderTabButton)?.spokenLabel ?? super.accessibilityLabel()
    }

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

    private var labelInk: InkSpan {
        Self.ink(of: attributedTitle)
    }

    /// The symbol's ink, the gap and the label's ink, and the taller of the symbol and the label.
    override var cellSize: NSSize {
        /// The symbol alone, or the symbol, the gap and the label.
        let width = switch style {
        case .standard: ink.width + Self.gap + labelInk.width
        case .words: max(ConversationHeaderChrome.compactTabSide, labelInk.width)
        case .symbol: ConversationHeaderChrome.compactTabSide
        }
        return NSSize(width: width, height: max(image?.size.height ?? 0, attributedTitle.size().height).rounded(.up))
    }

    /// The left edge of a box whose ink, starting `ink.start` into it and `ink.width` wide, sits `offset` from `rect`'s
    /// leading edge: from its left edge, or from its right edge in a right-to-left language.
    private func boxX(inkAt offset: CGFloat, _ ink: InkSpan, in rect: NSRect) -> CGFloat {
        let mirror = LayoutMirror(minX: rect.minX, maxX: rect.maxX, direction: userInterfaceLayoutDirection)
        return mirror.x(rect.minX + offset, width: ink.width) - ink.start
    }

    /// The symbol, its ink at the leading edge, centred on the height.
    override func imageRect(forBounds rect: NSRect) -> NSRect {
        guard style != .words, let image else {
            return .zero
        }
        return NSRect(
            x: boxX(inkAt: style == .symbol ? (rect.width - ink.width) / 2 : 0, ink, in: rect), y: rect.minY + ((rect.height - image.size.height) / 2).rounded(), width: image.size.width,
            height: image.size.height)
    }

    /// The label, its ink the gap after the symbol's ink, centred on the height.
    override func titleRect(forBounds rect: NSRect) -> NSRect {
        let size = attributedTitle.size()
        let label = labelInk
        let offset = style == .words ? (rect.width - label.width) / 2 : ink.width + Self.gap
        return NSRect(
            x: boxX(inkAt: offset, label, in: rect), y: rect.minY + ((rect.height - size.height) / 2).rounded(), width: size.width,
            height: size.height)
    }

    /// The symbol and the title in the tab's ink: its tint, or the hover ink while the pointer is over it.
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let tab = controlView as? HeaderTabButton
        if style != .words, let image {
            let tint = tab?.drawnInk ?? (controlView as? NSButton)?.contentTintColor ?? FabricColor.color(.nameText)
            BandSearchField.tinted(image, tint).draw(in: imageRect(forBounds: cellFrame), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        guard style != .symbol else { return }
        var title = attributedTitle
        if let tab, tab.isHovered, let ink = tab.hoverInk {
            let recoloured = NSMutableAttributedString(attributedString: title)
            recoloured.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: recoloured.length))
            title = recoloured
        }
        title.draw(in: titleRect(forBounds: cellFrame))
    }
}
