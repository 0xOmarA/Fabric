package import AppKit
internal import FabricCore

/// Slack's Activity page: the header with its title, density toggle and settings over the tabs, the toolbar, and a native
/// table of full-width rows, which keeps scrolling, keyboard and accessible row navigation independent of source detail.
package final class ActivityFeedPane: FlippedProgrammaticView, ListSurfacePainting, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    package var onAction: (ActivityFeedAction) -> Void = { _ in }
    /// A live prepend would move the action the person is reaching for at the top of the feed.
    package var pointingAtActions: Bool {
        !hoverBar.isHidden && scroll.contentView.bounds.minY <= 0 &&
            (markHovered.isHovered || clearHovered.isHovered || moreHovered.isHovered)
    }
    package var onLeaveActions: () -> Void = {}
    package var onDismissActions: (NSView) -> Void = { _ in }
    package var onLinkHover: (String, ActivityFeedLink?, NSView) -> Void = { _, _, _ in }
    package var onLinkOpen: (String, ActivityFeedLink) -> Void = { _, _ in }
    package var keyboardTarget: NSView { table }
    /// When typing answers the open notification, editing its draft starts there too.
    package var selectReplyText: () -> Bool = { false }

    /// An arrow-key selection may point somewhere other than the open pane.
    /// Only the selected, visible destination can take a reply from this list.
    package var canTypeInDetail: Bool {
        guard table.hasFocus, state.checkedCount == 0, query.stringValue == state.query else { return false }
        return row(at: table.selectedRow)?.opened == true
    }
    package var filterAnchor: NSView { filters.isHidden ? overflow : filters }
    /// Reflects the filter panel's actual lifetime in the toolbar chevron.
    package var filtersPresented: Bool {
        get { filters.expanded }
        set { filters.expanded = newValue }
    }
    package var addViewAnchor: NSView { addView }
    package var settingsAnchor: NSView { settings }
    package var rowActions: NSView { hoverBar }
    package var surfaceFill: NSColor { style.surface }

    /// The page header the host supplies, drawn under the title row's controls and the tabs.
    private let header: NSView?
    private let headerBand = FlippedContainerView(frame: .zero)
    private let heading = NSTextField(labelWithString: "Activity")
    private let settings = ActivityFeedPane.iconButton()
    private let density: ActivityDensityToggle
    private let addView = IconButtonView(image: nil, label: "", shape: IconButtonShape(side: ActivityFeedPane.addViewSide, radius: ActivityFeedPane.addViewSide / 2), colours: ActivityFeedStyle.system.icon)
    private let viewOverflow = ActivityFeedPane.iconButton()
    private let tabs: TabStripView
    private let select = ActivitySelectSplit(frame: .zero)
    private let unread = ActivityToolbarButton(frame: .zero)
    private let filters = ActivityToolbarButton(frame: .zero)
    private let reset = ActivityToolbarButton(frame: .zero)
    private let search = ActivityToolbarButton(frame: .zero)
    private let overflow = ActivityFeedPane.iconButton()
    private let scope = NSTextField(labelWithString: "")
    private let bulk = ActivityBulkSelectionBar(frame: .zero)
    private let closeSearch = ActivityFeedPane.iconButton()
    private lazy var query = MemberLookupField(editorFont: style.controlFont(15), editorCell: ActivitySearchCell(textCell: ""), palette: { [weak self] _ in
        let style = self?.style ?? .system
        return .init(ink: style.unreadText, fill: style.surface, edge: style.actionRing, placeholder: style.rowMeta, focus: style.link)
    }) { ink in
        ToolbarSearchField.tinted(ActivityFeedGlyphs.search(), ink)
    }
    private let scroll = ListScrollView()
    /// A temporary list replaces the notifications and their filters.
    /// Keep the Activity tabs and any open conversation in place.
    package var listArea: CGRect {
        bounds.divided(atDistance: Self.headerHeight, from: .minYEdge).remainder.intersection(visibleRect)
    }
    /// The host supplies the same rest interval and window-local pointer as the transcript.
    package var pointerAfterRest: (@MainActor () async throws -> CGPoint?)?
    private var resting: Task<Void, Never>?
    private let table = ActivityFeedTable()
    private let emptyEmoji = NSTextField(labelWithString: "")
    private let emptyHeading = NSTextField(labelWithString: "")
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let emptyLink = NSButton(title: "", target: nil, action: nil)
    private let historyFooter = ActivityHistoryFooter()
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let olderMentions = NSButton(title: "", target: nil, action: nil)
    private let markHovered = IconButtonView(image: nil, label: "", shape: .messageAction, colours: ActivityFeedStyle.system.icon)
    private let clearHovered = IconButtonView(image: nil, label: "", shape: .messageAction, colours: ActivityFeedStyle.system.icon)
    private let moreHovered = IconButtonView(image: nil, label: "", shape: .messageAction, colours: ActivityFeedStyle.system.icon)
    private lazy var hoverBar = RowActionsBar(buttons: [markHovered, clearHovered, moreHovered], fill: style.surface, ring: style.actionRing)
    private var hoverBarTracking: NSTrackingArea?
    /// The row under the pointer or keyboard. Its controls needn't appear in transit.
    private var hoveredRow: String?
    private var hover = ActivityNotificationRowView.Hover.none
    /// Keeps actions with the keyboard selection until the pointer actually moves.
    private var keyboardActions = false
    /// Whether the current button offers Mark read, used to update the glyph when its meaning changes.
    private var markShowsRead = false
    private var state = ActivityFeedState(tabs: [], selectedTab: "", rows: [])
    private var searching = false
    private var measuredRowWidth: CGFloat = 0
    private var rowWords: [String: ActivityRowWords] = [:]
    private var rowHeights: [CGFloat] = []
    private let labels: ActivityFeedLabels
    package private(set) var style: ActivityFeedStyle
    private weak var hostingWindow: NSWindow?
    private var scrollObservation: NotificationObservation?
    private var actions: [NSView] { [select, unread, filters, reset, search, scope] }
    private var iconButtons: [IconButtonView] {
        [settings, density.detailed, density.dense, addView, viewOverflow, overflow, closeSearch, markHovered, clearHovered, moreHovered]
    }
    /// Gives each icon button the host's pointer hover and pointing hand.
    private let installIconButton: (IconButtonView) -> Void

    /// The header's title row: the title's line top, the controls' top, and the tabs' top and height.
    private static let titleLineTop: CGFloat = 16
    private static let controlsTop: CGFloat = 11.25
    private static let tabsTop: CGFloat = 53
    /// The add-view button's round hover, as Slack's.
    private static let addViewSide: CGFloat = 28
    /// The header's height, its bottom rule included.
    package static let headerHeight: CGFloat = 87
    /// The toolbar's top and the list's top under it.
    private static let toolbarTop: CGFloat = 103
    private static let listTop: CGFloat = 152

    /// A feed in `style` with `labels` under `header`; `installIconButton` gives every icon button the host's hover.
    package init(
        style: ActivityFeedStyle = .system, labels: ActivityFeedLabels = .init(), header: NSView? = nil,
        installIconButton: @escaping (IconButtonView) -> Void = { _ in }
    ) {
        self.labels = labels
        self.style = style
        self.header = header
        self.installIconButton = installIconButton
        density = ActivityDensityToggle(
            detailed: IconButtonView(image: ActivityFeedGlyphs.detailed(), label: labels.detailed, tooltip: labels.multiLine, shape: IconButtonShape(side: 30, radius: 8), colours: style.icon),
            dense: IconButtonView(image: ActivityFeedGlyphs.dense(), label: labels.dense, tooltip: labels.singleLine, shape: IconButtonShape(side: 30, radius: 8), colours: style.icon))
        tabs = TabStripView(style: Self.tabStyle(style)) { _ in Self.tabColours(style) }
        super.init(frame: .zero)
        wantsLayer = true
        configureHeading()
        configureActions()
        configureList()
        configureFeedback()
        headerBand.wantsLayer = true
        if let header { headerBand.addSubview(header) }
        for view in [heading, settings, density, tabs, addView, viewOverflow] { headerBand.addSubview(view) }
        addSubview(headerBand)
        for view in [bulk, query, closeSearch, scroll, emptyEmoji, emptyHeading, empty, emptyLink, notice, olderMentions] + actions + [overflow] {
            addSubview(view)
        }
        heading.isHidden = header != nil
        hoverBar.isHidden = true
        addSubview(hoverBar)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow], owner: self))
        iconButtons.forEach(installIconButton)
        updateStyle(style)
    }

    /// Slack's page tabs: 13 pt bold words 8 pt in from each side of a 33 pt tab whose 2 pt bar spans it.
    private static func tabStyle(_ style: ActivityFeedStyle) -> TabStripStyle {
        TabStripStyle(font: style.controlFont(13, emphasized: true), spacing: 0, underlineGap: 6.5, underlineHeight: 2, underlineRadius: 0, glyphGap: 4,
                      padding: 8, topPadding: 8.5, badgeSpace: 28)
    }

    private static func tabColours(_ style: ActivityFeedStyle) -> TabStripColours {
        TabStripColours(rest: style.rowText, selected: style.unreadText, underline: style.tabUnderline ?? style.accent,
                        hover: style.hover, badge: CountBadgeColours(fill: style.badgeFill, ink: style.badgeText))
    }

    package override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }

    package override func viewWillMove(toWindow newWindow: NSWindow?) {
        if hostingWindow !== newWindow { clearActionHover() }
        hostingWindow = newWindow
        super.viewWillMove(toWindow: newWindow)
    }

    private func configureHeading() {
        heading.stringValue = labels.heading
        heading.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        tabs.setAccessibilityLabel(labels.views)
        tabs.acceptsReselection = true
        tabs.moveFocus = { [weak self] view in self?.hostingWindow?.makeFirstResponder(view) }
        settings.reach = .local
        settings.setAccessibilityIdentifier("activity-settings")
        icon(settings, ActivityFeedGlyphs.settings(), labels.settings, #selector(openSettings))
        addView.reach = .local
        addView.setAccessibilityIdentifier("activity-manage-views")
        icon(addView, ActivityFeedGlyphs.addTab(), labels.manageViews, #selector(createView))
        addView.toolTip = labels.addViewTip
        icon(viewOverflow, NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil), labels.allViews, #selector(showViews))
        bind(density.detailed, #selector(detailed))
        bind(density.dense, #selector(dense))
    }

    private func configureActions() {
        select.setAccessibilityIdentifier("activity-select-page")
        select.caret = ActivityFeedGlyphs.caret()
        select.onCheck = { [weak self] in self?.onAction(.checkPage) }
        select.onMenu = { [weak self] in self?.showSelectMenu() }
        unread.glyph = ActivityFeedGlyphs.unreads()
        unread.words = labels.unreads
        unread.name(labels.unreadOnly)
        unread.setAccessibilityRole(.checkBox)
        unread.cell?.setAccessibilityRole(.checkBox)
        unread.setAccessibilityIdentifier("activity-unreads")
        filters.glyph = ActivityFeedGlyphs.filters()
        filters.caret = ActivityFeedGlyphs.caret()
        filters.setAccessibilityIdentifier("activity-filters")
        reset.words = labels.reset
        reset.name(labels.resetFilters)
        reset.setAccessibilityIdentifier("activity-reset")
        bind(reset, #selector(resetQuery))
        search.glyph = ActivityFeedGlyphs.search()
        search.glyphSide = 20
        search.brightInk = true
        search.name(labels.search)
        bind(unread, #selector(toggleUnreads))
        bind(filters, #selector(openFilters))
        bind(search, #selector(revealSearch))
        icon(overflow, NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil), labels.more, #selector(showOverflow))
        query.placeholderString = labels.typeToFilter
        let cancel = (query.cell as? NSSearchFieldCell)?.cancelButtonCell
        cancel?.isTransparent = true
        cancel?.setAccessibilityElement(false)
        icon(closeSearch, IconOutline.close.image(side: 18), labels.closeSearch, #selector(dismissSearch))
        query.setAccessibilityIdentifier("activity-search")
        query.identifier = NSUserInterfaceItemIdentifier("activity-search")
        query.cell?.setAccessibilityIdentifier("activity-search")
        query.setAccessibilityLabel(labels.search)
        query.cell?.setAccessibilityLabel(labels.search)
        query.delegate = self
        query.sendsSearchStringImmediately = true
        query.target = self
        query.action = #selector(searchEdited)
        markHovered.installHoverGlyph(.markAsUnread)
        clearHovered.installHoverGlyph(.eraser)
        moreHovered.installHoverGlyph(.ellipsisVertical)
        markHovered.setAccessibilityIdentifier("activity-hover-mark")
        bind(markHovered, #selector(markHoveredRow))
        bind(clearHovered, #selector(clearHoveredRow))
        bind(moreHovered, #selector(moreHoveredRow))
        moreHovered.setAccessibilityLabel(labels.moreActions)
        moreHovered.cell?.setAccessibilityLabel(labels.moreActions)
        moreHovered.toolTip = labels.moreActions
    }

    private func configureList() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("activity-notification"))
        column.minWidth = 0
        column.resizingMask = []
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.backgroundColor = .clear
        table.usesAlternatingRowBackgroundColors = false
        table.allowsEmptySelection = true
        table.setAccessibilityLabel(labels.notifications)
        table.target = self
        table.action = #selector(openClickedRow)
        table.focusChanged = { [weak self] in self?.refreshFocus() }
        table.navigated = { [weak self] in self?.showKeyboardActions() }
        table.command = { [weak self] key, shift in self?.applyListKey(key, shift: shift) ?? false }
        table.beginSearch = { [weak self] event in
            guard let self, state.checkedCount == 0, !canTypeInDetail else { return false }
            focusSearch()
            guard let editor = query.currentEditor() as? NSTextView else { return false }
            editor.keyDown(with: event)
            return true
        }
        table.selectReplyText = { [weak self] in
            guard let self, canTypeInDetail else { return false }
            return selectReplyText()
        }
        table.contextAction = { [weak self] row in self?.send(ActivityFeedAction.more, at: row) }
        table.dataSource = self
        table.delegate = self
        scroll.onWheel = { [weak self] in self?.personScrolled() }
        scroll.show(table)
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in self?.didScroll() }
    }

    private func configureFeedback() {
        emptyHeading.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        for label in [emptyEmoji, emptyHeading, empty] {
            label.alignment = .center
        }
        emptyEmoji.setAccessibilityElement(false)
        empty.maximumNumberOfLines = 3
        emptyLink.isBordered = false
        notice.maximumNumberOfLines = 2
        notice.setAccessibilityRole(.staticText)
        bind(olderMentions, #selector(loadOlderMentions))
        bind(emptyLink, #selector(followEmptyLink))
    }

    /// Installs a presentation snapshot while preserving the focused ID and the bounding row at the top.
    package func show(_ state: ActivityFeedState) {
        let previous = self.state
        let sameView = previous.selectedTab == state.selectedTab && previous.cleared == state.cleared
        if !sameView || previous.density != state.density { clearActionHover() }
        let atTop = scroll.contentView.bounds.minY <= 0
        let anchor = sameView && !atTop ? scrollAnchor() : nil
        let selection = sameView ? retainedSelection(in: state) : nil
        self.state = state
        if keyboardActions { hoveredRow = selection }
        if let hoveredRow, index(of: hoveredRow) == nil { clearActionHover() }
        updateTabs()
        updateToolbar()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            updateList(previous: previous, sameView: sameView, resetOffset: !sameView || atTop, anchor: anchor, selection: selection)
        }
        updateSelectionTitle()
        needsLayout = true
    }

    /// Clearing or reading the focused notification can remove it. Continue at the next surviving
    /// notification, or back up one at the end. New arrivals may have shifted all the indexes.
    private func retainedSelection(in next: ActivityFeedState) -> String? {
        let index = table.selectedRow
        guard let selected = row(at: index) else { return nil }
        if next.rows.contains(where: { $0.id == selected.id }) { return selected.id }
        guard keyboardActions, next.query == state.query, !next.rows.isEmpty else { return nil }
        let remaining = Set(next.rows.map(\.id))
        return state.rows.dropFirst(index + 1).first { remaining.contains($0.id) }?.id
            ?? state.rows.prefix(index).last { remaining.contains($0.id) }?.id
    }

    private func updateList(previous: ActivityFeedState, sameView: Bool, resetOffset: Bool, anchor: ScrollAnchor?, selection: String?) {
        let sameRows = sameView && previous.rows.map(\.id) == state.rows.map(\.id) && previous.hasHistoryFooter == state.hasHistoryFooter
        let previousRows = Dictionary(previous.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let currentRows = Dictionary(state.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rowWords = rowWords.filter { id, _ in
            guard let old = previousRows[id], let new = currentRows[id] else { return false }
            return old.preview == new.preview && old.pills == new.pills && old.searchMatch == new.searchMatch
                && old.reactionEmphasis == new.reactionEmphasis && (old.unread == 0) == (new.unread == 0)
        }
        let measuredChanges = measureRows(at: measuredRowWidth)
        let baseHeight = ActivityNotificationRowView.height(for: state.density, scale: style.scale)
        if table.rowHeight != baseHeight { table.rowHeight = baseHeight }
        if !sameRows {
            // A different tab can go through an empty loading snapshot. Removing those rows
            // lets the table reuse their views. A full reload discards the reuse queue.
            let difference = state.rows.map(\.id).difference(from: previous.rows.map(\.id))
            var removed = IndexSet(difference.removals.compactMap { change in
                if case .remove(let index, _, _) = change { return index }
                return nil
            })
            var inserted = IndexSet(difference.insertions.compactMap { change in
                if case .insert(let index, _, _) = change { return index }
                return nil
            })
            if previous.hasHistoryFooter && !state.hasHistoryFooter { removed.insert(previous.rows.count) }
            if state.hasHistoryFooter && !previous.hasHistoryFooter { inserted.insert(state.rows.count) }
            table.beginUpdates()
            table.removeRows(at: removed, withAnimation: [])
            table.insertRows(at: inserted, withAnimation: [])
            table.endUpdates()
            if let selection, let index = index(of: selection) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
        }
        let resized = sameRows ? measuredChanges : IndexSet(integersIn: 0..<rowHeights.count)
        if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
        if state.hasHistoryFooter {
            historyFooter.show(message: state.notices, action: state.olderMentionsAction, style: style) { [weak self] in
                self?.onAction(.loadOlderMentions)
            }
        }
        if !sameRows || !resized.isEmpty {
            if let anchor, let index = index(of: anchor.id) {
                // A pixel inside a detailed row can be halfway through the
                // sender in Dense. Keep the same item, starting at its name.
                let offset = previous.density == state.density ? anchor.offset : 0
                scroll.contentView.scroll(to: CGPoint(x: 0, y: max(0, table.rect(ofRow: index).minY + offset)))
            } else if resetOffset {
                scroll.contentView.scroll(to: .zero)
            }
        }
        updateVisibleRows()
        if state.rows.last?.id != requestedPage || !state.canLoadMore { requestedPage = nil }
        updateEmptyState()
        notice.stringValue = state.notices ?? ""
        olderMentions.title = state.retryTitle ?? ""
        olderMentions.isEnabled = state.retryTitle != nil && !state.isLoading
    }

    private func updateEmptyState() {
        let loading = state.isLoading && state.rows.isEmpty
        emptyHeading.stringValue = loading ? labels.loading : state.emptyTitle
        empty.stringValue = loading ? "" : state.emptyMessage
        emptyEmoji.stringValue = loading ? "" : (state.emptyEmoji ?? "")
        emptyHeading.setAccessibilityLabel([emptyHeading.stringValue, empty.stringValue].filter { !$0.isEmpty }.joined(separator: ". "))
        let link = loading ? nil : state.retryTitle ?? state.olderMentionsAction ?? state.unreadMessagesLink ?? state.emptyLink
        emptyLink.isHidden = link == nil
        emptyLink.isEnabled = link != nil && !state.isLoading
        emptyLink.attributedTitle = NSAttributedString(string: link ?? "", attributes: [.font: style.font(15), .foregroundColor: style.link])
        emptyLink.setAccessibilityLabel(link)
    }

    private func updateTabs() {
        let items = state.tabs.map {
            StripItem(id: $0.id, title: $0.title, image: $0.image, count: $0.unread, showsDot: $0.showsUnreadDot,
                      accessibilityTitle: $0.accessibilityTitle)
        }
        tabs.show(items, selected: state.selectedTab) { [weak self] id in
            self?.onAction(.selectTab(id))
        }
    }

    private var filterTitle: String { state.activeFilterCount == 0 ? labels.filters : labels.filterCount(state.activeFilterCount) }

    /// The leading visible notification determines the current block of up to 50.
    package func selectionPage(groupCount: Int) -> Range<Int> {
        let visible = table.rows(in: table.visibleRect)
        let atEnd = groupCount == state.rows.count && groupCount > 0 && visible.location != NSNotFound
            && visible.location > 0 && NSMaxRange(visible) >= groupCount
            && table.rect(ofRow: groupCount - 1).maxY <= table.visibleRect.maxY + 1
        let row = atEnd ? groupCount - 1 : visible.location
        let start = (0..<groupCount).contains(row) ? row / 50 * 50 : 0
        return start..<min(groupCount, start + 50)
    }

    private func updateSelectionTitle() {
        let title = labels.selectPage(selectionPage(groupCount: state.rows.count).count)
        select.show(style: style, checkLabel: title, menuLabel: labels.selectOptions)
    }

    private func updateToolbar() {
        updateSelectionTitle()
        settings.setAccessibilityValue(labels.sortOrder(state.oldestFirst ? labels.oldest : labels.newest))
        select.isEnabled = !state.rows.isEmpty
        select.state = state.checkedCount == 0 ? .off : state.pageCheck
        unread.isOn = state.unreadOnly
        unread.setAccessibilityValue(NSNumber(value: state.unreadOnly))
        unread.cell?.setAccessibilityValue(NSNumber(value: state.unreadOnly))
        unread.isEnabled = !state.cleared
        filters.isOn = state.activeFilterCount > 0
        filters.words = filterWords
        filters.name(filterTitle)
        let names = state.filterNames.isEmpty ? nil : state.filterNames.joined(separator: ", ")
        filters.toolTip = names ?? filterTitle
        filters.setAccessibilityHelp(names)
        filters.cell?.setAccessibilityHelp(names)
        for button in [unread, filters, reset, search] {
            button.show(style: style)
        }
        scope.stringValue = state.scope ?? ""
        density.isDense = state.density == .dense
        if !state.query.isEmpty { searching = true }
        if state.query != query.stringValue { query.stringValue = state.query }
        bulk.show(state, style: style, labels: labels) { [weak self] in self?.onAction($0) }
    }

    package func updateStyle(_ style: ActivityFeedStyle) {
        rowWords.removeAll()
        self.style = style
        updateSurface()
        query.font = style.controlFont(15)
        query.applyColours()
        heading.font = style.headingFont
        heading.textColor = style.ink
        for button in iconButtons {
            button.colours = style.icon
        }
        let toggle = IconButtonColours(ink: style.rowMeta, hoverInk: style.unreadText, pressed: style.icon.hover,
                                       selected: style.icon.hover, selectedInk: style.unreadText)
        density.detailed.colours = toggle
        density.dense.colours = toggle
        for button in [markHovered, clearHovered, moreHovered] {
            button.colours = IconButtonColours(ink: style.unreadText, hover: style.icon.hover, pressed: style.icon.pressed)
        }
        hoverBar.fill = style.surface
        hoverBar.ring = style.actionRing
        density.show(style: style, label: labels.density)
        emptyEmoji.font = NSFont.systemFont(ofSize: 31)
        emptyHeading.font = style.font(15, emphasized: true)
        emptyHeading.textColor = style.toolbarText
        empty.font = style.font(15)
        empty.textColor = style.toolbarText
        for label in [notice, scope] {
            label.font = style.controlFont(13)
            label.textColor = style.rowMeta
        }
        tabs.setColours { _ in Self.tabColours(style) }
        tabs.setStyle(Self.tabStyle(style))
        guard !state.tabs.isEmpty else { return }
        show(state)
    }

    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
        table.needsDisplay = true
    }

    private func updateSurface() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill = style.surface.cgColor
            layer?.backgroundColor = fill
            headerBand.layer?.backgroundColor = fill
        }
    }

    /// Reuses the title and tabs across the two panes without moving the feed toolbar or table.
    package func placeHeader(in host: NSView?, inset: CGFloat = 0) {
        let parent = host ?? self
        let moved = unsafe headerBand.superview !== parent
        if moved { parent.addSubview(headerBand, positioned: .below, relativeTo: nil) }
        let y = parent.isFlipped ? inset : parent.bounds.height - Self.headerHeight - inset
        let frame = CGRect(x: inset, y: y, width: max(0, parent.bounds.width - 2 * inset), height: Self.headerHeight)
        guard moved || headerBand.frame != frame else { return }
        headerBand.frame = frame
        layoutHeader()
    }

    package func containsControl(_ view: NSView) -> Bool {
        view.isDescendant(of: self) || view.isDescendant(of: headerBand)
    }

    /// Start where the first Down arrow will land, in the chosen view and sort
    /// order. Keep a selection in progress exactly where the person left it.
    package func focusOnEntry() {
        if state.checkedCount == 0 {
            clearActionHover()
            table.deselectAll(nil)
            if searching { endSearch() }
            scroll.contentView.scroll(to: .zero)
        }
        hostingWindow?.makeFirstResponder(table)
    }

    /// Keeps open detail and table focus independent. Opening a row is always an explicit operation.
    package func focusRow(_ id: String) {
        guard let index = index(of: id) else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        hostingWindow?.makeFirstResponder(table)
        showKeyboardActions()
    }

    package func focusSearch() {
        onDismissActions(search)
        searching = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        hostingWindow?.makeFirstResponder(query)
        query.selectText(nil)
    }

    /// Returns a visible row for an anchored action menu and falls back to the table at its scroll position.
    package func sourceAnchor(for id: String) -> NSView {
        if id == hoveredRow, !hoverBar.isHidden { return moreHovered }
        guard let index = index(of: id) else { return table }
        return table.view(atColumn: 0, row: index, makeIfNecessary: false) ?? table
    }

    package func numberOfRows(in tableView: NSTableView) -> Int { state.rows.count + (state.hasHistoryFooter ? 1 : 0) }

    package func tableView(_ tableView: NSTableView, shouldSelectRow index: Int) -> Bool { state.rows.indices.contains(index) }

    package func tableView(_ tableView: NSTableView, heightOfRow index: Int) -> CGFloat {
        rowHeights.indices.contains(index) ? rowHeights[index] : tableView.rowHeight
    }

    private func measureRows(at width: CGFloat) -> IndexSet {
        // The hidden feed can receive its first page before its table has a width.
        // Measure those previews once the viewport is known.
        guard width > 0 else { return [] }
        let detailed = state.density == .detailed
        var heights = state.rows.map { row -> CGFloat in
            var words = rowWords[row.id]
            if detailed, words == nil {
                let layout = ActivityRowWords(row, style: style, density: .detailed)
                rowWords[row.id] = layout
                words = layout
            }
            return ActivityNotificationRowView.height(for: row, density: state.density, style: style, width: width,
                                                      reservesActions: reservesActions, words: words)
        }
        if state.hasHistoryFooter {
            heights.append(ActivityHistoryFooter.height(message: state.notices, hasAction: state.olderMentionsAction != nil, width: width, style: style))
        }
        let changed = IndexSet(heights.indices.filter { !rowHeights.indices.contains($0) || rowHeights[$0] != heights[$0] })
        rowHeights = heights
        return changed
    }

    package func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
        if index == state.rows.count && state.hasHistoryFooter { return historyFooter }
        let identifier = NSUserInterfaceItemIdentifier("activity-row")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? ActivityNotificationRowView)
            ?? ActivityNotificationRowView(style: style, installIconButton: installIconButton)
        cell.identifier = identifier
        cell.onHover = { [weak self] point in self?.updateHover(at: point) }
        cell.onLinkHover = { [weak self] id, link, view in self?.onLinkHover(id, link, view) }
        cell.onLinkOpen = { [weak self] id, link in self?.onLinkOpen(id, link) }
        configure(cell, index: index)
        return cell
    }

    /// Follows selection changes made by the native table as well as by shortcuts.
    package func tableViewSelectionDidChange(_ notification: Notification) { refreshFocus() }

    /// Shows one focused row and releases its actions when focus leaves the list.
    private func refreshFocus() {
        if keyboardActions && !table.hasFocus { clearActionHover() }
        let focused = table.hasFocus ? table.selectedRow : -1
        forVisibleRows { cell, index in cell.showKeyboardFocus(index == focused) }
    }

    /// Visits only mounted notification cells without asking the table to create more.
    private func forVisibleRows(_ body: (ActivityNotificationRowView, Int) -> Void) {
        let visible = table.rows(in: scroll.contentView.bounds)
        guard visible.location != NSNotFound else { return }
        for index in visible.location ..< NSMaxRange(visible) {
            if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? ActivityNotificationRowView {
                body(cell, index)
            }
        }
    }

    /// Refreshes the visible notifications before positioning their shared toolbar.
    private func updateVisibleRows() {
        forVisibleRows(configure)
        updateHoverBar()
    }

    private var reservesActions: Bool { state.density == .detailed }

    private func configure(_ cell: ActivityNotificationRowView, index: Int) {
        guard let row = row(at: index) else { return }
        cell.show(row, density: state.density, style: style, cleared: state.cleared, selecting: state.checkedCount > 0,
                  focused: table.selectedRow == index && table.hasFocus,
                  hover: row.id == hoveredRow ? hover : .none, reservesActions: reservesActions, measuredWords: rowWords[row.id]) { [weak self] action in
            guard let self else { return }
            // Arrows and Shift-Space continue from the row just checked. Do not
            // open it or scroll a partially visible notification out of place.
            if case .check(let id, _) = action, let position = self.index(of: id) {
                table.selectRowIndexes(IndexSet(integer: position), byExtendingSelection: false)
                hostingWindow?.makeFirstResponder(table)
            }
            onAction(action)
        }
    }

    // MARK: Hover

    /// Moves the toolbar to the selected notification even with a stationary pointer over another row.
    private func showKeyboardActions() {
        guard table.hasFocus, let id = row(at: table.selectedRow)?.id else { return }
        resting?.cancel()
        resting = nil
        keyboardActions = true
        hoveredRow = id
        hover = .actions
        refreshHover()
    }

    /// A move can reach a button in the same row or return after a menu
    /// covered the list. Neither necessarily produces another enter event.
    package override func mouseMoved(with event: NSEvent) {
        guard keyboardActions || hover != .actions else { return }
        keyboardActions = false
        updateHover(at: event.locationInWindow)
    }

    /// A move can reach the toolbar and its row in either tracking order.
    private func updateHover(at windowPoint: CGPoint, settled: Bool = false) {
        guard !keyboardActions, resting == nil || hoveredRow != nil else { return }
        let point = convert(windowPoint, from: nil)
        if !hoverBar.isHidden, hoverBar.box.contains(hoverBar.convert(point, from: self)) { return }
        let index = table.row(at: table.convert(windowPoint, from: nil))
        guard scroll.frame.contains(point), let next = row(at: index)?.id,
            let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? ActivityNotificationRowView
        else { clearActionHover(); return }
        if next == hoveredRow, hover == .actions { return }
        var intent = cell.approach(at: cell.convert(windowPoint, from: nil))
        // An exposed checkbox stays visible on the way to the other buttons.
        let choosing = next == hoveredRow && hover == .checkbox
        if intent == .passing && (settled || choosing || pointerAfterRest == nil || state.checkedCount > 0) { intent = .actions }
        guard next != hoveredRow || intent != hover else { return }
        resting?.cancel()
        resting = nil
        hoveredRow = next
        hover = intent
        if intent == .passing { awaitPointerRest() }
        refreshHover()
    }

    private func refreshHover() {
        forVisibleRows { cell, index in
            cell.showHover(row(at: index)?.id == hoveredRow ? hover : .none)
        }
        updateHoverBar()
    }

    /// Keep each action inside the message it affects, including when a
    /// neighbouring row is selected or the list is only partly scrolled.
    private func updateHoverBar() {
        guard hover == .actions, let id = hoveredRow, state.checkedCount == 0, let index = index(of: id), let item = row(at: index),
            let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? ActivityNotificationRowView, !scroll.isHidden
        else {
            hideHoverBar()
            return
        }
        let content = convert(cell.contentFrame, from: cell)
        let width = cell.actionWidth
        let height = 2 * RowActionsBarMetrics.padding + RowActionsBarMetrics.button
        let available = content.intersection(scroll.frame)
        guard available.height >= height else { hideHoverBar(); return }
        let ideal: CGFloat
        if cell.usesWideLines {
            ideal = content.minY + 13.75 + 11.25 * style.scale - height / 2
        } else {
            ideal = content.minY + (content.height - 1 - height) / 2
        }
        let top = min(max(ideal, available.minY), available.maxY - height)
        let inset = state.density == .dense || cell.usesWideLines ? cell.denseActionInset : 16
        let leading = userInterfaceLayoutDirection == .rightToLeft ? inset : bounds.width - inset - width
        let box = CGRect(x: leading, y: top, width: width, height: height)
        let unread = item.unread > 0
        if unread != markShowsRead {
            markHovered.installHoverGlyph(unread ? .markSelectedRead : .markAsUnread)
            markHovered.setHovered(markHovered.isHovered, animated: false)
            markShowsRead = unread
        }
        let markTitle = unread ? labels.markRead : labels.markUnread
        markHovered.setAccessibilityLabel(markTitle)
        markHovered.cell?.setAccessibilityLabel(markTitle)
        markHovered.toolTip = markTitle
        markHovered.isHidden = !cell.showsMark
        let clearTitle = state.cleared ? labels.restore : labels.clear
        clearHovered.setAccessibilityLabel(clearTitle)
        clearHovered.cell?.setAccessibilityLabel(clearTitle)
        clearHovered.toolTip = clearTitle
        if !hoverBar.isHidden, hoverBarTracking?.rect != box { retireActions() }
        hoverBar.frame = RowActionsBarMetrics.frame(around: box)
        hoverBar.isHidden = false
        guard hoverBarTracking?.rect != box else { return }
        if let hoverBarTracking { removeTrackingArea(hoverBarTracking) }
        let tracking = NSTrackingArea(rect: box, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(tracking)
        hoverBarTracking = tracking
    }

    /// A live change can move the actions out from under a stationary pointer without an exit event.
    private func retireActions() {
        for button in [markHovered, clearHovered, moreHovered] { button.setHovered(false, animated: false) }
        onDismissActions(hoverBar)
    }

    /// A keyboard selection owns its actions until the next pointer movement.
    package func pauseReadingHover() {
        if !keyboardActions { clearActionHover() }
    }

    package func clearActionHover() {
        keyboardActions = false
        resting?.cancel()
        resting = nil
        guard hoveredRow != nil else { return }
        hoveredRow = nil
        hover = .none
        refreshHover()
    }

    private func hideHoverBar() {
        if !hoverBar.isHidden { retireActions() }
        hoverBar.isHidden = true
        if let hoverBarTracking {
            removeTrackingArea(hoverBarTracking)
            self.hoverBarTracking = nil
        }
    }

    package override func mouseExited(with event: NSEvent) {
        // The next move may go straight into the adjoining conversation.
        // Leave the selection in place, but let go of its action buttons.
        if !bounds.contains(convert(event.locationInWindow, from: nil)) {
            if pointingAtActions { onLeaveActions() }
            clearActionHover()
            return
        }
        guard let hoverBarTracking, event.trackingArea === hoverBarTracking else { return super.mouseExited(with: event) }
        onLeaveActions()
        updateHover(at: event.locationInWindow)
    }

    @objc private func markHoveredRow() {
        if let id = hoveredRow, let item = state.rows.first(where: { $0.id == id }) { onAction(.mark(id, unread: item.unread == 0)) }
    }

    @objc private func clearHoveredRow() {
        if let id = hoveredRow { onAction(.clear(id)) }
    }

    @objc private func moreHoveredRow() {
        if let id = hoveredRow { onAction(.more(id)) }
    }

    // MARK: Rows

    private struct ScrollAnchor {
        let id: String
        let offset: CGFloat
    }

    private func scrollAnchor() -> ScrollAnchor? {
        let y = scroll.contentView.bounds.minY
        let index = table.row(at: CGPoint(x: 1, y: y + 1))
        return row(at: index).map { ScrollAnchor(id: $0.id, offset: y - table.rect(ofRow: index).minY) }
    }

    private func index(of id: String) -> Int? { state.rows.firstIndex { $0.id == id } }
    private func row(at index: Int) -> ActivityFeedRow? { state.rows.indices.contains(index) ? state.rows[index] : nil }

    private func send(_ command: (String) -> ActivityFeedAction, at index: Int) {
        if let id = row(at: index)?.id { onAction(command(id)) }
    }

    @objc private func openClickedRow() { send(ActivityFeedAction.open, at: table.clickedRow) }

    /// Handles focused actions, range checking and the return to the search field.
    private func applyListKey(_ key: String, shift: Bool) -> Bool {
        if key == "escape", state.checkedCount > 0 {
            onAction(.cancelSelection)
            return true
        }
        if searching, !query.isHidden, key == "escape" || (key == "up" && table.selectedRow <= 0) {
            focusSearch()
            return true
        }
        guard let current = row(at: table.selectedRow) else { return false }
        switch key {
        case "return": onAction(.reply(current.id))
        case "x", " ":
            showKeyboardActions()
            onAction(.check(current.id, range: shift))
        case "r":
            showKeyboardActions()
            onAction(.mark(current.id, unread: false))
        case "c", "e":
            showKeyboardActions()
            onAction(.clear(current.id))
        default: return false
        }
        return true
    }

    package func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === query { searchEdited() }
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === query else { return false }
        if commandSelector == #selector(NSResponder.moveDown(_:)) || commandSelector == #selector(NSResponder.insertNewline(_:)) {
            // The previous results may still be on screen during a local search.
            guard !textView.hasMarkedText(), query.stringValue == state.query, let first = state.rows.first else { return true }
            focusRow(first.id)
            if commandSelector == #selector(NSResponder.insertNewline(_:)) { onAction(.reply(first.id)) }
            return true
        }
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if query.stringValue.isEmpty {
            dismissSearch()
        } else {
            query.stringValue = ""
            searchEdited()
        }
        return true
    }

    @objc private func dismissSearch() {
        endSearch()
        hostingWindow?.makeFirstResponder(search.isHidden ? overflow : search)
    }

    private func endSearch() {
        onDismissActions(closeSearch)
        query.stringValue = ""
        searchEdited()
        searching = false
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    @objc private func searchEdited() {
        if query.stringValue != state.query { onAction(.search(query.stringValue)) }
    }

    private var requestedPage: String?

    /// Keep the buttons off the moving rows. A page load or keyboard scroll doesn't start a wheel gesture.
    func personScrolled() {
        guard pointerAfterRest != nil, table.bounds.height > scroll.contentView.bounds.height else { return }
        if pointingAtActions { onLeaveActions() }
        clearActionHover()
        awaitPointerRest()
    }

    /// A wheel gesture skips all rows. Crossing rows with the pointer preserves immediate
    /// feedback. In both cases consult the live position after the same pause.
    private func awaitPointerRest() {
        guard let pointerAfterRest else { return }
        resting = ComponentTask.start { [weak self] in
            let point = try? await pointerAfterRest()
            guard !Task.isCancelled, let self else { return }
            resting = nil
            if let point { updateHover(at: point, settled: true) } else { clearActionHover() }
        }
    }

    private func didScroll() {
        updateSelectionTitle()
        updateHoverBar()
        guard state.canLoadMore, !state.isLoading, let last = state.rows.last?.id, requestedPage != last,
              table.bounds.height - scroll.contentView.bounds.maxY < table.rowHeight * 2 else { return }
        requestedPage = last
        // The host defers changing the table until this scroll or layout has finished.
        onAction(.nextPage)
    }

    @objc private func openSettings() { onAction(.settings) }
    @objc private func createView() { onAction(.addView) }
    @objc private func openFilters() { onAction(.filters) }
    @objc private func checkPage() { onAction(.checkPage) }
    @objc private func selectMatches() { onAction(.selectAll) }
    @objc private func toggleUnreads() { onAction(.toggleUnreads) }
    @objc private func revealSearch() { focusSearch() }
    @objc private func resetQuery() {
        handOffFocus(from: [reset], to: [filters, overflow, table])
        onAction(.reset)
    }
    @objc private func loadOlderMentions() { onAction(state.retryTitle == nil ? .loadOlderMentions : .retry) }
    @objc private func detailed() { onAction(.setDensity(.detailed)) }
    @objc private func dense() { onAction(.setDensity(.dense)) }
    @objc private func cancelSelection() { onAction(.cancelSelection) }

    @objc private func followEmptyLink() {
        if state.retryTitle != nil { onAction(.retry) }
        else if state.olderMentionsAction != nil { onAction(.loadOlderMentions) }
        else if state.unreadMessagesLink != nil { onAction(.showUnreadMessages) }
        else { onAction(.showAllActivity) }
    }

    /// Slack's select menu under the split button.
    private func showSelectMenu() {
        let menu = NSMenu()
        let page = selectionPage(groupCount: state.rows.count)
        if state.pageCheck != .on {
            let title = state.filteredRowCount == page.count ? labels.selectAllRows : labels.selectPage(page.count)
            let item = menu.addItem(withTitle: title, action: #selector(checkPage), keyEquivalent: "")
            item.target = self
            item.isEnabled = !page.isEmpty
        }
        if state.checkedCount == 0 || state.selectAllOffered, let total = state.filteredRowCount, total > page.count {
            menu.addItem(withTitle: labels.selectAll(total), action: #selector(selectMatches), keyEquivalent: "").target = self
        }
        if state.checkedCount > 0 {
            menu.addItem(withTitle: labels.deselect, action: #selector(cancelSelection), keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: select.bounds.height + 4), in: select)
    }

    @objc private func showViews() {
        let menu = NSMenu()
        for tab in state.tabs {
            let item = menu.addItem(withTitle: tab.visibleTitle, action: #selector(chooseView(_:)), keyEquivalent: "")
            item.representedObject = tab.id
            item.target = self
            item.state = state.selectedTab == tab.id ? .on : .off
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: viewOverflow.bounds.height), in: viewOverflow)
    }

    @objc private func chooseView(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onAction(.selectTab(id)) }
    }

    @objc private func showOverflow() {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, checked: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = checked ? .on : .off
        }
        if unread.isHidden { add(labels.unreadOnly, #selector(toggleUnreads), checked: state.unreadOnly) }
        if filters.isHidden { add(filterTitle, #selector(openFilters)) }
        if search.isHidden && !searching { add(labels.search, #selector(revealSearch)) }
        if state.canReset { add(labels.resetFilters, #selector(resetQuery)) }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: overflow.bounds.height), in: overflow)
    }

    // MARK: Layout

    package override func layout() {
        super.layout()
        if unsafe headerBand.superview === self {
            headerBand.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        }
        layoutHeader()
        let top = layoutToolbar(start: Self.toolbarTop)
        layoutContent(start: top)
    }

    private func layoutHeader() {
        let width = headerBand.bounds.width
        header?.frame = CGRect(x: 0, y: 0, width: width, height: Self.headerHeight)
        let titleHeight = ceil(heading.intrinsicContentSize.height)
        place(heading, x: 14, y: Self.titleLineTop + (22.5 - titleHeight) / 2, w: width - 140, h: titleHeight)
        place(settings, x: width - 16 - 28, y: Self.controlsTop, w: 28, h: 28)
        place(density, x: width - 16 - 28 - 6 - ActivityDensityToggle.size.width, y: Self.controlsTop,
              w: ActivityDensityToggle.size.width, h: ActivityDensityToggle.size.height)
        let size = tabs.intrinsicContentSize
        let room = width - 16 - 16
        viewOverflow.isHidden = size.width + 24 <= room
        let tabWidth = max(0, room - (viewOverflow.isHidden ? 24 : 24 + 32))
        place(tabs, x: 16, y: Self.tabsTop, w: tabWidth, h: size.height)
        let focusedTab = hostingWindow?.firstResponder as? NSButton
        tabs.fitTabs(in: tabWidth)
        if let focusedTab, focusedTab.isHidden, tabs.buttons.contains(where: { $0 === focusedTab }) {
            hostingWindow?.makeFirstResponder(viewOverflow)
        }
        let shown = min(tabWidth, tabs.buttons.filter { !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width })
        // The hover circle is wider than the plus, centred where the plus stands.
        let addInset = (Self.addViewSide - 16) / 2
        place(addView, x: 16 + shown + 8 - addInset, y: Self.tabsTop + 8.5 - addInset, w: Self.addViewSide, h: Self.addViewSide)
        if !viewOverflow.isHidden {
            place(viewOverflow, x: width - 16 - 28, y: Self.tabsTop + 2.5, w: 28, h: 28)
        }
        let selected = state.tabs.first { $0.id == state.selectedTab }
        viewOverflow.toolTip = selected.map { labels.selectedView($0.visibleTitle) } ?? labels.allViews
    }

    private func layoutToolbar(start: CGFloat) -> CGFloat {
        let selected = state.checkedCount > 0
        if selected {
            handOffFocus(from: [unread, filters, reset, search, scope, query, closeSearch], to: [table])
        } else {
            handOffFocus(from: [bulk], to: [unread, search, table])
        }
        bulk.isHidden = !selected
        for view in [unread, filters, reset, search, scope] { view.isHidden = selected }
        place(select, x: 16, y: start, w: ActivitySelectSplit.size.width, h: ActivitySelectSplit.size.height)
        query.isHidden = selected || !searching
        closeSearch.isHidden = query.isHidden
        if selected {
            let x = 16 + ActivitySelectSplit.size.width + 8
            place(bulk, x: x, y: start, w: max(0, bounds.width - x), h: ActivitySelectSplit.size.height)
            overflow.isHidden = true
        } else {
            layoutActions(y: start)
        }
        return Self.listTop
    }

    /// Keep the type of a persistent filter visible after returning to All.
    /// A longer combination still names each choice in the tooltip and VoiceOver.
    private var filterWords: String? {
        guard state.activeFilterCount > 0 else { return nil }
        guard let name = state.filterNames.first else { return "(\(state.activeFilterCount.formatted()))" }
        return state.activeFilterCount == 1 ? name : "\(name) +\((state.activeFilterCount - 1).formatted())"
    }

    private var toolbarButtons: [ActivityToolbarButton] {
        var result = [unread, filters]
        if !reset.isHidden { result.append(reset) }
        if !searching { result.append(search) }
        return result
    }

    private func layoutActions(y: CGFloat) {
        let gap: CGFloat = 8
        let inset: CGFloat = 16
        var x = inset + ActivitySelectSplit.size.width + gap
        // Expand in place so opening search never moves a notification out from under the pointer.
        // As the detail pane narrows, move the least useful controls into the overflow menu.
        let reserve: CGFloat = searching ? 180 + gap : 0
        reset.isHidden = !state.canReset || state.activeFilterCount == 0
        let leading = toolbarButtons
        search.isHidden = searching
        let needed = x + leading.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width + gap } - gap + reserve
        let compact = needed > bounds.width - inset
        overflow.isHidden = !compact
        let limit = compact ? bounds.width - inset - 28 - gap : bounds.width - inset
        if compact { place(overflow, x: bounds.width - inset - 28, y: y + 2, w: 28, h: 28) }
        for control in leading {
            let size = control.intrinsicContentSize.width
            control.isHidden = x + size + reserve > limit + 0.5
            if !control.isHidden {
                place(control, x: x, y: y, w: size, h: 32)
                x += size + gap
            }
        }
        if searching {
            let width = min(500, max(0, limit - x))
            place(query, x: x, y: y, w: width, h: 32)
            place(closeSearch, x: x + width - 32, y: y + 2, w: 28, h: 28)
            x += width + gap
        }
        scope.isHidden = compact || scope.stringValue.isEmpty || scope.intrinsicContentSize.width > limit - x
        if !scope.isHidden { place(scope, x: x, y: y + 7, w: limit - x, h: 18) }
    }

    private func layoutContent(start: CGFloat) {
        let width = bounds.width
        var bottom = bounds.height
        let isEmpty = state.rows.isEmpty
        olderMentions.isHidden = isEmpty || state.retryTitle == nil
        if !olderMentions.isHidden {
            bottom -= 38
            let buttonWidth = min(max(0, width - 32), max(100, olderMentions.intrinsicContentSize.width + 12))
            place(olderMentions, x: 16, y: bottom + 4, w: buttonWidth, h: 28)
        }
        notice.isHidden = state.hasHistoryFooter || notice.stringValue.isEmpty
        if !notice.isHidden {
            bottom -= 44
            place(notice, x: 16, y: bottom + 5, w: width - 32, h: 38)
        }
        // An empty snapshot between two tabs isn't an empty inbox. Keep the
        // keyboard in the table under the loading label until the answer arrives.
        let showEmpty = isEmpty && !state.isLoading
        if showEmpty { handOffFocus(from: [scroll], to: [unread, search]) }
        scroll.isHidden = showEmpty
        // Opening a detail can shrink the feed after Next Unread already revealed its target.
        let selected = table.selectedRow
        let keepVisible = state.rows.indices.contains(selected) && state.rows[selected].opened
            && table.visibleRect.intersects(table.rect(ofRow: selected))
        let previousSize = scroll.frame.size
        place(scroll, x: 0, y: start, w: width, h: max(0, bottom - start))
        if width != measuredRowWidth {
            let anchor = scrollAnchor()
            measuredRowWidth = width
            let resized = measureRows(at: width)
            RowHeightChange.commit {
                table.setFrameSize(CGSize(width: width, height: table.frame.height))
                table.tableColumns.first?.width = width
                if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
                table.tile()
                // AppKit can leave a retained row at its old frame when the feed moves between shell panes.
                table.enumerateAvailableRowViews { view, index in
                    let frame = self.table.rect(ofRow: index)
                    if view.frame != frame { view.frame = frame }
                }
                if let anchor, let index = index(of: anchor.id) {
                    let row = table.rect(ofRow: index)
                    let y = row.minY + min(anchor.offset, max(0, row.height - 1))
                    let origin = scroll.contentView.constrainBoundsRect(CGRect(origin: CGPoint(x: 0, y: y), size: scroll.contentView.bounds.size)).origin
                    scroll.contentView.scroll(to: origin)
                }
            }
        }
        if keepVisible, previousSize != scroll.frame.size {
            table.scrollRowToVisible(selected)
            updateSelectionTitle()
        }
        layoutEmptyState(top: start, bottom: bounds.height + 8, shown: isEmpty)
        updateHoverBar()
    }

    /// Slack's empty state: the emoji, the title, the words and the link, centred as one block in the list's place.
    /// Moves the keyboard focus out of views about to hide, to the first shown candidate that takes it, else to the
    /// window: a hidden first responder would hand it to the window's next key view, the toolbar search.
    private func handOffFocus(from leaving: [NSView], to candidates: [NSView]) {
        guard let window = hostingWindow, let responder = window.firstResponder as? NSView,
              leaving.contains(where: { !$0.isHidden && (responder === $0 || responder.isDescendant(of: $0)) }) else { return }
        for candidate in candidates where !candidate.isHiddenOrHasHiddenAncestor && !leaving.contains(candidate) {
            if window.makeFirstResponder(candidate) { return }
        }
        window.makeFirstResponder(nil)
    }

    private func layoutEmptyState(top: CGFloat, bottom: CGFloat, shown: Bool) {
        let views: [NSView] = [emptyEmoji, emptyHeading, empty, emptyLink]
        guard shown else {
            views.forEach { $0.isHidden = true }
            return
        }
        emptyEmoji.isHidden = emptyEmoji.stringValue.isEmpty
        emptyHeading.isHidden = false
        empty.isHidden = empty.stringValue.isEmpty
        let width = min(372, max(0, bounds.width - 48))
        let line: CGFloat = 22
        let messageHeight: CGFloat = empty.isHidden ? 0 : {
            empty.preferredMaxLayoutWidth = width
            let rect = (empty.stringValue as NSString).boundingRect(
                with: CGSize(width: width - 4, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], attributes: [.font: style.font(15)])
            return max(1, (rect.height / (style.font(15).ascender - style.font(15).descender + style.font(15).leading)).rounded()) * line
        }()
        var height = line
        if !emptyEmoji.isHidden { height += 32 + 8 }
        if !empty.isHidden { height += 4 + messageHeight }
        if !emptyLink.isHidden { height += 12 + line }
        var y = ((top + bottom - height) / 2).rounded()
        let x = (bounds.width - width) / 2
        if !emptyEmoji.isHidden {
            let emojiHeight = ceil(emptyEmoji.intrinsicContentSize.height)
            place(emptyEmoji, x: x, y: y + (32 - emojiHeight) / 2, w: width, h: emojiHeight)
            y += 40
        }
        func centre(_ label: NSView, height: CGFloat) {
            let own = ceil(label.intrinsicContentSize.height)
            place(label, x: x, y: y + (height - own) / 2, w: width, h: own)
        }
        let headingHeight = ceil(emptyHeading.intrinsicContentSize.height)
        place(emptyHeading, x: x, y: y + (line - headingHeight) / 2, w: width, h: headingHeight)
        y += line
        if !empty.isHidden {
            y += 4
            let lines = max(1, messageHeight / line)
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.minimumLineHeight = line
            paragraph.maximumLineHeight = line
            let font = style.font(15)
            empty.attributedStringValue = NSAttributedString(string: empty.stringValue, attributes: [
                .font: font, .foregroundColor: style.toolbarText, .paragraphStyle: paragraph,
                .baselineOffset: (line - (font.ascender - font.descender)) / 2,
            ])
            place(empty, x: x, y: y, w: width, h: lines * line)
            y += messageHeight
        }
        if !emptyLink.isHidden {
            y += 12
            let linkWidth = ceil(emptyLink.intrinsicContentSize.width)
            centre(emptyLink, height: 22)
            place(emptyLink, x: (bounds.width - linkWidth) / 2, y: emptyLink.frame.minY, w: linkWidth, h: emptyLink.frame.height)
        }
    }

    private func place(_ view: NSView, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) {
        let width = max(0, w)
        let parentWidth = unsafe view.superview?.bounds.width ?? bounds.width
        let leading = userInterfaceLayoutDirection == .rightToLeft ? parentWidth - x - width : x
        view.frame = CGRect(x: leading, y: y, width: width, height: h)
    }

    private func bind(_ button: NSButton, _ action: Selector) {
        button.target = self
        button.action = action
    }

    private func icon(_ button: IconButtonView, _ image: NSImage?, _ title: String, _ action: Selector) {
        button.image = image
        button.setAccessibilityLabel(title)
        button.cell?.setAccessibilityLabel(title)
        button.toolTip = title
        bind(button, action)
    }

    /// One of the header's icon buttons (Slack's 28 pt `c-icon_button` with 8 pt corners).
    private static func iconButton() -> IconButtonView {
        IconButtonView(image: nil, label: "", shape: .header, colours: ActivityFeedStyle.system.icon)
    }
}

/// Activity draws a magnifier and provides its own larger close button. Keep
/// AppKit's internal cells intact but expose only the visible actions to clients.
private final class ActivitySearchCell: MemberLookupCell {
    override func accessibilityChildren() -> [Any]? { [] }

    @available(macOS, deprecated: 10.10, message: "AppKit also queries search cell children through this method.")
    nonisolated override func accessibilityAttributeValue(_ attribute: NSAccessibility.Attribute) -> Any? {
        if attribute == .children { return [] }
        return super.accessibilityAttributeValue(attribute)
    }
}

/// Keeps Activity's one-key actions local to the focused native list.
private final class ActivityFeedTable: NSTableView {
    var focusChanged: () -> Void = {}
    var selectReplyText: () -> Bool = { false }
    private(set) var hasFocus = false

    override func selectAll(_ sender: Any?) {
        if !selectReplyText() { super.selectAll(sender) }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        hasFocus = true
        focusChanged()
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        hasFocus = false
        focusChanged()
        return true
    }

    /// Tells the feed when keyboard navigation takes precedence over hover.
    var navigated: () -> Void = {}
    /// Offers the key and its Shift state to the feed before falling back to native handling.
    var command: (String, Bool) -> Bool = { _, _ in false }
    var beginSearch: (NSEvent) -> Bool = { _ in false }
    var contextAction: (Int) -> Void = { _ in }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key: String
        switch event.keyCode {
        case 36, 76: key = "return"
        case 53: key = "escape"
        case 126: key = "up"
        default: key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        }
        let extend = modifiers == .shift && (key == "x" || key == " ")
        if modifiers.isEmpty || extend {
            // An action can put a different notification under the same key. Require a new press.
            if event.isARepeat && ["c", "e", "r", "x", " ", "return"].contains(key) { return }
            if command(key, extend) { return }
        }
        // Once a word begins, subsequent letters must not clear or mark rows.
        // Arrow navigation and the focused row's action keys still take precedence.
        if modifiers.intersection([.command, .control]).isEmpty, let character = event.characters?.first,
           character.isLetter || character.isNumber || character.isPunctuation || character.isSymbol,
           beginSearch(event) { return }
        super.keyDown(with: event)
        if [115, 116, 119, 121, 125, 126].contains(event.keyCode) { navigated() }
    }

    override func rightMouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index >= 0 { contextAction(index) }
        else { super.rightMouseDown(with: event) }
    }
}
