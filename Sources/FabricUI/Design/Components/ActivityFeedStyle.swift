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
            border: FabricColor.color(.fixed(.paneDivider), contrast: contrast),
            accent: FabricColor.color(.fixed(.accent), contrast: contrast),
            selection: FabricColor.color(.fixed(.threadRootTint), contrast: contrast),
            hover: FabricColor.color(.fixed(.activityRowHover), contrast: contrast),
            baseFont: FabricFont.font(.messageBody),
            headingFont: FabricFont.font(.headerTitle),
            scale: textScale,
            bulkSelection: FabricColor.color(.fixed(.activityQuickFilterFill), contrast: contrast),
            badgeFill: FabricColor.color(.theme(.railBadge), contrast: contrast),
            badgeText: FabricColor.color(.theme(.railBadgeText), contrast: contrast),
            senderFont: scaled(.senderName),
            messageFont: scaled(.messageBody),
            timeFont: scaled(.messageTime),
            tabUnderline: FabricColor.color(.fixed(.pageTabBar), contrast: contrast),
            icon: iconColours(contrast: contrast),
            rowText: FabricColor.color(.fixed(.activityRowText), contrast: contrast),
            rowMeta: FabricColor.color(.fixed(.activityRowMeta), contrast: contrast),
            unreadText: FabricColor.color(.fixed(.activityRowUnread), contrast: contrast),
            toolbarText: FabricColor.color(.fixed(.bodyText), contrast: contrast),
            link: FabricColor.color(.fixed(.link), contrast: contrast),
            pillFill: FabricColor.color(.fixed(.activityPillFill), contrast: contrast),
            ownMentionText: FabricColor.color(.fixed(.mentionSelfText), contrast: contrast),
            ownMentionFill: FabricColor.color(.fixed(.mentionSelfFill), contrast: contrast),
            toggleTrack: FabricColor.color(.fixed(.threadsField), contrast: contrast),
            toggleEdge: FabricColor.color(.fixed(.activityToggleEdge), contrast: contrast),
            actionRing: FabricColor.color(.fixed(.activityActionRing), contrast: contrast),
            checkboxFill: FabricColor.color(.fixed(.activityCheckboxFill), contrast: contrast),
            checkboxEdge: FabricColor.color(.fixed(.activityCheckboxEdge), contrast: contrast),
            checkboxChecked: FabricColor.color(.fixed(.checkboxChecked), contrast: contrast),
            quickFilterFill: FabricColor.color(.fixed(.activityQuickFilterFill), contrast: contrast),
            quickFilterInk: FabricColor.color(.fixed(.activityQuickFilterInk), contrast: contrast))
    }

    /// The feed's icon buttons: in dark Slack's #B9BABD glyph, #F8F8F8 on its #E8E8E8 wash while hovered; in light the
    /// native control glyph with no plate, as the feed's light look has always had.
    private static func iconColours(contrast: ContrastSetting) -> IconButtonColours {
        IconButtonColours(
            ink: inDark(.iconButtonGlyph, light: .controlTextColor, contrast: contrast),
            hoverInk: inDark(.iconButtonGlyphHover, light: .controlTextColor, contrast: contrast),
            hover: inDark(.iconButtonHover, light: .clear, contrast: contrast),
            pressed: inDark(.glassFill, light: .clear, contrast: contrast))
    }

    /// `role` where the drawing appearance is dark, `light` (a native colour, resolved in that appearance) elsewhere.
    private static func inDark(_ role: ColourRole, light: NSColor, contrast: ContrastSetting) -> NSColor {
        NSColor(name: nil) { native in
            let appearance = DesignAppearance(native, contrast: contrast)
            guard !appearance.isDark else {
                return FabricColor.resolved(role, in: appearance).color
            }
            var resolved = light
            native.performAsCurrentDrawingAppearance { resolved = light.usingColorSpace(.sRGB) ?? light }
            return resolved
        }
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
        labels.addViewTip = L10n.tooltipAddNewView()
        labels.allViews = L10n.activityFeedAllViews()
        labels.unreadOnly = L10n.a11yUnreadOnly()
        labels.filters = L10n.searchFiltersHeader()
        labels.reset = L10n.shortcutsReset()
        labels.resetFilters = L10n.activityFeedResetFilters()
        labels.search = L10n.agentsActivitySearch()
        labels.typeToFilter = L10n.activityFeedTypeToFilter()
        labels.closeSearch = L10n.activityFeedCloseSearch()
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
        labels.unreads = L10n.activityFeedUnreads()
        labels.showAll = L10n.activityFeedShowAll()
        labels.selectOptions = L10n.activityFeedSelectOptions()
        labels.selectAllRows = L10n.activityFeedSelectAllRows()
        labels.markSelectedRead = L10n.activityFeedMarkSelectedRead()
        labels.clearSelected = L10n.activityFeedClearSelected()
        labels.multiLine = L10n.activityFeedMultiLine()
        labels.singleLine = L10n.activityFeedSingleLine()
        labels.markUnread = L10n.activityInboxMarkUnread()
        labels.selectPage = { L10n.activityFeedSelectPage(count: $0) }
        labels.filterCount = { L10n.activityFeedFilterCount(count: $0) }
        labels.selected = { L10n.activityFeedSelected(count: $0) }
        labels.selectedOnPage = { L10n.activityFeedSelectedOnPage(count: $0) }
        labels.selectAll = { L10n.activityFeedSelectAll(total: $0) }
        labels.sortOrder = { L10n.activityFeedSortOrder(order: $0) }
        labels.selectedView = { L10n.activityFeedSelectedView(view: $0) }
        return labels
    }
}
