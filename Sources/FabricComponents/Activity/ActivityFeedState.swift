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

/// A projected row containing only presentation data the account may currently show.
package struct ActivityFeedRow {
    package var id: String
    package var sender: String
    package var context: String
    package var preview: String
    package var time: String
    package var unread: Int
    package var total: Int
    package var opened: Bool
    package var checked: Bool
    package var avatar: NSImage?
    package var reason: NSImage?
    package var absoluteTime: String?
    package var status: String?

    package init(
        id: String, sender: String, context: String, preview: String, time: String, unread: Int = 0, total: Int = 1,
        opened: Bool = false, checked: Bool = false, avatar: NSImage? = nil, reason: NSImage? = nil,
        absoluteTime: String? = nil, status: String? = nil
    ) {
        self.id = id
        self.sender = sender
        self.context = context
        self.preview = preview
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

    /// The row's spoken state distinguishes exact counts, selection, and the open source detail.
    var spokenLabel: String {
        [
            sender, context, unread == 0 ? "Read" : "\(unread) unread", checked ? "Checked" : "",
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
    var hasHistoryFooter: Bool { !rows.isEmpty && retryTitle == nil && (notices != nil || olderMentionsAction != nil) }

    package init(
        tabs: [ActivityFeedTab], selectedTab: String, rows: [ActivityFeedRow], density: ActivityFeedDensity = .detailed,
        unreadOnly: Bool = false, activeFilterCount: Int = 0, cleared: Bool = false, checkedCount: Int = 0,
        pageCheck: NSControl.StateValue = .off, canMarkRead: Bool = false, isLoading: Bool = false,
        canLoadMore: Bool = false, query: String = "", emptyTitle: String = "No activity",
        emptyMessage: String = "", scope: String? = nil, filteredRowCount: Int? = nil,
        selectAllOffered: Bool = false, canReset: Bool = false, notices: String? = nil, olderMentionsAction: String? = nil, retryTitle: String? = nil, oldestFirst: Bool = false
    ) {
        self.tabs = tabs
        self.selectedTab = selectedTab
        self.rows = rows
        self.density = density
        self.unreadOnly = unreadOnly
        self.activeFilterCount = activeFilterCount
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
    case sort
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
}

/// A single set of ink and geometry roles used by the feed and its reusable row.
package struct ActivityFeedStyle {
    package var surface: NSColor
    package var ink: NSColor
    package var metadata: NSColor
    package var border: NSColor
    package var accent: NSColor
    package var selection: NSColor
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

    package init(
        surface: NSColor, ink: NSColor, metadata: NSColor, border: NSColor, accent: NSColor,
        selection: NSColor, hover: NSColor, baseFont: NSFont, headingFont: NSFont, scale: CGFloat = 1,
        senderFont: NSFont? = nil, messageFont: NSFont? = nil, timeFont: NSFont? = nil, tabUnderline: NSColor? = nil,
        icon: IconButtonColours = IconButtonColours(ink: .controlTextColor)
    ) {
        self.surface = surface
        self.ink = ink
        self.metadata = metadata
        self.border = border
        self.accent = accent
        self.selection = selection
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

    /// Scaled typography for the heading in an anchored Activity filter card.
    package var filterHeadingFont: NSFont { font(14, emphasized: true) }

    package func font(_ size: CGFloat, emphasized: Bool = false) -> NSFont {
        let body = NSFontManager.shared.convert(baseFont, toSize: size * scale)
        return emphasized ? NSFontManager.shared.convert(body, toHaveTrait: .boldFontMask) : body
    }
}
