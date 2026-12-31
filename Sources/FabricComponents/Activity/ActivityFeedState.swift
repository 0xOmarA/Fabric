package import AppKit

/// The two Activity row densities. Density changes leave the feed's selection and scroll anchor intact.
nonisolated package enum ActivityFeedDensity: Sendable, Equatable {
    case detailed
    case dense
}

/// Display values for a saved or built-in view, independent of the data used to populate it.
package struct ActivityFeedTab {
    package var id: String
    package var title: String
    package var image: NSImage?
    package var unread: Int
    /// A view with unnumbered unread thread replies retains a passive mark.
    package var showsUnreadDot: Bool

    package init(id: String, title: String, image: NSImage? = nil, unread: Int = 0, showsUnreadDot: Bool = false) {
        self.id = id
        self.title = title
        self.image = image
        self.unread = unread
        self.showsUnreadDot = showsUnreadDot
    }

    var visibleTitle: String {
        unread > 0 ? "\(title)  \(unread > 99 ? "99+" : String(unread))" : title
    }

    /// The exact count or quiet unread indication for VoiceOver.
    var accessibilityTitle: String {
        if unread > 0 { return "\(title), \(unread) unread" }
        if showsUnreadDot { return "\(title), unread messages" }
        return title
    }
}

/// The UTF-16 range of an Activity mention and whether it names the current account.
nonisolated package struct ActivityFeedPill: Sendable, Equatable {
    package let range: NSRange
    package let isOwnMention: Bool
    package let linkIndex: Int?

    package init(range: NSRange, isOwnMention: Bool, linkIndex: Int? = nil) {
        self.range = range
        self.isOwnMention = isOwnMention
        self.linkIndex = linkIndex
    }
}

/// The part of a notification that opens independently of its source.
nonisolated package enum ActivityFeedLink: Equatable {
    case sender
    case pill(Int)
}

/// A projected row containing only presentation data the account may currently show.
package struct ActivityFeedRow {
    package var id: String
    package var sender: String
    /// Full Matrix ID for invitations and senders who share a name.
    package var senderID: String?
    /// The same distinguishing fragment as the sidebar when the full ID crowds out the name.
    package var shortSenderID: String?
    /// The dense invitation icon already describes the action. Put the room first.
    package var invitationRoom: String?
    package var hasSenderLink: Bool
    package var context: String
    /// A one-to-one message has no separate room name to read.
    package var isDirectMessage = false
    /// The opening line of a discussion, distinct from the reply itself.
    package var threadSubject: String?
    package var preview: String
    /// A matching word in the message takes priority over a later mention while filtering.
    package var searchMatch: NSRange?
    /// The localized reaction description's ranges, separate from the quoted message.
    package var reactionEmphasis: [NSRange]
    package var sourceBadge: String?
    package var allowsMarkUnread: Bool
    /// Where `preview` draws its person and room pills.
    package var pills: [ActivityFeedPill]
    package var time: String
    package var unread: Int
    package var total: Int
    package var opened: Bool
    package var checked: Bool
    package var avatar: NSImage?
    package var reason: NSImage?
    package var absoluteTime: String?
    package var status: String?
    /// The day's name drawn over the row when it starts a new day, as Slack's date headings.
    package var heading: String?

    package init(
        id: String, sender: String, senderID: String? = nil, invitationRoom: String? = nil, context: String, preview: String,
        pills: [ActivityFeedPill] = [], time: String, unread: Int = 0, total: Int = 1,
        opened: Bool = false, checked: Bool = false, avatar: NSImage? = nil, reason: NSImage? = nil,
        absoluteTime: String? = nil, status: String? = nil, heading: String? = nil, hasSenderLink: Bool = false, threadSubject: String? = nil,
        reactionEmphasis: [NSRange] = [], sourceBadge: String? = nil, allowsMarkUnread: Bool = true, searchMatch: NSRange? = nil
    ) {
        self.heading = heading
        self.id = id
        self.sender = sender
        self.senderID = senderID
        self.invitationRoom = invitationRoom
        self.hasSenderLink = hasSenderLink
        self.context = context
        self.threadSubject = threadSubject
        self.preview = preview
        self.searchMatch = searchMatch
        self.reactionEmphasis = reactionEmphasis
        self.sourceBadge = sourceBadge
        self.allowsMarkUnread = allowsMarkUnread
        self.pills = pills
        self.time = time
        self.unread = unread
        self.total = total
        self.opened = opened
        self.checked = checked
        self.avatar = avatar
        self.reason = reason
        self.absoluteTime = absoluteTime
        self.status = status
    }

    var spokenSender: String {
        guard let senderID, senderID != sender else { return sender }
        return sender + ", " + senderID
    }

    /// The row's spoken state distinguishes exact counts, selection, and the open source detail.
    var spokenLabel: String {
        [
            spokenSender, sourceBadge ?? "", context, threadSubject ?? "", unread == 0 ? "Read" : "\(unread) unread", checked ? "Checked" : "",
            opened ? "Detail open" : "", status ?? "", total > 1 ? "\(total) notifications" : "",
            absoluteTime ?? time, preview,
        ].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The current presentation of one Activity window, supplied by its owning account.
package struct ActivityFeedState {
    package var tabs: [ActivityFeedTab]
    package var selectedTab: String
    package var rows: [ActivityFeedRow]
    package var density: ActivityFeedDensity
    package var unreadOnly: Bool
    package var activeFilterCount: Int
    package var filterNames: [String]
    package var cleared: Bool
    package var checkedCount: Int
    package var pageCheck: NSControl.StateValue
    package var canMarkRead: Bool
    package var isLoading: Bool
    package var canLoadMore: Bool
    package var query: String
    package var emptyTitle: String
    package var emptyMessage: String
    package var scope: String?
    package var filteredRowCount: Int?
    package var selectAllOffered: Bool
    package var canReset: Bool
    package var notices: String?
    package var retryTitle: String?
    package var oldestFirst: Bool
    package var olderMentionsAction: String?
    /// The empty state's emoji over its title, as Slack's caught-up check.
    package var emptyEmoji: String?
    /// The empty state's link back to every activity.
    package var emptyLink: String?
    package var unreadMessagesLink: String?
    var hasHistoryFooter: Bool { !rows.isEmpty && retryTitle == nil && (notices != nil || olderMentionsAction != nil) }

    package init(
        tabs: [ActivityFeedTab], selectedTab: String, rows: [ActivityFeedRow], density: ActivityFeedDensity = .detailed,
        unreadOnly: Bool = false, activeFilterCount: Int = 0, filterNames: [String] = [], cleared: Bool = false, checkedCount: Int = 0,
        pageCheck: NSControl.StateValue = .off, canMarkRead: Bool = false, isLoading: Bool = false,
        canLoadMore: Bool = false, query: String = "", emptyTitle: String = "No activity",
        emptyMessage: String = "", scope: String? = nil, filteredRowCount: Int? = nil,
        selectAllOffered: Bool = false, canReset: Bool = false, notices: String? = nil, olderMentionsAction: String? = nil, retryTitle: String? = nil, oldestFirst: Bool = false,
        emptyEmoji: String? = nil, emptyLink: String? = nil, unreadMessagesLink: String? = nil
    ) {
        self.emptyEmoji = emptyEmoji
        self.emptyLink = emptyLink
        self.unreadMessagesLink = unreadMessagesLink
        self.tabs = tabs
        self.selectedTab = selectedTab
        self.rows = rows
        self.density = density
        self.unreadOnly = unreadOnly
        self.activeFilterCount = activeFilterCount
        self.filterNames = filterNames
        self.cleared = cleared
        self.checkedCount = checkedCount
        self.pageCheck = pageCheck
        self.canMarkRead = canMarkRead
        self.isLoading = isLoading
        self.canLoadMore = canLoadMore
        self.query = query
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
        self.scope = scope
        self.filteredRowCount = filteredRowCount
        self.selectAllOffered = selectAllOffered
        self.canReset = canReset
        self.notices = notices
        self.retryTitle = retryTitle
        self.oldestFirst = oldestFirst
        self.olderMentionsAction = olderMentionsAction
    }
}

/// Commands reported to the host. Moving focus, opening a source, and checking a row are separate operations.
nonisolated package enum ActivityFeedAction: Equatable, Sendable {
    case selectTab(String)
    case addView
    case settings
    case filters
    case toggleUnreads
    case search(String)
    case setDensity(ActivityFeedDensity)
    case reset
    case retry
    case open(String)
    case reply(String)
    case check(String, range: Bool)
    case mark(String, unread: Bool)
    case clear(String)
    case more(String)
    case checkPage
    case selectAll
    case markCheckedRead
    case clearChecked
    case cancelSelection
    case nextPage
    case loadOlderMentions
    case showAllActivity
    case showUnreadMessages
}

/// A single set of ink and geometry roles used by the feed and its reusable row.
package struct ActivityFeedStyle {
    package var surface: NSColor
    package var ink: NSColor
    package var metadata: NSColor
    package var border: NSColor
    package var accent: NSColor
    package var selection: NSColor
    package var bulkSelection: NSColor
    package var badgeFill: NSColor
    package var badgeText: NSColor
    package var hover: NSColor
    package var baseFont: NSFont
    package var headingFont: NSFont
    package var scale: CGFloat
    package var senderFont: NSFont?
    package var messageFont: NSFont?
    package var timeFont: NSFont?
    package var tabUnderline: NSColor?
    /// The header's, toolbar's and rows' icon buttons.
    package var icon: IconButtonColours
    /// A read row's name and words.
    package var rowText: NSColor
    /// A row's time, context line and the date headings' neighbours.
    package var rowMeta: NSColor
    /// An unread row's name and words.
    package var unreadText: NSColor
    /// The toolbar buttons' words and glyphs, and the empty state's words.
    package var toolbarText: NSColor
    /// Mentions and room names in a row's words.
    package var link: NSColor
    /// The fill behind a mention or room name in a row's words.
    package var pillFill: NSColor
    /// The transcript's colours for mentions of the current account.
    package var ownMentionText: NSColor
    package var ownMentionFill: NSColor
    /// The density toggle's track.
    package var toggleTrack: NSColor
    /// The edge of the density toggle's chosen half.
    package var toggleEdge: NSColor
    /// The ring round the hovered row's buttons.
    package var actionRing: NSColor
    /// The page checkbox's fill and edge.
    package var checkboxFill: NSColor
    package var checkboxEdge: NSColor
    /// The ticked checkbox's fill; its tick takes the unticked fill.
    package var checkboxChecked: NSColor
    /// The Unreads button's fill, and its edge, glyph and words, while on.
    package var quickFilterFill: NSColor
    package var quickFilterInk: NSColor

    package init(
        surface: NSColor, ink: NSColor, metadata: NSColor, border: NSColor, accent: NSColor,
        selection: NSColor, hover: NSColor, baseFont: NSFont, headingFont: NSFont, scale: CGFloat = 1,
        bulkSelection: NSColor? = nil, badgeFill: NSColor? = nil, badgeText: NSColor? = nil,
        senderFont: NSFont? = nil, messageFont: NSFont? = nil, timeFont: NSFont? = nil, tabUnderline: NSColor? = nil,
        icon: IconButtonColours = IconButtonColours(ink: .controlTextColor), rowText: NSColor? = nil, rowMeta: NSColor? = nil,
        unreadText: NSColor? = nil, toolbarText: NSColor? = nil, link: NSColor? = nil, pillFill: NSColor? = nil,
        ownMentionText: NSColor = .labelColor, ownMentionFill: NSColor = .systemYellow.withAlphaComponent(0.25),
        toggleTrack: NSColor? = nil, toggleEdge: NSColor? = nil, actionRing: NSColor? = nil, checkboxFill: NSColor? = nil,
        checkboxEdge: NSColor? = nil, checkboxChecked: NSColor? = nil, quickFilterFill: NSColor? = nil, quickFilterInk: NSColor? = nil
    ) {
        self.rowText = rowText ?? ink
        self.rowMeta = rowMeta ?? metadata
        self.unreadText = unreadText ?? ink
        self.toolbarText = toolbarText ?? ink
        self.link = link ?? .linkColor
        self.pillFill = pillFill ?? accent.withAlphaComponent(0.12)
        self.ownMentionText = ownMentionText
        self.ownMentionFill = ownMentionFill
        self.toggleTrack = toggleTrack ?? hover
        self.toggleEdge = toggleEdge ?? border
        self.actionRing = actionRing ?? border
        self.checkboxFill = checkboxFill ?? surface
        self.checkboxEdge = checkboxEdge ?? border
        self.checkboxChecked = checkboxChecked ?? accent
        self.quickFilterFill = quickFilterFill ?? accent.withAlphaComponent(0.09)
        self.quickFilterInk = quickFilterInk ?? accent
        self.surface = surface
        self.ink = ink
        self.metadata = metadata
        self.border = border
        self.accent = accent
        self.selection = selection
        self.bulkSelection = bulkSelection ?? accent.withAlphaComponent(0.19)
        self.badgeFill = badgeFill ?? accent
        self.badgeText = badgeText ?? .alternateSelectedControlTextColor
        self.hover = hover
        self.baseFont = baseFont
        self.headingFont = headingFont
        self.scale = scale
        self.senderFont = senderFont
        self.messageFont = messageFont
        self.timeFont = timeFont
        self.tabUnderline = tabUnderline
        self.icon = icon
    }

    /// The default dynamic AppKit colours follow the window appearance.
    package static var system: Self {
        Self(
            surface: .controlBackgroundColor, ink: .labelColor, metadata: .secondaryLabelColor, border: .separatorColor,
            accent: .controlAccentColor, selection: .unemphasizedSelectedContentBackgroundColor,
            hover: .quaternaryLabelColor, baseFont: .systemFont(ofSize: 14), headingFont: .boldSystemFont(ofSize: 20))
    }

    package func font(_ size: CGFloat, emphasized: Bool = false) -> NSFont {
        controlFont(size * scale, emphasized: emphasized)
    }

    /// Fixed-height controls and badges follow the window chrome, independent of message zoom.
    func controlFont(_ size: CGFloat, emphasized: Bool = false) -> NSFont {
        let body = NSFontManager.shared.convert(baseFont, toSize: size)
        return emphasized ? NSFontManager.shared.convert(body, toHaveTrait: .boldFontMask) : body
    }
}
