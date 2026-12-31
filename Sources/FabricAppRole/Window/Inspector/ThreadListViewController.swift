package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import Observation
internal import FabricStrings
package import FabricSync
package import FabricTextLayout
package import FabricUI

/// A Threads visit that can restore the visible rows and the unfinished reply together.
nonisolated package struct ThreadsPagePlace: Hashable, Sendable {
    /// The leading row and its offset, including rows partway through a conversation.
    var anchor: PageAnchor<ThreadsTabRowKey>?
    /// Root of the active reply box if it was visible when the reader left.
    var reply: EventId?
    /// Reply counts already revealed by the reader, keyed by thread root.
    var expanded: [EventId: Int] = [:]
}

/// The Threads tab of a conversation (ES 1.8.2, DC 9.6; DESIGN.md C54, Slack's Threads view `threads/028`, `031`): one card
/// per thread on the grey field, most recently active first, each holding the root and the thread's newest replies as the
/// conversation's own rows (`TimelineRowView`, the same text layout, pictures and row metrics) and, when the thread has
/// more replies than the card shows, "Show N more replies", which expands the card. The cards come from
/// `ThreadListModel`'s read with `cardReplies` (`ThreadsTabCard`) and are applied once per frame as one table of rows, each
/// card flattened into its top, its rows, its "more" line and its bottom (`ThreadsTabRow`).
///
/// Updates go through `TableUpdatePlan`, never `reloadData()`: a reply arriving in a
/// thread updates that card in place for this visit, with a jump to offscreen replies in the header. Keep the first
/// row in view held where it was (`keepingReadingPlace`). Selecting a row opens nothing and marks nothing read: the arrow
/// keys move over the rows only, and nothing here reaches the window's attention publisher.
///
/// ```swift
/// let threads = ThreadListViewController(scheduler: scheduler, locale: locale, rows: ThreadsTabRowServices(
///     account: key, textLayout: textLayout, people: TimelinePeoplePhotos(source: peoplePhotos), room: { _ in room },
///     title: { header.content?.name ?? "" }), clock: time.continuous) { root in
///     window.openThread(root, in: conversation)
/// }
/// threads.show(ThreadListModel(room: room, own: device, reader: pool, feed: feed, scheduler: scheduler, formatter: formatter,
///     history: threads, events: loader, clock: time.continuous, cardReplies: ThreadListViewController.cardReplies))
/// ```
package final class ThreadListViewController: ProgrammaticViewController, FrameClient, TabContentWait {
    /// Keep the previous reply visible when a response arrives, including the one just sent from this card.
    package static let cardReplies = 2
    /// The height of a card's top row, over its root.
    package static let topHeight = ActivityCardGeometry.threadTopHeight
    /// The height of a card's bottom row, under its reply box.
    package static let bottomHeight = ActivityCardGeometry.threadBottomHeight
    /// How far a card's message rows stand in beyond the transcript's gutter, so their avatars stand on the card's
    /// content inset, Slack's (`ActivityCardGeometry.threadContentInset`).
    package static let rowSideInset = ActivityCardGeometry.threadContentInset - TimelineRowMetrics.leadingInset
    /// The height of the field between two cards.
    package static let gapHeight = ActivityCardGeometry.threadGapHeight
    /// The room's own tab already has its title in the fixed header. In the
    /// account-wide list every discussion still identifies its conversation.
    private var showsConversation: Bool { model?.scope == .participated }
    /// The height of the "Show N more replies" row.
    package static let moreHeight = ActivityCardGeometry.threadMoreHeight
    /// The margin of the field around the cards.
    package static let fieldMargin = ActivityCardGeometry.threadFieldMargin
    /// The font of the rows and the empty line: Lato at the body's 15 pt, never the system font.
    @MainActor
    static var textFont: NSFont {
        FabricFont.font(size: 15, weight: .regular, design: .standard)
    }

    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The locale row texts are formatted in.
    private let locale: Locale
    /// What the card rows are drawn with.
    private let services: ThreadsTabRowServices
    /// Opens a thread by its root.
    private let open: (EventId) -> Void
    let scrollView: DetailsScrollView
    package let table: ThreadsTabTable
    /// The line shown while the room has no thread.
    /// The empty state as Slack's `threads/040` (C38, C54): 🧵 over "Replies in threads you follow appear here.", once a
    /// read found no thread; none while the first read runs, so the tab never says the room has no threads before it
    /// knows.
    package private(set) var emptyState: EmojiStateView?
    /// The inline weather line replacing an unreadable thread list.
    package private(set) var readFailure: InlineNoticeView?
    /// The list shown; readable so a caller can tell how its fetch of the server's thread list stands.
    package private(set) var model: ThreadListModel?
    /// The threads the table shows.
    package private(set) var displayed: [ThreadListItem] = []
    /// The rows the table shows: every card flattened.
    package private(set) var rows: [ThreadsTabRow] = []
    /// The full page can name a thread in its fixed header while its own heading is above the viewport.
    var readingContextChanged: ((ThreadListItem?) -> Void)?
    private var readingContextRoot: EventId?

    var onNewReplies: ((ThreadReplyJump?) -> Void)?
    private var newReplies = IndexSet()
    private var jump: ThreadReplyJump?

    /// Track arrivals only for this visit. Seeing a preview clears its shortcut,
    /// without publishing a read receipt or opening the thread.
    private func noteArrivals(in target: [ThreadsTabRow], cards: [ThreadsTabCard]) {
        guard !displayed.isEmpty else { return }
        let waiting = Set(newReplies.compactMap { rows[$0].item?.shownEvent })
        let known = Set(displayed.map(\.latest)).subtracting(waiting)
        // Use the same boundary as the visible New line, including a room
        // discussion without an account-wide notification.
        let unread = Set(cards.lazy.filter { $0.newLine != nil }.map(\.thread.latest)).subtracting(known)
        newReplies = IndexSet(target.indices.filter { index in
            guard let event = target[index].item?.shownEvent else { return false }
            return unread.contains(event)
        })
    }

    private func updateReplyJump() {
        guard !newReplies.isEmpty || jump != nil else { return }
        let visible = scrollView.contentView.documentVisibleRect
        guard table.numberOfRows == rows.count, !visible.isEmpty || newReplies.isEmpty else { return }
        for row in newReplies {
            if TimelineVisibility.isHalfVisible(table.rect(ofRow: row), in: visible) { newReplies.remove(row) }
        }
        let above = newReplies.first.map { table.rect(ofRow: $0).midY < visible.minY }
        guard above != jump?.above else { return }
        jump = above.map { ThreadReplyJump(above: $0) }
        jump?.target = self
        jump?.action = #selector(showNewReply)
        onNewReplies?(jump)
    }

    @objc private func showNewReply() {
        guard let row = newReplies.first, rows.indices.contains(row) else { return }
        let reply = table.rect(ofRow: row)
        let clip = scrollView.contentView
        let top = rows.firstIndex { $0.id.root == rows[row].id.root } ?? row
        let y = max(table.rect(ofRow: top).minY, reply.maxY - clip.bounds.height + Self.fieldMargin)
        FormKit.window(of: view)?.makeFirstResponder(table)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        clip.scroll(to: NSPoint(x: 0, y: min(y, reply.minY)))
        scrollView.reflectScrolledClipView(clip)
        updateReplyJump()
    }

    func followReadingContext(refresh: Bool = false) {
        updateReplyJump()
        guard let readingContextChanged else { return }
        let clip = scrollView.contentView.bounds
        let first = table.rows(in: clip).location
        let root: EventId?
        if rows.indices.contains(first) {
            let row = rows[first]
            switch row.id.place {
            case .head: root = table.rect(ofRow: first).minY < clip.minY ? row.id.root : nil
            case .bottom, .gap: root = nil
            case .top, .row, .more, .reply: root = row.id.root
            }
        } else {
            root = nil
        }
        guard refresh || root != readingContextRoot else { return }
        readingContextRoot = root
        readingContextChanged(root.flatMap { id in displayed.first { $0.id == id } })
    }
    /// The rows' table heights and reaction layouts at `heightsWidth`.
    var rowMeasurements: [ThreadsTabRowKey: TimelineRowMeasurement] = [:]
    /// The width the heights were measured at.
    private var heightsWidth: LayoutWidth?
    /// The text layout's style the rows were laid out in: a change of appearance or text size lays them out again.
    private var shownStyle: StyleRevision?
    /// Whether a frame is asked for.
    private var frameRequested = false
    /// The text preparation under way.
    private let preparing = ModelTasks()
    /// A recycled view can miss the window's shared prepared-text cache even though its row height is still valid.
    private let preparingRecycledText = ModelTasks()
    private var isPreparingRecycledText = false
    /// Coalesces scroll and layout changes before asking the account for visible media.
    private let mediaViewportWork = ModelTasks()
    private var mediaViewportPending = false
    /// The clock the loading state's 150 ms wait runs on.
    private let clock: any Clock<Duration>
    /// The 150 ms wait before the skeleton shows.
    private let loadingWait = ModelTasks()
    /// The minute tick that has the cards' relative times ("8 minutes ago") say the time again, as Slack's do.
    private let minuteTick = ModelTasks()
    /// Whether the first read is under way (the wait runs or the skeleton shows).
    private var loading = false
    /// Whether the last frame found the first read under way: the frame starts and ends the loading state on a change.
    private var framedLoading = false
    /// Whether a frame has applied the model's content.
    private var framed = false
    /// Called each time the list may have stopped showing nothing (`TabContentWait`).
    package var mayShowSomething: (() -> Void)?

    /// Whether the list shows nothing yet: no frame applied the model, or its first read is under way and the loading
    /// wait has not passed (`TabContentWait`).
    package var showsNothingYet: Bool {
        !framed || (loading && skeleton == nil)
    }
    /// The skeleton cards, shown while the first read takes longer than 150 ms (C38: nothing for 150 ms, then skeletons).
    package private(set) var skeleton: SkeletonView?
    /// Whether the skeleton shows in the first frame of the first read with no wait: a page opened in the card's place,
    /// which Slack never shows blank.
    package var skeletonAtOnce = false
    /// What the table did (tests and diagnostics).
    package private(set) var statistics = ThreadsTabStatistics()
    /// How many times each message row was configured, by row (tests: a reply arriving configures no other card's row).
    private var configured: [ThreadsTabRowKey: Int] = [:]
    /// The live reply box's surface, hosted by the reply row of the card being typed in (`ThreadsTabReplyBox.swift`); it
    /// follows the app's formatting bar choice, as every card's box at rest does.
    package let replySurface: ComposerSurfaceView
    /// Only the active editor accepts file drops. The other cards can belong to different rooms.
    let replyDrop = ConversationDropView(frame: .zero)
    let replyUploads: ComposerUploadsFollower
    weak var replyHost: (any ComposerHost & ComposerPrompting)?
    /// The card whose reply box holds the live composer, nil while every box is at rest.
    package internal(set) var replyingIn: EventId?
    /// The side panel already shows this thread's reply editor.
    private(set) var panelRoot: EventId?

    func showPanel(_ content: InspectorContent) {
        let next: EventId?
        if case .thread(let room, let root) = content, model?.room == room {
            next = root
        } else {
            next = nil
        }
        guard next != panelRoot else { return }
        let prior = panelRoot
        panelRoot = next
        table.needsDisplay = true
        let splitChanged = prior == nil || next == nil
        if splitChanged { restingBoxesChanged() }
        reconfigure(IndexSet(rows.indices.filter { index in
            let row = rows[index]
            return row.id.place == .reply && (splitChanged || row.id.root == prior || row.id.root == next)
        }))
    }
    /// The history position awaiting both rows and a measured viewport.
    var returningTo: ThreadsPagePlace?
    weak var returningInput: ReturningComposer?
    /// The drafts to display while the shared reply editor is in another card.
    var replyDrafts: [TimelineKey: DraftListing] = [:]
    /// Prepared previews kept only while their corresponding drafts remain current.
    private var draftLayouts: [TimelineKey: ComposerDraftPreview] = [:]
    /// Resolve local names while a draft is on screen, before its editor is requested.
    var prepareReplyPreview: (ComposerDraftPreview) -> Void = { _ in }

    /// Remeasures inactive boxes whose drafts changed without disturbing the live editor.
    func showReplyDrafts(_ drafts: [TimelineKey: DraftListing]) {
        guard drafts != replyDrafts else { return }
        let previous = replyDrafts
        replyDrafts = drafts
        draftLayouts = draftLayouts.filter { drafts[$0.key] == $0.value.draft }
        for row in rows where row.id.place == .reply && row.id.root != replyingIn && row.id.root != panelRoot {
            guard let key = draftKey(row.id.root), drafts[key] != previous[key] else { continue }
            replyHeightChanged(row.id.root)
        }
    }

    /// Resolves the account and room as well as the root before looking up a reply.
    private func draftKey(_ root: EventId) -> TimelineKey? {
        room(of: root).map { TimelineKey(account: services.account, room: $0, thread: .thread(root: root)) }
    }

    /// Reuses the formatted preview until its draft or typography changes.
    func draftLayout(_ root: EventId) -> ComposerDraftPreview? {
        guard !replyDrafts.isEmpty, let key = draftKey(root), let draft = replyDrafts[key] else { return nil }
        if let kept = draftLayouts[key], kept.draft == draft { return kept }
        let layout = ComposerDraftPreview(draft, typography: ComposerTypography(pointSize: services.textLayout.style.textSize.points))
        draftLayouts[key] = layout
        prepareReplyPreview(layout)
        return layout
    }

    /// Remember the box if still in view, even when a sidebar click has already taken focus.
    var pagePlace: ThreadsPagePlace {
        if let returningTo { return returningTo }
        let editing = replyingIn.flatMap { root -> Int? in
            guard let index = rows.firstIndex(where: { $0.id.root == root && $0.id.place == .reply }),
                  table.rect(ofRow: index).intersects(scrollView.contentView.bounds) else { return nil }
            return index
        }
        return ThreadsPagePlace(anchor: anchor(holding: editing), reply: editing == nil ? nil : replyingIn, expanded: model?.expandedReplies ?? [:])
    }

    private func anchor(holding index: Int?) -> PageAnchor<ThreadsTabRowKey>? {
        PageAnchor(table: table, scroll: scrollView, holding: index) { rows.indices.contains($0) ? rows[$0].id : nil }
    }

    /// Restores the visible row before reopening a reply, provided focus is still on the list.
    func restorePage() {
        guard let place = returningTo, !rows.isEmpty, scrollView.contentSize.height > 0, layoutWidth != nil else { return }
        if model?.room != nil, view.isHiddenOrHasHiddenAncestor { return }
        returningTo = nil
        place.anchor?.restore(table: table, scroll: scrollView) { key in rows.firstIndex { $0.id == key } }
        // Don't take focus back from a subsequent action or open a stale thread.
        if let root = place.reply, let index = rows.firstIndex(where: { $0.id.root == root && $0.id.place == .reply }) {
            if FormKit.window(of: view)?.firstResponder === table {
                reply(in: root)
            } else if model?.room != nil {
                // Keyboard Navigation keeps focus in the tab strip.
                table.scrollRowToVisible(index)
            }
        }
        finishRestoringReply()
    }

    private func finishRestoringReply() {
        if let shell = FormKit.window(of: view) as? ShellWindow {
            returningInput?.resume(in: shell, composer: replyComposer)
        }
        returningInput = nil
    }
    /// The live composer and the thread model it came with.
    var liveReply: (model: TimelineModel, composer: ComposerController)?
    /// Sends made here which the separate Threads list read has yet to include.
    var submittedReplies: Set<TimelineRowID> = []
    /// The live reply box's composer, nil while every box is at rest.
    package var replyComposer: ComposerController? {
        liveReply?.composer
    }
    /// Makes the thread's composer for a card's box; nil when the panel shows that thread (its composer takes the focus).
    var makeReplyComposer: (EventId, [UserId: Bool]) -> (model: TimelineModel, composer: ComposerController)? = { _, _ in nil }
    /// A reply went out from the card of the first root; the second is the newest reply the card showed.
    package var replied: (EventId, EventId) -> Void = { _, _ in }
    /// The conversation's hover bar over the hovered card message (`ThreadsTabCardBar.swift`).
    package let cardBar = TimelineHoverBar()
    /// The message the bar shows over, nil while it shows over none.
    package internal(set) var hoveredMessage: TimelineItem?
    /// Does a bar cell's action the window takes on a card message: the message, its card's root and the cell to anchor a
    /// picker to.
    package var act: (TimelineRowAction, TimelineItem, EventId, NSView?) -> Void = { _, _, _, _ in }
    /// A reaction from the card's own pills, with the room of that particular thread.
    package var react: (RowInteraction, TimelineItem, RoomId, NSView?) -> Void = { _, _, _, _ in }
    /// The scroll's notifications, which take the card's ⋯ away.
    var cardBarScroll: NotificationObservation?
    /// The root of the card the bar shows over, nil while it shows over none.
    package internal(set) var hoveredCard: EventId?
    /// What the account may do, which the cards' rows offer their actions under.
    package var accountCapabilities: () -> AccountCapabilities = { .member }
    /// Reads a room's power rules live, which the rows of that room's cards offer their actions under.
    package var makeRoomRules: (RoomId) -> RoomCapabilitiesModel? = { _ in nil }
    /// Each card room's rules, read once per room while the list shows.
    var roomRules: [RoomId: RoomCapabilitiesModel] = [:]
    /// The rows' reconfiguration after a room's rules change.
    private let rulesTasks = ModelTasks()
    /// Does a card message's menu action in the window: the action, the message and its card's root.
    package var performRowAction: (TimelineRowAction, TimelineItem, EventId) -> Void = { _, _, _ in }
    package var openLink: (RegionTarget, TimelineKey) -> Void = { _, _ in }
    /// The item that turns the account's notifications for a root's replies off or on; nil when it cannot be read.
    package var repliesNotificationItem: (EventId) async -> NSMenuItem? = { _ in nil }
    /// The bar's More menu, opened once the replies' notification choice is read.
    let menuTasks = ModelTasks()
    /// Takes the card's menu in place of the menu card the bar's More opens (tests read the menu instead of tracking it).
    package var popUpCardMenu: ((NSMenu, NSView) -> Void)?
    /// Called after every update the table applied, before any text is prepared again (tests read every update's frame).
    package var didApply: () -> Void = {}

    /// Opens the thread of the first root in the panel with the second event in view (a click on a card's message).
    package var openThreadAt: (EventId, EventId) -> Void = { _, _ in }
    /// Goes to a message in the conversation: the Messages tab at it, flashed (a click on a card message's time).
    package var goToMessage: (EventId) -> Void = { _ in }
    /// Copies a thread root's permalink (the card menu's Copy Link), as the message menu's Copy Link does.
    package var copyLink: (EventId) -> Void = { _ in }

    var showsMessageReceipts = false {
        didSet {
            guard oldValue != showsMessageReceipts, isViewLoaded else { return }
            refreshMountedMessageReceipts()
        }
    }
    var receiptReader: (TimelineKey) -> MessageReadersReading? = { _ in nil }
    var receiptChanges: ((RoomId) -> RoomReceiptChanges)?
    var receiptScope: () -> AccountUIScope? = { nil }
    var receiptToday: () -> TranscriptToday = { .unknown }
    var openReceiptProfile: (UserId, RoomId) -> Void = { _, _ in }
    /// Only mounted rows have a receipt subscription. Moving one card leaves other cards' subscriptions alone.
    private var messageReceipts: [ObjectIdentifier: (event: EventId, indicator: MessageReceiptIndicator)] = [:]
    private weak var receiptSheet: SeenBySheetController?
    private var receiptSheetWindow: SheetWindow?
    var receiptMenu: (menu: NSMenu, key: TimelineKey, event: EventId, section: MessageMenuReceipts)?
    var receiptPeople: TimelinePeoplePhotos? { services.people }

    /// A thread list applying at `scheduler`'s frames, its rows drawn with `rows`, its loading state timed by `clock`,
    /// its reply boxes following the app's `formatting` choice, opening threads through `open`.
    package init(
        scheduler: any FrameScheduling, locale: Locale, rows: ThreadsTabRowServices, clock: any Clock<Duration>,
        formatting: ComposerFormattingPreference = ComposerFormattingPreference(), open: @escaping (EventId) -> Void
    ) {
        self.scheduler = scheduler
        self.locale = locale
        self.clock = clock
        services = rows
        self.open = open
        replySurface = ComposerSurfaceView(formatting: formatting, protectionInHeader: true, threadList: true)
        replyUploads = ComposerUploadsFollower(surface: replySurface)
        let table = ThreadsTabTable()
        self.table = table
        scrollView = DetailsScrollView(rows: table, alwaysOverlay: true)
        super.init()
    }

    /// Builds the table and the status line.
    package override func loadView() {
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(AppCopy.threadsLabel)
        table.cardSpans = { [weak self] in
            self?.cardSpans ?? []
        }
        table.isOpenBeside = { [weak self] index in
            guard let self, let panelRoot, rows.indices.contains(index) else { return false }
            return rows[index].id.root == panelRoot
        }
        // A reply begun from a card names its message as the card shows it.
        replySurface.replyPreview = { [weak self] event in
            ComposerReplyPreview.of(event, in: self?.rows.compactMap(\.item) ?? [])
        }
        table.unreadSpans = { [weak self] in
            self?.unreadSpans ?? []
        }
        table.messageAt = { [weak self] index in
            guard let self, rows.indices.contains(index), let item = rows[index].item, item.id != .readMarker else {
                return nil
            }
            return rows[index].id
        }
        table.onRowClick = { [weak self] index in
            self?.openThread(fromRow: index)
        }
        table.keyMove = { [weak self] move in
            self?.key(move) ?? false
        }
        table.typeInSelection = { [weak self] event, window in
            guard let self else { return false }
            let index = table.selectedRow
            guard rows.indices.contains(index), let key = draftKey(rows[index].id.root),
                  TimelineVisibility.isHalfVisible(table.rect(ofRow: index), in: table.visibleRect) else { return false }
            if event.characters == " " {
                let draft = replyingIn == rows[index].id.root ? replyComposer?.textView : draftLayout(rows[index].id.root)?.view
                guard draft?.string.isEmpty == false else { return false }
            }
            reply(in: rows[index].id.root)
            guard let editor = window.firstResponder as? ComposerTextView,
                  let owner = editor.actions as? ComposerController, owner.draftKey == key else { return false }
            TypingForward.deliver(event, to: editor, in: window)
            return true
        }
        table.cardMenu = { [weak self] row in
            self?.cardMenu(atRow: row)
        }
        let container = ActivityCardField(fill: FabricColor.color(.threadsField))
        container.addSubview(scrollView)
        view = container
        installCardBar(in: container)
        replyDrop.dropSurface = replySurface
        replySurface.frame = replyDrop.bounds
        replySurface.autoresizingMask = [.width, .height]
        replyDrop.addSubview(replySurface)
        replySurface.sideInset = Self.replyFieldInset
        replySurface.bottomInset = ComposerFieldMetrics.cardBottomInset
        replySurface.heightChanged = { [weak self] in
            if let root = self?.replyingIn {
                self?.replyHeightChanged(root)
            }
        }
        replySurface.formatting.observe(self) { [weak self] in
            self?.restingBoxesChanged()
        }
        services.people?.onPhoto = { [weak self] _ in
            self?.photosArrived()
        }
        services.media?.onTile = { [weak self] row, _ in
            self?.mediaArrived(for: row)
        }
    }

    package override func viewDidAppear() {
        super.viewDidAppear()
        requestMediaViewport()
    }

    package override func viewDidDisappear() {
        super.viewDidDisappear()
        mediaViewportWork.cancelAll()
        mediaViewportPending = false
        services.media?.releaseAll()
    }

    /// Frames the list and the status line; a new width measures the rows again.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let margin = Self.fieldMargin
        let frame = view.bounds.insetBy(dx: margin, dy: 0)
        let editing = scrollView.frame.size == frame.size ? nil : visibleReplyBeingEdited
        let heightChanged = scrollView.frame.height != frame.height
        scrollView.frame = frame
        emptyState?.frame = view.bounds
        layoutReadFailure()
        if skeletonAtOnce, loading, skeleton == nil, view.bounds.width > 0 {
            showSkeleton()
        }
        if let width = layoutWidth, width != heightsWidth {
            measureAll(at: width)
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
            // Rows that came before the tab had a width were drawn without their words: lay them out at this width.
            reconfigure(IndexSet(rows.indices.filter { rows[$0].item != nil }))
            prepareText()
        } else if heightChanged {
            if !replyDrafts.isEmpty { restingBoxesChanged() }
            else if let root = replyingIn { replyHeightChanged(root) }
        }
        if let editing { revealReply(in: editing) }
        restorePage()
        followReadingContext()
        requestMediaViewport()
    }

    package func show(_ model: ThreadListModel) {
        letGoOfReply()
        services.media?.releaseAll()
        preparing.cancelAll()
        preparingRecycledText.cancelAll()
        isPreparingRecycledText = false
        messageReceipts.removeAll()
        if let receiptMenu { clearReceiptMenu(receiptMenu.menu) }
        self.model = model
        minuteTick.cancelAll()
        let clock = clock
        minuteTick.spawn { [weak self] in
            while (try? await clock.sleep(for: .seconds(60))) != nil {
                // A frame builds the rows again with the new minute; only the rows whose words changed are configured.
                self?.requestFrame()
            }
        }
        framed = false
        framedLoading = false
        showLoading(false)
        if skeletonAtOnce {
            // The skeleton stands from the mount's frame until the first frame applies the read.
            framedLoading = true
            showLoading(true)
        }
        showEmptyState(false)
        showReadFailure(nil)
        newReplies = []
        updateReplyJump()
        displayed = []
        rows = []
        table.openingSelection.begin()
        rowMeasurements = [:]
        table.reloadData()
        requestFrame()
    }

    /// The rows of each card, from its top to its bottom, which the table draws one card behind.
    var cardSpans: [ClosedRange<Int>] {
        var spans: [ClosedRange<Int>] = []
        var start: Int?
        for (index, row) in rows.enumerated() {
            switch row.part {
            case .top: start = index
            case .bottom:
                if let first = start {
                    spans.append(first...index)
                }
                start = nil
            case .head, .row, .more, .reply, .gap: break
            }
        }
        return spans
    }

    /// The rows each card tints as unread (Slack's Threads view, `threads/031`): the replies under its New line, down to
    /// its reply box.
    package var unreadSpans: [ClosedRange<Int>] {
        var spans: [ClosedRange<Int>] = []
        var start: Int?
        for (index, row) in rows.enumerated() {
            switch row.part {
            case .row(let item) where item.id == .readMarker: start = index + 1
            case .reply, .bottom:
                // The tint ends at the reply box (its own look) or, without one, the card's bottom.
                if let first = start, first < index {
                    spans.append(first...(index - 1))
                }
                start = nil
            case .head, .top, .row, .more, .gap: break
            }
        }
        return spans
    }

    /// The text column's width the rows are laid out at, none before the table has a width: the transcript's column in
    /// a row as wide as the card less its rows' side insets.
    var layoutWidth: LayoutWidth? {
        let available = max(scrollView.contentSize.width - 2 * Self.rowSideInset, 0)
        guard available > 0 else {
            return nil
        }
        return try? LayoutWidth(points: Double(TimelineRowMetrics.textWidth(inTableOf: available)))
    }

    /// Applies the model's cards: the rows of every card through one diff, the rows on screen kept where they are.
    /// While the list is open, update existing discussions in place. The next
    /// visit starts in activity order. New threads still enter at their proper
    /// end of the list, whether live or from an older page.
    private func cardsInReadingOrder(_ cards: [ThreadsTabCard]) -> [ThreadsTabCard] {
        if displayed.isEmpty {
            // The combined inbox is for catching up. Keep activity order within each group.
            guard showsConversation else { return cards }
            return cards.filter { $0.thread.unread.count > 0 } + cards.filter { $0.thread.unread.count == 0 }
        }
        guard !cards.elementsEqual(displayed, by: { $0.id == $1.id }) else { return cards }
        let byRoot = Dictionary(cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let surviving = displayed.compactMap { byRoot[$0.id] }
        let existing = Set(surviving.map(\.id))
        var previous = surviving.makeIterator()
        return cards.map { existing.contains($0.id) ? previous.next() ?? $0 : $0 }
    }

    package func frame(_ tick: FrameTick) {
        frameRequested = false
        guard let model else {
            return
        }
        defer { mayShowSomething?() }
        let (content, cards) = withObservationTracking {
            _ = services.textLayout.style
            let content = model.content
            var cards = content.cards
            if let root = replyingIn, let timeline = liveReply?.model, let index = cards.firstIndex(where: { $0.id == root }) {
                // Keep the same expansion while the send is local and once sync confirms it.
                let limit = model.expandedReplies[root] ?? Self.cardReplies
                cards[index] = cards[index].includingReplies(from: timeline, preview: limit, submitted: &submittedReplies)
            }
            return (content, cardsInReadingOrder(cards))
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
        let output: ThreadListOutput? =
            switch content {
            case .loaded(let output), .failedKeeping(let output, _): output
            case .loading, .failed: nil
            }
        let items = cards.isEmpty ? output?.items ?? [] : cards.map(\.thread)
        let now = services.now()
        let locale = locale
        let today = (try? model.formatter.dayStamp(of: now)).map(TranscriptToday.known) ?? .unknown
        let unique = ThreadsTabRow.firstOfEach(
            ThreadsTabRow.rows(of: cards) { item in
                // Only the Threads list counts back in minutes. Use the same reading
                // for a pending reply and the message that takes its place.
                if case .outgoing(var echo) = item.content, let stamp = echo.stamp {
                    let time = Self.cardTime(of: stamp.instant, time: stamp.time, day: stamp.day, now: now, today: today, locale: locale)
                    echo.stamp = EchoStamp(instant: stamp.instant, time: time, day: stamp.day)
                    return TimelineItem(id: item.id, content: .outgoing(echo), placement: item.placement)
                }
                return item.withHeader { $0.time = Self.cardTime(of: $0.timestamp, time: $0.time, day: $0.day, now: now, today: today, locale: locale) }
            })
        if unique.dropped > 0 {
            // A repeated row would take another row's height and view (as `UniqueRows` guards the conversation's).
            statistics.repeatedRows += unique.dropped
            Log.ui.fault("the Threads tab left out \(unique.dropped, privacy: .public) repeated rows")
        }
        let target = unique.rows
        // The people the cards mention, named as the store holds them; a name that arrived late re-lays only the rows
        // whose pills name them, in place (owner report R14).
        let renamed = services.textLayout.names.learn(people: output?.mentionedNames ?? [:])
        if !renamed.isEmpty, !rows.isEmpty, let width = layoutWidth {
            let mentioning = IndexSet(rows.indices.filter { index in
                guard let item = rows[index].item else {
                    return false
                }
                return TimelineTextLayout.pillUsers(of: item.content).contains(where: renamed.contains)
            })
            for index in mentioning {
                rowMeasurements[rows[index].id] = measure(of: rows[index], width: width)
            }
            table.noteHeightOfRows(withIndexesChanged: mentioning)
            reconfigure(mentioning)
        }
        let style = services.textLayout.style.revision
        if style != shownStyle {
            let restyled = shownStyle != nil
            shownStyle = style
            let points = services.textLayout.style.textSize.points
            replySurface.setTextSize(points)
            if restyled {
                for layout in draftLayouts.values { layout.view.setTextSize(points) }
                restingBoxesChanged()
                reconfigure(IndexSet(rows.indices.filter { rows[$0].id.place == .reply && rows[$0].id.root != replyingIn }))
                // A previous size can already be cached. The rows still show the old
                // size until their text and heights are installed together.
                prepareText(refreshCached: true)
            }
        }
        applyReadState(content)
        defer {
            if showsMessageReceipts || !messageReceipts.isEmpty { refreshMountedMessageReceipts() }
        }
        let rowsChanged = target != rows
        if rowsChanged { noteArrivals(in: target, cards: cards) }
        displayed = items
        if let root = replyingIn, rowsChanged { showReplySubject(of: root) }
        if rowsChanged { apply(target) }
        if !framedLoading, rows.isEmpty {
            returningTo = nil
            finishRestoringReply()
        }
        restorePage()
        if !framedLoading { table.openingSelection.finish(in: table) }
        if let root = replyingIn, let timeline = liveReply?.model, !timeline.echoesAwaitingDraw.isEmpty {
            revealSentReply(in: root, pending: timeline.echoesAwaitingDraw)
            timeline.echoesDrawn(rows.compactMap { $0.id.root == root ? $0.item : nil })
        }
        followReadingContext(refresh: rowsChanged)
    }

    /// Installs the feedback for the current read before the room replaces its transcript.
    package func applyReadState(_ content: ThreadListContent) {
        let loadingFirst: Bool
        let empty: Bool
        let failed: Bool
        switch content {
        case .loading:
            (loadingFirst, empty, failed) = (true, false, false)
        case .loaded(let output):
            (loadingFirst, empty, failed) = (false, output.items.isEmpty, false)
        case .failedKeeping(let output, _):
            (loadingFirst, empty, failed) = (false, false, output.items.isEmpty)
        case .failed:
            (loadingFirst, empty, failed) = (false, false, true)
        }
        if loadingFirst != framedLoading {
            framedLoading = loadingFirst
            showLoading(loadingFirst)
        }
        showEmptyState(empty)
        showReadFailure(failed ? content.canRetryRead : nil)
        framed = true
    }

    /// Applies `target` in one table update, the first row in view kept at its place.
    private func apply(_ target: [ThreadsTabRow]) {
        let plan = TableUpdatePlan(from: rows, to: target)
        let changed = IndexSet(plan.updates)
        keepingReadingPlace {
            let wasEmpty = rows.isEmpty
            rows = target
            services.people?.want(TimelinePeoplePhotos.wanted(by: target.compactMap(\.item), intro: .unknown))
            if let width = layoutWidth {
                for (index, row) in target.enumerated() where rowMeasurements[row.id] == nil || changed.contains(index) {
                    rowMeasurements[row.id] = measure(of: row, width: width)
                }
            }
            if wasEmpty {
                prepareTextInView()
                table.reloadData()
                statistics.reloads += 1
            } else {
                // A card is several rows. Moving them independently makes replies
                // cross paths with another conversation during the list update.
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    context.allowsImplicitAnimation = false
                    table.beginUpdates()
                    plan.apply(to: table)
                    table.endUpdates()
                    table.noteHeightOfRows(withIndexesChanged: changed)
                }
                reconfigure(changed)
            }
        }
        statistics.updates += 1
        didApply()
        prepareText()
        requestMediaViewport()
    }

    /// Requests nearby attachments once the table has applied its current rows and viewport.
    func requestMediaViewport() {
        guard let media = services.media, !mediaViewportPending else { return }
        mediaViewportPending = true
        mediaViewportWork.onNextTurn { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.mediaViewportPending = false
            guard FormKit.window(of: self.view) != nil, !self.view.isHiddenOrHasHiddenAncestor else { return }
            let viewport = self.scrollView.contentView.documentVisibleRect
            let range = self.table.rows(in: viewport.insetBy(dx: 0, dy: -viewport.height * TimelineMediaInterest.releaseScreens))
            let frames = (range.lowerBound..<range.upperBound).compactMap { index -> RowFrame? in
                guard self.rows.indices.contains(index), let item = self.rows[index].item, case .media = item.content else { return nil }
                return RowFrame(item: item, rect: self.table.rect(ofRow: index))
            }
            media.viewportChanged(frames: frames, viewport: viewport)
        }
    }

    /// Updates only the loaded tile for this message, without reconfiguring its row or measuring the cards.
    private func mediaArrived(for id: TimelineRowID) {
        guard let index = rows.firstIndex(where: { $0.item?.id == id }), let item = rows[index].item,
              let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView,
              row.item == item, let tile = services.media?.shownTile(for: item) else { return }
        row.showTile(tile)
    }

    /// Keep the editor still during incoming updates. When sending, let the
    /// reply use the space below it before scrolling the whole page.
    func keepingReadingPlace(_ change: () -> Void) {
        let editing = visibleReplyBeingEdited
        defer {
            if let editing { revealReply(in: editing) }
            table.placeRowViews(afterUpdate: true)
        }
        let pinEditor = liveReply?.model.echoesAwaitingDraw.isEmpty == false ? nil : editing
        let editor = pinEditor.flatMap { root in
            rows.firstIndex { $0.id.root == root && $0.id.place == .reply }
        }
        let place = anchor(holding: editor)
        change()
        place?.restore(table: table, scroll: scrollView) { key in rows.firstIndex { $0.id == key } }
    }

    /// Measures `row` at the text column's width, including the reaction frames a message shows.
    func measure(of row: ThreadsTabRow, width: LayoutWidth) -> TimelineRowMeasurement {
        let textWidth = CGFloat(width.points)
        let height: CGFloat
        switch row.part {
        case .top: height = Self.topHeight
        case .bottom: height = Self.bottomHeight
        case .head: height = showsConversation ? ActivityCardGeometry.threadHeadHeight : 40
        case .reply: height = replyHeight(of: row.id.root)
        case .gap: height = Self.gapHeight
        case .more: height = Self.moreHeight
        case .row(let item):
            let layout = services.textLayout
            guard let key = layoutTimeline(of: row.id.root) else {
                return TimelineRowMetrics.measure(of: item, textHeight: 0, textWidth: textWidth, locale: locale)
            }
            let text = layout.textHeight(of: item, in: key, width: width) ?? layout.textRow(for: item, width: width).map { layout.measureNow($0, in: key) } ?? 0
            // Whole points keep the restored top of the reader's row exact.
            var measurement = TimelineRowMetrics.measure(of: item, textHeight: text, textWidth: textWidth, locale: locale)
            measurement.height.round(.up)
            return measurement
        }
        return TimelineRowMeasurement(height: height, textWidth: textWidth)
    }

    /// Measures every row at `width`.
    private func measureAll(at width: LayoutWidth) {
        heightsWidth = width
        for row in rows {
            rowMeasurements[row.id] = measure(of: row, width: width)
        }
    }

    /// The loaded card rows that show a message without its typeset text (tests): none once a pass has ended.
    package var rowsWithoutText: Int {
        var count = 0
        table.enumerateAvailableRowViews { view, index in
            guard let row = view as? TimelineRowView, rows.indices.contains(index), case .message? = rows[index].item?.content else {
                return
            }
            if row.textView.text == nil {
                count += 1
            }
        }
        return count
    }

    /// Waits for the text requested by mounted rows and any replacements that arrived while it was prepared.
    package func recycledTextSettled() async {
        _ = await preparingRecycledText.untilRunning(atMost: 0)
    }

    /// The room of the one bucket of the window's text caches every card's text is kept in: a name no server gives
    /// (`.invalid` is reserved), so no conversation shares it.
    private static let bucketRoom = try? RoomId("!threads-tab:fabric.invalid")

    /// Where a card's rows are kept in the window's text caches: one bucket for every card of the tab. The caches keep
    /// the lines of five timelines and the heights of ten; kept per thread, a tab of six or more threads pushed out the
    /// shown conversation's lines and its own first cards' in every pass, and drew those cards without their text
    /// (`.build/reviews/text-cache-writers-1122.md`). A row's layout key names its event, so one bucket keeps them apart.
    /// The thread card typesets the thread it opens in its own timeline, as before.
    private func layoutTimeline(of root: EventId) -> TimelineKey? {
        guard let room = Self.bucketRoom ?? model?.room ?? room(of: root) ?? services.room(root) else {
            return nil
        }
        return TimelineKey(account: services.account, room: room, thread: .main)
    }

    /// Typesets the words of the rows the first reload brings into view now, so no card draws a frame without them.
    private func prepareTextInView() {
        guard let width = layoutWidth else {
            return
        }
        let layout = services.textLayout
        var top: CGFloat = 0
        for row in rows where top < scrollView.contentView.bounds.height {
            top += rowMeasurements[row.id]?.height ?? 0
            guard let item = row.item, let key = layoutTimeline(of: row.id.root) else {
                continue
            }
            let texts = layout.unprepared([item], in: key, width: width)
            texts.forEach { _ = layout.prepareNow($0, in: key) }
            if !texts.isEmpty {
                rowMeasurements[row.id] = measure(of: row, width: width)
            }
        }
    }

    /// Prepares the text of the rows not yet prepared, then configures their views again.
    private func prepareText(refreshCached: Bool = false) {
        guard let width = layoutWidth else {
            return
        }
        let layout = services.textLayout
        var wanted: [TimelineKey: [TextRow]] = [:]
        for row in rows {
            guard let item = row.item, let key = layoutTimeline(of: row.id.root) else {
                continue
            }
            wanted[key, default: []] += layout.unprepared([item], in: key, width: width)
        }
        guard wanted.values.contains(where: { !$0.isEmpty }) else {
            if refreshCached {
                preparing.cancelAll()
                displayPreparedText()
            }
            return
        }
        preparing.cancelAll()
        preparing.spawn { [weak self] in
            for (key, texts) in wanted where !texts.isEmpty {
                guard !Task.isCancelled else {
                    return
                }
                await layout.prepare(texts, in: key)
            }
            guard !Task.isCancelled, let self else {
                return
            }
            self.displayPreparedText()
        }
    }

    /// Updates measured rows in place so a text size change preserves the reading position.
    private func displayPreparedText() {
        guard let width = layoutWidth else { return }
        let messages = IndexSet(rows.indices.filter { rows[$0].item != nil })
        var changed = IndexSet()
        for index in messages {
            let row = rows[index]
            let measured = measure(of: row, width: width)
            if rowMeasurements[row.id]?.height != measured.height { changed.insert(index) }
            rowMeasurements[row.id] = measured
        }
        if !changed.isEmpty {
            keepingReadingPlace {
                table.noteHeightOfRows(withIndexesChanged: changed)
            }
        }
        reconfigure(messages)
    }

    /// Coalesces misses once AppKit has finished mounting the rows it asked for.
    private func requestRecycledText() {
        guard !isPreparingRecycledText else { return }
        isPreparingRecycledText = true
        preparingRecycledText.onNextTurn { [weak self] in
            guard !Task.isCancelled else { return }
            self?.prepareRecycledText()
        }
    }

    /// Refills only mounted message rows that missed the cache, leaving their existing heights in place.
    private func prepareRecycledText() {
        guard preparing.count == 0, let proposed = layoutWidth else {
            isPreparingRecycledText = false
            return
        }
        let layout = services.textLayout
        var missing: [TimelineKey: [TextRow]] = [:]
        table.enumerateAvailableRowViews { [self] view, index in
            guard let row = view as? TimelineRowView, row.textView.text == nil, rows.indices.contains(index),
                  let item = rows[index].item, row.item?.id == item.id, let key = layoutTimeline(of: rows[index].id.root) else { return }
            let width = rowMeasurements[rows[index].id].flatMap { try? LayoutWidth(points: Double($0.textWidth)) } ?? proposed
            if let prepared = layout.preparedText(of: item, in: key, width: width) {
                row.showPrepared(prepared)
            } else if let request = layout.textRow(for: item, width: width) {
                missing[key, default: []].append(request)
            }
        }
        guard !missing.isEmpty else {
            isPreparingRecycledText = false
            return
        }
        let requests = missing
        preparingRecycledText.spawn { [weak self] in
            for (key, text) in requests {
                guard !Task.isCancelled else { return }
                await layout.prepare(text, in: key)
            }
            guard !Task.isCancelled, let self else { return }
            // The viewport may have moved while the work ran. Resolve the current row and layout again before
            // handing it lines, and let the same bounded pass pick up any newly exposed misses.
            self.prepareRecycledText()
        }
    }

    /// Starts the loading state when `now`: nothing for 150 ms, then the skeleton cards; ends it otherwise. The frame
    /// calls it while the first read is under way; tests call it to hold the state as long as they need.
    package func showLoading(_ now: Bool) {
        guard now != loading else {
            return
        }
        loading = now
        loadingWait.cancelAll()
        skeleton?.removeFromSuperview()
        skeleton = nil
        guard now else {
            return
        }
        if skeletonAtOnce {
            // A view with no width yet shows it at its first layout.
            if view.bounds.width > 0 {
                showSkeleton()
            }
            return
        }
        let clock = clock
        loadingWait.spawn { [weak self] in
            guard (try? await clock.sleep(for: .seconds(MotionToken.loadingDelay.seconds))) != nil, let self, self.loading, self.skeleton == nil else {
                return
            }
            self.showSkeleton()
        }
    }

    /// Lays the skeleton cards over the field: three cards of a block and two bars each, fading toward the bottom.
    private func showSkeleton() {
        let margin = Self.fieldMargin
        let bounds = view.bounds.insetBy(dx: margin, dy: margin)
        let shapes = SkeletonView.rows(count: 3, block: TimelineRowMetrics.avatarSide, width: bounds.width)
        let shown = SkeletonView(shapes: shapes, surface: .card, fade: .towardBottom, frame: bounds)
        shown.autoresizingMask = [.width, .height]
        shown.hideFromVoiceOver()
        view.addSubview(shown)
        skeleton = shown
        statistics.skeletons += 1
        mayShowSomething?()
    }

    /// Configures the views of `indices` again, with no layout.
    private func reconfigure(_ indices: IndexSet) {
        for index in indices {
            guard let view = table.rowView(atRow: index, makeIfNecessary: false) else {
                continue
            }
            configure(view, at: index)
        }
    }

    /// People's pictures arrived: the rows that show them take them.
    private func photosArrived() {
        receiptSheet?.showPhotos(services.people?.images ?? [:])
        receiptMenu?.section.showPhotos(services.people?.images ?? [:])
        reconfigure(IndexSet(rows.indices.filter { rows[$0].item != nil }))
    }

    func configure(_ view: NSTableRowView, at index: Int) {
        guard rows.indices.contains(index) else {
            return
        }
        let row = rows[index]
        if let rowView = view as? TimelineRowView, case .row(let item) = row.part, let proposed = layoutWidth, let key = layoutTimeline(of: row.id.root) {
            let measurement = rowMeasurements[row.id]
            let width = measurement.flatMap { try? LayoutWidth(points: Double($0.textWidth)) } ?? proposed
            let prepared = services.textLayout.preparedText(of: item, in: key, width: width)
            rowView.sideInset = Self.rowSideInset
            rowView.configure(
                TimelineRowConfiguration(
                    item: item, prepared: prepared,
                    textHeight: services.textLayout.textHeight(of: item, in: key, width: width) ?? 0, image: nil,
                    context: TimelineRowContext(
                        backward: .idle, freshness: .live, names: services.textLayout.mentionNames, locale: locale, capabilities: accountCapabilities(),
                        room: rowRules(of: row.id.root), thread: .thread(root: row.id.root), linkedRoom: room(of: row.id.root)),
                    handler: self, photos: services.people?.images ?? [:], columnWidth: CGFloat(width.points),
                    tile: services.media?.shownTile(for: item), measurement: measurement))
            rowView.tableKeyboardFocus = table.keyboardFocus
            updateMessageReceipt(on: rowView, at: index)
            if prepared == nil, case .message = item.content {
                requestRecycledText()
            }
            statistics.rowConfigurations += 1
            configured[row.id, default: 0] += 1
        } else if let chrome = view as? ThreadsTabChromeRow {
            // "Show N more replies" expands the card in place (R8, as Slack's Threads view).
            let root = row.id.root
            chrome.show(
                row.part,
                more: { [weak self] in
                    // A thread never opened has no stored order to expand from: its thread card seeds it.
                    if self?.model?.showMoreReplies(of: root) != true {
                        self?.openThread(root)
                    }
                },
                summary: { [weak self] in self?.summary(of: root) },
                // VoiceOver's press on the card's top opens the thread once its call is answered (row B49).
                view: { [weak self] in
                    TimelineMessageElement.afterAnswering { self?.openThread(root) }
                },
                actions: { [weak self] in self?.cardActions(of: root) },
                head: head(of: row.part))
            if case .reply = row.part {
                if panelRoot == root {
                    chrome.showReplyInPanel { [weak self] in self?.openThread(root) }
                    return
                }
                // The card being typed in hosts the live composer; every other card its box at rest.
                let draft = replyingIn == root ? nil : draftLayout(root)
                chrome.showReply(
                    replyingIn == root ? replyDrop : nil, resting: replySurface.formatting, draft: draft, compact: panelRoot != nil,
                    openDrafts: replySurface.openDrafts, attachmentLimit: replySurface.attachmentLimit, pointSize: services.textLayout.style.textSize.points
                ) { [weak self] in
                    guard let self else { return nil }
                    reply(in: root)
                    return replyingIn == root ? replySurface : nil
                }
            }
        }
    }

    private func updateMessageReceipt(on view: TimelineRowView, at index: Int) {
        let id = ObjectIdentifier(view)
        let row = rows[index]
        let root = row.id.root
        let times = TimeFormatter(calendar: .autoupdatingCurrent, locale: locale)
        let today = receiptToday()
        guard showsMessageReceipts, let item = row.item, let event = item.shownEvent, event != root,
              displayed.first(where: { $0.id == root })?.latest == event,
              let delivery = MessageMenuReceipts.delivery(of: item.withHeader { $0.time = times.time(of: $0.timestamp) }, times: times, today: today),
              let room = room(of: root) else {
            removeMessageReceipt(from: view)
            return
        }
        if let receipt = messageReceipts[id], receipt.event == event {
            view.mountMessageReceipt(receipt.indicator.button)
            return
        }
        removeMessageReceipt(from: view)
        let key = TimelineKey(account: services.account, room: room, thread: .thread(root: root))
        guard let source = receiptSource(for: event, in: key) else { return }
        let indicator = MessageReceiptIndicator { [weak self] in
            self?.showMessageReaders(source: source, room: room)
        }
        messageReceipts[id] = (event, indicator)
        indicator.show(delivery: delivery.title, source: source)
        view.mountMessageReceipt(indicator.button)
    }

    private func refreshMountedMessageReceipts() {
        table.enumerateAvailableRowViews { [self] view, index in
            guard rows.indices.contains(index), let message = view as? TimelineRowView,
                  message.item?.id == rows[index].item?.id else { return }
            updateMessageReceipt(on: message, at: index)
        }
    }

    private func removeMessageReceipt(from view: TimelineRowView) {
        messageReceipts.removeValue(forKey: ObjectIdentifier(view))?.indicator.stop()
        view.mountMessageReceipt(nil)
    }

    func receiptSource(for event: EventId, in key: TimelineKey, excluding sender: UserId? = nil) -> SeenBySheetController.Source? {
        guard let reader = receiptReader(key), let receiptChanges else { return nil }
        return SeenBySheetController.Source(
            order: { await reader.order(of: event, excluding: sender) },
            names: { await reader.named($0) }, changes: { receiptChanges(key.room) })
    }

    func showMessageReaders(source: SeenBySheetController.Source, room: RoomId, count: Int? = nil) {
        guard receiptSheet == nil, let scope = receiptScope(), let parent = FormKit.window(of: view) else { return }
        let sheet = SeenBySheetController(
            count: count, times: model?.formatter ?? .current, today: receiptToday(),
            photos: services.people?.images ?? [:], source: source)
        sheet.fit(to: parent)
        let window = SheetWindow(fitting: sheet)
        let presentation = scope.attach(window, to: parent, as: .form) { [weak self, weak sheet] in
            sheet?.stopFollowing()
            self?.receiptSheet = nil
            self?.receiptSheetWindow = nil
            self?.services.people?.wantForSheet([])
        }
        guard presentation != nil else { return }
        receiptSheet = sheet
        receiptSheetWindow = window
        sheet.wantPhotos = { [weak self] in self?.services.people?.wantForSheet($0) }
        sheet.onCancel = { [weak window, weak parent] in
            if let window, let parent { AccountUIScope.end(window, on: parent) }
        }
        sheet.openPerson = { [weak self, weak sheet] user in
            sheet?.onCancel?()
            self?.openReceiptProfile(user, room)
        }
        sheet.tasks.spawn { [weak sheet] in await sheet?.open() }
    }

    /// The words of a card's head for `part`: the conversation's name, with its mark, over the thread's people; nil for
    /// any other part. A conversation the store has not summarised takes the name `services` gives.
    private func head(of part: ThreadsTabPart) -> ThreadsTabHead? {
        guard case .head(let people, let withYou, let conversation) = part else {
            return nil
        }
        let title = conversation.name.map { RoomListText.title(RoomTitle($0, locale: locale), locale: locale) } ?? services.title()
        let participants = ThreadsTabWords.people(people, withYou: withYou, locale: locale)
        let status = showsConversation && conversation.notEncrypted ? L10n.headerNotEncrypted() : ""
        let detail = [status, participants].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        return ThreadsTabHead(title: title, people: detail, mark: conversation.mark, showsConversation: showsConversation)
    }

    /// The glyph a card's head draws before a room's name, as Slack's Threads view does, in its 12 pt box: the hash of a
    /// room anyone may join, the padlock of one people must be invited to; none for a direct conversation.
    package static func headGlyph(of mark: ConversationMark) -> NSImage? {
        let side = ActivityCardGeometry.threadHeadingGlyphSide
        switch mark {
        case .person: return nil
        case .room(.open): return SlackGlyph.hash.image(scale: side / SlackGlyph.hash.size.height, label: "")
        case .room(.closed): return SlackGlyph.padlock.image(scale: side / SlackGlyph.padlock.size.height, label: "")
        }
    }

    /// The power rules of the room of `root`'s card as last read, its rows configured again whenever they change.
    private func rowRules(of root: EventId) -> RowRoomCapabilities {
        guard let room = room(of: root) else {
            return .notRead
        }
        if let rules = roomRules[room] {
            return .read(rules.current)
        }
        guard let rules = makeRoomRules(room) else {
            return .notRead
        }
        roomRules[room] = rules
        follow(rules)
        return .read(rules.current)
    }

    /// Configures the message rows again whenever `rules` change, while the list keeps them.
    private func follow(_ rules: RoomCapabilitiesModel) {
        _ = withObservationTracking {
            rules.current
        } onChange: { [weak self, weak rules] in
            MainActor.assumeIsolated {
                self?.rulesTasks.onNextTurn { [weak self, weak rules] in
                    guard let self, let rules, self.roomRules[rules.room] === rules else {
                        return
                    }
                    self.follow(rules)
                    self.reconfigure(IndexSet(self.rows.indices.filter { self.rows[$0].item != nil }))
                }
            }
        }
    }

    /// The room of the thread of `root`, while the list shows it.
    package func room(of root: EventId) -> RoomId? {
        displayed.first { $0.id == root }?.room
    }

    /// The name of the conversation of the thread of `root` as its card's head shows it; the name `services` gives while
    /// the list does not show the thread or the store has not summarised its conversation.
    package func conversationTitle(of root: EventId) -> String {
        guard let name = displayed.first(where: { $0.id == root })?.conversation.name else {
            return services.title()
        }
        return RoomListText.title(RoomTitle(name, locale: locale), locale: locale)
    }

    /// The room of the thread whose card shows `event`, its root or one of its replies; nil while no card shows it.
    package func room(ofCardShowing event: EventId) -> RoomId? {
        let root = rows.first { $0.id.root == event || $0.item?.shownEvent == event }?.id.root
        return root.flatMap(room(of:))
    }

    /// A browsing card's message time (`ThreadTimeLabel`), as Slack's Threads view says it: "Just now",
    /// "8 minutes ago" within the hour, then "Today at 4:03 AM", "Yesterday at", the weekday and the date; never hours ago.
    package static func cardTime(
        of instant: ServerInstant, time: String, day: DayStamp?, now: ServerInstant, today: TranscriptToday, locale: Locale
    ) -> String {
        ThreadTimeLabel.text(time: time, day: day, today: today, locale: locale, instant: instant, now: now)
    }

    /// What a card's top says to VoiceOver: the thread's `text(of:)` as the list reads it now; nil while it is not listed.
    func summary(of root: EventId) -> String? {
        displayed.first { $0.id == root }.map(text(of:))
    }

    /// The text of a thread's row: its root, its reply count, and whether it has unread replies.
    package func text(of item: ThreadListItem) -> String {
        let root: String =
            switch item.root {
            case .shown(let content):
                TimelineText.summary(
                    of: content, context: TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: locale))
            case .notShown, .blocked: AppCopy.threadRootHidden
            case .missing(.fetching): AppCopy.threadRootLoading
            case .missing(.notFound): AppCopy.threadRootNotFound
            case .missing(.forbidden): AppCopy.threadRootForbidden
            case .missing(.unavailable): AppCopy.threadRootUnavailable
            }
        let replies: String =
            switch item.replies {
            case .exact(let count): AppCopy.threadReplies(count)
            case .approximate(let count): AppCopy.threadRepliesAtLeast(count)
            }
        let unread = ThreadUnreadWords.of(item.unread)
        return unread.isEmpty ? "\(root)\n\(replies)" : "\(root)\n\(replies) · \(unread)"
    }

    /// The message row configurations of the cards whose root `include` takes.
    package func configurations(_ include: (EventId) -> Bool) -> Int {
        configured.filter { include($0.key.root) }.values.reduce(0, +)
    }

    /// Opens the thread of `root` in the thread card, as a replies bar in its card and its menu's View thread do.
    package func openThread(_ root: EventId) {
        open(root)
    }

    /// Opens the thread of the message row at `index` in the panel with that message in view; false for any other row
    /// (a card's head, top, "more" line, reply box, bottom, the New line).
    @discardableResult
    package func openThread(fromRow index: Int) -> Bool {
        guard let item = threadMessage(at: index) else {
            return false
        }
        let root = rows[index].id.root
        let event = item.shownEvent ?? root
        // A click or VoiceOver's press: the thread opens on the next turn, after an assistive call that asked for it has
        // been answered (an opening during the call reads as a failed action, AXError -25200; row B49).
        TimelineMessageElement.afterAnswering { [weak self] in
            self?.openThreadAt(root, event)
        }
        return true
    }

    /// The message that a click or an assistive client's press can open.
    private func threadMessage(at index: Int) -> TimelineItem? {
        guard rows.indices.contains(index), let item = rows[index].item, item.id != .readMarker else {
            return nil
        }
        return item
    }

    /// Opens the thread of the card holding the row at `index` (VoiceOver's press on a card row).
    package func openThread(at index: Int) {
        guard rows.indices.contains(index) else {
            return
        }
        open(rows[index].id.root)
    }

    /// Shows [C38]'s text-only state when `shown`, or takes it away.
    private func showEmptyState(_ shown: Bool) {
        guard shown != (emptyState != nil) else {
            return
        }
        guard shown else {
            emptyState?.removeFromSuperview()
            emptyState = nil
            return
        }
        let state = EmojiStateView(emoji: L10n.threadsTabEmptyEmoji(), line: L10n.threadsTabEmptyLine(), appearance: DesignAppearance(view.effectiveAppearance))
        state.frame = view.bounds
        view.addSubview(state)
        emptyState = state
    }

    /// Shows one in-place weather line and offers a retry only for a recoverable read.
    private func showReadFailure(_ canRetry: Bool?) {
        guard canRetry != readFailure.map({ $0.retry != nil }) else {
            return
        }
        readFailure?.removeFromSuperview()
        readFailure = nil
        guard let canRetry else {
            return
        }
        let retry = canRetry ? StateAction(title: L10n.pinsTabTryAgain()) { [weak self] in self?.model?.retryRead() } : nil
        let sentence = model?.scope == .participated ? L10n.threadsPageReadFailed() : L10n.threadsTabReadFailed()
        let line = makeInlineRetryNotice(sentence: sentence, retry: retry, appearance: DesignAppearance(view.effectiveAppearance))
        view.addSubview(line)
        readFailure = line
        layoutReadFailure()
    }

    /// Keeps the failure in the tab's content column and resizes wrapped text with the field.
    private func layoutReadFailure() {
        guard let readFailure else {
            return
        }
        let inset = Self.fieldMargin
        let width = max(view.bounds.width - 2 * inset, 0)
        readFailure.frame.size.width = width
        readFailure.layoutSubtreeIfNeeded()
        let height = readFailure.contentHeight
        readFailure.frame = CGRect(x: inset, y: max(view.bounds.height - inset - height, 0), width: width, height: height)
    }

    /// Asks for one frame unless one is asked for.
    func requestFrame() {
        guard !frameRequested else {
            return
        }
        frameRequested = true
        scheduler.requestFrame(for: self)
    }
}

/// The table's rows.
extension ThreadListViewController: NSTableViewDataSource, NSTableViewDelegate {
    package func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    /// A row's height, measured when it entered the table.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else {
            return 1
        }
        if let known = rowMeasurements[rows[row].id] {
            return known.height
        }
        guard let width = layoutWidth else {
            return 1
        }
        let measured = measure(of: rows[row], width: width)
        rowMeasurements[rows[row].id] = measured
        return measured.height
    }

    /// A reused row view of the row's kind: the conversation's own row for a message, the card's chrome otherwise.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard rows.indices.contains(row) else {
            return nil
        }
        func chrome(_ kind: ThreadsTabChromeRow.Kind) -> ThreadsTabChromeRow {
            tableView.makeView(withIdentifier: kind.identifier, owner: nil) as? ThreadsTabChromeRow ?? ThreadsTabChromeRow(kind: kind)
        }
        let view: NSTableRowView
        switch rows[row].part {
        case .row(let item):
            let identifier = TimelineRowMetrics.kind(of: item).reuseIdentifier
            view = tableView.makeView(withIdentifier: identifier, owner: nil) as? TimelineRowView ?? TimelineRowView()
        case .head, .more: view = chrome(.label)
        case .top, .bottom, .gap: view = chrome(.spacing)
        case .reply: view = chrome(.reply)
        }
        configure(view, at: row)
        return view
    }

    package func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        if let view = rowView as? TimelineRowView { removeMessageReceipt(from: view) }
    }

    /// The row view draws everything; its one cell view draws nothing.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), case .row = rows[row].part else {
            return nil
        }
        return tableView.makeView(withIdentifier: TimelineRowCell.reuseIdentifier, owner: nil) as? TimelineRowCell ?? TimelineRowCell()
    }

    /// No row is selected by the pointer; the arrow keys move over the rows and open nothing (Slack's Threads view opens
    /// no thread as the keys pass).
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard rows.indices.contains(row), let item = rows[row].item else {
            return false
        }
        return TimelineRowMetrics.kind(of: item) != .readMarker
    }
}

/// A card's rows act as the conversation's do: the replies bar and "Show N more replies" open the thread card, and the
/// message menu's actions go to the window.
extension ThreadListViewController: TimelineRowHandling {
    package func retryMedia(of item: TimelineItem) {
        services.media?.retry(item.id)
    }

    package var offersDownloads: Bool { true }

    /// The Threads tab shows no single timeline: a menu built in another one does not act.
    package var shownTimeline: TimelineKey? {
        nil
    }

    /// A card's root took or lost the pointer: the card's top over it takes the same wash, up to the card's edge.
    package func hoverChanged(_ row: TimelineRowView, hovering: Bool) {
        let index = table.row(for: row)
        guard index > 0, let span = cardSpans.first(where: { $0.lowerBound == index - 1 }) else { return }
        if hovering {
            table.washedRow = (span.lowerBound, FabricColor.color(.messageRowHover))
        } else if table.washedRow?.row == span.lowerBound {
            table.washedRow = nil
        }
    }

    /// A card message's menu action goes to the window with its card's root.
    package func perform(_ action: TimelineRowAction, on item: TimelineItem) {
        guard let root = rows.first(where: { $0.item?.id == item.id })?.id.root else {
            return
        }
        performRowAction(action, item, root)
    }

    package func open(_ target: RegionTarget) {}

    package func previewTimeline(for row: TimelineRowView) -> TimelineKey? {
        let index = table.row(for: row)
        guard rows.indices.contains(index), let room = room(of: rows[index].id.root) else { return nil }
        return TimelineKey(account: services.account, room: room, thread: .main)
    }

    package func open(_ target: RegionTarget, from row: TimelineRowView) {
        guard let timeline = previewTimeline(for: row) else { return }
        openLink(target, timeline)
    }

    /// Accessibility focus moves nothing.
    package func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}

    /// A message row offers the same thread opening through VoiceOver as it does through a click.
    package func canClickMessage(_ row: TimelineRowView) -> Bool {
        threadMessage(at: table.row(for: row)) != nil
    }

    /// One click on a card's message (its root or a reply, outside a link, a pill, a picture, a button or a selection
    /// drag), or VoiceOver's press on it, opens the thread in the thread panel with that message in view (the owner's
    /// report of 2026-11-18: the tab must take him to the message and its thread). Opening reads the thread as View thread
    /// does; the arrow keys and the pointer passing over read nothing.
    package func messageClicked(_ row: TimelineRowView) -> Bool {
        openThread(fromRow: table.row(for: row))
    }

    /// A card's message times are links, as Slack's are.
    package func timeIsLink(of item: TimelineItem) -> Bool {
        item.shownEvent != nil
    }

    /// A click on a message's time goes to the message in the conversation: the Messages tab at it, flashed.
    package func timeClicked(of item: TimelineItem) {
        guard let event = item.shownEvent else {
            return
        }
        goToMessage(event)
    }

    /// The replies bar opens the thread card of the card the row is in.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {
        guard let row = rows.first(where: { $0.item?.id == item.id }) else {
            return
        }
        switch interaction {
        case .openThread:
            open(row.id.root)
        case .toggleReaction, .addReaction:
            guard let room = room(of: row.id.root) else { return }
            react(interaction, item, room, anchor)
        default:
            break
        }
    }
}

/// What a card's rows are drawn with: the window's text layout and people's pictures, and the account the rows belong to.
package struct ThreadsTabRowServices {
    package let account: AccountKey
    /// The window's text layout, shared with the conversation and the thread card.
    package let textLayout: TimelineTextLayout
    /// People's pictures, when the window shows them.
    package let people: TimelinePeoplePhotos?
    /// Attachment previews, requested near the viewport through the account's media repository.
    package let media: TimelineMediaInterest?
    /// The room a thread belongs to when no model is shown (never in use: the rows come from a model).
    package let room: (EventId) -> RoomId?
    /// The conversation's name as its header shows it, which each card's head shows over its people.
    package let title: () -> String
    /// The Mac's time now, which the cards' relative times count from (`TimeSource.mac`).
    package let now: () -> ServerInstant

    /// Services from their parts.
    package init(
        account: AccountKey, textLayout: TimelineTextLayout, people: TimelinePeoplePhotos?, room: @escaping (EventId) -> RoomId?,
        title: @escaping () -> String, now: @escaping () -> ServerInstant, media: TimelineMediaInterest? = nil
    ) {
        self.account = account
        self.textLayout = textLayout
        self.people = people
        self.media = media
        self.room = room
        self.title = title
        self.now = now
    }
}

/// What the Threads table did (tests and diagnostics).
package struct ThreadsTabStatistics: Equatable {
    /// Whole reloads: only the first rows ever shown.
    package var reloads = 0
    /// Diffed updates.
    package var updates = 0
    package var rowConfigurations = 0
    /// Rows left out because an earlier row had their identity.
    package var repeatedRows = 0
    package var skeletons = 0
}

/// Where a row sits in a card.
package enum ThreadsTabPart: Equatable {
    /// The card's head on the field above it: the conversation's name over the thread's people (others by name, and
    /// whether the account took part).
    case head(people: [ThreadReplier], withYou: Bool, conversation: ConversationHeading)
    /// The card's top, its rounded upper edge.
    case top
    /// A timeline row of the card: the root, a reply or the New line.
    case row(TimelineItem)
    /// "Show N more replies": the replies the card does not show.
    case more(Int64)
    /// The card's reply box, over its bottom.
    case reply
    /// The card's bottom, its rounded lower edge.
    case bottom
    /// The field between this card and the next.
    case gap
}

/// A row's identity in the Threads table: its card's root and its place in the card. A reply belongs to one thread, so a
/// timeline row is unique within the table.
nonisolated package struct ThreadsTabRowKey: Hashable, Sendable {
    package let root: EventId
    package let place: Place

    /// The places of a card's rows.
    package enum Place: Hashable, Sendable {
        /// The card's head, above it.
        case head
        case top
        case row(TimelineRowID)
        /// "Show N more replies".
        case more
        /// The card's reply box.
        case reply
        case bottom
        /// The field after the card.
        case gap
    }
}

/// One row of the Threads table.
package struct ThreadsTabRow: Identifiable, Equatable {
    /// Its identity.
    package let id: ThreadsTabRowKey
    /// What it shows.
    package let part: ThreadsTabPart

    /// The timeline item, when the row is one.
    package var item: TimelineItem? {
        if case .row(let item) = part { item } else { nil }
    }

    /// `rows` without any row whose identity an earlier row has, and how many were left out.
    package static func firstOfEach(_ rows: [ThreadsTabRow]) -> (rows: [ThreadsTabRow], dropped: Int) {
        var seen = Set<ThreadsTabRowKey>()
        let kept = rows.filter { seen.insert($0.id).inserted }
        return (kept, rows.count - kept.count)
    }

    /// The rows of `cards`, each card its head, its top, its root, "Show N more replies" when replies are hidden, its
    /// replies (with the New line among them), its bottom and the field after it; each message row's item as `shown`
    /// makes it (the cards' relative times).
    package static func rows(of cards: [ThreadsTabCard], shown: (TimelineItem) -> TimelineItem = { $0 }) -> [ThreadsTabRow] {
        var rows: [ThreadsTabRow] = []
        for card in cards {
            let root = card.id
            rows.append(ThreadsTabRow(id: ThreadsTabRowKey(root: root, place: .head), part: .head(people: card.people, withYou: card.withYou, conversation: card.thread.conversation)))
            rows.append(ThreadsTabRow(id: ThreadsTabRowKey(root: root, place: .top), part: .top))
            if let item = card.root.map(shown) {
                rows.append(ThreadsTabRow(id: ThreadsTabRowKey(root: root, place: .row(item.id)), part: .row(item)))
            }
            if card.hidden > 0 {
                rows.append(ThreadsTabRow(id: ThreadsTabRowKey(root: root, place: .more), part: .more(card.hidden)))
            }
            for (index, item) in card.replies.map(shown).enumerated() {
                if index == card.newLine {
                    let line = TimelineItem(id: .readMarker, content: .readMarker)
                    rows.append(ThreadsTabRow(id: ThreadsTabRowKey(root: root, place: .row(line.id)), part: .row(line)))
                }
                rows.append(ThreadsTabRow(id: ThreadsTabRowKey(root: root, place: .row(item.id)), part: .row(item)))
            }
            rows.append(ThreadsTabRow(id: ThreadsTabRowKey(root: root, place: .reply), part: .reply))
            rows.append(ThreadsTabRow(id: ThreadsTabRowKey(root: root, place: .bottom), part: .bottom))
            rows.append(ThreadsTabRow(id: ThreadsTabRowKey(root: root, place: .gap), part: .gap))
        }
        return rows
    }
}

/// The Threads table: it draws each card, a rounded `resultCard` with its 1 pt `resultCardEdge` (the message cards C64
/// lays on the conversation card, as Slack's Threads view lays its cards on its field, `threads/028`), behind the card's
/// rows, which draw on it as they draw on the conversation card.
package final class ThreadsTabTable: ThreadCardsTable {
    let openingSelection = OpeningSelection()
    /// Uses the same palette as the adjoining conversation.
    package init() {
        super.init(palette: { ActivityCard.Palette.threads() })
        trackMessageFocus()
    }

    /// The Threads controller supplies the table's navigation behavior in code.
    package required init?(coder: NSCoder) { nil }

    /// Acts on a key of the Threads tab (`ThreadsTabKeyMove`); false lets the table handle it.
    var keyMove: (ThreadsTabKeyMove) -> Bool = { _ in false }
    var typeInSelection: (NSEvent, ShellWindow) -> Bool = { _, _ in false }
    /// The card menu of a row (`ThreadListViewController.cardMenu(atRow:)`); nil for a message row and outside a card.
    var cardMenu: (Int) -> NSMenu? = { _ in nil }
    /// Told the row under the pointer as it moves over the table, nil when it leaves (the card's ⋯ follows it).
    var onPointer: (Int?) -> Void = { _ in }
    private var pointerTracking: NSTrackingArea?

    /// Tracks the pointer over the table's visible part.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking {
            removeTrackingArea(pointerTracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        pointerTracking = area
    }

    /// The pointer moved: the row under it.
    package override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let index = row(at: convert(event.locationInWindow, from: nil))
        onPointer(index >= 0 ? index : nil)
    }

    /// The pointer left the table.
    package override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onPointer(nil)
    }

    /// A secondary click on a card outside its message rows opens the card's menu.
    package override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return cardMenu(row) ?? super.menu(for: event)
    }

    /// The message under a pointer at a row index, identified across table updates.
    var messageAt: (Int) -> ThreadsTabRowKey? = { _ in nil }
    /// Opens the message at the row of a completed click.
    var onRowClick: (Int) -> Void = { _ in }
    /// The message and the window position where a press began.
    private var pressedMessage: (id: ThreadsTabRowKey, point: NSPoint)?

    /// Tracks message padding on the ordinary mouse event path. Other rows retain the table's own behavior.
    package override func mouseDown(with event: NSEvent) {
        let point = event.locationInWindow
        let index = row(at: convert(point, from: nil))
        guard event.clickCount == 1, !event.modifierFlags.contains(.control), let id = messageAt(index) else {
            pressedMessage = nil
            super.mouseDown(with: event)
            return
        }
        pressedMessage = (id, point)
    }

    /// Opens the pressed message only when the release is still on the same row and within the click slop.
    package override func mouseUp(with event: NSEvent) {
        guard let pressed = pressedMessage else {
            super.mouseUp(with: event)
            return
        }
        pressedMessage = nil
        let point = event.locationInWindow
        let index = row(at: convert(point, from: nil))
        if messageAt(index) == pressed.id, abs(point.x - pressed.point.x) < 3, abs(point.y - pressed.point.y) < 3 {
            onRowClick(index)
        }
    }

    /// Keep navigation on the list until the reader starts writing in a chosen discussion.
    package override func keyDown(with event: NSEvent) {
        if openingSelection.take(event) { return }
        if let move = ThreadsTabKeyMove(event), keyMove(move) { return }
        if let window = FormKit.window(of: self) as? ShellWindow, window.firstResponder === self, !window.isUnderSheet,
           TypingForward.isTyping(event), typeInSelection(event, window) { return }
        super.keyDown(with: event)
    }
}

/// The words of a card's head: the conversation's name and the thread's people.
struct ThreadsTabHead: Equatable {
    /// The conversation's name.
    let title: String
    /// Who took part ("Greg Taylor and you").
    let people: String
    /// The conversation's mark, which Slack's head draws before its name: a room's hash or padlock.
    var mark: ConversationMark? = nil
    let showsConversation: Bool
}

/// A card's head, top, bottom, "more" line or the field between cards.
final class ThreadsTabChromeRow: NSTableRowView {
    /// Keep the costly resting box on a reply row when a card scrolls out of view. The table paints
    /// the card edges and gaps itself, so those rows need no heading, buttons or editor.
    enum Kind: String {
        case label = "threadsTabChrome"
        case spacing = "threadsTabSpacing"
        case reply = "threadsTabReply"

        var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }
    }

    private let face: ThreadCardRowFace?
    /// What it draws.
    private var part: ThreadsTabPart = .gap
    /// What the card's top says to VoiceOver (its thread's root, reply count and unread state), read when asked so it is
    /// never older than the list.
    private var summary: () -> String? = { nil }
    /// Opens the card's thread: the top's press, as the card menu's View thread (VoiceOver's press on the card).
    private var view: () -> Void = {}
    /// The card's offers as VoiceOver's actions on its top (its menu's items).
    private var actions: () -> [NSAccessibilityCustomAction]? = { nil }
    /// The element the card's top is read and pressed through (a table's row view is never the element itself: out of
    /// process AppKit serves it as the row's cell, whose press answers failure although it acts); hidden on every other
    /// part.
    package let pressTarget = RowPressTarget()

    /// Supplies the localized copy and appearance roles of the Threads view.
    private static func makeFace() -> ThreadCardRowFace {
        let rest = ThreadReplyRestButton(label: L10n.actionReplyInThread())
        return ThreadCardRowFace(
            titleFont: FabricFont.font(size: ActivityCardGeometry.threadTitleSize, weight: .bold, design: .standard), titleInk: FabricColor.color(.nameText),
            peopleFont: FabricFont.font(size: 12, weight: .regular, design: .standard), peopleInk: FabricColor.color(.threadsHeadPeople),
            linkLeading: TimelineRowMetrics.textLeading + ThreadListViewController.rowSideInset,
            linkInk: FabricColor.color(.link), reply: rest, fieldInset: ThreadListViewController.replyFieldInset,
            editorInsets: ThreadListViewController.replyEditorInsets)
    }

    init(kind: Kind) {
        face = kind == .spacing ? nil : Self.makeFace()
        super.init(frame: .zero)
        identifier = kind.identifier
        if let face { addSubview(face) }
        pressTarget.install(in: self)
        pressTarget.read = { [weak self] in self?.spoken }
        pressTarget.press = { [weak self] in
            guard let self, isTop else {
                return false
            }
            view()
            return true
        }
        pressTarget.actions = { [weak self] in
            guard let self, isTop else {
                return nil
            }
            return actions()
        }
        pressTarget.isHidden = true
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `part`; the "more" line's link calls `more`; the top says `summary` to VoiceOver, its press calls `view` and its
    /// actions are `actions`; a head shows `head`.
    func show(
        _ part: ThreadsTabPart, more: @escaping () -> Void, summary: @escaping () -> String?, view: @escaping () -> Void,
        actions: @escaping () -> [NSAccessibilityCustomAction]?, head: ThreadsTabHead?
    ) {
        self.part = part
        face?.onMore = more
        self.summary = summary
        self.view = view
        self.actions = actions
        // The top reads as a cell that opens the thread; the head as the text it shows; the other parts are not read.
        pressTarget.role = isTop ? .cell : .staticText
        pressTarget.isHidden = !isTop && head == nil
        let caption: String?
        if case .more(let count) = part {
            caption = AppCopy.threadShowMoreReplies(count)
        } else {
            caption = nil
        }
        face?.showHeading(
            head.map { ($0.title, $0.people) }, glyph: head?.mark.flatMap(ThreadListViewController.headGlyph(of:)),
            showsConversation: head?.showsConversation == true, more: caption)
    }

    /// The table paints the card behind this row.
    override func drawBackground(in dirtyRect: NSRect) {}

    /// Lets the component fill the native row in the same coordinate direction.
    override func layout() {
        super.layout()
        face?.usesFlippedCoordinates = isFlipped
        face?.frame = bounds
    }

    /// Focus the open reply instead of displaying a second, stale copy of the draft.
    func showReplyInPanel(_ focus: @escaping () -> Void) {
        showReply(nil)
        face?.onMore = focus
        face?.showHeading(nil, more: L10n.threadsReplyBeside())
    }

    /// Updates the component's reply slot without rebuilding its native targets: the live editor, or, with `press`, the
    /// box at rest, made following `formatting` the first time the row rests a box.
    func showReply(
        _ live: NSView?, resting formatting: ComposerFormattingPreference? = nil, draft: ComposerDraftPreview? = nil, compact: Bool = false,
        openDrafts: (() -> Void)? = nil, attachmentLimit: @escaping () -> Int64? = { nil },
        pointSize: Double? = nil, press: (() -> ComposerSurfaceView?)? = nil
    ) {
        guard let face else { return }
        if live == nil, press != nil, face.restingLook == nil, let formatting {
            face.restingLook = ThreadsTabRestingBox(formatting: formatting)
        }
        if let box = face.restingLook as? ThreadsTabRestingBox {
            box.activate = press
            box.surface.openDrafts = openDrafts
            box.surface.attachmentLimit = attachmentLimit
            box.surface.showRestingDraft(live == nil ? draft : nil, compact: compact)
            if let pointSize { box.surface.setTextSize(pointSize) }
        }
        let label = draft.map { [L10n.newMessageResumeDraft(), $0.excerpt].filter { !$0.isEmpty }.joined(separator: ", ") }
        face.setReplyLabel(label ?? L10n.actionReplyInThread())
        face.showReply(live, press: press.map { open in { _ = open() } })
    }

    /// What the row says through its press target: the card's thread on its top, the conversation's name and the people on
    /// its head.
    private var spoken: String? {
        if isTop {
            return summary()
        }
        return face?.spokenHeading
    }

    private var isTop: Bool {
        if case .top = part { true } else { false }
    }
}
