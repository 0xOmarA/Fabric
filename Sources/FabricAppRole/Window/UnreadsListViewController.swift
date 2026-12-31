package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStrings
internal import FabricRichText
internal import FabricSync
internal import FabricTextLayout
internal import FabricUI

/// The Unreads view in the list pane (Slack's All unreads, shortcut census rows 042 to 046): every conversation with
/// unread messages in the sidebar's order, each a group headed by its name, its count and Mark as read, with its unread
/// messages oldest first, applied once per frame from `UnreadGroupsModel`. A click, or Return on a message, opens the
/// conversation at it, and Unreads stays the view; the caret opens or collapses a group, and Mark as read reads the whole
/// conversation, which then leaves the view. Up and Down move between rows. Left collapses a conversation
/// and Right expands it, with the keyboard staying on the same conversation.
///
/// ```swift
/// let unreads = UnreadsListViewController(scheduler: scheduler, locale: locale, open: window.open, markRead: window.markRead)
/// unreads.show(UnreadGroupsModel(own: device, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter))
/// ```
package final class UnreadsListViewController: ProgrammaticViewController, FrameClient {
    /// One line of the list: a conversation's header or one of its messages.
    package enum Entry: Equatable {
        /// A conversation's header, open or collapsed.
        case header(UnreadGroup, collapsed: Bool)
        /// One unread message.
        case message(UnreadMessageRow)
    }

    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The locale texts are formatted in.
    private let locale: Locale
    weak var avatars: (any RoomAvatarImages)?
    private let open: (Destination) -> Void
    /// Marks a conversation read.
    private let markRead: (RoomId) -> Void
    /// The kit's heading, field and viewport.
    private var pane: MentionsListPane?
    private var scrolling: NotificationObservation?
    /// The rows.
    package let table = MentionsTable()
    /// The empty state while it replaces the table.
    private var emptyState: ContentStateView?
    /// The failure of a first read, in the rows' place, or above the rows kept.
    private var failure: InlineNoticeView?
    package private(set) var model: UnreadGroupsModel?
    /// The lines the table shows.
    package private(set) var entries: [Entry] = []
    var changed: () -> Void = {}
    /// Keep the incoming table mounted for immediate keys while the previous
    /// surface is still visible. The first useful frame ends the handoff.
    var reveal: (() -> Void)?
    func revealIfWaiting() {
        let finish = reveal
        reveal = nil
        finish?()
    }
    var showRooms: () -> Void = {}
    /// Only the editor the reader actually left can resume on dismissal.
    weak var interruptedEditor: ComposerTextView?
    var backTitle = L10n.unreadsShowRooms()

    /// Follow the first visible preview, skipping collapsed conversations.
    var firstUnread: Int? {
        entries.firstIndex { if case .message = $0 { true } else { false } }
    }

    func openFirst() {
        guard let firstUnread else { return }
        table.selectRowIndexes(IndexSet(integer: firstUnread), byExtendingSelection: false)
        table.scrollRowToVisible(firstUnread)
        activate(row: firstUnread)
    }
    /// Whether a frame is asked for.
    private var frameRequested = false
    private var rowWidth: CGFloat = 0

    /// An Unreads view applying at `scheduler`'s frames.
    package init(
        scheduler: any FrameScheduling, locale: Locale, open: @escaping (Destination) -> Void, markRead: @escaping (RoomId) -> Void
    ) {
        self.scheduler = scheduler
        self.locale = locale
        self.open = open
        self.markRead = markRead
        super.init()
    }

    /// What holds the keyboard: the table, or the pane while a state covers it.
    package var keyboardTarget: NSView {
        emptyState != nil || (failure != nil && entries.isEmpty) ? (pane ?? table) : table
    }

    /// Whether the empty state shows in the rows' place.
    package var showsEmptyState: Bool {
        emptyState != nil
    }

    /// Builds the heading and the table.
    package override func loadView() {
        table.dataSource = self
        table.delegate = self
        table.selectionHighlightStyle = .regular
        table.floatsGroupRows = true
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.onReturn = { [weak self] row in
            self?.activate(row: row)
        }
        table.onOpenFirst = { [weak self] in self?.openFirst() }
        table.onCancel = { [weak self] in self?.showRooms() }
        table.onDisclosure = { [weak self] expand in self?.discloseSelection(expand) }
        table.setAccessibilityLabel(L10n.unreadsListLabel())
        let pane = MentionsListPane(
            heading: L10n.unreadsHeader(), font: FabricFont.font(.headerTitle),
            ink: FabricColor.color(.nameText), fill: FabricColor.color(.tabField), table: table)
        pane.heading.setVoiceOverRole(.headingRole)
        pane.back.image = FabricSymbol.image(SymbolUse(.chevronLeft, 14, .semibold))
        pane.back.toolTip = backTitle
        pane.back.setVoiceOverLabel(backTitle)
        pane.back.target = self
        pane.back.action = #selector(leaveUnreads(_:))
        pane.back.isHidden = false
        self.pane = pane
        let clip = pane.scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        scrolling = NotificationObservation(center: .default, names: [NSView.boundsDidChangeNotification], object: clip, delivery: .duringPost) {
            [weak self] in self?.loadMoreIfNeeded()
        }
        view = pane
    }

    @objc private func leaveUnreads(_ sender: Any?) {
        showRooms()
    }

    package override func viewDidLayout() {
        super.viewDidLayout()
        // The scroll view and table can still have their previous width.
        // Size the rows for the pane AppKit is about to display.
        guard let scroll = pane?.scrollView else { return }
        let width = NSScrollView.contentSize(
            forFrameSize: view.bounds.size, horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self,
            borderType: scroll.borderType, controlSize: scroll.verticalScroller?.controlSize ?? .regular, scrollerStyle: scroll.scrollerStyle).width
        guard width > 0, rowWidth != width else { return }
        let anchor = readingPosition(in: entries)
        rowWidth = width
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: entries.indices))
        }
        restore(anchor)
    }

    package func show(_ model: UnreadGroupsModel) {
        self.model = model
        table.openingSelection.begin()
        entries = []
        table.reloadData()
        requestFrame()
    }

    /// Applies the model's groups.
    package func frame(_ tick: FrameTick) {
        frameRequested = false
        guard let model else {
            return
        }
        let (content, collapsed) = withObservationTracking {
            (model.content, model.collapsed)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        let output: UnreadGroupsOutput? =
            switch content {
            case .loaded(let output), .failedKeeping(let output, _): output
            case .loading, .failed: nil
            }
        let failed: Bool =
            switch content {
            case .failed, .failedKeeping: true
            case .loading, .loaded: false
            }
        showFailure(failed)
        apply(output?.groups ?? [], collapsed: collapsed, loaded: output != nil && output?.nextLimit == nil)
        if !entries.isEmpty || failed || (output != nil && output?.nextLimit == nil) {
            revealIfWaiting()
            table.openingSelection.finish(in: table)
        }
        loadMoreIfNeeded()
        changed()
    }

    /// Start the next page a screen ahead of the reader. A snapshot whose
    /// candidate messages were all hidden must still advance.
    private func loadMoreIfNeeded() {
        guard let model, let visible = pane?.scrollView.contentView.bounds, visible.height > 0 else { return }
        if entries.isEmpty || table.bounds.height - visible.maxY <= visible.height {
            model.loadMore()
        }
    }

    /// The lines of `groups`: each header, then its messages unless collapsed.
    package static func entries(of groups: [UnreadGroup], collapsed: Set<RoomId>) -> [Entry] {
        groups.flatMap { group -> [Entry] in
            let shut = collapsed.contains(group.id)
            return [.header(group, collapsed: shut)] + (shut ? [] : group.messages.map(Entry.message))
        }
    }

    /// Shows the lines of `groups`, keeping the selection on the same line when it stays.
    private func apply(_ groups: [UnreadGroup], collapsed: Set<RoomId>, loaded: Bool) {
        showEmptyState(loaded && groups.isEmpty)
        let next = Self.entries(of: groups, collapsed: collapsed)
        guard next != entries else {
            return
        }
        let selected = entries.indices.contains(table.selectedRow) ? Self.identity(of: entries[table.selectedRow]) : nil
        let anchor = readingPosition(in: next)
        entries = next
        table.reloadData()
        if let selected, let row = entries.firstIndex(where: { Self.identity(of: $0) == selected }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        } else if selected != nil {
            table.deselectAll(nil)
        }
        restore(anchor)
    }

    /// Another device can remove a whole group above the viewport. Keep the first
    /// surviving visible entry at the same offset, including partially visible cards.
    private func readingPosition(in next: [Entry]) -> (row: Int, offset: CGFloat)? {
        // A shrinking parent clips the old table before the scroll view resizes.
        // Only the clip view's own bounds describe where the person scrolled.
        guard let visible = table.enclosingScrollView?.contentView.bounds, visible.minY > 0, !next.isEmpty else { return nil }
        let rows = table.rows(in: visible)
        for index in rows.location..<NSMaxRange(rows) where entries.indices.contains(index) {
            let id = Self.identity(of: entries[index])
            if let row = next.firstIndex(where: { Self.identity(of: $0) == id }) {
                return (row, visible.minY - table.rect(ofRow: index).minY)
            }
        }
        return nil
    }

    private func restore(_ position: (row: Int, offset: CGFloat)?) {
        guard let position, let scroll = table.enclosingScrollView else { return }
        let y = table.rect(ofRow: position.row).minY + position.offset
        scroll.contentView.scroll(to: CGPoint(x: 0, y: max(0, y)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// A line's identity across reads: the conversation of a header, the message of a row.
    private static func identity(of entry: Entry) -> String {
        switch entry {
        case .header(let group, _): "room:\(group.id.rawValue)"
        case .message(let row): "event:\(row.id.rawValue)"
        }
    }

    /// The conversation of the selected line: its header or the group of its message.
    package var selectedGroup: RoomId? {
        guard entries.indices.contains(table.selectedRow) else {
            return nil
        }
        switch entries[table.selectedRow] {
        case .header(let group, _): return group.id
        case .message(let row): return row.room
        }
    }

    /// Select the header before hiding its messages. Right on an already open header enters the group.
    private func discloseSelection(_ expand: Bool) {
        guard let room = selectedGroup, let model, let header = entries.firstIndex(where: {
            if case .header(let group, _) = $0 { group.id == room } else { false }
        }) else { return }
        let collapsed = model.collapsed.contains(room)
        if !expand {
            table.selectRowIndexes(IndexSet(integer: header), byExtendingSelection: false)
            table.scrollRowToVisible(header)
        } else if !collapsed, table.selectedRow == header, entries.indices.contains(header + 1),
            case .message(let next) = entries[header + 1], next.room == room {
            table.selectRowIndexes(IndexSet(integer: header + 1), byExtendingSelection: false)
            table.scrollRowToVisible(header + 1)
        }
        if expand == collapsed { model.setCollapsed(!expand, room) }
    }

    /// Marks the conversation of the selected line read.
    package func markSelectedGroupRead() {
        guard let room = selectedGroup else {
            return
        }
        markRead(room)
    }

    /// A click, or Return: a message opens; a header opens or collapses its group.
    func activate(row: Int) {
        guard entries.indices.contains(row) else {
            return
        }
        switch entries[row] {
        case .header(let group, let collapsed): model?.setCollapsed(!collapsed, group.id)
        case .message(let message): open(message.destination)
        }
    }

    /// A click on a line.
    @objc private func rowClicked(_ sender: Any?) {
        activate(row: table.clickedRow)
    }

    /// Shows or hides the empty state, the rows taking its place.
    private func showEmptyState(_ empty: Bool) {
        guard empty != showsEmptyState, let pane else { return }
        let window = FormKit.window(of: pane)
        // Hiding the focused table otherwise activates the toolbar search field.
        if empty, let responder = window?.firstResponder as? NSView, responder === table || responder.isDescendant(of: table) {
            window?.makeFirstResponder(pane)
        }
        if empty {
            let back = ContentLinkButton(title: backTitle, font: FabricFont.font(.listEmptyBody))
            back.target = self
            back.action = #selector(leaveUnreads(_:))
            emptyState = SidebarActivityState.empty(
                title: L10n.unreadsEmptyTitle(), body: L10n.unreadsEmptyLine(), back: back, appearance: DesignAppearance(view.effectiveAppearance))
        } else {
            if let emptyState, let focus = window?.firstResponder as? NSView, focus.isDescendant(of: emptyState) {
                window?.makeFirstResponder(pane)
            }
            emptyState = nil
        }
        pane.show(emptyState)
        if !empty, failure == nil, window?.firstResponder === pane {
            window?.makeFirstResponder(table)
        }
    }

    /// Shows a failed read with Try Again: in the rows' place before any read, above the rows kept after.
    private func showFailure(_ failed: Bool) {
        guard failed != (failure != nil) else {
            return
        }
        guard failed else {
            failure = nil
            pane?.showNotice(nil)
            pane?.show(emptyState)
            return
        }
        let notice = makeInlineRetryNotice(sentence: L10n.unreadsLocalReadFailed(), retry: .tryAgain { [weak self] in
            self?.model?.retry()
        }, appearance: DesignAppearance(view.effectiveAppearance))
        failure = notice
        if entries.isEmpty {
            pane?.showInitialFailure(notice)
        } else {
            pane?.showNotice(notice)
        }
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard !frameRequested else {
            return
        }
        frameRequested = true
        scheduler.requestFrame(for: self)
    }

    /// A header's words, symbols and actions.
    private func header(of group: UnreadGroup, collapsed: Bool) -> UnreadGroupHeaderView {
        let name = group.roomName.map { RoomListText.title(RoomTitle($0, locale: locale), locale: locale) } ?? group.id.rawValue
        let symbol: SymbolName =
            switch group.roomMark {
            case .person: .personFill
            case .room(let access): access.sidebarSymbol
            }
        let count = switch group.count {
        case .exact(let number): L10n.unreadsGroupCount(count: number)
        case .atLeast(let number): L10n.unreadsGroupAtLeast(count: number)
        }
        let header = UnreadGroupHeaderView(
            title: name, count: count, markReadTitle: L10n.unreadsMarkRead(),
            markReadImage: FabricSymbol.image(SymbolUse(.checkmark, 14, .semibold)),
            caret: FabricSymbol.image(SymbolUse(collapsed ? .chevronRight : .chevronDown, 11, .semibold)),
            mark: FabricSymbol.image(SymbolUse(symbol, 12, .regular)),
            titleFont: FabricFont.font(.senderName), countFont: FabricFont.font(.mentionsRowContext),
            ink: FabricColor.color(.nameText), secondaryInk: FabricColor.color(.metaText), actionInk: FabricColor.color(.link))
        let room = UserText(name)
        let toggle = collapsed ? L10n.unreadsExpandRoom(room: room) : L10n.unreadsCollapseRoom(room: room)
        header.caret.setVoiceOverLabel(toggle)
        header.caret.toolTip = toggle
        let mark = L10n.unreadsMarkRoom(room: room)
        header.markRead.setVoiceOverLabel(mark)
        header.markRead.toolTip = mark
        header.onToggle = { [weak self] in self?.model?.setCollapsed(!collapsed, group.id) }
        header.onMarkRead = { [weak self] in self?.markRead(group.id) }
        header.setAccessibilityElement(true)
        header.setAccessibilityRole(.group)
        header.setAccessibilityLabel("\(name), \(count)")
        return header
    }
}

/// The lines.
extension UnreadsListViewController: NSTableViewDataSource, NSTableViewDelegate {
    package func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        guard entries.indices.contains(row), case .header = entries[row] else { return false }
        return true
    }

    /// One line per entry.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    /// A header's height or a message card's.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard entries.indices.contains(row), case .message(let message) = entries[row] else {
            return UnreadGroupHeaderView.height(forWidth: rowWidth)
        }
        guard case .shown(let content) = message.event else { return ActivityCardGeometry.mentionHeight }
        let font = FabricFont.font(ActivityCardGeometry.readingWidth(rowWidth) ? .messageBody : .mentionsRowMessage)
        return ActivityCardGeometry.height(for: excerpt(content).text, width: rowWidth, font: font)
    }

    private func excerpt(_ content: TimelineItemContent) -> (text: String, mentions: [Range<Int>]) {
        if case .message(let message) = content, case .naming(let me) = message.mentionsOfYou.pills {
            return VisibleText.shown(of: message.document, marking: .user(me))
        }
        let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale, remedies: .unknown)
        return (TimelineText.summary(of: content, context: context), [])
    }

    /// Move between messages. A folded conversation still needs one stop to reopen it.
    /// Left from any message selects its heading and folds the group.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard entries.indices.contains(row) else { return false }
        if case .header(let group, let collapsed) = entries[row] {
            return collapsed || group.messages.isEmpty
        }
        return true
    }

    /// A message uses the sidebar's card row; a header is a plain row holding the kit's header.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard entries.indices.contains(row) else { return nil }
        guard case .message(let message) = entries[row] else {
            return UnreadHeaderRow()
        }
        let view = tableView.makeView(withIdentifier: ActivityMentionCard.reuseIdentifier, owner: nil) as? ActivityMentionCard
            ?? SidebarActivityState.unreadRow()
        let activate: () -> Bool = { [weak self] in
            guard let self, entries.contains(.message(message)) else {
                return false
            }
            open(message.destination)
            return true
        }
        if case .shown(let content) = message.event, let header = TimelineRowHeader.header(of: content) {
            let preview = excerpt(content)
            view.show(
                time: message.time, sender: TimelineText.senderName(header.senderLabel), excerpt: preview.text, mentions: preview.mentions,
                picture: .generated(header.sender), open: activate)
            if let photo = header.senderAvatar {
                view.portrait.show(person: PersonPictureInput(user: header.sender, photo: photo, room: message.room), from: avatars)
            }
        } else {
            view.show(time: message.time, sender: "", excerpt: "", picture: .unknown, open: activate)
        }
        return view
    }

    /// Returning nil for a message exposes the row's press target. An empty cell masks it from VoiceOver.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row), case .header(let group, let collapsed) = entries[row] else {
            return nil
        }
        return header(of: group, collapsed: collapsed)
    }
}

/// AppKit's floating group background can be transparent over the scrolling previews.
/// Fill the whole band and draw the keyboard position using the same palette as the cards.
private final class UnreadHeaderRow: NSTableRowView {
    override var isSelected: Bool { didSet { needsDisplay = true } }
    override var isEmphasized: Bool { didSet { needsDisplay = true } }

    override func drawBackground(in dirtyRect: NSRect) {
        FabricColor.color(.tabField).setFill()
        dirtyRect.intersection(bounds).fill()
        if isSelected {
            ActivityCard.draw(in: bounds.insetBy(dx: 6, dy: 1), state: isEmphasized ? .focused : .selected, palette: .fabric())
        }
    }

    override func drawSelection(in dirtyRect: NSRect) {}
}
