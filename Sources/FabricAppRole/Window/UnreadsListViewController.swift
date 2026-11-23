package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricStrings
internal import FabricRichText
internal import FabricSync
internal import FabricUI

/// The Unreads view in the list pane (Slack's All unreads, shortcut census rows 042 to 046): every conversation with
/// unread messages in the sidebar's order, each a group headed by its name, its count and Mark as read, with its unread
/// messages oldest first, applied once per frame from `UnreadGroupsModel`. A click, or Return on a message, opens the
/// conversation at it, and Unreads stays the view; the caret opens or collapses a group, and Mark as read reads the whole
/// conversation, which then leaves the view. The keys (↑ ↓ between messages, ← → on a group, Escape for Mark as read)
/// come from the shortcut registry through `toggleSelectedGroup` and `markSelectedGroupRead`, never from bindings here.
///
/// ```swift
/// let unreads = UnreadsListViewController(scheduler: scheduler, locale: locale, open: window.open, markRead: window.markRead)
/// unreads.show(UnreadGroupsModel(own: device, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter))
/// ```
package final class UnreadsListViewController: NSViewController, FrameClient {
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
    /// Opens a message.
    private let open: (Destination) -> Void
    /// Marks a conversation read.
    private let markRead: (RoomId) -> Void
    /// The kit's heading, field and viewport.
    private var pane: MentionsListPane?
    /// The rows.
    package let table = MentionsTable()
    /// The empty state while it replaces the table.
    private var emptyState: ContentStateView?
    /// The failure of a first read, in the rows' place, or above the rows kept.
    private var failure: InlineNoticeView?
    /// The groups shown.
    package private(set) var model: UnreadGroupsModel?
    /// The lines the table shows.
    package private(set) var entries: [Entry] = []
    /// Whether a frame is asked for.
    private var frameRequested = false

    /// An Unreads view applying at `scheduler`'s frames.
    package init(
        scheduler: any FrameScheduling, locale: Locale, open: @escaping (Destination) -> Void, markRead: @escaping (RoomId) -> Void
    ) {
        self.scheduler = scheduler
        self.locale = locale
        self.open = open
        self.markRead = markRead
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) { nil }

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
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.onReturn = { [weak self] row in
            self?.activate(row: row)
        }
        table.setAccessibilityLabel(L10n.unreadsListLabel())
        let pane = MentionsListPane(
            heading: L10n.unreadsHeader(), font: FabricFont.font(.headerTitle),
            ink: FabricColor.color(.nameText), fill: FabricColor.color(.tabField), table: table)
        pane.heading.setVoiceOverRole(.headingRole)
        self.pane = pane
        view = pane
    }

    /// Shows `model`'s groups.
    package func show(_ model: UnreadGroupsModel) {
        self.model = model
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
        apply(output?.groups ?? [], collapsed: collapsed, loaded: output != nil)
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
        entries = next
        table.reloadData()
        if let selected, let row = entries.firstIndex(where: { Self.identity(of: $0) == selected }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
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

    /// Opens or collapses the group of the selected line (Slack's ← and →, bound by the shortcut registry).
    package func toggleSelectedGroup() {
        guard let room = selectedGroup, let model else {
            return
        }
        model.setCollapsed(!model.collapsed.contains(room), room)
    }

    /// Marks the conversation of the selected line read (Slack's Escape on a group, bound by the shortcut registry).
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
        guard empty != showsEmptyState else {
            return
        }
        emptyState = empty
            ? SidebarActivityState.empty(
                title: L10n.unreadsEmptyTitle(), body: L10n.unreadsEmptyLine(), appearance: DesignAppearance(view.effectiveAppearance))
            : nil
        pane?.show(emptyState)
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

    /// A message's card: its conversation and time, its sender and its text.
    private func words(of row: UnreadMessageRow) -> ActivityMentionCard.Content {
        let context = L10n.mentionsContext(room: "", time: row.time)
        let parts = ActivityMentionCard.ContextParts(room: "", time: row.time, glyph: nil)
        guard case .shown(let content) = row.event, let header = TimelineRowHeader.header(of: content) else {
            return ActivityMentionCard.Content(event: row.id, address: nil, context: context, sender: "", excerpt: "", picture: .unknown, contextParts: parts)
        }
        let rowContext = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale, remedies: .unknown)
        return ActivityMentionCard.Content(
            event: row.id, address: header.senderAvatar, context: context, sender: TimelineText.senderName(header.senderLabel),
            excerpt: TimelineText.summary(of: content, context: rowContext), picture: .generated(header.sender), contextParts: parts)
    }

    /// A header's words, symbols and actions.
    private func header(of group: UnreadGroup, collapsed: Bool) -> UnreadGroupHeaderView {
        let name = group.roomName.map { RoomListText.title(RoomTitle($0, locale: locale), locale: locale) } ?? group.id.rawValue
        let symbol: SymbolName =
            switch group.roomMark {
            case .person: .personFill
            case .room(let access): access.sidebarSymbol
            }
        let header = UnreadGroupHeaderView(
            title: name, count: L10n.unreadsGroupCount(count: group.count), markReadTitle: L10n.unreadsMarkRead(),
            caret: FabricSymbol.image(SymbolUse(collapsed ? .chevronRight : .chevronDown, 11, .semibold)),
            caretLabel: collapsed ? L10n.unreadsExpand() : L10n.unreadsCollapse(),
            mark: FabricSymbol.image(SymbolUse(symbol, 12, .regular)),
            titleFont: FabricFont.font(.senderName), countFont: FabricFont.font(.mentionsRowContext),
            ink: FabricColor.color(.nameText), secondaryInk: FabricColor.color(.metaText), actionInk: FabricColor.color(.link))
        header.onToggle = { [weak self] in self?.model?.setCollapsed(!collapsed, group.id) }
        header.onMarkRead = { [weak self] in self?.markRead(group.id) }
        header.setAccessibilityElement(true)
        header.setAccessibilityRole(.group)
        header.setAccessibilityLabel("\(name), \(L10n.unreadsGroupCount(count: group.count))")
        return header
    }
}

/// The lines.
extension UnreadsListViewController: NSTableViewDataSource, NSTableViewDelegate {
    /// One line per entry.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        entries.count
    }

    /// A header's height or a message card's.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard entries.indices.contains(row), case .message = entries[row] else {
            return UnreadGroupHeaderView.height
        }
        return ActivityCardGeometry.mentionHeight
    }

    /// Every line can hold the keyboard's place, so ↑ and ↓ pass headers too.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        entries.indices.contains(row)
    }

    /// A message uses the sidebar's card row; a header is a plain row holding the kit's header.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard entries.indices.contains(row), case .message(let message) = entries[row] else {
            return nil
        }
        let view = tableView.makeView(withIdentifier: RoomListRowView.mentionReuseIdentifier, owner: nil) as? RoomListRowView ?? RoomListRowView()
        view.identifier = RoomListRowView.mentionReuseIdentifier
        view.configure(words(of: message), makePicture: Self.makePicture) { [weak self] in
            guard let self, entries.contains(.message(message)) else {
                return false
            }
            open(message.destination)
            return true
        }
        return view
    }

    /// A header's view; a message's cell is the row itself.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard entries.indices.contains(row), case .header(let group, let collapsed) = entries[row] else {
            return NSTableCellView()
        }
        return header(of: group, collapsed: collapsed)
    }

    /// Creates the picture at the shared row's requested size with the account's renderer.
    private static func makePicture(side: CGFloat) -> (view: AvatarView, display: (PersonPictureState) -> Void) {
        let portrait = AvatarView(side: side, surface: .card)
        return (portrait, { [weak portrait] state in
            if let image = state.pixels {
                portrait?.show(.photo(image))
            } else if let user = state.user {
                portrait?.show(.defaultAvatar(userID: user))
            } else {
                portrait?.show(.personNotKnown)
            }
        })
    }
}
