package import AppKit
package import FabricComponents
internal import FabricStrings

extension ActivityFeedStyle {
    /// The feed uses the same card, text, hover and selected surface roles as the surrounding Fabric window.
    package static func fabric(contrast: ContrastSetting, textScale: CGFloat) -> ActivityFeedStyle {
        func scaled(_ role: TextRole) -> NSFont {
            let font = FabricFont.font(role)
            return NSFontManager.shared.convert(font, toSize: font.pointSize * textScale)
        }
        return ActivityFeedStyle(
            surface: FabricColor.color(.fixed(.cardBackground), contrast: contrast),
            ink: FabricColor.color(.fixed(.bodyText), contrast: contrast),
            metadata: FabricColor.color(.fixed(.metaText), contrast: contrast),
            border: FabricColor.color(.fixed(.hairline), contrast: contrast),
            accent: FabricColor.color(.fixed(.accent), contrast: contrast),
            selection: FabricColor.color(.fixed(.selectedCardTint), contrast: contrast),
            hover: FabricColor.color(.fixed(.rowHover), contrast: contrast),
            baseFont: FabricFont.font(.messageBody),
            headingFont: FabricFont.font(.headerTitle),
            scale: textScale,
            senderFont: scaled(.senderName),
            messageFont: scaled(.messageBody),
            timeFont: scaled(.messageTime),
            tabUnderline: FabricColor.color(ThemeColourRole.tabUnderline))
    }
}

extension ActivityFeedLabels {
    /// Resolves both the normal and compact controls through the same application strings.
    package static var localized: Self {
        var labels = Self()
        labels.heading = L10n.activityInboxTitle()
        labels.views = L10n.activityFeedViews()
        labels.settings = L10n.activityFeedSettings()
        labels.manageViews = L10n.activityFeedManageViews()
        labels.allViews = L10n.activityFeedAllViews()
        labels.unreadOnly = L10n.a11yUnreadOnly()
        labels.filters = L10n.searchFiltersHeader()
        labels.reset = L10n.shortcutsReset()
        labels.resetFilters = L10n.activityFeedResetFilters()
        labels.search = L10n.agentsActivitySearch()
        labels.more = L10n.activityFeedMore()
        labels.density = L10n.activityFeedDensity()
        labels.detailed = L10n.activityFeedDetailed()
        labels.dense = L10n.activityFeedDense()
        labels.notifications = L10n.activityFeedNotifications()
        labels.loading = L10n.activityFeedLoading()
        labels.markRead = L10n.activityInboxMarkRead()
        labels.clear = L10n.activityInboxClear()
        labels.restore = L10n.activityInboxRestore()
        labels.deselect = L10n.activityFeedDeselect()
        labels.newest = L10n.activityInboxNewest()
        labels.oldest = L10n.activityInboxOldest()
        labels.selectPage = { L10n.activityFeedSelectPage(count: $0) }
        labels.filterCount = { L10n.activityFeedFilterCount(count: $0) }
        labels.selected = { L10n.activityFeedSelected(count: $0) }
        labels.selectAll = { L10n.activityFeedSelectAll(selected: $0, total: $1) }
        labels.sortOrder = { L10n.activityFeedSortOrder(order: $0) }
        labels.selectedView = { L10n.activityFeedSelectedView(view: $0) }
        return labels
    }
}
