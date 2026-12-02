package import AppKit
internal import FabricCore

/// A native table keeps Activity scroll, keyboard and accessible row navigation independent of source detail.
package final class ActivityFeedPane: NSView, ListSurfacePainting, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    package var onAction: (ActivityFeedAction) -> Void = { _ in }
    package var keyboardTarget: NSView { table }
    package var filterAnchor: NSView { filters }
    package var addViewAnchor: NSView { addView }
    package var settingsAnchor: NSView { settings }
    package var sortAnchor: NSView { sort }
    package var surfaceFill: NSColor { style.surface }

    private let heading = NSTextField(labelWithString: "Activity")
    private let settings = ActivityIconButton(frame: .zero)
    private let addView = ActivityIconButton(frame: .zero)
    private let viewOverflow = NSButton(title: "", target: nil, action: nil)
    private let tabs: TabStripView
    private let rule = NSBox()
    private let pageCheck = NSButton(title: "Select page", target: nil, action: nil)
    private let unread = NSButton(checkboxWithTitle: "Unreads", target: nil, action: nil)
    private let filters = NSButton(title: "Filters", target: nil, action: nil)
    private let search = NSButton(title: "", target: nil, action: nil)
    private let reset = NSButton(title: "Reset", target: nil, action: nil)
    private let density = SegmentedControlView()
    private let sort = NSButton(title: "", target: nil, action: nil)
    private let overflow = NSButton(title: "", target: nil, action: nil)
    private let scope = NSTextField(labelWithString: "")
    private let bulk = ActivityBulkSelectionBar(frame: .zero)
    private let expand = NSButton(title: "", target: nil, action: nil)
    private let query = NSSearchField()
    private let scroll = NSScrollView()
    private let table = ActivityFeedTable()
    private let emptyHeading = NSTextField(labelWithString: "")
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let emptyHistory = NSButton(title: "", target: nil, action: nil)
    private lazy var emptyState = ContentStateView(placement: .card, spokenText: "", heading: emptyHeading, details: [empty], actions: [emptyHistory])
    private let notice = NSTextField(wrappingLabelWithString: "")
    private let olderMentions = NSButton(title: "", target: nil, action: nil)
    private var state = ActivityFeedState(tabs: [], selectedTab: "", rows: [])
    private var searching = false
    private var measuredRowWidth: CGFloat = 0
    private var style: ActivityFeedStyle
    private weak var hostingWindow: NSWindow?
    private var scrollObservation: NotificationObservation?
    private var actions: [NSView] { [pageCheck, unread, filters, search, reset, sort, density, scope, overflow] }

    package init(style: ActivityFeedStyle = .system) {
        self.style = style
        tabs = TabStripView(
            style: TabStripStyle(font: style.font(13, emphasized: true), spacing: 18, underlineGap: 6, underlineHeight: 2, underlineRadius: 1)
        ) { _ in TabStripColours(rest: style.metadata, selected: style.ink, underline: style.tabUnderline ?? style.accent) }
        super.init(frame: .zero)
        wantsLayer = true
        configureHeading()
        configureActions()
        configureList()
        configureFeedback()
        for view in [heading, settings, tabs, addView, viewOverflow, rule, bulk, expand, query, scroll, emptyState, notice, olderMentions] + actions {
            addSubview(view)
        }
        updateStyle(style)
    }

    package required init?(coder: NSCoder) { nil }

    package override var isFlipped: Bool { true }

    package override func setFrameSize(_ newSize: CGSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }

    package override func viewWillMove(toWindow newWindow: NSWindow?) {
        hostingWindow = newWindow
        super.viewWillMove(toWindow: newWindow)
    }

    private func configureHeading() {
        heading.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        tabs.setAccessibilityLabel("Activity views")
        tabs.allowsArrowSelection = true
        tabs.moveFocus = { [weak self] view in self?.hostingWindow?.makeFirstResponder(view) }
        rule.boxType = .separator
        settings.reach = .local
        settings.setAccessibilityIdentifier("activity-settings")
        icon(settings, "gearshape", "Activity settings", #selector(openSettings))
        addView.reach = .local
        addView.setAccessibilityIdentifier("activity-manage-views")
        icon(addView, "plus", "Add or manage Activity views", #selector(createView))
        icon(viewOverflow, "chevron.down", "All Activity views", #selector(showViews))
    }

    private func configureActions() {
        pageCheck.setAccessibilityLabel("Select this page")
        unread.setAccessibilityLabel("Unreads")
        bind(pageCheck, #selector(checkPage))
        bind(unread, #selector(toggleUnreads))
        bind(filters, #selector(openFilters))
        bind(reset, #selector(resetQuery))
        bind(expand, #selector(expandSelection))
        icon(search, "magnifyingglass", "Search Activity", #selector(revealSearch))
        icon(sort, "arrow.up.arrow.down", "Sort activity", #selector(openSort))
        icon(overflow, "ellipsis", "More Activity controls", #selector(showOverflow))
        density.setAccessibilityLabel("Row density")
        query.placeholderString = "Search activity"
        query.setAccessibilityIdentifier("activity-search")
        query.setAccessibilityLabel("Search activity")
        query.delegate = self
        query.sendsSearchStringImmediately = true
        query.target = self
        query.action = #selector(searchEdited)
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
        table.setAccessibilityLabel("Activity notifications")
        table.target = self
        table.action = #selector(openClickedRow)
        table.command = { [weak self] key in self?.applyListKey(key) ?? false }
        table.contextAction = { [weak self] row in self?.send(ActivityFeedAction.more, at: row) }
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in self?.didScroll() }
    }

    private func configureFeedback() {
        emptyHeading.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        emptyHeading.alignment = .center
        empty.alignment = .center
        empty.maximumNumberOfLines = 3
        notice.maximumNumberOfLines = 2
        notice.setAccessibilityRole(.staticText)
        bind(olderMentions, #selector(loadOlderMentions))
        bind(emptyHistory, #selector(loadOlderMentions))
    }

    /// Installs a presentation snapshot while preserving the focused ID and the bounding row at the top.
    package func show(_ state: ActivityFeedState) {
        let previous = self.state
        let sameView = previous.selectedTab == state.selectedTab && previous.query == state.query && previous.cleared == state.cleared
        let atTop = scroll.contentView.bounds.minY <= 0
        let anchor = sameView && !atTop ? scrollAnchor() : nil
        let selection = sameView ? row(at: table.selectedRow)?.id : nil
        self.state = state
        updateTabs()
        updateToolbar()
        updateList(previous: previous, sameView: sameView, resetOffset: !sameView || atTop, anchor: anchor, selection: selection)
        needsLayout = true
    }

    private func updateList(previous: ActivityFeedState, sameView: Bool, resetOffset: Bool, anchor: ScrollAnchor?, selection: String?) {
        let sameRows = sameView && previous.rows.map(\.id) == state.rows.map(\.id)
        let baseHeight = ActivityNotificationRowView.height(for: state.density, scale: style.scale)
        let remeasure = previous.density != state.density || table.rowHeight != baseHeight
        if remeasure { table.rowHeight = baseHeight }
        if !sameRows {
            if sameView {
                // Keep the row views and their tracking areas for notifications that stayed in the feed.
                let difference = state.rows.map(\.id).difference(from: previous.rows.map(\.id))
                let removed = IndexSet(difference.removals.compactMap { change in
                    if case .remove(let index, _, _) = change { return index }
                    return nil
                })
                let inserted = IndexSet(difference.insertions.compactMap { change in
                    if case .insert(let index, _, _) = change { return index }
                    return nil
                })
                table.beginUpdates()
                table.removeRows(at: removed, withAnimation: [])
                table.insertRows(at: inserted, withAnimation: [])
                table.endUpdates()
            } else {
                table.reloadData()
            }
            if let selection, let index = index(of: selection) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
        }
        let resized = if !sameRows || remeasure {
            IndexSet(integersIn: state.rows.indices)
        } else {
            IndexSet(state.rows.indices.filter { index in
                let old = previous.rows[index]
                let new = state.rows[index]
                return old.context != new.context || old.preview != new.preview || (old.unread == 0) != (new.unread == 0)
            })
        }
        if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
        if !sameRows || !resized.isEmpty {
            if let anchor, let index = index(of: anchor.id) {
                scroll.contentView.scroll(to: CGPoint(x: 0, y: max(0, table.rect(ofRow: index).minY + anchor.offset)))
            } else if resetOffset {
                scroll.contentView.scroll(to: .zero)
            }
        }
        updateVisibleRows()
        if state.rows.last?.id != requestedPage || !state.canLoadMore { requestedPage = nil }
        emptyHeading.stringValue = state.isLoading && state.rows.isEmpty ? "Loading activity…" : state.emptyTitle
        empty.stringValue = state.emptyMessage
        emptyState.setAccessibilityLabel([emptyHeading.stringValue, state.emptyMessage].filter { !$0.isEmpty }.joined(separator: ". "))
        notice.stringValue = state.notices ?? ""
        for action in [olderMentions, emptyHistory] {
            action.title = state.olderMentionsAction ?? ""
            action.isEnabled = state.olderMentionsAction != nil && !state.isLoading
        }
        emptyHistory.isHidden = state.olderMentionsAction == nil
        emptyHistory.sizeToFit()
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

    private func updateToolbar() {
        pageCheck.isEnabled = !state.rows.isEmpty
        unread.state = state.unreadOnly ? .on : .off
        unread.isEnabled = !state.cleared
        filters.title = state.activeFilterCount == 0 ? "Filters" : "Filters (\(state.activeFilterCount))"
        filters.setAccessibilityLabel(filters.title)
        scope.stringValue = state.scope ?? ""
        density.show([StripItem(id: "detailed", title: "Detailed"), StripItem(id: "dense", title: "Dense")],
                     selected: state.density == .detailed ? "detailed" : "dense") { [weak self] id in
            self?.onAction(.setDensity(id == "dense" ? .dense : .detailed))
        }
        if !state.query.isEmpty { searching = true }
        if state.query != query.stringValue { query.stringValue = state.query }
        bulk.show(state, style: style) { [weak self] in self?.onAction($0) }
        if let count = state.filteredRowCount {
            expand.title = "\(state.checkedCount) selected on this page. Select all \(count)"
        }
    }

    package func updateStyle(_ style: ActivityFeedStyle) {
        self.style = style
        layer?.backgroundColor = style.surface.cgColor
        heading.font = style.headingFont
        heading.textColor = style.ink
        emptyHeading.font = style.font(17, emphasized: true)
        emptyHeading.textColor = style.ink
        for label in [empty, notice, scope] {
            label.font = style.font(13)
            label.textColor = style.metadata
        }
        tabs.setColours { _ in TabStripColours(rest: style.metadata, selected: style.ink, underline: style.tabUnderline ?? style.accent) }
        guard !state.tabs.isEmpty else { return }
        show(state)
    }

    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = style.surface.cgColor }
        table.needsDisplay = true
    }

    /// Keeps open detail and table focus independent. Opening a row is always an explicit operation.
    package func focusRow(_ id: String) {
        guard let index = index(of: id) else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
        hostingWindow?.makeFirstResponder(table)
    }

    package func focusSearch() {
        searching = true
        needsLayout = true
        layoutSubtreeIfNeeded()
        hostingWindow?.makeFirstResponder(query)
    }

    /// Returns a visible row for an anchored action menu and falls back to the table at its scroll position.
    package func sourceAnchor(for id: String) -> NSView {
        guard let index = index(of: id) else { return table }
        return table.view(atColumn: 0, row: index, makeIfNecessary: false) ?? table
    }

    package func numberOfRows(in tableView: NSTableView) -> Int { state.rows.count }

    package func tableView(_ tableView: NSTableView, heightOfRow index: Int) -> CGFloat {
        guard let row = row(at: index) else { return tableView.rowHeight }
        return ActivityNotificationRowView.height(for: row, density: state.density, style: style, width: measuredRowWidth)
    }

    package func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row index: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("activity-row")
        let cell = (tableView.makeView(withIdentifier: identifier, owner: self) as? ActivityNotificationRowView)
            ?? ActivityNotificationRowView(style: style)
        cell.identifier = identifier
        configure(cell, index: index)
        return cell
    }

    package func tableViewSelectionDidChange(_ notification: Notification) { updateVisibleRows() }

    private func updateVisibleRows() {
        let visible = table.rows(in: scroll.contentView.bounds)
        guard visible.location != NSNotFound else { return }
        for index in visible.location ..< NSMaxRange(visible) {
            if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? ActivityNotificationRowView {
                configure(cell, index: index)
            }
        }
    }

    private func configure(_ cell: ActivityNotificationRowView, index: Int) {
        guard let row = row(at: index) else { return }
        cell.show(row, density: state.density, style: style, cleared: state.cleared, selecting: state.checkedCount > 0,
                  focused: table.selectedRow == index && hostingWindow?.firstResponder === table) { [weak self] in self?.onAction($0) }
    }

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

    private func applyListKey(_ key: String) -> Bool {
        if key == "escape", state.checkedCount > 0 {
            onAction(.cancelSelection)
            return true
        }
        guard let current = row(at: table.selectedRow) else { return false }
        switch key {
        case "return": onAction(.reply(current.id))
        case "x", " ": onAction(.check(current.id, range: false))
        case "r": onAction(.mark(current.id, unread: false))
        case "c", "e": onAction(.clear(current.id))
        default: return false
        }
        return true
    }

    package func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === query { searchEdited() }
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === query, commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if query.stringValue.isEmpty {
            searching = false
            needsLayout = true
            hostingWindow?.makeFirstResponder(search)
        } else {
            query.stringValue = ""
            searchEdited()
        }
        return true
    }

    @objc private func searchEdited() {
        if query.stringValue != state.query { onAction(.search(query.stringValue)) }
    }

    private var requestedPage: String?

    private func didScroll() {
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
    @objc private func toggleUnreads() { onAction(.toggleUnreads) }
    @objc private func revealSearch() { focusSearch() }
    @objc private func resetQuery() { onAction(.reset) }
    @objc private func expandSelection() { onAction(.selectAll) }
    @objc private func openSort() { onAction(.sort) }
    @objc private func loadOlderMentions() { onAction(.loadOlderMentions) }
    @objc private func detailed() { onAction(.setDensity(.detailed)) }
    @objc private func dense() { onAction(.setDensity(.dense)) }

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
        for (title, action) in [("Sort activity…", #selector(openSort)), ("Detailed", #selector(detailed)), ("Dense", #selector(dense))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
        }
        if state.canReset {
            menu.addItem(withTitle: "Reset filters", action: #selector(resetQuery), keyEquivalent: "").target = self
        }
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: overflow.bounds.height), in: overflow)
    }

    package override func layout() {
        super.layout()
        layoutHeader()
        let top = layoutToolbar(start: 83)
        layoutContent(start: top)
    }

    private func layoutHeader() {
        let width = bounds.width
        place(heading, x: 16, y: 10, w: width - 72, h: 29)
        place(settings, x: width - 44, y: 8, w: 28, h: 28)
        let size = tabs.intrinsicContentSize
        viewOverflow.isHidden = size.width <= width - 66
        place(addView, x: viewOverflow.isHidden ? 16 + size.width + 8 : width - 44, y: 48, w: 28, h: 28)
        let selected = state.tabs.first { $0.id == state.selectedTab }
        viewOverflow.toolTip = selected.map { "All Activity views (\($0.visibleTitle) selected)" } ?? "All Activity views"
        if !viewOverflow.isHidden { place(viewOverflow, x: width - 74, y: 48, w: 28, h: 28) }
        let tabWidth = max(0, width - (viewOverflow.isHidden ? 66 : 96))
        place(tabs, x: 16, y: 48, w: tabWidth, h: max(29, size.height))
        let focusedTab = hostingWindow?.firstResponder as? NSButton
        tabs.fitTabs(in: tabWidth)
        if let focusedTab, focusedTab.isHidden, tabs.buttons.contains(where: { $0 === focusedTab }) {
            hostingWindow?.makeFirstResponder(viewOverflow)
        }
        place(rule, x: 0, y: 82, w: width, h: 1)
    }

    private func layoutToolbar(start: CGFloat) -> CGFloat {
        let selected = state.checkedCount > 0
        bulk.isHidden = !selected
        actions.forEach { $0.isHidden = selected }
        var y = start + 44
        if selected {
            place(bulk, x: 0, y: start, w: bounds.width, h: 44)
        } else {
            layoutActions(y: start + 8)
        }
        let expanded = selected && state.selectAllOffered && state.filteredRowCount != nil
        expand.isHidden = !expanded
        if expanded {
            place(expand, x: 16, y: y, w: bounds.width - 32, h: 28)
            y += 30
        }
        query.isHidden = selected || !searching
        if !query.isHidden {
            place(query, x: 16, y: y, w: bounds.width - 32, h: 28)
            y += 38
        }
        return y
    }

    private func layoutActions(y: CGFloat) {
        let width = bounds.width
        let compact = width < 540
        let iconOnly = width < 640
        var leading: CGFloat = 16
        for (control, size) in [(pageCheck, 102.0), (unread, 78), (filters, iconOnly ? 30 : 94), (search, 30)] {
            place(control, x: leading, y: y, w: size, h: 28)
            leading += size + 6
        }
        filters.image = iconOnly ? NSImage(systemSymbolName: "line.3.horizontal.decrease", accessibilityDescription: nil) : nil
        filters.imagePosition = iconOnly ? .imageOnly : .noImage
        density.isHidden = compact
        sort.isHidden = compact
        reset.isHidden = compact || !state.canReset
        scope.isHidden = compact || scope.stringValue.isEmpty
        overflow.isHidden = !compact
        if compact {
            place(overflow, x: width - 44, y: y, w: 28, h: 28)
        } else {
            place(density, x: width - 145, y: y, w: 129, h: 28)
            place(sort, x: width - 179, y: y, w: 28, h: 28)
            if state.canReset {
                place(reset, x: leading, y: y, w: 58, h: 28)
                leading += 64
            }
            place(scope, x: leading, y: y + 5, w: width - 185 - leading, h: 20)
        }
    }

    private func layoutContent(start: CGFloat) {
        let width = bounds.width
        var bottom = bounds.height
        let isEmpty = state.rows.isEmpty
        olderMentions.isHidden = isEmpty || state.olderMentionsAction == nil
        if !olderMentions.isHidden {
            bottom -= 38
            let buttonWidth = min(max(0, width - 32), max(100, olderMentions.intrinsicContentSize.width + 12))
            place(olderMentions, x: 16, y: bottom + 4, w: buttonWidth, h: 28)
        }
        notice.isHidden = notice.stringValue.isEmpty
        if !notice.isHidden {
            bottom -= 44
            place(notice, x: 16, y: bottom + 5, w: width - 32, h: 38)
        }
        scroll.isHidden = isEmpty
        place(scroll, x: 0, y: start, w: width, h: max(0, bottom - start))
        let rowWidth = width
        if rowWidth != measuredRowWidth {
            let anchor = scrollAnchor()
            let selected = table.selectedRow
            measuredRowWidth = rowWidth
            table.setFrameSize(CGSize(width: rowWidth, height: table.frame.height))
            table.tableColumns.first?.width = rowWidth
            // AppKit can keep the old row frames when the same table moves between shell panes.
            table.reloadData()
            table.tile()
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: state.rows.indices))
            if state.rows.indices.contains(selected) {
                table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            }
            if let anchor, let index = index(of: anchor.id) {
                let row = table.rect(ofRow: index)
                let y = row.minY + min(anchor.offset, max(0, row.height - 1))
                let origin = scroll.contentView.constrainBoundsRect(CGRect(origin: CGPoint(x: 0, y: y), size: scroll.contentView.bounds.size)).origin
                scroll.contentView.scroll(to: origin)
            }
        }
        emptyState.isHidden = !isEmpty
        empty.isHidden = state.emptyMessage.isEmpty
        place(emptyState, x: 0, y: start, w: width, h: max(0, bottom - start))
    }

    private func place(_ view: NSView, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) {
        let width = max(0, w)
        let leading = userInterfaceLayoutDirection == .rightToLeft ? bounds.maxX - x - width : x
        view.frame = CGRect(x: leading, y: y, width: width, height: h)
    }

    private func bind(_ button: NSButton, _ action: Selector) {
        button.target = self
        button.action = action
    }

    private func icon(_ button: NSButton, _ symbol: String, _ title: String, _ action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.setAccessibilityLabel(title)
        button.toolTip = title
        bind(button, action)
    }
}

/// VoiceOver reaches the same icon action as a pointer click.
final class ActivityIconButton: ActionButtonView {
    /// The button reports whether its target handled the action.
    override func accessibilityPerformPress() -> Bool {
        isEnabled && sendAction(action, to: target)
    }
}

/// Keeps Activity's one-key actions local to the focused native list.
private final class ActivityFeedTable: NSTableView {
    var command: (String) -> Bool = { _ in false }
    var contextAction: (Int) -> Void = { _ in }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let key: String
        switch event.keyCode {
        case 36, 76: key = "return"
        case 53: key = "escape"
        default: key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        }
        if modifiers.isEmpty && command(key) { return }
        super.keyDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let index = row(at: convert(event.locationInWindow, from: nil))
        if index >= 0 { contextAction(index) }
        else { super.rightMouseDown(with: event) }
    }
}
