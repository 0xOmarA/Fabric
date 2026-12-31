package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricPlatform
internal import FabricProtocol
package import FabricPresentation
package import FabricRuntime
internal import FabricStore
internal import FabricStrings
internal import FabricSync
internal import FabricTextLayout
internal import SwiftUI

/// The list pane's Home list (ES 1.8.4; DESIGN.md 3.4): the list header [C32], then the conversations in Slack's
/// sections [C33] with their rows [C34], over a `RoomListModel`; diffs by row identity with moves inside one update,
/// selection that follows the room, and reorders that wait for the user.
///
/// Moves wait while the list holds keyboard or accessibility focus (frozen until focus leaves or the user asks for a
/// refresh, then applied with one "Room list updated" announcement) and up to 2 s while only the pointer is over the
/// list (`RoomListReorderPolicy`); inserts, removals and badge updates always apply at once, in place. Section headers
/// collapse and expand on a click; a collapsed section keeps its selected and unread rows. The Filter button opens the
/// Filter menu (Unread, and Tags when the account has user tags); New Message does what ⌘N does. The account's
/// freshness is no part of the list: the window's footer draws it as a [C36] line (`RoomListText.freshnessLine`), and
/// while the store is being created that line reads "Loading rooms…" as each committed skeleton segment's rooms appear
/// (R2-PERFORMANCE-09). The list ends at the footer's top line (`footerHeight`), so no row draws under the lines, and
/// the "Unread mentions" capsule sits at the edge it points toward.
///
/// ```swift
/// let list = RoomListViewController(environment: environment)
/// list.show(RoomListModel(account: key, reader: pool, feed: feed, scheduler: scheduler, freshness: board))
/// ```
package final class RoomListViewController: ProgrammaticViewController, FrameClient {
    /// The mounted rows and header use the destination's palette without replacing their views.
    package var sidebarPalette: SidebarPalette {
        get { palette }
        set { applyPalette(newValue, keepingRows: true) }
    }
    private var palette = SidebarPalette.workspace

    /// New rows are created in the destination's palette during the same sidebar update.
    package func prepareScopePalette(_ palette: SidebarPalette) {
        applyPalette(palette, keepingRows: false)
    }

    private func applyPalette(_ palette: SidebarPalette, keepingRows: Bool) {
        guard palette != self.palette else { return }
        self.palette = palette
        header.sidebarPalette = palette
        findField.applyColours()
        if isViewLoaded { footerEdge.needsDisplay = true }
        emptyState = nil
        if keepingRows {
            table.enumerateAvailableRowViews { view, _ in
                switch view {
                case let row as RoomListRowView: row.sidebarPalette = palette
                case let row as SidebarSectionHeaderView: row.sidebarPalette = palette
                case let row as SidebarAddRowView: row.sidebarPalette = palette
                case let row as SidebarLinkRowView: row.sidebarPalette = palette
                case let row as SidebarDividerRowView: row.sidebarPalette = palette
                default: break
                }
            }
            updateEmptyList()
        }
    }
    /// The window-wide services.
    private let environment: RoomListEnvironment
    /// The density of the Home list's rows: compact, Slack's 28 pt rows, in the app (3.4.4: the Home list never draws
    /// the list with previews, which is the DMs view's); standard for the tests that need every room's avatar drawn.
    package private(set) var density: RoomListDensity
    /// The list header.
    package let header = ListHeaderView()
    /// Find narrows the conversation rows themselves, including the DM previews.
    package let findField = SidebarFindField.sidebar()
    /// Up and Down in Find preview a choice without reading it.
    package private(set) var directMatch: RoomId?
    private var findingDirect: Bool { scope == .directMessages && !findText.isEmpty }
    /// Whether the list fills a rail peek card: over DMs, Slack's peek header with a rule under it and no find field.
    package var isPeek = false {
        didSet {
            header.isPeek = isPeek
            view.needsLayout = true
        }
    }
    /// The rule under the DMs peek card's header.
    private let peekRule = CALayer()
    /// The words to find, as `SidebarFind.query` trims the field's text; empty while the list shows everything.
    package private(set) var findText = ""
    /// Return arrived before the list reached a match. Editing the query,
    /// changing scope or leaving the field cancels the request.
    private var awaitingFindMatch = false
    /// Searches the account's messages for the words typed when the find matched no conversation's name, as Slack's
    /// "Search <workspace>" under its empty find; nil leaves the button out.
    package var searchAccount: ((String) -> Void)?
    /// The scroll view.
    private let scrollView = ListScrollView()
    /// Clips the rows under the top unread capsule without resizing the native scroll view during a gesture.
    private let listViewport = NSView()
    /// The boundary just above the health footer.
    private lazy var footerEdge = makeFooterEdge()
    /// First-sync decoration fills the space after the last committed native row.
    private var loadingRows: SidebarLoadingRows?
    /// Keeps short loads from showing placeholders at all.
    private let loadingDelay = ModelTasks()
    /// Whether the first-sync grace period has started.
    private var awaitsFirstSync = false
    /// Retains the actionable failure of one scoped store read beside the last usable list.
    private var failedScope: (space: RoomId, notice: InlineNoticeView)?
    /// The scoped Retry target, when a space read failed.
    package var scopeRetryButton: NSButton? { failedScope?.notice.retry }
    /// The C38 view occupying an empty list body.
    private var emptyView: NSView?
    /// The visible empty state of this scope.
    private var emptyState: EmptyListState?
    /// The first-conversation state while the account's Home list has no rows.
    package var emptyAccountView: ListStateView? { emptyView as? ListStateView }
    /// Try Again under "Conversations couldn't be loaded." while the list's first read failed, nil otherwise.
    package var readFailureRetry: NSButton? { emptyState == .failed ? (emptyView as? SidebarEmptyFilterView)?.button : nil }
    /// The first-conversation actions that the window can offer.
    package var emptyAccountActions: () -> [StateAction] = { [] }
    /// Keeps the roomless card in step with the account's Home state.
    package var emptyAccountChanged: () -> Void = {}
    /// Told after the listed conversations changed (their order, names or unread counts).
    package var displayedChanged: () -> Void = {}
    /// The current account's Explore Space action when it is available.
    package var exploreUnjoined: (RoomId) -> (() -> Void)? = { _ in nil }
    /// The name a space goes by on the rail, for a notice about a space the list does not show (N28M-18).
    package var spaceName: (RoomId) -> String? = { _ in nil }
    /// The observation of the clip view's scrolling, ended with the controller.
    private var scrollObservation: NotificationObservation?
    /// The observations of the table's and the clip view's frames, which recheck the mentions capsule.
    private var frameObservations: [NotificationObservation] = []
    /// The table.
    package let table = RoomListTableView(identifier: "rooms")
    /// The "Unread mentions" capsule, shown while a row with an unread mention is scrolled out of view.
    package let mentionsCapsule = UnreadMentionsCapsule()
    /// Keeps the view's contrast and glass settings tied to the current window.
    private var mentionsDisplay: DisplayOptionsRegistration?
    /// The new conversations held for want of a connection, at the list's top (DESIGN 3.12.3).
    package let heldStrip = HeldConversationsStrip()
    /// The capsule's host on the list pane (DESIGN.md 5.5's `list-capsule-host`): the one place glass sits on the pane.
    package let mentionsCapsuleHost = UnreadMentionsCapsuleHost()
    /// The height of the window's footer lines over the pane's foot [C36], 0 with none: the list ends at their top
    /// line, so its last row scrolls into view above them (3.4.8). The sidebar sets it from the foot it measures
    /// (`SessionSidebarController.footInset`).
    package var footerHeight: CGFloat = 0 {
        didSet {
            if footerHeight != oldValue, isViewLoaded {
                frameList()
                updateMentionsCapsule()
                view.needsLayout = true
            }
        }
    }
    /// Whether the window's footer lines show at the pane's foot, also while they cover none of the list (AppKit placed
    /// the list above them, `footerHeight` 0): the list then still ends at its rule above them.
    package var footerShown = false {
        didSet {
            if footerShown != oldValue, isViewLoaded {
                frameList()
                view.needsLayout = true
            }
        }
    }
    /// Whether the list follows a footer, whatever part of it the footer covers.
    private var followsFooter: Bool {
        footerShown || footerHeight > 0
    }
    /// The list's frame in the pane (tests read it back): from the footer's top line up to the header.
    package var listFrame: NSRect {
        listViewport.frame
    }
    /// Whether the capsule is in the view tree (only while it shows).
    private var capsulePlacement = CapsulePlacement.detached
    /// The timer task of a pointer hold.
    private let tasks = ModelTasks()
    /// The list shown.
    package private(set) var model: RoomListModel?
    /// The rooms the list holds, in the room list's order (frozen while moves wait).
    package private(set) var displayed: [RoomListItem] = []
    /// The rows the table shows: section headers and conversations.
    package private(set) var rows: [SidebarRow] = [] {
        didSet { capsuleRows = nil }
    }
    /// The row that holds the keyboard cursor in place of the selected row, if one does: a section header (C33: a header
    /// takes focus from Up and Down), the rooms section's Add row or a link, on which Slack's arrows stop as on its Add
    /// channels and its Threads; the selected row keeps its selection meanwhile.
    package private(set) var focusedMark: SidebarRowID?
    /// The pages the Home list links to above its sections, as each Slack workspace's sidebar lists Threads, Drafts &
    /// sent and Directories over its divider, whether Home shows the whole account or a space; the window sets the ones
    /// it shows. The DMs view shows none, and the find field hides them while it finds.
    package var links: [SidebarLink] = [] {
        didSet { if links != oldValue, isViewLoaded { reloadRows() } }
    }
    /// The link whose page shows, which draws the selected pill; the window sets it.
    package var currentLink: SidebarLink? {
        didSet { if currentLink != oldValue, isViewLoaded { showCurrentLink() } }
    }
    /// Opens a link's page, for a click, Return or VoiceOver's press on it; the window sets it.
    package var openLink: (SidebarLink) -> Void = { _ in }
    /// The pencil is a choice to continue writing. A normal row press opens the conversation.
    package var resumeDraft: ((RoomId) -> Void)?
    /// A conversation can already be selected while Threads, Pins or Files
    /// occupies its pane. An explicit press then reveals the existing messages.
    package var revealMessages: (RoomId) -> Bool = { _ in false }
    /// The section header that holds the keyboard cursor, if one does.
    package var focusedHeader: SidebarSectionID? {
        if case .header(let section)? = focusedMark { section } else { nil }
    }
    /// Local scope choices also work in a standalone sidebar without a window preferences store.
    private var rememberedDisclosures: [String: Set<String>] = [:]
    /// The account's relaunch storage supplied by the window.
    private var disclosureMemory: SidebarDisclosureMemory?
    /// The stable identities currently collapsed in the shown scope.
    private var collapsedKeys: Set<String> = [SidebarSectionID.lowPriority.disclosureKey]
    /// The current layout's resolved collapsed sections, with fresh subspace titles and positions.
    package var collapsed: Set<SidebarSectionID> {
        let known = SidebarSectionID.baseDisclosures + space.disclosureSections
        let tags = collapsedKeys.compactMap(SidebarSectionID.disclosureTag(for:))
        return Set(known.filter { collapsedKeys.contains($0.disclosureKey) } + tags)
    }
    /// The DM switch and the Home gear are different controls over different lists.
    private var homeFilter = SidebarFilter()
    private var directFilter = SidebarFilter()
    package var filter: SidebarFilter { scope == .directMessages ? directFilter : homeFilter }
    /// A command after a rail change addresses the selected view, even while
    /// its first page is being read and the old list is still on screen.
    private var selectsDirectMessages: Bool { model.map { $0.filter == .people } ?? (scope == .directMessages) }
    package var selectedFilter: SidebarFilter { selectsDirectMessages ? directFilter : homeFilter }
    /// The scope the model's page was read in.
    package private(set) var scope = ListScopeTitle.account
    /// A rail detour can change the sidebar's height, width and row order. Remember visible
    /// identities and their offsets, never a copy of the previous room list.
    private struct SidebarPosition {
        /// Sidebar scope that owned this scroll position.
        let scope: String
        /// The selected conversation when the reader left this list.
        let selection: RoomId?
        /// Visible row identities and their distances from the top edge, with conversations first.
        let anchors: [(id: SidebarRowID, offset: CGFloat)]
    }
    /// Recent positions kept separately for each sidebar scope.
    private var positions: [SidebarPosition] = []
    /// A restored selection that should leave the reader’s scroll position alone.
    private var returningSelection: RoomId?
    /// Lets the shell present a change of view (Home, DMs, a space: `sameView(_:_:)`) with the destination's rows ready,
    /// so the window's other parts change in the same turn.
    package var presentScope: (_ scope: ListScopeTitle, _ apply: () -> Void) -> Void = { _, apply in apply() }
    /// Leave the DMs layout intact while the Home conversation is being read.
    package var waitForHome: ([RoomListItem]) -> Bool = { _ in false }
    /// A space scope's own children and subspace sections (3.5.4).
    package private(set) var space = SidebarSpace.none
    /// The space menu of a space (3.5.2), which the list header's name and chevron open in its scope; the window sets it.
    package var spaceMenu: (RoomId) -> NSMenu? = { _ in nil }
    /// The account menu, which the list header's name and chevron open in the whole account, as Slack's workspace name
    /// opens its workspace menu; the window sets it.
    package var accountMenu: () -> NSMenu? = { nil }
    /// The context menu of a room row or a section header (3.4.5); the window sets it.
    package var rowMenu: (SidebarRow) -> NSMenu? = { _ in nil }
    /// One swipe interaction for all visible rows in this list.
    private let swipe = SidebarRowSwipeController()
    /// A row's swipe actions (3.4.5), built from the same facts as its menu; the window sets it.
    package var rowSwipes: (SidebarRow) -> [RowSwipe] = { _ in [] }
    /// Whether the account may move rooms between sections, which writes tags (3.4.7: a guest drops nowhere); the
    /// window sets it.
    package var rowsMayMove: () -> Bool = { false }
    /// A row dropped into a section (3.4.7); the window writes its tags.
    package var onDrop: (SidebarDrop) -> Void = { _ in }
    /// The row being dragged, while a drag from the list is under way.
    package private(set) var dragSource: SidebarDragSource?
    /// The sections that refuse the row being dragged, drawn at 50 percent while it is (3.4.7).
    package private(set) var refusingSections: Set<SidebarSectionID> = []
    /// The drop look: the accepting section's fill and the insertion line.
    package let dropFeedback = SidebarDropFeedback()
    /// The name the list header gives the whole account, as Slack's header names its workspace: the account's server;
    /// "Home" until the session sets it.
    package var workspaceName: String? {
        didSet {
            if workspaceName != oldValue, isViewLoaded {
                header.show(headerContent)
                view.needsLayout = true
            }
        }
    }
    /// The selected room.
    package private(set) var selectedRoom: RoomId? {
        didSet { if selectedRoom != oldValue { capsuleRows = nil } }
    }
    /// The section of the selected room's row: a room listed in two sections is selected in one of them; nil until the
    /// list has placed it.
    package private(set) var selectedSection: SidebarSectionID?
    /// The observations of the window's key state.
    private var keyObservations: [NotificationObservation] = []
    /// Whether the window is key.
    package private(set) var windowKey = WindowKeyState.key
    /// When moves wait for the user.
    private var policy = RoomListReorderPolicy()
    /// Moves waiting to apply.
    private var pending = PendingMoves.none
    /// Whether the user asked for the current order.
    private var refresh = RefreshRequest.none
    /// Whether a frame is asked for.
    private var frameRequest = ControllerFrameRequest.idle
    /// Whether a pointer-hold timer runs.
    private var holdTimer = JobState.idle
    /// Whether the selection is being restored by the controller (not a user choice).
    private var restoringSelection = SelectionRestore.idle
    /// The row ↑ and ↓ moved the highlight to, which is not opened: only Return or a click opens it (the owner's rule:
    /// nothing another person can see happens because a highlight moved, and opening marks a conversation read). Nil
    /// while the highlight is on the open conversation; cleared when a conversation opens or the list loses the keyboard.
    private var cursorRoom: (room: RoomId, section: SidebarSectionID)?
    /// The tracking area that tells the reorder policy whether the pointer is over the list.
    private var tracking: NSTrackingArea?
    /// The list's one hover: which row, if any, is under the pointer, decided from where the pointer is and the rows'
    /// layout (`HoverTracker`); exactly one row shows the hover look, or none.
    package let hover = HoverTracker<SidebarRowID>()
    /// The pointer's shape over the list: the pointing hand over the hovered row or header, which a click acts on, as
    /// Slack shows it over its rows.
    package let pointerCursor = PointerCursor()
    /// The row heights by kind: they change only with the density or the list size (3.4.1).
    package private(set) var heights = RowHeightCache()
    /// The lines each standard row's preview lays out on at the list's width (Slack's rows are as tall as their
    /// preview), measured when rows change or the width does, so `heightOfRow` stays a lookup.
    package private(set) var previewLines = PreviewLineCounts()
    /// The name lines rows reported from their own layout, by room (`noteNameLines`).
    private var nameLineReports: [RoomId: NameLineReport] = [:]
    private var nameMeasurements: [RoomId: StandardRowName.Measurement] = [:]
    /// Counts for tests and diagnostics.
    package private(set) var statistics = RoomListViewStatistics()

    /// A controller over the window's services.
    package init(environment: RoomListEnvironment) {
        self.environment = environment
        density = environment.density
        super.init()
        let apply: (DisplayOptions) -> Void = { [weak capsule = mentionsCapsule] options in
            capsule?.showDisplayOptions(
                increasedContrast: options.contrast == .increased, reducesTransparency: options.transparency == .reduced)
        }
        apply(environment.options.options)
        mentionsDisplay = environment.options.observe(apply)
    }

    /// Gives back the observation on the account window's display settings.
    isolated deinit {
        mentionsDisplay?.cancel()
    }

    /// The footer boundary, drawn in the sidebar's palette, or the workspace one once the list is gone.
    private func makeFooterEdge() -> SidebarFooterEdge {
        SidebarFooterEdge { [weak self] native in
            let palette = self?.sidebarPalette ?? .workspace
            return palette.color(.listRule, in: palette.appearance(native))
        }
    }

    /// Prepare the likely destination of a pointer movement or a Find command.
    package var prepareConversation: (RoomId) -> Void = { _ in }

    /// The conversations immediately before and after the selected row, in display order.
    package var nearbyConversations: [RoomId] {
        let index = table.selectedRow
        guard rows.indices.contains(index) else { return [] }
        let next = rows.dropFirst(index + 1).lazy.compactMap { $0.item?.id }.first
        let previous = rows.prefix(index).reversed().lazy.compactMap { $0.item?.id }.first
        return [next, previous].compactMap { $0 }
    }

    /// Builds the header, the scroll view and the table.
    package override func loadView() {
        hover.element = { [weak self] point in self?.hoverRow(at: point) }
        hover.changed = { [weak self] _, row in
            guard let self else { return }
            updateRowCursor()
            showHover()
            if row == nil, case .held = pending { requestFrame() }
        }
        hover.pointerMoved = { [weak self] row in
            guard let self else { return }
            if case .room(let room, _) = row {
                // A message may have arrived long before the pointer reached its
                // next target. Only real movement renews the hold, never a layout
                // change or another message. The existing timer checks it again.
                if case .held = pending { pending = .held(since: environment.clock.now()) }
                if findingDirect { highlightMatch(room) }
                prepareConversation(room)
            }
        }
        table.didTrackClick = { [weak self] in
            guard let self else { return }
            hover.recompute(.move)
            updateRowCursor()
            requestFrame()
        }
        table.cancelDrag = { [weak self] in
            guard let self, dragSource != nil else { return false }
            finishDrag(cancelled: true)
            return true
        }
        table.localDrag = { [weak self] in self?.localDrag(phase: $0, row: $1) }
        scrollView.show(table, endInset: SidebarViewportLayout.endInset)
        scrollView.onWheel = { [weak self] in self?.personScrolled() }
        scrollView.verticalScrollElasticity = .none
        scrollView.contentView.postsBoundsChangedNotifications = true
        table.useConversationAppearance()
        table.dataSource = self
        table.delegate = self
        table.onRowSwipe = { [weak self] horizontal, phase, index in
            self?.trackSwipe(horizontal: horizontal, phase: phase, at: index) ?? false
        }
        table.onOrdinaryScroll = { [weak self] in self?.swipe.close("an ordinary scroll") }
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.setAccessibilityLabel(L10n.roomListLabel())
        table.onUpdateOrder = { [weak self] in
            self?.refreshOrder()
        }
        table.dialogFocus = { [weak self] in
            guard let self, rows.indices.contains(cursorIndex), case .room(let room, let section) = rows[cursorIndex] else { return nil }
            let original = room.id
            let index = cursorIndex
            return { [weak self] in
                guard let self, table.hasKeyboardFocus, !rows.contains(where: { $0.id == .room(original, section) }) else { return }
                let candidates = rows.indices.filter { index in
                    if case .room(_, let current) = rows[index] { return current == section }
                    return false
                }
                guard let nearest = candidates.min(by: { abs($0-index) < abs($1-index) }),
                      case .room(let room, _) = rows[nearest] else { return }
                focus(nil)
                cursorRoom = (room.id, section)
                restoreSelection()
                table.scrollRowToVisible(nearest)
            }
        }
        table.onKeyboardFocus = { [weak self] focus in
            self?.policy.keyboard = focus
            if focus == .unfocused, self?.cursorRoom != nil {
                // The keyboard left the list: the highlight goes back to the open conversation.
                self?.cursorRoom = nil
                self?.restoreSelection()
            }
            self?.focusChanged()
        }
        table.onDisclosureKey = { [weak self] disclosure in
            self?.disclose(disclosure) ?? false
        }
        table.onStepKey = { [weak self] step in
            self?.step(step) ?? false
        }
        table.onOpenKey = { [weak self] in
            self?.openUnderCursor() ?? false
        }
        table.rowMenu = { [weak self] index in
            guard let self, self.rows.indices.contains(index) else {
                return nil
            }
            return self.rowMenu(self.rows[index])
        }
        table.showRowMenu = { [weak self] index, point in
            guard let self, self.rows.indices.contains(index), case .room = self.rows[index] else {
                return false
            }
            return self.showRowCard(self.rows[index].id, from: self.table, placement: .at(point))
        }
        // Rows move between sections by a drag inside the list only (3.4.7); the table draws no drop look of its own.
        table.registerForDraggedTypes([SidebarDragType.row])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.setDraggingSourceOperationMask([], forLocal: false)
        table.draggingDestinationFeedbackStyle = .none
        table.onDragExit = { [weak self] in
            self?.dropFeedback.hide()
        }
        header.filter.target = self
        header.filter.action = #selector(showFilterMenu(_:))
        header.newMessage.target = self
        header.newMessage.action = #selector(newMessageClicked(_:))
        header.unreadSwitch.target = self
        header.unreadSwitch.action = #selector(toggleUnreadFilter(_:))
        header.show(headerContent)
        findField.palette = { [weak self] native in
            SidebarFindField.palette(self?.sidebarPalette ?? .workspace, in: native)
        }
        findField.changed = { [weak self] typed in self?.findChanged(typed) }
        findField.leaveDown = { [weak self] in self?.enterListFromFind() ?? false }
        findField.moveMatch = { [weak self] step in self?.moveDirectMatch(step) ?? false }
        findField.leftField = { [weak self] in
            self?.awaitingFindMatch = false
            if self?.findingDirect == true { self?.finishDirectFind() }
        }
        findField.openMatch = { [weak self] in self?.openFindMatch() ?? false }
        showFindScope()
        header.scopeButton.scopeMenu = { [weak self] in
            guard let self else {
                return nil
            }
            switch self.scope {
            case .space(let space, _, _): return self.spaceMenu(space)
            case .account: return self.accountMenu()
            case .directMessages: return nil
            }
        }
        let container = ListPaneView()
        container.onWindow = { [weak self] window in
            self?.observeKeyState(of: window)
        }
        container.addSubview(header)
        listViewport.clipsToBounds = true
        listViewport.setAccessibilityElement(false)
        listViewport.addSubview(scrollView)
        container.addSubview(listViewport)
        container.addSubview(footerEdge)
        container.addSubview(topEdge)
        container.addSubview(footEdge)
        container.addSubview(heldStrip)
        // Over the header's foot and the list's head, which its focus halo reaches past the box.
        container.addSubview(findField)
        mentionsCapsule.isHidden = true
        mentionsCapsuleHost.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        mentionsCapsuleHost.addSubview(mentionsCapsule)
        mentionsCapsule.button.target = self
        mentionsCapsule.button.action = #selector(scrollToUnreadMention(_:))
        view = container
        requestFrame()
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scrollView.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.scrolled()
        }
        table.postsFrameChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true
        frameObservations = [table, scrollView.contentView].map { observed in
            NotificationObservation(center: .default, names: [NSView.frameDidChangeNotification], object: observed, delivery: .duringPost) { [weak self] in
                self?.updateMentionsCapsule()
            }
        }
        frameObservations.append(NotificationObservation(
            center: .default, names: [NSScrollView.willStartLiveScrollNotification], object: scrollView, delivery: .duringPost
        ) { [weak self] in self?.personScrolled() })
    }

    /// A wheel, trackpad or scrollbar gesture takes precedence over a pending jump.
    private func personScrolled() {
        // Scrolling past a name should not replace its date or unread badge
        // with actions. A pointer move can target the new row immediately.
        if hover.current != nil { hover.pauseUntilPointerMoves() }
        followingUnreads = nil
        pendingJoinedReveal = nil
        revealedRow = nil
    }

    /// Frames the header and list down to the window's footer and tracks the pointer over the list.
    package override func viewDidLayout() {
        super.viewDidLayout()
        frameList()
        remeasurePreviews()
        if tracking == nil {
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect], owner: self)
            scrollView.addTrackingArea(area)
            tracking = area
            hover.install(on: scrollView)
        }
        hover.recompute()
        updateMentionsCapsule()
        revealJoinedRoomIfReady()
        loadMoreIfNeeded()
    }

    /// The band the find field takes under the header: Slack's 28 pt field and the 4 pt under it, and in Home and a space
    /// the 6 pt Slack's list keeps above its first row. Slack draws no rule under its header while the field shows.
    private var findBand: CGFloat {
        header.peeks ? 0 : SidebarFindFieldMetrics.band(findField.variant)
    }

    /// Draws the DMs peek card's rule along the header's foot, in the rows' separator colour.
    private func placePeekRule(under frame: CGRect) {
        guard header.peeks, let layer = view.layer else {
            peekRule.removeFromSuperlayer()
            return
        }
        if peekRule.superlayer !== layer { layer.addSublayer(peekRule) }
        let appearance = header.sidebarPalette.appearance(view.effectiveAppearance)
        let rule: ThemeColourRole = header.sidebarPalette == .workspace ? .listTile : .listRule
        peekRule.backgroundColor = header.sidebarPalette.color(rule, in: appearance).cgColor
        let y = view.isFlipped ? frame.maxY : frame.minY - 1
        peekRule.frame = CGRect(x: view.bounds.minX, y: y, width: view.bounds.width, height: 1)
    }

    /// The pane's bounds inside its rims (`listPaneRim`), where its header and rows lie: every inset of the pane counts
    /// from its inner edges, as Slack's sidebar lies inside its 1 px border by the rail and its 1 px separator before the
    /// conversation. The rims are alike, so the bounds are the same in a right-to-left language.
    static func innerBounds(of bounds: CGRect) -> CGRect {
        let rim = FabricMetric.listPaneRim
        return CGRect(x: bounds.minX + rim, y: bounds.minY, width: max(bounds.width - 2 * rim, 0), height: bounds.height)
    }

    /// Frames the list from the footer lines' top edge (`footerHeight`, the pane's foot while none show) up to the find
    /// field's band: the footer has no backdrop, so a list that ran on under it would draw its rows under the lines.
    private func frameList() {
        let clip = scrollView.contentView
        // A resize can put the clip at its end during a jump. Keep the
        // destination still when the account notices arrive underneath it.
        let wasAtEnd = listIsAtEnd
        let followEnd = revealedRow == nil && wasAtEnd
        let previous = listVisibleRect
        let inset = FabricMetric.listRowInset
        let content = Self.innerBounds(of: view.bounds)
        let width = max(content.width - inset * 2, 0)
        let noticeHeight = failedScope?.notice.height(forWidth: width) ?? 0
        let layout = SidebarViewportLayout(
            in: content, headerHeight: header.height, findHeight: findBand, heldHeight: heldStrip.height,
            footerHeight: footerHeight, liveListHeight: 2 * rowDensity.rowHeight(environment.listSize),
            noticeHeight: noticeHeight > 0 ? noticeHeight + 4 : 0, footerShown: followsFooter)
        failedScope?.notice.frame = CGRect(x: content.minX + inset, y: layout.notice.maxY - noticeHeight, width: width, height: noticeHeight)
        header.frame = layout.header
        findField.isHidden = header.peeks
        placePeekRule(under: layout.header)
        findField.frame = SidebarFindFieldMetrics.frame(top: layout.find.maxY - SidebarFindFieldMetrics.above(findField.variant), minX: content.minX, maxX: content.maxX)
        heldStrip.frame = layout.held
        var scrollFrame = layout.listFrame
        listFoot = scrollFrame.minY
        listHead = scrollFrame.maxY
        let reserved = min(capsuleBand, scrollFrame.height)
        if capsuleEdge == .below {
            scrollFrame.origin.y += reserved
            scrollFrame.size.height -= reserved
        }
        let top = capsuleEdge == .above ? reserved : 0
        var viewport = scrollFrame
        viewport.size.height -= top
        if listViewport.frame != viewport {
            listViewport.frame = viewport
            // Keep the scroll view in the pane's coordinate system while its visible top moves.
            listViewport.bounds = viewport
        }
        table.topScrollClearance = top
        if scrollView.scrollerInsets.top != top { scrollView.scrollerInsets.top = top }
        if scrollView.frame != scrollFrame {
            scrollView.frame = scrollFrame
            if followEnd {
                clip.scroll(to: listEnd)
                scrollView.reflectScrolledClipView(clip)
            }
        }
        // An unread can switch edges without changing the viewport height.
        // Only protect a jump here. A scroll clears revealedRow and must win.
        let landing = updatingCapsule && rows.indices.contains(table.selectedRow)
            && rows[table.selectedRow].id == revealedRow && hover.current == nil
        if !followEnd, table.selectedRow >= 0, landing || (!updatingCapsule && viewport.height < previous.height) {
            let row = table.rect(ofRow: table.selectedRow)
            if row.minY >= previous.minY, row.maxY <= previous.maxY, !landing || !listVisibleRect.contains(row) {
                revealSelectedRow(alignAfterClamp: wasAtEnd)
            }
        }
        footerEdge.frame = layout.footerRule
        footerEdge.isHidden = !layout.showsFooterRule
        emptyView?.frame = emptyListFrame
        placeLoadingRows()
    }

    /// Keep the end of a scrolled list visible if a footer, banner or unread capsule changes its viewport.
    private var listIsAtEnd: Bool {
        let clip = scrollView.contentView
        return clip.bounds.minY > 0 && clip.bounds.minY >= listEnd.y - 0.5
    }

    private var listEnd: CGPoint {
        let clip = scrollView.contentView
        var proposed = clip.bounds
        proposed.origin.y = clip.documentRect.maxY + scrollView.contentInsets.bottom
        return clip.constrainBoundsRect(proposed).origin
    }

    /// The visible rows exclude the top capsule's band, which lies inside the native scroll range.
    private var listVisibleRect: CGRect {
        var visible = scrollView.contentView.documentVisibleRect
        let covered = min(visible.height, topCapsuleBand)
        visible.origin.y += covered
        visible.size.height -= covered
        return visible
    }

    private var topCapsuleBand: CGFloat {
        max(0, scrollView.frame.height - listFrame.height)
    }

    /// Gives the visible part of the first-sync placeholder the space beyond the last committed row.
    private func placeLoadingRows() {
        guard let loadingRows else { return }
        let bottom = rows.isEmpty ? 0 : table.rect(ofRow: rows.count - 1).maxY
        let visible = listVisibleRect
        let occupied = max(bottom - visible.minY, 0)
        let frame = listFrame
        loadingRows.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(frame.height - occupied, 0))
    }

    /// Shows a row at the list's top for each held new conversation or room, and lays the list out under them.
    package func showHeld(_ rows: [HeldListRow]) {
        heldStrip.show(rows)
        frameList()
    }

    /// Shows `model`'s list.
    package func show(_ model: RoomListModel) {
        guard self.model !== model else {
            return
        }
        self.model = model
        positions.removeAll()
        returningSelection = nil
        stopLoadingRows()
        updateScopedRetry(nil)
        showEmptyView(nil, as: nil)
        model.setUnreadRows(needsUnreadRows)
        displayed = []
        rows = []
        pending = .none
        table.reloadData()
        rowsMovedUnderThePointer()
        requestFrame()
    }

    /// One frame: re-reads the model and applies its rows, holding or freezing moves as the policy says.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        draw()
    }

    /// Applies a prepared sidebar page in the turn of the rail click.
    package func drawPreparedScope() -> Bool {
        guard let model, case .loaded(let page) = model.content, !Self.sameView(page.value.scope, scope),
              !table.isTrackingPress, dragSource == nil else { return false }
        draw()
        return Self.sameView(page.value.scope, scope)
    }

    private func draw() {
        guard !table.isTrackingPress, dragSource == nil, let model else {
            return
        }
        defer {
            updateEmptyList()
            updateLoadingRows(model)
            updateScopedRetry(model.failedSpace)
            if awaitingFindMatch {
                awaitingFindMatch = false
                if findField.currentEditor() != nil, !findField.isHiddenOrHasHiddenAncestor, scope.matches(model.filter) {
                    _ = openFindMatch()
                }
            }
        }
        let (target, scope, sections) = observedItems(of: model)
        // A cached page for a scope the user already left can still be in the model until the next read lands.
        guard scope.matches(model.filter) || Self.sameView(scope, self.scope) else { return }
        let nextSpace = SidebarSpace(sections, locale: environment.locale)
        if !Self.sameView(scope, self.scope) {
            if self.scope == .directMessages, scope == .account, waitForHome(target) { return }
            rememberSidebarPosition()
            revealedRow = nil
            if (self.scope == .directMessages) != (scope == .directMessages), !rows.isEmpty {
                // Moving the divider makes AppKit lay out the whole window synchronously. Retire the
                // outgoing rows before that happens. The replacement still arrives in this same turn.
                let old = IndexSet(integersIn: rows.indices)
                restoringSelection = .restoring
                rows = []
                RowHeightChange.commit {
                    table.removeRows(at: old, withAnimation: [])
                }
            }
            presentScope(scope) {
                self.clearFind()
                self.takeScope(scope, of: model)
                self.space = nextSpace
                self.apply(target, replacingScope: true)
                self.pending = .none
            }
            return
        }
        if scope != self.scope {
            takeScope(scope, of: model)
        }
        if nextSpace != space {
            space = nextSpace
            if target == displayed {
                reloadRows()
            }
        }
        guard target != displayed else {
            pending = .none
            revealJoinedRoomIfReady()
            loadMoreIfNeeded()
            return
        }
        let frozen = RoomListReorderPolicy.frozenOrder(shown: displayed, target: target)
        guard !displayed.isEmpty, frozen.map(\.id) != target.map(\.id) else {
            apply(target)
            pending = .none
            return
        }
        let now = environment.clock.now()
        let since = pending.since ?? now
        // A row can be under the pointer before AppKit delivers mouseEntered, for example when
        // switching panes. Give its visible actions the same two-second hold as a tracked entry.
        var currentPolicy = policy
        if hover.current != nil { currentPolicy.pointer = .inside }
        let decision: ReorderDecision =
            switch refresh {
            case .requested: .apply
            case .none: currentPolicy.decision(pendingSince: since, at: now)
            }
        refresh = .none
        switch decision {
        case .apply:
            apply(target)
            if case .frozen = pending {
                environment.poster.announce(L10n.roomListUpdated(), priority: .medium, from: table)
                statistics.updateAnnouncements += 1
            }
            statistics.reorders += 1
            pending = .none
        case .hold(let until):
            pending = .held(since: since)
            apply(frozen)
            scheduleHold(until: until)
        case .freeze:
            pending = .frozen(since: since)
            apply(frozen)
        }
    }

    /// Whether `one` and `other` are the same view's rows: the whole account, the DMs, or the same space (whatever its
    /// name or topic read now). A page of another view is shown through `presentScope`, with the window's other parts.
    package static func sameView(_ one: ListScopeTitle, _ other: ListScopeTitle) -> Bool {
        switch (one, other) {
        case (.account, .account), (.directMessages, .directMessages): true
        case (.space(let a, _, _), .space(let b, _, _)): a == b
        default: false
        }
    }

    /// Presents the title and row configuration for the scope that delivered this page.
    private func takeScope(_ scope: ListScopeTitle, of model: RoomListModel) {
        self.scope = scope
        restoreDisclosure()
        model.setUnreadRows(needsUnreadRows)
        header.show(headerContent)
        showFindScope()
        view.needsLayout = true
    }

    /// The find field as the scope lays it out: Slack's "Find a DM…" in the DMs view, "Find a conversation…" elsewhere,
    /// which VoiceOver reads as the field's name.
    private func showFindScope() {
        let direct = scope == .directMessages
        let words = direct ? L10n.listFindDirectMessage() : L10n.listFindConversation()
        findField.variant = direct ? .directMessages : .conversations
        findField.compactPlaceholder = direct ? nil : L10n.listFindByName()
        findField.placeholderString = words
        findField.setVoiceOverLabel(words)
    }

    /// The field's text changed: the list shows the conversations whose names match, from its top.
    private func findChanged(_ typed: String) {
        let query = SidebarFind.query(typed)
        // AppKit can send the same field action again on Return.
        guard query != findText else { return }
        awaitingFindMatch = false
        if scope == .directMessages {
            if findText.isEmpty { rememberSidebarPosition() }
            // The person under the pointer can change when a query ends.
            if query.isEmpty { hover.pauseUntilPointerMoves() }
        }
        findText = query
        directMatch = nil
        // Find replaces the result set and starts at its top. An AppKit batch update of
        // hundreds of rows can take a frame or more before the typed character appears.
        reloadRows(rebuildTable: true)
        if scope == .directMessages, query.isEmpty {
            restoreSidebarPosition()
            returningSelection = nil
        } else {
            scrollList(to: 0)
            if query.isEmpty { revealSelectedRow() }
            else if let first = rows.lazy.compactMap(\.item).first { prepareConversation(first.id) }
        }
        updateEmptyList()
    }

    /// Another view's rows are coming: the field and the list forget the words typed for this one.
    private func clearFind() {
        awaitingFindMatch = false
        directMatch = nil
        findField.stringValue = ""
        findText = ""
    }

    /// Search messages only after a complete read actually found no conversations.
    private func openFindMatch() -> Bool {
        guard !findText.isEmpty else { return false }
        if let directMatch {
            chooseDirectMatch(directMatch)
        } else if let first = rows.lazy.compactMap(\.item).first {
            openConversation(first.id, .keyboard)
        } else if let model {
            switch model.content {
            case .loading:
                awaitingFindMatch = true
            case .loaded(let page) where page.value.more == .available:
                awaitingFindMatch = true
                loadMoreIfNeeded()
            case .loaded:
                guard searchAccount != nil else { return findingDirect }
                searchForFind(nil)
            case .failed, .failedKeeping: break
            }
        } else if searchAccount != nil {
            searchForFind(nil)
        } else {
            return findingDirect
        }
        return true
    }

    private func moveDirectMatch(_ step: Int) -> Bool {
        guard findingDirect else { return false }
        guard let directMatch, let index = row(of: directMatch) else { return true }
        let target = (index + step + rows.count) % rows.count
        guard let room = rows[target].item?.id else { return true }
        highlightMatch(room)
        prepareConversation(room)
        table.scrollRowToVisible(target)
        if let view = table.rowView(atRow: target, makeIfNecessary: true) as? RoomListRowView {
            environment.poster.post(.focusedUIElementChanged, for: view.pressTarget)
        }
        return true
    }

    private func highlightMatch(_ room: RoomId) {
        guard directMatch != room else { return }
        directMatch = room
        applyHeldSelectionLook()
    }

    private func finishDirectFind() {
        findField.stringValue = ""
        findChanged("")
    }

    private func chooseDirectMatch(_ room: RoomId) {
        guard findingDirect, row(of: room) != nil else { return }
        finishDirectFind()
        openConversation(room, .keyboard)
    }

    /// Down enters the results on the first match. Keep an unfiltered list's usual
    /// entry point, the first link or header in Home and the current DM in DMs.
    private func enterListFromFind() -> Bool {
        guard !rows.isEmpty, let window = FormKit.window(of: table), table.takeKeyboardFocus(in: window) else {
            return false
        }
        if !findText.isEmpty, let match = rows.firstIndex(where: { $0.item != nil }) {
            table.movingKeyboardCursor { moveCursor(to: match) }
            return true
        }
        switch rows[0] {
        case .header, .link:
            moveCursor(to: 0)
        case .room:
            if table.selectedRow < 0 { table.movingKeyboardCursor { moveCursor(to: 0) } }
        case .add, .divider:
            break
        }
        return true
    }

    /// AppKit can restore its arrow during selection while the same room is still hovered.
    package override func cursorUpdate(with event: NSEvent) {
        if hoverRow(at: event.locationInWindow) != nil {
            pointerCursor.apply(.pointingHand)
        } else {
            pointerCursor.leave()
        }
    }

    /// The pointer entered the list.
    package override func mouseEntered(with event: NSEvent) {
        pointerMoved(.inside)
    }

    /// The pointer left the list.
    package override func mouseExited(with event: NSEvent) {
        pointerMoved(.outside)
    }

    /// The pointer entered or left the list; leaving lets held moves apply at the next frame.
    package func pointerMoved(_ presence: PointerPresence) {
        policy.pointer = presence
        if case .outside = presence {
            requestFrame()
        }
    }

    /// The user asked for the list's current order (VoiceOver action "Update list").
    package func refreshOrder() {
        refresh = .requested
        requestFrame()
    }

    /// The table row of `room`, if the list shows it: the selected copy when `room` is selected, otherwise its first
    /// (a room in two sections is two rows).
    package func row(of room: RoomId) -> Int? {
        if room == selectedRoom, let section = selectedSection, let index = rows.firstIndex(where: { $0.id == .room(room, section) }) {
            return index
        }
        return rows.firstIndex { $0.item?.id == room }
    }

    /// The identity of `room`'s row as `row(of:)` finds it: the selected copy when `room` is selected (where Go ›
    /// Previous and Next Room step from, ES 1.8.8), otherwise its first.
    package func rowID(of room: RoomId) -> SidebarRowID? {
        row(of: room).map { rows[$0].id }
    }

    /// The room at table row `row`, if that row is a conversation.
    package func room(atRow row: Int) -> RoomId? {
        rows.indices.contains(row) ? rows[row].item?.id : nil
    }

    /// The rooms the table shows, top to bottom (a room in two tag sections is listed twice).
    package var shownRooms: [RoomId] {
        rows.compactMap { $0.item?.id }
    }

    /// The particular copy to keep lit (a room can appear under Starred and a custom section),
    /// `.some(nil)` for none, nil while the rows follow the table's selection.
    private var heldSelectionLook: SidebarRowID??
    /// A draft covers the conversation without changing the room the list returns to.
    package var selectionCovered = false {
        didSet { if selectionCovered != oldValue, isViewLoaded { applyHeldSelectionLook() } }
    }

    /// Keeps the rows drawing `room` as the selected conversation, whatever the table selects, until
    /// `releaseSelectionLook()`: a switch's pressed row takes its selected look in the turn the conversation pane shows
    /// the new conversation, not before (DECISIONS "Motion" rule 4: what is selected and what is shown change together).
    package func holdSelectionLook(on room: RoomId?) {
        heldSelectionLook = .some(room.flatMap { rowID(of: $0) })
        applyHeldSelectionLook()
    }

    /// The rows follow the table's selection again, in this turn.
    package func releaseSelectionLook() {
        guard heldSelectionLook != nil else {
            return
        }
        heldSelectionLook = nil
        applyHeldSelectionLook()
    }

    /// Gives every loaded conversation row the held look, or none.
    private func applyHeldSelectionLook() {
        let rows = self.rows
        table.enumerateAvailableRowViews { view, index in
            guard let view = view as? RoomListRowView, rows.indices.contains(index), case .room = rows[index] else {
                return
            }
            view.heldSelected = heldSelection(for: rows[index].id)
        }
    }

    /// Arrow keys move the ring. The filled row belongs to the open conversation
    /// until Return commits a new one, including across a delayed opening.
    private func heldSelection(for row: SidebarRowID) -> Bool? {
        if findingDirect, case .room(let room, _) = row { return room == directMatch }
        if selectionCovered { return false }
        if let heldSelectionLook { return heldSelectionLook == row }
        if cursorRoom != nil, case .room(let room, let section) = row {
            return selectedRoom == room && selectedSection == section
        }
        return nil
    }

    /// Selects `room`'s row without opening it (the window opened it); a room the list does not show leaves no row
    /// selected, and stays the selection when it appears. A room listed in two sections takes the copy in `section`
    /// when one is named (the row a step of Go › Next Room reached); otherwise it keeps the copy the user chose, and
    /// chosen from outside the list it takes its first. The rows are laid out again, so a collapsed section or a filter
    /// lists the new selection and lets the old one go. A new selection takes the keyboard cursor off a section header,
    /// so Up, Down, Left and Right go on from the selected row, not from a header the cursor was left on.
    package func select(_ room: RoomId?, in section: SidebarSectionID? = nil) {
        if selectedRoom != room { followingUnreads = nil }
        let resuming = returningSelection != nil && room == returningSelection && section == nil
        returningSelection = nil
        let moved = room != selectedRoom || (room != nil && section != nil && section != selectedSection)
        let jumpOffset = moved && !resuming && section == nil ? matchingOffset(for: room) : nil
        let previousSection = selectedSection
        let clearsCursor = cursorRoom != nil
        cursorRoom = nil
        if room != nil, let section {
            selectedSection = section
        } else if room != selectedRoom {
            selectedSection = nil
        }
        selectedRoom = room
        if room != pendingJoinedReveal?.room { pendingJoinedReveal = nil }
        if moved {
            revealedRow = nil
            focus(nil)
            finishSelection(from: previousSection, reveal: !resuming && jumpOffset == nil)
            if let room, let jumpOffset {
                if selectedSection == .directMessages, model?.extendingPage == true {
                    pendingJoinedReveal = (room, jumpOffset)
                } else {
                    restoreReadingOffset(jumpOffset, of: room)
                }
            }
        } else if clearsCursor {
            restoreSelection()
            showKeyboardFocus()
        }
    }

    /// Reveals the selected room's row as soon as it appears in the sidebar.
    package func revealJoinedRoom(_ room: RoomId, clearingSearchAndTag: Bool = false) {
        guard room == selectedRoom else { return }
        pendingJoinedReveal = (room, nil)
        if clearingSearchAndTag {
            let searching = !findText.isEmpty
            clearFind()
            if filter.tag != nil {
                setFilter(SidebarFilter(unread: filter.unread))
            } else if searching {
                reloadRows()
                updateEmptyList()
            }
        }
        revealJoinedRoomIfReady()
    }

    /// Read a missing destination alongside the conversation. A DM already on
    /// the first page can also move a long way when earlier rooms arrive.
    package func prepareJump(to room: RoomId) {
        guard let model, case .loaded(let page) = model.content, page.value.more == .available else { return }
        if let row = rowID(of: room) {
            if row == .room(room, .directMessages), matchingOffset(for: room) != nil {
                model.loadMore(fullPage: true)
            }
        } else if model.filter == .all || space.contains(room) {
            model.revealRoom(room, includingNeighbours: true)
        }
    }

    /// The selected room waiting for its neighbours, with a reading offset for a distant jump.
    private var pendingJoinedReveal: (room: RoomId, offset: CGFloat?)?
    private var joinedRevealScheduled = false
    /// Loading more rooms can insert rows between the top of the viewport and a jump target.
    private var revealedRow: SidebarRowID?

    /// Scrolls after the joined rows, their viewport, and the unread capsule have been laid out.
    private func revealJoinedRoomIfReady() {
        guard pendingJoinedReveal != nil, !joinedRevealScheduled else { return }
        joinedRevealScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.joinedRevealScheduled = false
            guard self.isViewLoaded, FormKit.window(of: self.view) != nil, !self.view.isHiddenOrHasHiddenAncestor,
                  let (room, offset) = self.pendingJoinedReveal, self.model?.extendingPage != true, let index = self.row(of: room),
                  case .room(let item, let section) = self.rows[index], item.section != .invites, item.standing == .member else { return }
            // A room fetched separately can be the temporary last row of the
            // first page. Place it with its neighbours when the page arrives.
            if item.unreadBeyondPage, let model = self.model, case .loaded(let page) = model.content, page.value.more == .available {
                model.loadMore(fullPage: true)
                return
            }
            self.pendingJoinedReveal = nil
            self.view.layoutSubtreeIfNeeded()
            if let offset {
                self.restoreReadingOffset(offset, of: room)
                if self.readingOffset(of: room) != nil { return }
            }
            self.revealedRow = self.rows[index].id
            self.revealSelectedRow(in: section, keepingContext: true)
        }
    }

    /// A selection changes the row set only when a collapsed section or the unread filter keeps a selected row.
    private func finishSelection(from previousSection: SidebarSectionID?, reveal: Bool = true) {
        let folded = collapsed
        if filter.unread || [previousSection, selectedSection].compactMap({ $0 }).contains(where: folded.contains)
            || (selectedRoom != nil && selectedSection == nil) {
            reloadRows()
        } else {
            restoreSelection()
            showKeyboardFocus()
        }
        if reveal { revealSelectedRow() }
    }

    /// Left or Right in the list: collapses or expands the focused section, which is the focused header's or else the
    /// selected row's, keeping that row selected (a collapsed section still lists it); false when neither a header nor
    /// a row has the cursor or the section already is that way.
    package func disclose(_ disclosure: SectionDisclosure) -> Bool {
        guard canDisclose(disclosure), let section = sectionUnderCursor else { return false }
        // The Add row folds away with its section's rooms: the cursor goes up to the section's header.
        if case .add? = focusedMark {
            focus(.header(section))
        }
        toggle(section)
        return true
    }

    /// Whether the current section can change to this disclosure state.
    package func canDisclose(_ disclosure: SectionDisclosure) -> Bool {
        guard let section = sectionUnderCursor else { return false }
        return collapsed.contains(section) == (disclosure == .expand)
    }

    /// The current section follows the header or Add row under the cursor, or else the selected conversation.
    private var sectionUnderCursor: SidebarSectionID? {
        let index = cursorIndex
        guard scope != .directMessages, rows.indices.contains(index) else { return nil }
        return rows[index].section
    }

    /// Up or Down in the list: moves the keyboard cursor to the row, section header, Add row or link above or below it
    /// (C33), so a collapsed section's header stays reachable whatever rows it lists; the rule under the links is passed
    /// over. A header, the Add row or a link takes the cursor and leaves the selection;
    /// a room gets the keyboard highlight until Return opens it. With no cursor, Down starts at the top and Up at
    /// the bottom, including in the headerless DMs view.
    package func step(_ step: RowStep) -> Bool {
        guard !rows.isEmpty else { return false }
        let index = cursorIndex
        var target: Int =
            switch (rows.indices.contains(index), step) {
            case (true, .up): index - 1
            case (true, .down): index + 1
            case (false, .up): rows.count - 1
            case (false, .down): 0
            }
        while rows.indices.contains(target), !Self.takesCursor(rows[target]) {
            target += step == .up ? -1 : 1
        }
        guard rows.indices.contains(target) else {
            return true
        }
        moveCursor(to: target)
        return true
    }

    /// Closing a DM leaves the keyboard at that person without reopening the conversation.
    package func placeCursor(on room: RoomId) {
        guard let index = row(of: room) else { return }
        table.movingKeyboardCursor { moveCursor(to: index) }
    }

    private func moveCursor(to target: Int) {
        switch rows[target] {
        case .header, .add, .link:
            focus(rows[target].id)
            table.scrollRowToVisible(target)
            announceFocus(at: target)
        case .divider:
            break
        case .room:
            focus(nil)
            let reached = rows[target].id
            if table.selectedRow != target {
                table.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
            }
            // Selecting lays the rows out again, which may drop rows above the one reached (the row selected before,
            // listed only while selected): scroll to where the reached row is now.
            table.scrollRowToVisible(rows.firstIndex { $0.id == reached } ?? target)
        }
    }

    /// Whether the keyboard cursor stops on `row`: every row but the rule under the links.
    private static func takesCursor(_ row: SidebarRow) -> Bool {
        switch row {
        case .header, .room, .add, .link: true
        case .divider: false
        }
    }

    /// Return in the list (3.4.10, ES 1.8.7): opens the conversation under the keyboard cursor, collapses or expands the
    /// section whose header has the cursor, opens the Add row's menu, or opens a link's page; false with no cursor.
    package func openUnderCursor() -> Bool {
        let index = cursorIndex
        guard rows.indices.contains(index) else {
            return false
        }
        switch rows[index] {
        case .header(let header):
            toggle(header.section)
        case .room(let item, _):
            openConversation(item.id, .keyboard)
        case .add(let section):
            openAddMenu(section)
        case .link(let link):
            openLink(link)
        case .divider:
            return false
        }
        return true
    }

    /// Tells VoiceOver the keyboard cursor reached the section header or Add row at table row `index`, so it reads the
    /// header's name and state before Left or Right collapse or expand that section, or the Add row's name.
    private func announceFocus(at index: Int) {
        let target: NSView? =
            switch table.rowView(atRow: index, makeIfNecessary: true) {
            case let view as SidebarSectionHeaderView: view.pressTarget
            case let view as SidebarAddRowView: view.pressTarget
            case let view as SidebarLinkRowView: view.pressTarget
            default: nil
            }
        guard let target else {
            return
        }
        environment.poster.post(.focusedUIElementChanged, for: target)
    }

    /// The row the keyboard cursor is on: the focused header or Add row, otherwise the selected row (-1 for none).
    private var cursorIndex: Int {
        if let focusedMark, let index = rows.firstIndex(where: { $0.id == focusedMark }) {
            return index
        }
        return table.selectedRow
    }

    /// Moves the keyboard cursor onto a section's header or Add row (`mark`), or off every one, and redraws the rows it
    /// left and reached.
    private func focus(_ mark: SidebarRowID?) {
        guard focusedMark != mark else {
            return
        }
        focusedMark = mark
        showKeyboardFocus()
    }

    /// Tells each loaded header, Add row and room row whether it holds the keyboard cursor (only while the table has
    /// keyboard focus), which draws its focus ring.
    private func showKeyboardFocus() {
        let shown = table.showsKeyboardRing ? focusedMark : nil
        table.enumerateAvailableRowViews { view, index in
            if let view = view as? SidebarSectionHeaderView {
                view.keyboardFocused = view.header.map { .header($0.section) == shown } ?? false
            } else if let view = view as? SidebarAddRowView {
                view.keyboardFocused = view.section.map { .add($0) == shown } ?? false
            } else if let view = view as? SidebarLinkRowView {
                view.keyboardFocused = view.link.map { .link($0) == shown } ?? false
            } else if let view = view as? RoomListRowView {
                view.keyboardFocused = holdsKeyboardCursor(index)
                if rows.indices.contains(index) { view.heldSelected = heldSelection(for: rows[index].id) }
            }
        }
    }

    /// Whether the room row at `index` holds the list's keyboard cursor: the list has keyboard focus, no header or Add
    /// row has the cursor, and the row is the selected one (C33, C34).
    private func holdsKeyboardCursor(_ index: Int) -> Bool {
        table.showsKeyboardRing && focusedMark == nil && index == table.selectedRow
    }

    /// Restores and retains disclosure choices for the account owned by this sidebar.
    package func rememberDisclosure(_ memory: SidebarDisclosureMemory) {
        disclosureMemory = memory
        rememberedDisclosures = [:]
        restoreDisclosure()
        model?.setUnreadRows(needsUnreadRows)
        if isViewLoaded { reloadRows() }
    }

    /// A scope key separate from the display name and from any user tag.
    private var disclosureScope: String {
        switch scope {
        case .account: "home"
        case .directMessages: "direct"
        case .space(let room, _, _): room.rawValue
        }
    }

    /// Loads a scope's choices without disturbing which rows are selected and unread.
    private func restoreDisclosure() {
        let key = disclosureScope
        if let stored = disclosureMemory?.load(key) {
            collapsedKeys = Set(stored)
        } else {
            collapsedKeys = rememberedDisclosures[key] ?? [SidebarSectionID.lowPriority.disclosureKey]
        }
    }

    /// Collapses or expands `section`.
    package func toggle(_ section: SidebarSectionID) {
        let key = section.disclosureKey
        if !collapsedKeys.insert(key).inserted { collapsedKeys.remove(key) }
        saveDisclosure()
        foldingSection = DisplayOptions.reading(.shared).motion == .reduced ? nil : section
        reloadRows()
        foldingSection = nil
    }

    /// Saves changed disclosure keys and updates the room pages needed to draw them.
    private func saveDisclosure() {
        rememberedDisclosures[disclosureScope] = collapsedKeys
        disclosureMemory?.save(disclosureScope, collapsedKeys.sorted())
        model?.setUnreadRows(needsUnreadRows)
    }

    /// The section a person is folding or unfolding during this update, whose caret turns as Slack's does while its rows
    /// change at once; nil for every other update and under Reduce Motion, which turns nothing.
    private var foldingSection: SidebarSectionID?

    /// Shows the compact placeholder during first sync, as outstanding rows commit into its slots, in every scope; and
    /// while the account's list is empty but the account is not live yet, since its conversations may still arrive.
    private func updateLoadingRows(_ model: RoomListModel) {
        let loading: Bool = switch model.content {
        case .loading: rows.isEmpty || model.freshness == .neverLoaded
        case .loaded(let loaded):
            model.freshness == .neverLoaded
                || (rows.isEmpty && model.freshness != .live && loaded.value.more == .complete && scope == .account && !filter.isOn
                    && findText.isEmpty && model.filter == .all)
        case .failedKeeping, .failed: false
        }
        guard isViewLoaded, loading else {
            stopLoadingRows()
            return
        }
        placeLoadingRows()
        guard !awaitsFirstSync else { return }
        awaitsFirstSync = true
        let clock = environment.clock
        let deadline = clock.now().advanced(by: MotionToken.loadingDelay.duration)
        loadingDelay.spawn { [weak self] in
            guard (try? await clock.sleep(until: deadline)) != nil, let self, awaitsFirstSync else { return }
            let loading = SidebarLoadingRows(listSize: environment.listSize, label: L10n.roomListLoading())
            loadingRows = loading
            loading.showsRows = true
            view.addSubview(loading, positioned: .below, relativeTo: scrollView)
            placeLoadingRows()
            // The next frame draws them, and a test waits on it rather than on the task.
            requestFrame()
        }
    }

    /// Removes the decoration when the first load finishes or another scope takes its place.
    private func stopLoadingRows() {
        guard awaitsFirstSync else { return }
        awaitsFirstSync = false
        loadingDelay.cancelAll()
        loadingRows?.removeFromSuperview()
        loadingRows = nil
    }

    /// The notice's sentence when `space`'s conversations could not be read: the space by the name the rail gives it, or
    /// "This space" before it has one (N28M-18: under a header naming the server, "this space" read as Home failing).
    package func failedSpaceSentence(for space: RoomId) -> String {
        spaceName(space).map { L10n.roomListSpaceNotLoaded(space: UserText($0)) } ?? L10n.roomListThisSpaceNotLoaded()
    }

    /// Keeps the previous results usable and puts the retry above them when the requested space fails.
    private func updateScopedRetry(_ space: RoomId?) {
        guard isViewLoaded, failedScope?.space != space else { return }
        failedScope?.notice.removeFromSuperview()
        failedScope = nil
        if let space {
            let retry = StateAction.tryAgain { [weak self] in
                guard let self, model?.failedSpace == space else { return }
                model?.refresh()
            }
            // On the sidebar in the list's own ink (N28M-11: the card's grey was barely readable on the purple pane); the
            // list keeps what was open, and the sentence says so, since the rail stays on it too. The sentence names the
            // space, as the header above names what is shown instead (N28M-18).
            let notice = makeInlineRetryNotice(
                sentence: failedSpaceSentence(for: space), retry: retry,
                appearance: DesignAppearance(view.effectiveAppearance), ink: .theme(.listText))
            failedScope = (space, notice)
            view.addSubview(notice)
        }
        frameList()
    }

    /// The inputs retained while the empty view remains the same.
    private enum EmptyListState: Equatable {
        /// A new account's Home, with the available action titles.
        case account([String])
        /// An empty DMs list with no filter on, with the available action titles.
        case directMessages([String])
        /// An empty scope or filter with its own message and optional action.
        case filtered(ListScopeTitle, line: String, actionTitle: String?)
        /// The first read of the list failed; Try Again reads it again.
        case failed
        /// No conversation's name matched the find field's words, with the search button's title.
        case find(actionTitle: String?)
    }

    /// Follows an exhausted read of the actual scope, after table filtering has applied, and a failed first read.
    private func updateEmptyList() {
        if isViewLoaded, rows.isEmpty, let model, case .failed = model.content {
            guard emptyState != .failed else { return }
            let appearance = sidebarPalette.appearance(view.effectiveAppearance)
            let text = stateText(L10n.roomListReadFailed(), role: .listEmptyLine, colour: .theme(.listMeta), appearance: appearance, alignment: .center)
            let heading = NSMutableAttributedString(attributedString: text)
            heading.addAttribute(.foregroundColor, value: sidebarPalette.color(.listMeta, in: appearance), range: NSRange(location: 0, length: heading.length))
            let retry = SidebarEmptyFilterView.Command(pushTitle: L10n.designTryAgain(), font: ContentButtonStyle.smallOutlined.font) {
                [weak self] in self?.model?.refresh()
            }
            let tone = sidebarPalette.paneTone(in: appearance)
            let status = SidebarEmptyFilterView(
                heading: heading, command: retry, buttonAppearance: tone.controlAppearance(contrast: appearance), wrapsHeading: true)
            showEmptyView(status, as: .failed)
            return
        }
        guard isViewLoaded, rows.isEmpty || rows.last == .divider, let model, case .loaded(let loaded) = model.content, loaded.value.more == .complete else {
            showEmptyView(nil, as: nil)
            return
        }
        let appearance = sidebarPalette.appearance(view.effectiveAppearance)
        if !findText.isEmpty {
            showFindNothing(appearance: appearance)
            return
        }
        if scope == .account, !filter.isOn, model.filter == .all {
            guard model.freshness == .live else {
                showEmptyView(nil, as: nil)
                return
            }
            let actions = emptyAccountActions()
            let kind = EmptyListState.account(actions.map(\.title))
            guard emptyState != kind else { return }
            showEmptyView(SidebarNewAccountState.list(actions: actions, appearance: appearance), as: kind)
            return
        }
        if scope == .directMessages, !filter.isOn {
            // The DMs' empty list is drawn as Home's (V2N-2): the glyph, the title, the sentence and New Message, in the
            // DMs' own palette.
            let actions = emptyAccountActions().filter { $0.title == L10n.menuNewMessage() }
            let kind = EmptyListState.directMessages(actions.map(\.title))
            guard emptyState != kind else { return }
            let state = ListStateView(
                symbol: .bubbleLeft, title: "No Direct Messages", body: "Conversations with one person or a small group appear here.",
                actions: actions, appearance: appearance, palette: sidebarPalette)
            showEmptyView(state, as: kind)
            return
        }
        let command = emptyFilterCommand(unjoined: loaded.value.sections.unjoined, appearance: appearance)
        let line = emptyFilterLine
        let kind = EmptyListState.filtered(scope, line: line, actionTitle: command?.title.string)
        guard emptyState != kind else { return }
        let text = stateText(line, role: .listEmptyLine, colour: .theme(.listMeta), appearance: appearance, alignment: .center)
        let heading = NSMutableAttributedString(attributedString: text)
        heading.addAttribute(.foregroundColor, value: sidebarPalette.color(.listMeta, in: appearance), range: NSRange(location: 0, length: heading.length))
        let tone = sidebarPalette.paneTone(in: appearance)
        let status = SidebarEmptyFilterView(
            heading: heading, command: command, buttonAppearance: tone.controlAppearance(contrast: appearance), wrapsHeading: filter.tag != nil)
        showEmptyView(status, as: kind)
    }

    /// A name search with no matches can continue in the account's messages.
    private func showFindNothing(appearance: DesignAppearance) {
        let title = searchAccount == nil ? nil : L10n.listFindSearch(scope: workspaceName ?? L10n.railHome())
        let kind = EmptyListState.find(actionTitle: title)
        guard emptyState != kind else { return }
        let words = L10n.listFindNothing()
        let text = stateText(words, role: .listFindNothing, colour: .theme(.listText), appearance: appearance, alignment: .center)
        let heading = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: heading.length)
        heading.addAttribute(.foregroundColor, value: sidebarPalette.color(.listText, in: appearance), range: whole)
        let label = ContentStateView.makeLabel(heading)
        let search = title.map { title in
            let button = SidebarOutlinedButton(title: title)
            button.target = self
            button.action = #selector(searchForFind(_:))
            button.appearance = sidebarPalette.paneTone(in: appearance).controlAppearance(contrast: appearance)
            return button
        }
        let state = ContentStateView(placement: .sidebarFind, spokenText: words, heading: label, actions: [search].compactMap { $0 })
        showEmptyView(state, as: kind)
    }

    /// The empty find's button: searches the account's messages for the words in the find field.
    @objc private func searchForFind(_ sender: Any?) {
        guard let searchAccount, !findText.isEmpty else { return }
        let query = findText
        // Once the toolbar owns the query, returning to Home should show the conversation list.
        findField.stringValue = ""
        findChanged("")
        searchAccount(query)
    }

    /// The short message naming what was filtered out.
    private var emptyFilterLine: String {
        if scope == .directMessages {
            return filter.unread ? "No Unread Direct Messages" : "No Direct Messages"
        }
        if let tag = filter.tag {
            return "No Conversations Tagged \(tag)"
        }
        if filter.unread || model?.filter == .unread {
            return "No Unread Conversations"
        }
        return "No Conversations in \(headerContent.title)"
    }

    /// The action available below the short message, if one applies to the scope.
    private func emptyFilterCommand(unjoined: Int, appearance: DesignAppearance) -> SidebarEmptyFilterView.Command? {
        if scope != .directMessages, filter.isOn {
            return .init(pushTitle: L10n.searchPageClearFilters(), font: ContentButtonStyle.smallOutlined.font) {
                [weak self] in self?.setFilter(SidebarFilter())
            }
        }
        if case .space(let space, _, _) = scope, unjoined > 0, let explore = exploreUnjoined(space) {
            let count = unjoined.formatted(.number.locale(environment.locale))
            let words = unjoined == 1 ? "+ \(count) more conversation to join" : "+ \(count) more conversations to join"
            let title = stateText(words, role: .listMoreRow, colour: .theme(.listText), appearance: appearance, alignment: .center)
            return .init(title: title, kind: .joinableRooms, perform: explore)
        }
        if scope == .directMessages, !filter.unread, let action = emptyAccountActions().first(where: { $0.title == L10n.menuNewMessage() }) {
            return .init(pushTitle: action.title, font: ContentButtonStyle.smallOutlined.font, perform: action.perform)
        }
        return nil
    }

    /// Keep navigation clickable when no conversation matches the filter.
    private var emptyListFrame: NSRect {
        var frame = listFrame
        if rows.last == .divider {
            let height = min(frame.height, table.rect(ofRow: rows.count - 1).maxY)
            frame.size.height -= height
            if view.isFlipped { frame.origin.y += height }
        }
        return frame
    }

    /// Replaces the body state and tells the card when the account's Home changed.
    private func showEmptyView(_ next: NSView?, as state: EmptyListState?) {
        // A palette change clears the record to rebuild the state in its new colours; a view still drawn with no record
        // goes too, or the DMs' empty state stayed over the Home rows after the rail switch (V2N-17).
        guard state != emptyState || (state == nil && emptyView != nil) else { return }
        let hadNewAccount = emptyAccountView != nil
        emptyView?.removeFromSuperview()
        emptyView = next
        emptyState = state
        if let next {
            next.frame = emptyListFrame
            view.addSubview(next)
        }
        if hadNewAccount || emptyAccountView != nil {
            emptyAccountChanged()
        }
    }

    /// Whether the visible room list has any collapsible groups.
    package var hasSidebarSections: Bool {
        rows.contains { if case .header = $0 { true } else { false } }
    }

    /// Whether the keyboard cursor is on a row that Return can open.
    package var hasRowUnderCursor: Bool {
        rows.indices.contains(cursorIndex)
    }

    /// Changes every displayed section to the same disclosure state as the section the person clicked or focused.
    package func toggleAllSidebarSections(from section: SidebarSectionID? = nil) {
        let keys = Set(rows.compactMap { row -> String? in
            if case .header(let header) = row { return header.section.disclosureKey }
            return nil
        })
        guard !keys.isEmpty else { return }
        let expand = (section ?? focusedHeader).map { collapsedKeys.contains($0.disclosureKey) } ?? keys.isSubset(of: collapsedKeys)
        if expand {
            collapsedKeys.subtract(keys)
        } else {
            collapsedKeys.formUnion(keys)
        }
        saveDisclosure()
        reloadRows()
    }

    /// Moves the sidebar cursor through the same rows as its arrow keys.
    package func stepShortcutCursor(_ direction: RowStep) {
        table.movingKeyboardCursor {
            _ = step(direction)
        }
    }

    /// Opens the Filter button's own menu.
    package func openSidebarFilter() {
        showFilterMenu(header.filter)
    }

    /// The focused sidebar row or header whose contextual command can run.
    package var rowUnderShortcutCursor: SidebarRow? {
        hasRowUnderCursor && table.keyboardFocus == .focused ? rows[cursorIndex] : nil
    }

    /// Whether the unread mention capsule is available.
    package var offersUnreadMentionShortcut: Bool {
        !mentionsCapsule.isHidden && mentionsCapsule.button.isEnabled
    }

    /// The unread mention capsule's scroll action.
    package func scrollToUnreadMentionFromShortcut() {
        scrollToUnreadMention(nil)
    }

    /// Whether the Filter menu can choose a tag.
    package var offersTagFilterShortcut: Bool {
        !filterTags.isEmpty
    }

    /// Opens the Filter and sort choices, the tags among them, under the gear.
    package func openTagFilter() {
        MenuCard.show(filterChoices(tags: filterTags), from: header.filter, placement: .belowGlyph)
    }

    /// Opens a contextual sidebar menu at the current keyboard cursor.
    package func openShortcutMenu(_ menu: NSMenu) {
        guard hasRowUnderCursor else { return }
        table.scrollRowToVisible(cursorIndex)
        let frame = table.rect(ofRow: cursorIndex)
        menu.popUp(positioning: nil, at: NSPoint(x: frame.minX, y: frame.maxY), in: table)
    }

    /// Whether the rows need the unread rooms past the model's page: the Unread filter is on, or a collapsed section
    /// still lists its unread rows (3.4.3); in the whole account Low Priority's own rows are read apart, so it alone
    /// collapsed needs none, and the DMs view has no sections.
    private var needsUnreadRows: Bool {
        switch scope {
        case .directMessages: filter.unread
        case .account: filter.unread || collapsedKeys.contains { $0 != SidebarSectionID.lowPriority.disclosureKey }
        case .space: filter.unread || !collapsedKeys.isEmpty
        }
    }

    /// Called once each time the filter changes, with the new filter: the window announces it (DESIGN.md 3.32.6).
    package var onFilterChange: (SidebarFilter) -> Void = { _ in }

    /// Sets the filter on top of the scope.
    package func setFilter(_ filter: SidebarFilter) {
        guard filter != selectedFilter else { return }
        let direct = selectsDirectMessages
        if direct { directFilter = filter }
        else { homeFilter = filter }
        defer { onFilterChange(filter) }
        // takeScope applies the new filter as its page replaces the outgoing one.
        guard direct == (scope == .directMessages) else { return }
        model?.setUnreadRows(needsUnreadRows)
        header.show(headerContent)
        view.needsLayout = true
        reloadRows()
        updateEmptyList()
    }

    /// The gear's card (DESIGN.md 3.5.7), where Slack finds unread conversations: one row, Filter and sort, naming the
    /// filter in force and opening its choices (`filterChoices(tags:)`).
    package func filterMenu() -> NSMenu {
        filterMenu(tags: filterTags)
    }

    /// The gear's card over `tags`, the account's user tags by display name.
    package func filterMenu(tags: [String]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let row = NSMenuItem(title: L10n.listFilterAndSort() + "\t" + filterWords, action: nil, keyEquivalent: "")
        row.setAccessibilityLabel([L10n.listFilterAndSort(), filterWords].joined(separator: ", "))
        row.submenu = filterChoices(tags: tags)
        menu.addItem(row)
        return menu
    }

    /// Filter and sort's choices, a card as wide as Slack's: under "Filter conversations by:", Unreads and All, the one
    /// in force chosen; then, when there are user tags, under "Filter by tag:", each tag by name, the chosen one chosen.
    package func filterChoices(tags: [String]) -> NSMenu {
        var choices = Set(tags)
        if let selectedTag = filter.tag { choices.insert(selectedTag) }
        let tags = choices.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.minimumWidth = MenuCard.width
        menu.addItem(MenuCard.headingItem(L10n.listFilterConversationsBy()))
        menu.addItem(filterOption(L10n.listFilterUnreads(), chosen: filter.unread, action: #selector(chooseUnreadsFilter(_:))))
        menu.addItem(filterOption(L10n.listFilterAll(), chosen: !filter.unread, action: #selector(chooseAllFilter(_:))))
        if !tags.isEmpty {
            menu.addItem(.separator())
            menu.addItem(MenuCard.headingItem(L10n.listFilterByTag()))
            for tag in tags {
                let item = filterOption(tag, chosen: filter.tag == tag, action: #selector(chooseTagFilter(_:)))
                item.representedObject = tag
                menu.addItem(item)
            }
        }
        return menu
    }

    /// One of Filter and sort's choices, sent to this list.
    private func filterOption(_ title: String, chosen: Bool, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.identifier = MenuCard.option
        item.state = chosen ? .on : .off
        return item
    }

    /// The filter in force as the gear's card names it after Filter and sort: Unreads, the chosen tag, both, or All.
    private var filterWords: String {
        let words = [filter.unread ? L10n.listFilterUnreads() : nil, filter.tag].compactMap { $0 }
        return words.isEmpty ? L10n.listFilterAll() : ListFormatter.localizedString(byJoining: words)
    }

    /// Keyboard or accessibility focus moved: frozen moves may apply, and the header or row holding the keyboard cursor
    /// shows its ring only while the list has keyboard focus.
    private func focusChanged() {
        showKeyboardFocus()
        requestFrame()
    }

    /// The items, scope and space sections of the model, read under observation so the next change asks for a frame.
    private func observedItems(of model: RoomListModel) -> ([RoomListItem], ListScopeTitle, SpaceSections) {
        withObservationTracking {
            let content = model.content
            _ = model.freshness
            _ = model.failedSpace
            switch content {
            case .loaded(let loaded), .failedKeeping(let loaded, _): return (model.presentedItems, loaded.value.scope, loaded.value.sections)
            case .loading, .failed: return (content.items, .account, .none)
            }
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
    }

    /// Applies `list` in one update, keeping the selected room selected.
    private func apply(_ list: [RoomListItem], replacingScope: Bool = false) {
        displayed = list
        if replacingScope {
            let previousCount = rows.count
            rows = layoutRows()
            previewLines = measurePreviews(rows, earlier: previewLines)
            statistics.previewsTypeset += previewLines.typeset
            restoringSelection = .restoring
            // Use unanimated updates to keep AppKit's reuse pool. The divider change may
            // already have retired the outgoing rows.
            RowHeightChange.commit {
                table.beginUpdates()
                if previousCount > 0 {
                    table.removeRows(at: IndexSet(integersIn: 0..<previousCount), withAnimation: [])
                }
                if !rows.isEmpty {
                    table.insertRows(at: IndexSet(integersIn: rows.indices), withAnimation: [])
                }
                table.endUpdates()
            }
            restoreSidebarPosition()
            revealCurrentLink()
            restoringSelection = .idle
            restoreSelection()
            showKeyboardFocus()
            rowsMovedUnderThePointer()
            updateMentionsCapsule()
            loadMoreIfNeeded()
        } else {
            reloadRows(keepingScrollPosition: true)
        }
        revealJoinedRoomIfReady()
        statistics.applications += 1
        displayedChanged()
    }

    /// Lays the rooms out in sections and applies the change to the table, keeping the selected row selected.
    private func reloadRows(keepingScrollPosition: Bool = false, rebuildTable: Bool = false) {
        let action = pointedRowAction()
        let sectionBefore = selectedSection
        let selectedWasVisible = selectedRoom.flatMap(row(of:)).map { visibleRows.contains($0) } ?? false
        let next = layoutRows()
        let plan = TableUpdatePlan(from: rows, to: next)
        let anchor = keepingScrollPosition && !plan.batches.isEmpty ? scrollAnchor(in: next) : nil
        let firstBefore = Dictionary(rows.compactMap { row in if case .header(let header) = row { (header.section, header.first) } else { nil } }) { first, _ in first }
        let linesBefore = previewLines
        previewLines = measurePreviews(next, earlier: linesBefore)
        statistics.previewsTypeset += previewLines.typeset
        rows = next
        if let focusedMark, !rows.contains(where: { $0.id == focusedMark }) {
            self.focusedMark = nil
        }
        restoringSelection = .restoring
        // Slack's sidebar folds and unfolds a section's rows at once; only its caret turns.
        RowHeightChange.commit {
            if rebuildTable, scope == .directMessages || !plan.batches.isEmpty {
                table.reloadData()
            } else {
                table.beginUpdates()
                plan.apply(to: table)
                table.endUpdates()
            }
        }
        for index in plan.updates {
            switch (rows[index], table.rowView(atRow: index, makeIfNecessary: false)) {
            case (.room(let item, _), let view as RoomListRowView):
                configure(view, with: item, at: index)
            case (.header(let header), let view as SidebarSectionHeaderView):
                let turn = header.section == foldingSection ? SectionCaretView.turnSeconds : 0
                view.configure(header, listSize: environment.listSize, caretTurn: turn)
            case (.add(let section), let view as SidebarAddRowView):
                view.configure(section, listSize: environment.listSize)
            case (.link(let link), let view as SidebarLinkRowView):
                view.configure(link, listSize: environment.listSize)
                view.badge = badge(of: link)
            default:
                break
            }
        }
        // A header that stayed but became the first (or stopped being it), and a standard row whose preview now takes
        // another number of lines, change height whether or not their views are loaded: the table asks again for
        // exactly those rows.
        let resized = IndexSet(
            rows.indices.filter { index in
                switch rows[index] {
                case .header(let header):
                    guard let before = firstBefore[header.section] else {
                        return false
                    }
                    return before != header.first
                case .room(let item, _):
                    return previewLines.resized(item.id, since: linesBefore)
                case .add, .link, .divider:
                    return false
                }
            })
        if !resized.isEmpty {
            noteHeights(of: resized)
        }
        statistics.heightNotes += resized.count
        if followsFooter, isViewLoaded { frameList() }
        if let anchor { scrollList(to: table.rect(ofRow: anchor.row).minY - anchor.offset) }
        restoringSelection = .idle
        restoreSelection()
        if selectedWasVisible, let sectionBefore, let selectedSection, selectedSection != sectionBefore {
            revealSelectedRow(in: selectedSection)
        }
        showKeyboardFocus()
        rowsMovedUnderThePointer()
        if let action, action.id != hover.current || action.kind != pointedRowAction()?.kind {
            // Let the list catch up, but don't put somebody else's command under a still pointer.
            hover.pauseUntilPointerMoves()
        }
        updateMentionsCapsule()
        loadMoreIfNeeded()
    }

    /// Only an acquired control needs protection. Moving over ordinary preview text should
    /// continue to highlight the room now under the pointer.
    private func pointedRowAction() -> (id: SidebarRowID, kind: RowSwipeKind?)? {
        guard let id = hover.current, case .room = id,
            let index = rows.firstIndex(where: { $0.id == id }),
            let view = table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView,
            let box = view.actionsBoxInWindow, let point = hover.pointerLocation(), box.contains(point)
        else { return nil }
        return (id, view.readAction?.kind)
    }

    /// Scrolls the current document and keeps its overlay scroller in sync.
    private func scrollList(to y: CGFloat) {
        let clip = scrollView.contentView
        var proposed = clip.bounds
        proposed.origin.y = y
        let origin = clip.constrainBoundsRect(proposed).origin
        guard origin != clip.bounds.origin else { return }
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// When even a minimal reveal would replace the entire list, keep the
    /// highlight still. Otherwise preserve as many neighbours as possible.
    private func matchingOffset(for room: RoomId?) -> CGFloat? {
        guard scope != .directMessages, !filter.isOn, findText.isEmpty,
              let room, let selectedRoom, let index = row(of: room) else { return nil }
        let frame = table.rect(ofRow: index)
        let visible = listVisibleRect
        let height = visible.height - scrollView.contentInsets.bottom
        let gap = max(frame.maxY - (visible.minY + height), visible.minY - frame.minY)
        guard gap >= height,
              let offset = readingOffset(of: selectedRoom), offset + frame.height <= height else { return nil }
        // A section break can change the row spacing. Prefer a whole name
        // at the top even if that shifts the highlight a fraction of a row.
        let top = frame.minY - offset
        let first = table.row(at: CGPoint(x: visible.midX, y: top))
        guard rows.indices.contains(first), first < index else { return offset }
        let start = table.rect(ofRow: first)
        let useStart = top <= start.midY && frame.maxY - start.minY <= height
        return frame.minY - (useStart ? start.minY : start.maxY)
    }

    /// A detour through a distant conversation should not move the group of
    /// neighbouring rooms the person was working through. Anchor on the room,
    /// so arrivals above it don't change its position on screen.
    package func readingOffset(of room: RoomId) -> CGFloat? {
        guard findText.isEmpty, !table.isHiddenOrHasHiddenAncestor, let index = row(of: room) else { return nil }
        let frame = table.rect(ofRow: index)
        let visible = listVisibleRect
        guard frame.minY >= visible.minY, frame.maxY <= visible.maxY - scrollView.contentInsets.bottom else { return nil }
        return frame.minY - visible.minY
    }

    package func restoreReadingOffset(_ offset: CGFloat, of room: RoomId) {
        guard selectedRoom == room, findText.isEmpty, !table.isHiddenOrHasHiddenAncestor, let index = row(of: room) else { return }
        let frame = table.rect(ofRow: index)
        // Keep the usual reveal if a resize would leave the room below the list.
        guard offset + frame.height <= listVisibleRect.height - scrollView.contentInsets.bottom else { return }
        if scope != .directMessages { revealedRow = rows[index].id }
        scrollList(to: frame.minY - topCapsuleBand - offset)
    }

    /// Remembers visible rows in the unfiltered list, keeping at most twelve recent scopes.
    private func rememberSidebarPosition() {
        let key = disclosureScope
        positions.removeAll { $0.scope == key }
        guard scrollView.contentView.bounds.minY > 0, findText.isEmpty else { return }
        let anchors = sidebarAnchors()
        positions.append(SidebarPosition(scope: key, selection: selectedRoom, anchors: anchors))
        if positions.count > 12 { positions.removeFirst() }
    }

    /// Keep a conversation still in preference to its section header. Otherwise inserting
    /// the first room below a clipped header pushes every conversation down one row.
    private func sidebarAnchors() -> [(id: SidebarRowID, offset: CGFloat)] {
        let top = scrollView.contentView.bounds.minY
        let visible = visibleRows.clamped(to: rows.indices)
        var rooms = visible.filter { rows[$0].item != nil }
        if let revealedRow, let position = rooms.firstIndex(where: { rows[$0].id == revealedRow }),
           listVisibleRect.contains(table.rect(ofRow: rooms[position])) {
            rooms.insert(rooms.remove(at: position), at: 0)
        }
        let other = visible.filter { rows[$0].item == nil }
        return (rooms + other).map { (rows[$0].id, table.rect(ofRow: $0).minY - top) }
    }

    /// Places the first surviving anchor at its previous offset after rows have been updated.
    private func restoreSidebarPosition() {
        returningSelection = nil
        let key = disclosureScope
        if let saved = positions.first(where: { $0.scope == key }) {
            for anchor in saved.anchors {
                guard let index = rows.firstIndex(where: { $0.id == anchor.id }) else { continue }
                scrollList(to: table.rect(ofRow: index).minY - anchor.offset)
                // Restoring the same automatically selected room must not undo a deliberate
                // scroll away from that room. A new selection still reveals its row.
                returningSelection = saved.selection
                return
            }
        }
        scrollList(to: 0)
    }

    /// Keeps a visible row at its screen offset when a page or live update inserts rows above it.
    private func scrollAnchor(in next: [SidebarRow]) -> (row: Int, offset: CGFloat)? {
        let clip = scrollView.contentView
        guard clip.bounds.minY > 0 else { return nil }
        // Following the old first visible row would push the DM we just answered above the
        // viewport. Leave the anchor alone for incoming traffic or if we browsed away.
        if scope == .directMessages, let first = next.first?.item, first.id == selectedRoom,
           let index = row(of: first.id), index > 0, listVisibleRect.contains(table.rect(ofRow: index)) {
            switch first.preview {
            case .yours, .outgoing: return (0, 0)
            default: break
            }
        }
        for anchor in sidebarAnchors() {
            if let row = next.firstIndex(where: { $0.id == anchor.id }) {
                return (row, anchor.offset)
            }
        }
        return nil
    }

    /// Reveal the open row after navigation. When the room moves to another section (B-106), include its
    /// header too if both fit. Live updates keep their scroll anchor unless the selection changes sections.
    private func revealSelectedRow(in section: SidebarSectionID? = nil, keepingContext: Bool = false, alignAfterClamp: Bool = false) {
        guard let selectedRoom, let index = row(of: selectedRoom) else { return }
        revealRow(index, in: section, keepingContext: keepingContext, alignAfterClamp: alignAfterClamp && revealedRow == rows[index].id)
    }

    /// Navigation and unread jumps both land on whole rows. Manual scrolling keeps its exact position.
    private func revealRow(
        _ index: Int, in section: SidebarSectionID? = nil, keepingContext: Bool = false, alignAfterClamp: Bool = false, clearanceBelow: CGFloat = 0
    ) {
        let row = table.rect(ofRow: index)
        // AppKit's document rect includes the bottom inset. Keep the entire
        // selection in the part of the clip that paints the rows.
        var viewport = listVisibleRect
        viewport.size.height = max(0, viewport.height - scrollView.contentInsets.bottom)
        var target = row
        if let section, let header = rows.firstIndex(where: { $0.id == .header(section) }) {
            let sectionStart = table.rect(ofRow: header).union(row)
            let roomForHeader = keepingContext ? viewport.height / 2 : viewport.height
            if sectionStart.height <= roomForHeader { target = sectionStart }
        }
        // A jump past several rooms should land among familiar names, clear
        // of either unread banner. Stepping by a row keeps its usual rhythm.
        if scope != .directMessages, clearanceBelow == 0,
           row.maxY < viewport.minY - row.height || row.minY > viewport.maxY + row.height {
            let neighbour = row.maxY < viewport.minY ? max(0, index - 2) : min(rows.count - 1, index + 2)
            let context = target.union(table.rect(ofRow: neighbour))
            if context.height <= viewport.height { target = context }
        }
        if keepingContext {
            // A distant destination is easier to locate with neighbours on both sides.
            target.size.height += max(0, (viewport.height - target.height) / 2)
        } else {
            target.size.height += min(clearanceBelow, max(0, viewport.height - target.height))
        }
        guard viewport.height > 0 else { return }
        let outside = target.minY < viewport.minY || target.maxY > viewport.maxY
        // An earlier reveal may have been clamped to the end. With a shorter
        // viewport we can now clear the clipped first row without losing the destination.
        guard outside || alignAfterClamp else { return }
        var top = target.minY
        if target.minY >= viewport.minY {
            top = max(viewport.minY, target.maxY - viewport.height)
            // Don't strand a partial name, or an inviter without the room,
            // below Find when revealing a selection farther down the list.
            let first = table.row(at: NSPoint(x: viewport.midX, y: top))
            if rows.indices.contains(first) {
                let frame = table.rect(ofRow: first)
                if frame.minY < top - 0.5, frame.maxY <= target.minY,
                   outside || frame.maxY - topCapsuleBand <= listEnd.y {
                    top = frame.maxY
                }
            }
        }
        // A jump near the end of the loaded list can itself request another
        // page. Keep the destination steady until the person scrolls again.
        // In the recency-sorted inbox, incoming messages can instead move the
        // selected person to the very top, away from the list being read.
        if outside, scope != .directMessages { revealedRow = rows[index].id }
        scrollList(to: top - topCapsuleBand)
    }

    /// The row under `point` (window coordinates) for the hover: the row the layout puts there, where a click would land
    /// in the list (a row's own hit test answers the table, so the layout says which row); none where anything else
    /// lies over the list and takes the click (the Unread mentions capsule, a modal's scrim, a card's layer).
    private func hoverRow(at point: CGPoint) -> SidebarRowID? {
        switch table.windowHit(at: point) {
        case .view(let hit):
            guard hit.isDescendant(of: scrollView) else {
                return nil
            }
        case .nothing:
            return nil
        case .outsideWindow:
            break
        }
        let local = table.convert(point, from: nil)
        let index = table.row(at: local)
        guard rows.indices.contains(index), Self.takesCursor(rows[index]), isOnFace(of: index, at: local) else {
            return nil
        }
        return rows[index].id
    }

    /// Whether `point` (table coordinates) is on the drawn part of row `index`: any point of a room's row, only the
    /// heading of a section header and not the gap above it (B-110).
    private func isOnFace(of index: Int, at point: NSPoint) -> Bool {
        guard case .header(let header) = rows[index] else {
            return true
        }
        return SidebarSectionHeaderView.face(of: table.rect(ofRow: index), first: header.first).contains(point)
    }

    /// Reclaims the hand when the pointer crosses rows or native click tracking ends on a room.
    private func updateRowCursor() {
        if hover.current == nil {
            pointerCursor.leave()
        } else {
            pointerCursor.apply(.pointingHand)
        }
    }

    /// Applies the hover highlight to the row under the pointer.
    private func showHover() {
        table.enumerateAvailableRowViews { view, index in
            (view as? any HoverLook)?.showHover(!findingDirect && rows.indices.contains(index) && rows[index].id == hover.current)
        }
    }

    /// The rows were laid out again or reloaded under a pointer that may not have moved: the hover is decided again, and
    /// every loaded row shows it or not (a row view reused for another row drops a look it had).
    private func rowsMovedUnderThePointer() {
        hover.recompute()
        showHover()
    }

    /// The rows for the current rooms, filter and selection. The selected room's row is the copy in
    /// `selectedSection`; when that copy is gone (or was never placed), the room's first row becomes the selection.
    private func layoutRows() -> [SidebarRow] {
        // While the find field holds words, the list shows only the conversations whose names match, every section open,
        // the open conversation too only when it matches, as Slack's sidebar find.
        let collapsed = findText.isEmpty ? collapsed : []
        if findingDirect {
            // Keep the same results under the pointer as new messages
            // arrive. Show fresh previews and append new matches below.
            var matches = displayed.compactMap { item -> RoomListItem? in
                let name = RoomListText.title(item.title, locale: environment.locale)
                if SidebarFind.matches(name, query: findText, locale: environment.locale) { return item }
                guard let peer = item.directPeer, peer.rawValue.localizedCaseInsensitiveContains(findText) else { return nil }
                return item.showingAddress(of: peer)
            }
            if let directMatch {
                let byRoom = Dictionary(matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let old = rows.compactMap { $0.item.flatMap { byRoom[$0.id] } }
                let known = Set(old.map(\.id))
                matches = old + matches.filter { !known.contains($0.id) }
                if byRoom[directMatch] == nil { self.directMatch = nil }
            }
            if directMatch == nil { directMatch = matches.first?.id }
            return matches.map { .room($0, in: .directMessages) }
        }
        let items = SidebarFind.matching(displayed, query: findText, locale: environment.locale)
        let layout = { (section: SidebarSectionID?) -> [SidebarRow] in
            self.scope == .directMessages
                ? SidebarLayout.directMessageRows(of: items, selected: self.selectedRoom, filter: self.filter, keepingOrder: self.pending.since != nil)
                : SidebarLayout.rows(
                    of: items, collapsed: collapsed, selected: self.selectedRoom, selectedIn: section, filter: self.filter, space: self.space,
                    locale: self.environment.locale, adding: self.findText.isEmpty,
                    links: self.findText.isEmpty ? self.links : [])
        }
        var next = layout(selectedSection)
        guard let room = selectedRoom else {
            return next
        }
        if let section = selectedSection {
            if next.contains(where: { $0.id == .room(room, section) }) {
                return next
            }
            next = layout(nil)
        }
        let first = next.lazy.compactMap { row -> SidebarSectionID? in
            if case .room(let item, let section) = row, item.id == room {
                return section
            }
            return nil
        }.first
        selectedSection = first
        return first.map { layout($0) } ?? next
    }

    /// Prepare the compact list for an initial flick after its first paint.
    /// Once moving, allow several screens for the next local read.
    private func loadMoreIfNeeded() {
        guard isViewLoaded, case .idle = restoringSelection, let model else { return }
        let visible = listVisibleRect
        let full = filter.isOn || !findText.isEmpty
        let compact = rowDensity == .compact
        let margin = compact ? max(3 * visible.height, environment.listSize.rowPitch * CGFloat(RoomListModel.pageRows)) : visible.height
        guard full || (visible.height > 0 && table.bounds.height - visible.maxY < margin) else { return }
        model.loadMore(fullPage: full, compact: compact)
    }

    /// Shows standard or compact rows (the app keeps compact; tests ask for standard rows to draw every room's avatar):
    /// every row is drawn again at the new height.
    package func setDensity(_ density: RoomListDensity) {
        guard density != self.density else {
            return
        }
        self.density = density
        previewLines = measurePreviews(rows, earlier: previewLines)
        noteHeights(of: IndexSet(integersIn: 0..<rows.count))
        table.reloadData()
        restoreSelection()
        rowsMovedUnderThePointer()
        updateMentionsCapsule()
    }

    /// The width a standard row's first preview line may take: the list's rows span the scroll view's content.
    private var previewWidth: CGFloat {
        StandardRowGeometry.previewWidth(rowWidth: scrollView.contentSize.width, trailingInset: FabricMetric.listTrailingInset)
    }

    /// `rows`' preview and name lines at the list's width, from `earlier`'s one-line widths where it measured them.
    private func measurePreviews(_ rows: [SidebarRow], earlier: PreviewLineCounts, widthOnly: Bool = false) -> PreviewLineCounts {
        let width = previewWidth
        let environment = environment
        let now = environment.now()
        let reports = nameLineReports
        if !widthOnly { nameMeasurements.removeAll(keepingCapacity: true) }
        return PreviewLineCounts(measuring: rows, density: rowDensity, width: width, earlier: earlier) { item in
            let measurement: StandardRowName.Measurement
            if let earlier = nameMeasurements[item.id] {
                measurement = earlier
            } else {
                measurement = StandardRowName.Measurement(
                    item: item, title: RoomListText.title(item.title, locale: environment.locale),
                    time: RoomListText.time(of: item, style: environment.timeStyle, now: now), listSize: environment.listSize)
                nameMeasurements[item.id] = measurement
            }
            if let report = reports[item.id], report.width == width, report.title == measurement.title {
                return report.lines
            }
            return measurement.lines(at: width)
        }
    }

    /// Keeps the name lines `room`'s row laid out at the list's width, where the list's own measure missed its trailing
    /// marks, and gives the row that height.
    private func noteNameLines(_ lines: Int, of room: RoomId, at rowWidth: CGFloat) {
        guard rowDensity == .standard, let index = row(of: room), let item = rows[index].item else {
            return
        }
        let width = previewWidth
        let measured = StandardRowGeometry.previewWidth(rowWidth: rowWidth, trailingInset: FabricMetric.listTrailingInset)
        guard rowWidth > 0, abs(measured - width) < 0.5 else { return }
        let report = NameLineReport(width: width, title: RoomListText.title(item.title, locale: environment.locale), lines: lines)
        guard nameLineReports[room] != report else {
            return
        }
        nameLineReports[room] = report
        if previewLines.width != report.width {
            remeasurePreviews()
        } else if previewLines.updateNameLines(lines, of: room) {
            noteHeights(of: IndexSet(integer: index))
        }
    }

    /// Reads the standard rows' preview lines again when the list's width changed, from the one-line widths already
    /// measured (`PreviewLineCounts`), and tells the table which rows changed height.
    private func remeasurePreviews() {
        guard rowDensity == .standard, previewLines.width != previewWidth else {
            return
        }
        let before = previewLines
        previewLines = measurePreviews(rows, earlier: before, widthOnly: true)
        statistics.previewsTypeset += previewLines.typeset
        let resized = IndexSet(rows.indices.filter { index in
            guard let id = rows[index].item?.id else {
                return false
            }
            return previewLines.resized(id, since: before)
        })
        if !resized.isEmpty {
            noteHeights(of: resized)
        }
        statistics.heightNotes += resized.count
    }

    /// Tells the table `indexes` changed height, at once: a view-based table animates the change otherwise, so a header
    /// that became the first would shrink over the rows already in place below it. Slack swaps its lists with no
    /// animation.
    private func noteHeights(of indexes: IndexSet) {
        RowHeightChange.commit {
            table.noteHeightOfRows(withIndexesChanged: indexes)
        }
    }

    /// The rows the capsule can jump to. Scrolling and resizing change their visibility, not their unread status.
    private var capsuleRows: (mentions: [Int], unread: [Int])?

    /// While following unread rooms, keep going in that direction even when
    /// the other end of the list goes out of view. Scrolling by hand ends the run.
    private var followingUnreads: UnreadMentionsDirection?

    private struct UnreadTarget {
        let direction: UnreadMentionsDirection
        let row: Int
        let mentions: Bool
    }

    private var capsuleTarget: UnreadTarget? {
        guard !findingDirect else { return nil }
        let nativeViewport = scrollView.contentView.documentVisibleRect
        // At the start the top capsule must get out of the way of the first rows it just covered.
        let visible = rows(in: nativeViewport.minY <= 0.5 ? nativeViewport : listVisibleRect)
        let candidates: (mentions: [Int], unread: [Int])
        if let capsuleRows {
            candidates = capsuleRows
        } else {
            var mentions: [Int] = []
            var unread: [Int] = []
            for (index, row) in rows.enumerated() {
                guard let item = row.item else { continue }
                if case .highlight = item.badge { mentions.append(index) }
                if item.id != selectedRoom, RowNameWeight.isBold(item) { unread.append(index) }
            }
            candidates = (mentions, unread)
            capsuleRows = candidates
        }
        func target(_ direction: UnreadMentionsDirection) -> UnreadTarget? {
            if let row = direction.nearest(inOrder: candidates.mentions, outside: visible) {
                return UnreadTarget(direction: direction, row: row, mentions: true)
            }
            return direction.nearest(inOrder: candidates.unread, outside: visible).map {
                UnreadTarget(direction: direction, row: $0, mentions: false)
            }
        }
        let below = target(.below)
        let above = target(.above)
        if let followingUnreads, let next = followingUnreads == .above ? above : below { return next }
        return above?.mentions == true && below?.mentions != true ? above : below ?? above
    }

    /// The 1 pt rule at the list's foot, shown while rows continue below the visible ones, so a row cut by the footer
    /// or the pane's edge reads as scrolled, not broken (C-421).
    package let footEdge = SidebarDropLayerView()
    /// The rule at the top of a scrolled list, where the next row may be partial.
    package let topEdge = SidebarDropLayerView()
    /// The height reserved at the capsule's edge for the pill and its two gaps.
    private var capsuleBand: CGFloat = 0
    /// The edge where the capsule currently reserves space, nil while hidden.
    private var capsuleEdge: UnreadMentionsDirection?
    /// The list's foot before the capsule's band.
    private var listFoot: CGFloat = 0
    /// The list's head before the capsule's band.
    private var listHead: CGFloat = 0
    /// Assigning the viewport can synchronously send another frame or scroll notification.
    private var updatingCapsule = false

    /// Draws one boundary at a clipped edge. The health footer already has its own rule.
    private func updateScrollEdges() {
        let visible = listVisibleRect
        let viewport = listFrame
        let height = SidebarFooterEdge.ruleHeight
        let ink = sidebarPalette.color(.listRule, in: sidebarPalette.appearance(view.effectiveAppearance))
        footEdge.isHidden = followsFooter || table.bounds.height - visible.maxY <= 0.5
        footEdge.fill = ink
        footEdge.frame = NSRect(x: viewport.minX, y: viewport.minY, width: viewport.width, height: height)
        let scrolled = visible.minY > 0.5
        topEdge.isHidden = !scrolled
        topEdge.fill = ink
        topEdge.frame = NSRect(x: viewport.minX, y: viewport.maxY - height, width: viewport.width, height: height)
    }

    /// The table rows in view.
    private var visibleRows: Range<Int> {
        rows(in: listVisibleRect)
    }

    private func rows(in rect: CGRect) -> Range<Int> {
        let range = table.rows(in: rect)
        return range.location..<(range.location + range.length)
    }

    /// Shows the capsule at the head or foot of the list, toward the unread rows. The capsule sits in its
    /// host, the pane's `list-capsule-host`, as large as the capsule; a hidden capsule's host leaves the view tree, so no
    /// glass of it is ever drawn.
    private func updateMentionsCapsule() {
        // Table resizing posts scroll notifications before the anchor is restored. Moving the
        // capsule then would shrink the viewport under the very row we are trying to keep visible.
        guard isViewLoaded, case .idle = restoringSelection, !updatingCapsule else { return }
        updatingCapsule = true
        defer {
            updatingCapsule = false
            updateScrollEdges()
        }
        guard let target = capsuleTarget else {
            followingUnreads = nil
            mentionsCapsule.isHidden = true
            if case .attached = capsulePlacement {
                mentionsCapsuleHost.removeFromSuperview()
                capsulePlacement = .detached
            }
            keepCapsuleBand(0, at: nil)
            return
        }
        let direction = target.direction
        if target.mentions {
            if mentionsCapsule.direction != direction || mentionsCapsule.isHidden || mentionsCapsule.shownCaption != L10n.listUnreadMentions() {
                mentionsCapsule.show(direction)
            }
        } else if mentionsCapsule.direction != direction || mentionsCapsule.isHidden || mentionsCapsule.shownCaption != L10n.listUnreadMessages() {
            let spoken = direction == .below ? L10n.a11yUnreadMessagesBelow() : L10n.a11yUnreadMessagesAbove()
            mentionsCapsule.show(direction, caption: L10n.listUnreadMessages(), spoken: spoken)
        }
        if case .detached = capsulePlacement {
            view.addSubview(mentionsCapsuleHost)
            capsulePlacement = .attached
        }
        mentionsCapsule.isHidden = false
        let size = mentionsCapsule.intrinsicContentSize
        // At the head of a compact list, an incoming banner can take the
        // place of two whole names without cutting into either one.
        var gap = UnreadMentionsCapsule.bottomGap
        if direction == .above, rowDensity == .compact, listHead - listFoot >= 4 * environment.listSize.rowPitch {
            gap = max(gap, environment.listSize.rowPitch - size.height / 2)
        }
        keepCapsuleBand(size.height + 2 * gap, at: direction)
        mentionsCapsuleHost.frame = NSRect(
            x: ((view.bounds.width - size.width) / 2).rounded(), y: direction == .above ? listHead - gap - size.height : listFoot + gap,
            width: size.width, height: size.height)
        mentionsCapsule.frame = mentionsCapsuleHost.bounds
    }

    /// Reserves the band on the indicated edge while preserving the rows' position in the pane.
    private func keepCapsuleBand(_ band: CGFloat, at edge: UnreadMentionsDirection?) {
        guard band != capsuleBand || edge != capsuleEdge else { return }
        capsuleBand = band
        capsuleEdge = edge
        frameList()
    }

    /// Show the next group of unreads in one jump, keeping the nearest
    /// destination on screen and leaving space for its neighbours and the pill.
    @objc private func scrollToUnreadMention(_ sender: Any?) {
        guard let target = capsuleTarget, let candidates = capsuleRows else { return }
        let row = target.row
        let first = table.rect(ofRow: row)
        let clearance = mentionsCapsule.intrinsicContentSize.height + UnreadMentionsCapsule.bottomGap
        let space = listVisibleRect.height - scrollView.contentInsets.bottom - 2 * max(first.height, clearance)
        let stops = target.mentions ? candidates.mentions : candidates.unread
        let step = target.direction == .above ? -1 : 1
        var end = row
        if var index = stops.firstIndex(of: row) {
            while stops.indices.contains(index + step) {
                index += step
                guard table.rect(ofRow: stops[index]).union(first).height <= space else { break }
                end = stops[index]
            }
        }
        followingUnreads = target.direction
        revealedRow = rows[end].id
        revealRow(end, clearanceBelow: target.direction == .below ? clearance : 0)
        updateMentionsCapsule()
    }

    /// Selects the selected row, or none.
    private func restoreSelection() {
        restoringSelection = .restoring
        if let cursorRoom, let index = rows.firstIndex(where: { $0.id == .room(cursorRoom.room, cursorRoom.section) }) {
            if table.selectedRow != index {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
        } else if let selectedRoom, let index = row(of: selectedRoom) {
            if table.selectedRow != index {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
        } else if table.selectedRow >= 0 {
            table.deselectAll(nil)
        }
        restoringSelection = .idle
    }

    /// An invitation's pending or refused decline follows its room when the table reuses a row.
    private var invitationDeclines: [RoomId: InvitationDeclineStatus] = [:]

    /// Updates only the affected invitation's status in the sidebar.
    package func showInvitationDecline(_ status: InvitationDeclineStatus?, in room: RoomId) {
        guard invitationDeclines[room] != status else { return }
        invitationDeclines[room] = status
        table.enumerateAvailableRowViews { view, _ in
            guard let row = view as? RoomListRowView, row.item?.id == room else { return }
            row.showInvitationDecline(status)
        }
    }

    /// Configures a room row view.
    private func configure(_ view: RoomListRowView, with item: RoomListItem, at index: Int) {
        let density = rowDensity
        let time: String
        switch density {
        case .standard: time = RoomListText.time(of: item, style: environment.timeStyle, now: environment.now())
        case .compact: time = ""
        }
        view.windowKey = windowKey
        view.sidebarPalette = sidebarPalette
        view.findResult = findingDirect
        view.resumeDraft = resumeDraft
        let room = item.id
        view.onNameLines = density == .standard ? { [weak self] lines, width in self?.noteNameLines(lines, of: room, at: width) } : nil
        view.readAction = density == .standard ? readAction(for: rows[index]) : nil
        view.configure(
            item, density: density, listSize: environment.listSize, locale: environment.locale, time: time, avatars: environment.avatars,
            presence: item.directPeer.flatMap(presence),
            invitationDecline: item.section == .invites && item.standing != .knocked ? invitationDeclines[item.id] : nil,
            draft: draftRooms.contains(item.id))
    }

    /// The rooms holding an unsent draft in the room or one of its threads; their rows draw the pencil (C-241). The
    /// session sets it after reading the drafts file.
    package var draftRooms: Set<RoomId> = [] {
        didSet {
            guard draftRooms != oldValue, isViewLoaded else { return }
            redrawDraftMarks(of: draftRooms.symmetricDifference(oldValue))
        }
    }
    /// How many unsent drafts the account holds, which the Drafts & sent link counts as Slack's does; the session sets it
    /// with `draftRooms`.
    package var draftCount = 0 {
        didSet {
            if draftCount != oldValue { refreshLinkBadge(.draftsAndSent) }
        }
    }

    /// Unread mentions and keywords in threads across the account.
    package var threadHighlightCount = 0 {
        didSet {
            if threadHighlightCount != oldValue { refreshLinkBadge(.threads) }
        }
    }

    private func refreshLinkBadge(_ link: SidebarLink) {
        guard isViewLoaded else { return }
        table.enumerateAvailableRowViews { view, _ in
            guard let view = view as? SidebarLinkRowView, view.link == link else { return }
            view.badge = badge(of: link)
        }
    }

    /// The count a link's row shows.
    private func badge(of link: SidebarLink) -> Int {
        switch link {
        case .draftsAndSent: draftCount
        case .threads: threadHighlightCount
        default: 0
        }
    }

    /// Re-resolve by identity on release. A new arrival can reorder DMs or reverse the offered command mid-click.
    private func readAction(for row: SidebarRow) -> RowSwipe? {
        guard let kind = rowSwipes(row).first(where: { $0.kind == .markRead || $0.kind == .markUnread })?.kind else { return nil }
        let id = row.id
        return RowSwipe(kind) { [weak self] in
            guard let self, let current = rows.first(where: { $0.id == id }) else { return }
            rowSwipes(current).first { $0.kind == kind }?.perform()
        }
    }

    /// Draws the pencil again on the shown rows of `changed`, the rooms whose draft came or went.
    private func redrawDraftMarks(of changed: Set<RoomId>) {
        table.enumerateAvailableRowViews { view, index in
            guard let row = view as? RoomListRowView, rows.indices.contains(index), case .room(let item, _) = rows[index], changed.contains(item.id) else {
                return
            }
            configure(row, with: item, at: index)
        }
    }

    /// The presence the account holds for a person, which one-to-one direct conversation rows show on their avatar
    /// (C29, C34); nil while the list is not told.
    package var presence: (UserId) -> PresenceSource? = { _ in nil }

    /// The presence the account holds changed: the shown one-to-one rows take their person's again.
    package func presenceChanged() {
        table.enumerateAvailableRowViews { view, _ in
            guard let row = view as? RoomListRowView, let peer = row.item?.directPeer else {
                return
            }
            row.showPresence(presence(peer))
        }
    }

    /// The density conversation rows draw at: the DMs view's rows are standard at every density (3.5.5).
    private var rowDensity: RoomListDensity {
        scope == .directMessages ? .standard : density
    }

    /// What the header shows: the scope's name and topic, and the filter that is on in the gear card's words.
    private var headerContent: ListHeaderContent {
        let filterName = filter.unread || filter.tag != nil ? filterWords : nil
        switch scope {
        case .account:
            return ListHeaderContent(title: workspaceName ?? L10n.railHome(), topic: nil, filter: filterName, unread: filter.unread)
        case .directMessages:
            return ListHeaderContent(title: L10n.listSectionDirectMessages(), topic: nil, filter: nil, kind: .directMessages, unread: filter.unread)
        case .space(_, let name, let topic):
            return ListHeaderContent(
                title: name.map { RoomListText.title($0, locale: environment.locale) } ?? L10n.railHome(), topic: topic, filter: filterName, kind: .space,
                unread: filter.unread)
        }
    }

    /// Follows `window`'s key state: the list observes the window it is in, so a window that is not key draws its
    /// selected pill in `listSelectedInactive`.
    private func observeKeyState(of window: NSWindow?) {
        keyObservations = []
        guard let window else {
            swipe.close("the list left its window")
            return
        }
        keyObservations = [
            NotificationObservation(center: .default, names: [NSWindow.didBecomeKeyNotification], object: window, delivery: .duringPost) { [weak self] in
                self?.windowKeyChanged(.key)
            },
            NotificationObservation(center: .default, names: [NSWindow.didResignKeyNotification], object: window, delivery: .duringPost) { [weak self] in
                self?.windowKeyChanged(.notKey)
            },
        ]
    }

    /// The window became key or resigned it: the selected pill takes `listSelectedInactive` while the window is not
    /// key.
    package func windowKeyChanged(_ state: WindowKeyState) {
        if state == .notKey { swipe.close("the window resigned key") }
        windowKey = state
        table.enumerateAvailableRowViews { view, _ in
            (view as? RoomListRowView)?.windowKey = state
            (view as? SidebarLinkRowView)?.windowKey = state
        }
    }

    /// A page chosen with the keyboard should be as easy to find in Home as
    /// a room. Reveal it together with the other links if it was out of sight.
    package func revealCurrentLink() {
        guard let currentLink, let row = rows.firstIndex(where: { $0.id == .link(currentLink) }),
            !listVisibleRect.contains(table.rect(ofRow: row)) else { return }
        scrollList(to: 0)
    }

    /// The page shown changed: the link to it takes the selected pill and the others drop it.
    private func showCurrentLink() {
        table.enumerateAvailableRowViews { view, _ in
            guard let view = view as? SidebarLinkRowView else { return }
            view.current = view.link != nil && view.link == currentLink
        }
    }

    private func openConversation(_ room: RoomId, _ origin: OpenOrigin) {
        if !revealMessages(room) { environment.open(room, origin) }
    }

    /// An assistive application pressed `room`'s row. False when the list no longer shows it.
    /// The selection runs on the main queue's next turn, once the press has answered: opening the conversation reloads
    /// the list's rows, and an element released while its press is still running answers the press as failed although
    /// the conversation opens.
    private func press(_ room: RoomId) -> Bool {
        if findingDirect {
            guard row(of: room) != nil else { return false }
            chooseDirectMatch(room)
            return true
        }
        guard row(of: room) != nil else {
            return false
        }
        // A row's own click (the first click into a window that was not key): its focus draws no keyboard ring.
        if let type = NSApplication.shared.currentEvent?.type, Self.pointerEvents.contains(type) {
            table.notePointerPress()
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let index = self.row(of: room) else { return }
                if self.table.selectedRow != index {
                    self.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                } else if self.selectionCovered || self.selectedRoom != room {
                    self.openConversation(room, .pointer)
                } else {
                    _ = self.revealMessages(room)
                }
            }
        }
        return true
    }

    /// A click on a row: a section header collapses or expands its section, the Add row opens its menu, a link opens its
    /// page, and a click on the conversation the arrows highlighted opens it (its selection did not change, so the
    /// selection change opened nothing).
    @objc private func rowClicked(_ sender: Any?) {
        let index = table.clickedRow
        if rows.indices.contains(index), case .add(let section) = rows[index] {
            openAddMenu(section)
            return
        }
        if rows.indices.contains(index), case .link(let link) = rows[index] {
            openLink(link)
            return
        }
        if rows.indices.contains(index), case .room(let item, let section) = rows[index] {
            guard item.id != selectedRoom || selectionCovered else {
                _ = revealMessages(item.id)
                return
            }
            let previousSection = selectedSection
            cursorRoom = nil
            selectedRoom = item.id
            selectedSection = section
            openConversation(item.id, .pointer)
            finishSelection(from: previousSection)
            return
        }
        guard rows.indices.contains(index), case .header(let header) = rows[index] else {
            return
        }
        if let event = NSApplication.shared.currentEvent, Self.pointerEvents.contains(event.type),
           !isOnFace(of: index, at: table.convert(event.locationInWindow, from: nil)) {
            return
        }
        activateSidebarHeader(header.section)
    }

    /// Applies the current default pointer gesture on either the table or the row's first-click path.
    private func activateSidebarHeader(_ section: SidebarSectionID) {
        let event = NSApp.currentEvent
        let gesture = ShortcutBindings.shared.pointerGesture(for: NavigationShortcuts.allSections)
        if let event, event.type == .leftMouseDown || event.type == .leftMouseUp,
            .click(MenuModifiers(event.modifierFlags)) == gesture
        {
            toggleAllSidebarSections(from: section)
        } else {
            toggle(section)
        }
    }

    /// Opens the Add row's menu under the row's pill, the card's trailing edge at the pill's, as Slack opens its Add
    /// channels menu; false when the list shows no such row or it has no menu. The row draws no hover while the card
    /// shows, and the hover is decided again when it closes, where the pointer is then.
    @discardableResult
    private func openAddMenu(_ section: SidebarSectionID) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == .add(section) }),
            let view = table.rowView(atRow: index, makeIfNecessary: true) as? SidebarAddRowView, let menu = rowMenu(.add(section))
        else {
            return false
        }
        let card = MenuCard.show(menu, from: view.menuAnchor, placement: .flushBelowTrailing, least: SidebarRowMetrics.addMenuWidth) {
            [weak self, weak view] _ in
            view?.menuShown = false
            self?.hover.recompute()
        }
        view.menuShown = card != nil
        return card != nil
    }

    /// Opens the gear's card under the gear, as Slack opens its sidebar header's gear menu.
    @objc private func showFilterMenu(_ sender: NSButton) {
        MenuCard.show(filterMenu(), from: sender, placement: .belowGlyph)
    }

    /// New Message does what ⌘N does. Its name is not the menu's `newMessage(_:)`: with focus in the list this controller
    /// is in the responder chain, so an action of that name sent up the chain would come back here for ever.
    @objc private func newMessageClicked(_ sender: Any?) {
        // Accessibility activation need not produce the mouse-up that normally dismisses the tip.
        if Tooltips.shared.target === header.newMessage { Tooltips.shared.dismiss() }
        FabricMenuAction.newMessage.send(from: (sender as? NSView) ?? header.newMessage)
    }

    /// The DMs view's Unread switch turns the Unread filter on or off.
    @objc private func toggleUnreadFilter(_ sender: Any?) {
        setFilter(SidebarFilter(unread: !filter.unread, tag: filter.tag))
    }

    /// Filter and sort's Unreads: the list shows only conversations with unread messages, under any chosen tag.
    @objc private func chooseUnreadsFilter(_ sender: Any?) {
        setFilter(SidebarFilter(unread: true, tag: filter.tag))
    }

    /// Filter and sort's All: the list shows every conversation, under any chosen tag.
    @objc private func chooseAllFilter(_ sender: Any?) {
        setFilter(SidebarFilter(unread: false, tag: filter.tag))
    }

    /// Chooses a tag filter, or turns it off when it is the chosen one.
    @objc private func chooseTagFilter(_ sender: NSMenuItem) {
        guard let tag = sender.representedObject as? String else {
            return
        }
        setFilter(SidebarFilter(unread: filter.unread, tag: filter.tag == tag ? nil : tag))
    }

    /// Wakes a frame when a pointer hold ends.
    private func scheduleHold(until instant: ContinuousClock.Instant) {
        guard case .idle = holdTimer else {
            return
        }
        holdTimer = .running
        let clock = environment.clock
        tasks.spawn { [weak self] in
            do {
                try await clock.sleep(until: instant)
            } catch {
                return
            }
            self?.holdTimer = .idle
            self?.requestFrame()
        }
    }

    /// Asks for one frame unless one is asked for.
    private func requestFrame() {
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        environment.scheduler.requestFrame(for: self)
    }

    /// Loads more rows when the viewport nears the end.
    private func scrolled() {
        swipe.close("the list scrolled")
        placeLoadingRows()
        hover.recompute()
        updateMentionsCapsule()
        loadMoreIfNeeded()
    }

    /// The user tags of the whole account, independent of whether the current space matches them.
    private var filterTags: [String] {
        model?.accountTags.map(\.displayName) ?? displayed.flatMap { $0.userTags.map(\.displayName) }
    }

    /// Records accessibility focus on a row.
    private func rowAccessibilityFocus(_ focus: RowFocus) {
        policy.accessibility = focus
        focusChanged()
    }
}

/// The table's data and row views.
extension RoomListViewController: NSTableViewDataSource, NSTableViewDelegate {
    /// The rows shown.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    /// A reused, configured room row or section header.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard rows.indices.contains(row) else {
            return nil
        }
        switch rows[row] {
        case .header(let header):
            let view =
                tableView.makeView(withIdentifier: SidebarSectionHeaderView.reuseIdentifier, owner: nil) as? SidebarSectionHeaderView ?? SidebarSectionHeaderView()
            view.sidebarPalette = sidebarPalette
            if view.caret.pause == nil {
                let clock = environment.clock
                view.caret.pause = { try await clock.sleep(until: clock.now().advanced(by: $0)) }
            }
            view.configure(header, listSize: environment.listSize)
            view.keyboardFocused = table.showsKeyboardRing && focusedMark == .header(header.section)
            view.onToggle = { [weak self] section in
                self?.activateSidebarHeader(section)
            }
            view.sectionMenu = { [weak self] header in
                self?.rowMenu(.header(header))
            }
            view.showHover(rows[row].id == hover.current)
            view.alphaValue = dragAlpha(of: rows[row])
            return view
        case .room(let item, _):
            let identifier = rowDensity == .standard ? RoomListRowView.previewReuseIdentifier : RoomListRowView.reuseIdentifier
            let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? RoomListRowView ?? RoomListRowView()
            if view.identifier != identifier { view.identifier = identifier }
            configure(view, with: item, at: row)
            view.heldSelected = heldSelection(for: rows[row].id)
            view.onAccessibilityFocus = { [weak self] focus in
                self?.rowAccessibilityFocus(focus)
            }
            let room = item.id
            view.onPress = { [weak self] in
                self?.press(room) ?? false
            }
            // VoiceOver's actions on the row are its context menu's items, read as the actions are asked for (3.4.5).
            let rowID = rows[row].id
            view.pressTarget.actions = { [weak self] in
                guard let self, let index = self.rows.firstIndex(where: { $0.id == rowID }) else {
                    return nil
                }
                return Self.customActions(of: self.rowMenu(self.rows[index]))
            }
            view.onMore = { [weak self, weak view] button in
                guard let self, let view else { return }
                openRowMenu(rowID, from: button, on: view)
            }
            // VoiceOver's Show Menu opens the card a right click opens, under the row.
            view.pressTarget.showMenu = { [weak self, weak view] in
                guard let self, let view else { return false }
                return self.showRowCard(rowID, from: view, placement: .belowLeading)
            }
            view.showHover(!findingDirect && rows[row].id == hover.current)
            view.keyboardFocused = holdsKeyboardCursor(row)
            view.alphaValue = dragAlpha(of: rows[row])
            return view
        case .add(let section):
            let view = tableView.makeView(withIdentifier: SidebarAddRowView.reuseIdentifier, owner: nil) as? SidebarAddRowView ?? SidebarAddRowView()
            view.sidebarPalette = sidebarPalette
            view.configure(section, listSize: environment.listSize)
            view.keyboardFocused = table.showsKeyboardRing && focusedMark == .add(section)
            view.onPress = { [weak self] in
                self?.openAddMenu(section) ?? false
            }
            view.showHover(rows[row].id == hover.current)
            view.alphaValue = dragAlpha(of: rows[row])
            return view
        case .link(let link):
            let view = tableView.makeView(withIdentifier: SidebarLinkRowView.reuseIdentifier, owner: nil) as? SidebarLinkRowView ?? SidebarLinkRowView()
            view.sidebarPalette = sidebarPalette
            view.configure(link, listSize: environment.listSize)
            view.badge = badge(of: link)
            view.current = link == currentLink
            view.windowKey = windowKey
            view.keyboardFocused = table.showsKeyboardRing && focusedMark == .link(link)
            view.onPress = { [weak self] in
                guard let self else { return false }
                openLink(link)
                return true
            }
            view.showHover(rows[row].id == hover.current)
            view.alphaValue = dragAlpha(of: rows[row])
            return view
        case .divider:
            let view = tableView.makeView(withIdentifier: SidebarDividerRowView.reuseIdentifier, owner: nil) as? SidebarDividerRowView ?? SidebarDividerRowView()
            view.sidebarPalette = sidebarPalette
            view.listSize = environment.listSize
            view.offersStar = offersFirstStar
            view.alphaValue = dragAlpha(of: rows[row])
            return view
        }
    }

    // MARK: Swipes (3.4.5)

    /// Applies a horizontal wheel phase at a row, using the same path for the live event and in-window input fixtures.
    package func trackSwipe(horizontal: CGFloat, phase: NSEvent.Phase, at index: Int) -> Bool {
        guard letsSwipe else { return false }
        return swipe.track(horizontal: horizontal, phase: phase, in: table, at: index,
                           actions: { swipeActions(forRow: $0, edge: $1) }, perform: { [weak self] kind, view in
            // A press on an action the strip shows performs it in a window that is not key too, as Slack's does (the
            // owner's report 6: a real click there did nothing, as `swipeActions(forRow:edge:)` offers no action
            // outside the key window); only starting a swipe needs the key window.
            guard let self else { return }
            let index = table.row(for: view)
            guard rows.indices.contains(index) else { return }
            rowSwipes(rows[index]).first { $0.kind == kind }?.perform()
        })
    }

    /// The native window must be key. A guarded test-copy input can prove the same path in its own background window.
    private var letsSwipe: Bool {
        guard let window = FormKit.window(of: table) else { return false }
        return window.isKeyWindow || SuiteDriverCommands.isDeliveringRowInput
    }

    /// The swipe actions of row `row` on `edge`: none unless the list's window is the key window, so a swipe over
    /// Fabric while another app is active neither reveals nor does anything (no receipt or leave from a gesture over a
    /// window the person has not brought forward).
    package func swipeActions(forRow row: Int, edge: NSTableView.RowActionEdge) -> [RowSwipe] {
        guard rows.indices.contains(row), letsSwipe else {
            return []
        }
        return rowSwipes(rows[row]).filter { $0.kind.edge == edge }
    }

    // MARK: Dragging between sections (3.4.7)

    /// The pasteboard item of a lifted row: its room's ID; nil for a row that may not move (an invitation, a knocked or
    /// held row, a header, any row of a guest). Starts the drag's look: the lifted row and the refusing sections at
    /// 50 percent.
    package func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard rows.indices.contains(row), SidebarDropRules.draggable(rows[row], mayMove: rowsMayMove()), case .room(let item, let section) = rows[row] else {
            return nil
        }
        beginDrag(SidebarDragSource(room: item.id, section: section, directness: item.directness))
        let pasted = NSPasteboardItem()
        pasted.setString(item.id.rawValue, forType: SidebarDragType.row)
        return pasted
    }

    /// The drag ended, dropped or not: its look goes.
    package func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finishDrag(cancelled: operation.isEmpty)
    }

    /// Whether the row may land where the pointer is: a move into a section that takes it, shown with that section's
    /// fill and, in an ordered section, the insertion line; nothing elsewhere.
    package func tableView(
        _ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard let proposal = dropProposal(info, row: row, operation: dropOperation) else {
            dropFeedback.hide()
            return []
        }
        tableView.setDropRow(proposal.tableRow, dropOperation: proposal.operation)
        dropFeedback.show(section: proposal.sectionRect, lineY: proposal.lineY, in: table)
        return .move
    }

    /// Drops the row: the window writes the tags of the drop.
    package func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        dropFeedback.hide()
        guard let proposal = dropProposal(info, row: row, operation: dropOperation) else {
            return false
        }
        onDrop(proposal.drop)
        return true
    }

    /// Opens a row's context menu from the More actions of its actions bar, under the bar with the card's trailing edge at
    /// the button's, as Slack's DMs list opens it; the bar stays while the menu shows. When the menu closes, the hover
    /// is decided again where the pointer is now, so the bar stays only over a row still under it.
    private func openRowMenu(_ rowID: SidebarRowID, from button: NSView, on view: RoomListRowView) {
        guard let index = rows.firstIndex(where: { $0.id == rowID }), let menu = rowMenu(rows[index]), let bar = view.actionsBoxInWindow else {
            return
        }
        let card = MenuCard.show(menu, from: button, placement: .belowBar(bar)) { [weak self, weak view] _ in
            self?.hover.recompute()
            view?.holdsActions = false
        }
        view.holdsActions = card != nil
    }

    /// Opens row `rowID`'s context menu as Slack's card from `anchor`; false where the row has no menu.
    private func showRowCard(_ rowID: SidebarRowID, from anchor: NSView, placement: MenuCard.Placement) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == rowID }), let menu = rowMenu(rows[index]) else {
            return false
        }
        return MenuCard.show(menu, from: anchor, placement: placement) != nil
    }

    /// The VoiceOver actions of a row's context menu: each item that acts, by its title, never a section heading; a
    /// submenu's items by "Submenu: Item".
    package static func customActions(of menu: NSMenu?) -> [NSAccessibilityCustomAction]? {
        guard let menu else {
            return nil
        }
        var actions: [NSAccessibilityCustomAction] = []
        func add(_ menu: NSMenu, prefix: String) {
            for (index, item) in menu.items.enumerated() where !item.isSeparatorItem && !item.isHidden && item.identifier != MenuCard.heading {
                if let submenu = item.submenu {
                    add(submenu, prefix: prefix + item.title + ": ")
                    continue
                }
                actions.append(
                    NSAccessibilityCustomAction(name: prefix + item.title) {
                        menu.performActionForItem(at: index)
                        return true
                    })
            }
        }
        add(menu, prefix: "")
        return actions.isEmpty ? nil : actions
    }

    /// Rows have no cell views.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        nil
    }

    /// A row's height: a lookup in the cache by row kind (3.4.1), never layout work.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        statistics.heightLookups += 1
        guard rows.indices.contains(row) else {
            return rowDensity.rowHeight(environment.listSize)
        }
        switch rows[row] {
        case .header(let header):
            return heights.height(of: header.first ? .firstHeader : .header, density: rowDensity, listSize: environment.listSize)
        case .room(let item, _):
            if rowDensity == .compact, item.section == .invites {
                return RoomListRowView.invitationHeight(environment.listSize)
            }
            // Keep one line for the latest message throughout Find. An incoming
            // sentence must not move a different match under the pointer.
            let lines = findingDirect ? 1 : previewLines.lines(of: item.id) ?? 0
            return heights.height(of: .room, density: rowDensity, listSize: environment.listSize, previewLines: lines,
                nameLines: previewLines.nameLines(of: item.id) ?? 1)
        case .add:
            return heights.height(of: .add, density: rowDensity, listSize: environment.listSize)
        case .link:
            return heights.height(of: .link, density: rowDensity, listSize: environment.listSize)
        case .divider:
            return heights.height(of: .divider, density: rowDensity, listSize: environment.listSize)
        }
    }

    /// Section headers are never selected: a click collapses them, and Up and Down put the keyboard cursor on them
    /// without selecting them (`step(_:)`); any other selecting key moves past them.
    package func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        Self.selection(proposing: proposed, rows: rows, selected: tableView.selectedRowIndexes, during: NSApplication.shared.currentEvent?.type)
    }

    /// Every event of a pointer press, its press, drag and release: the table's click tracking proposes a header on any
    /// of them, and none may move the selection off the open conversation (B-111).
    private static let pointerEvents: Set<NSEvent.EventType> = [
        .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseDragged, .rightMouseUp,
        .otherMouseDown, .otherMouseDragged, .otherMouseUp,
    ]

    /// The selection the table takes for `proposed` during an `event` of that type: a room's row as proposed; for a
    /// header, the current `selected` rows when a pointer press proposed it (the press only folds the section), else the
    /// nearest room past the header in the key's direction.
    package static func selection(proposing proposed: IndexSet, rows: [SidebarRow], selected: IndexSet, during event: NSEvent.EventType?) -> IndexSet {
        guard let index = proposed.first, rows.indices.contains(index), rows[index].item == nil else {
            return proposed
        }
        if let event, pointerEvents.contains(event) {
            return selected
        }
        let forward = index > (selected.first ?? -1)
        let candidates = forward ? Array(rows.indices.suffix(from: index + 1)) : Array(rows.indices.prefix(index).reversed())
        return candidates.first { rows[$0].item != nil }.map { IndexSet(integer: $0) } ?? selected
    }

    /// The type-select string of a row: its title; headers take none.
    package func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard rows.indices.contains(row), let item = rows[row].item else {
            return nil
        }
        return RoomListText.title(item.title, locale: environment.locale)
    }

    /// A user's selection opens the room, saying whether the pointer or the keyboard chose it (which decides where
    /// keyboard focus goes, ES 1.8.7).
    package func tableViewSelectionDidChange(_ notification: Notification) {
        swipe.close("the selection changed")
        let index = table.selectedRow
        guard case .idle = restoringSelection, rows.indices.contains(index), case .room(let item, let section) = rows[index] else {
            showKeyboardFocus()
            return
        }
        // A selection no key made (a click, the pointer's first click, an assistive app's choice) draws no keyboard
        // ring until a key moves the cursor (C33).
        if !table.isMovingKeyboardCursor {
            table.notePointerPress()
        }
        if table.isMovingKeyboardCursor {
            // An arrow moves the highlight only: nothing opens, so nothing is marked read or receipted.
            cursorRoom = item.id == selectedRoom && section == selectedSection ? nil : (item.id, section)
            focus(nil)
            showKeyboardFocus()
            return
        }
        cursorRoom = nil
        showKeyboardFocus()
        let previousSection = selectedSection
        selectedRoom = item.id
        selectedSection = section
        focus(nil)
        openConversation(item.id, .pointer)
        finishSelection(from: previousSection)
    }
}

/// Reads and saves the account's stable disclosure keys, by sidebar scope.
@MainActor
package struct SidebarDisclosureMemory {
    /// The stored keys, nil when the user has no choice for the scope yet.
    let load: (String) -> [String]?
    /// The complete replacement keys for one scope, including an explicitly expanded scope.
    let save: (String, [String]) -> Void

    /// Binds the sidebar to the window's own persistence.
    package init(load: @escaping (String) -> [String]?, save: @escaping (String, [String]) -> Void) {
        self.load = load
        self.save = save
    }
}

/// The kinds of rows the list's heights differ by.
nonisolated package enum RowHeightKind: Sendable, Hashable {
    /// A conversation.
    case room
    /// The first section's header.
    case firstHeader
    /// Every other section's header, with the gap above it.
    case header
    /// The rooms section's Add row.
    case add
    /// A link atop the Home list.
    case link
    /// The rule under the links.
    case divider
}

/// The row heights by kind, density and list size, computed once each (3.4.1: the height method is a lookup).
nonisolated package struct RowHeightCache: Sendable {
    /// The heights computed so far.
    private var heights: [Key: CGFloat] = [:]
    /// How many heights were computed rather than looked up (tests and diagnostics).
    package private(set) var computed = 0

    /// An empty cache.
    package init() {}

    /// The height of `kind` at `density` and `listSize`; a standard conversation row's also by the lines its preview
    /// takes.
    package mutating func height(of kind: RowHeightKind, density: RoomListDensity, listSize: ListSize, previewLines: Int = 0, nameLines: Int = 1) -> CGFloat {
        let standard = kind == .room && density == .standard
        let lines = standard ? min(max(previewLines, 0), 2) : 0
        let names = standard ? max(nameLines, 1) : 1
        let key = Key(kind: kind, density: density, listSize: listSize, previewLines: lines, nameLines: names)
        if let height = heights[key] {
            return height
        }
        computed += 1
        let height: CGFloat =
            switch kind {
            case .room: density.rowHeight(listSize, previewLines: lines, nameLines: names)
            case .firstHeader: SidebarSectionHeaderView.height(first: true, listSize: listSize)
            case .header: SidebarSectionHeaderView.height(first: false, listSize: listSize)
            case .add, .link: RoomListDensity.compact.rowHeight(listSize)
            case .divider: SidebarRowMetrics.dividerHeight
            }
        heights[key] = height
        return height
    }

    /// A cache key.
    private struct Key: Hashable {
        /// The row kind.
        let kind: RowHeightKind
        /// The density.
        let density: RoomListDensity
        /// The list size.
        let listSize: ListSize
        /// A standard conversation row's preview lines; 0 for every other row.
        let previewLines: Int
        /// A standard conversation row's name lines; 1 for every other row.
        let nameLines: Int
    }
}

/// The lines a row's name took in its own layout, at the list width and for the title it was laid out with.
private struct NameLineReport: Equatable {
    /// The list's text width.
    let width: CGFloat
    /// The conversation's title.
    let title: String
    /// The name's lines.
    let lines: Int
}

/// The lines each standard row's preview lays out on at one width (`PreviewLines.count`), by room; empty
/// for compact rows, which have no preview.
///
/// Each preview is typeset once for its text: its one-line width is kept, and the lines at any width are read from it
/// (one line when it fits, two when it does not), so a width change, a live drag of the divider included, typesets
/// nothing. Only a preview within a point of the width is typeset again at that width, so the count always agrees with
/// the row's own line break (`PreviewLines`). A list update typesets only the previews whose text changed.
nonisolated package struct PreviewLineCounts: Sendable, Equatable {
    /// The width the first line was measured at.
    package let width: CGFloat
    /// The lines by room, with the preview text they were measured for; kept through compact rows, which show no
    /// preview, so the DMs view's standard rows find them again.
    private var counts: [RoomId: MeasuredPreview]
    /// Whether the rows are standard: compact rows have no preview lines.
    private let standard: Bool
    /// How many previews this build typeset rather than took from the earlier one (tests read it back).
    package let typeset: Int

    /// No rows measured.
    package init() {
        width = -1
        counts = [:]
        standard = false
        typeset = 0
    }

    /// The conversation rows of `rows` measured at `width` when `density` is standard, reusing `earlier`'s one-line
    /// width for a preview whose text it measured, at any width; nothing at compact density.
    package init(
        measuring rows: [SidebarRow], density: RoomListDensity, width: CGFloat, earlier: PreviewLineCounts = PreviewLineCounts(),
        nameLines: (RoomListItem) -> Int = { _ in 1 }
    ) {
        self.width = width
        standard = density == .standard
        guard standard else {
            counts = earlier.counts
            typeset = 0
            return
        }
        let font = FabricFont.font(size: StandardRowGeometry.previewSize, weight: .regular, design: .standard)
        var counts: [RoomId: MeasuredPreview] = [:]
        var typeset = 0
        for row in rows {
            guard let item = row.item, counts[item.id] == nil else {
                continue
            }
            let text = RoomListText.preview(item.preview)
            let names = nameLines(item)
            if case .exchange = item.preview {
                counts[item.id] = MeasuredPreview(text: text, extent: .infinity, width: width, lines: 2, nameLines: names)
                continue
            }
            let known = earlier.counts[item.id].flatMap { $0.text == text ? $0 : nil }
            if let known, known.width == width {
                counts[item.id] = MeasuredPreview(text: text, extent: known.extent, width: width, lines: known.lines, nameLines: names)
                continue
            }
            let extent: CGFloat
            if let known {
                extent = known.extent
            } else {
                extent = PreviewLines.extent(text, font: font)
                typeset += 1
            }
            let lines: Int
            if let decided = StandardRowGeometry.previewLines(extent: extent, isEmpty: text.isEmpty, width: width) {
                lines = decided
            } else {
                lines = PreviewLines.count(text, font: font, width: width)
                typeset += 1
            }
            counts[item.id] = MeasuredPreview(text: text, extent: extent, width: width, lines: lines, nameLines: names)
        }
        self.counts = counts
        self.typeset = typeset
    }

    /// The lines `room`'s preview takes, nil when the room was not measured or the rows are compact.
    package func lines(of room: RoomId) -> Int? {
        standard ? counts[room]?.lines : nil
    }

    /// The lines `room`'s name wraps onto, nil when the room was not measured or the rows are compact.
    package func nameLines(of room: RoomId) -> Int? {
        standard ? counts[room]?.nameLines : nil
    }

    /// Records a laid-out title without measuring the other rows.
    mutating func updateNameLines(_ lines: Int, of room: RoomId) -> Bool {
        guard standard, let before = counts[room]?.nameLines, before != lines else { return false }
        counts[room]?.nameLines = lines
        return true
    }

    /// Whether `room`'s row is measured at another height than in `earlier`, which measured it.
    func resized(_ room: RoomId, since earlier: PreviewLineCounts) -> Bool {
        guard let before = earlier.lines(of: room) else {
            return false
        }
        return before != lines(of: room) || earlier.nameLines(of: room) != nameLines(of: room)
    }

    /// A preview, its one-line width and the lines it takes at the width it was last read at.
    private struct MeasuredPreview: Sendable, Equatable {
        /// The preview's text.
        let text: String
        /// Its width on one line, trailing white space aside.
        let extent: CGFloat
        /// The width `lines` holds for.
        let width: CGFloat
        /// Its lines.
        let lines: Int
        /// The lines the room's name wraps onto.
        var nameLines: Int
    }
}

/// The window-wide services of the room list.
package struct RoomListEnvironment {
    /// Where frames come from.
    package let scheduler: any FrameScheduling
    /// The window's live display settings.
    package let options: DisplayOptionsSource
    /// The continuous clock pointer holds are measured on.
    package let clock: any InstantClock
    /// Accessibility notifications.
    package let poster: any AccessibilityPosting
    /// The locale texts are formatted in.
    package let locale: Locale
    /// The density of the Home list's rows: compact in the app (3.4.4).
    package let density: RoomListDensity
    /// The system's sidebar size.
    package let listSize: ListSize
    /// Opens a room chosen in the list.
    package let open: (RoomId, OpenOrigin) -> Void
    /// The rooms' avatar images.
    package let avatars: any RoomAvatarImages
    /// The wall-clock time standard rows' times are relative to.
    package let now: () -> Date
    /// How standard rows format their times.
    package let timeStyle: RelativeTimeStyle

    /// An environment from its parts.
    package init(
        scheduler: any FrameScheduling, clock: any InstantClock, poster: any AccessibilityPosting, locale: Locale, density: RoomListDensity,
        listSize: ListSize = .medium, avatars: any RoomAvatarImages, now: @escaping () -> Date = Date.init,
        options: DisplayOptionsSource = .shared, open: @escaping (RoomId, OpenOrigin) -> Void
    ) {
        self.scheduler = scheduler
        self.options = options
        self.clock = clock
        self.poster = poster
        self.locale = locale
        self.density = density
        self.listSize = listSize
        self.avatars = avatars
        self.now = now
        self.open = open
        timeStyle = RelativeTimeStyle(formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: locale))
    }
}

/// How a room was chosen.
nonisolated package enum OpenOrigin: Sendable, Equatable {
    /// A pointer click: focus moves to the room's composer.
    case pointer
    /// The keyboard explicitly opened a conversation: focus moves to its composer.
    case keyboard
    /// The user moved the list cursor: the visible conversation follows while the list keeps the keyboard.
    case selection
}

/// Counts of one room list view, so tests check the reorder rules with numbers.
nonisolated package struct RoomListViewStatistics: Sendable, Equatable {
    /// Updates applied to the table.
    package var applications = 0
    /// Updates that applied waiting moves.
    package var reorders = 0
    /// "Room list updated" announcements.
    package var updateAnnouncements = 0
    /// Row heights the table asked for.
    package var heightLookups = 0
    /// Rows whose height the list told the table changed after an update.
    package var heightNotes = 0
    /// Previews the list typeset to count their lines, over its life.
    package var previewsTypeset = 0
}

/// Moves that wait to apply.
nonisolated private enum PendingMoves {
    /// None.
    case none
    /// Held for the pointer since this instant.
    case held(since: ContinuousClock.Instant)
    /// Frozen by focus since this instant.
    case frozen(since: ContinuousClock.Instant)

    /// When the moves became pending.
    var since: ContinuousClock.Instant? {
        switch self {
        case .none: nil
        case .held(let since), .frozen(let since): since
        }
    }
}

/// Whether the user asked for the list's current order.
nonisolated private enum RefreshRequest {
    /// No.
    case none
    /// Yes: the next frame applies waiting moves.
    case requested
}

/// Whether the mentions capsule is in the list's view tree.
nonisolated private enum CapsulePlacement {
    /// Out of it: hidden.
    case detached
    /// In it: shown.
    case attached
}

/// Whether the controller restores the selection itself.
nonisolated private enum SelectionRestore {
    /// Selection changes are the user's.
    case idle
    /// The controller is restoring the selection after an update.
    case restoring
}

/// A drop the pointer proposes, as the list places it.
private struct SidebarDropProposal {
    /// The drop.
    let drop: SidebarDrop
    /// The table row and operation the table draws the drop at.
    let tableRow: Int
    /// `.above`, or `.on` a header.
    let operation: NSTableView.DropOperation
    /// The accepting section's rows, header to last row.
    let sectionRect: NSRect
    /// The insertion line's middle, in an ordered section.
    let lineY: CGFloat?
}

extension RoomListViewController {
    /// Starts a drag of `source`: the lifted row and every section that refuses it draw at 50 percent.
    package func beginDrag(_ source: SidebarDragSource) {
        dragSource = source
        let mayMove = rowsMayMove()
        refusingSections = Set(
            rows.compactMap { row -> SidebarSectionID? in
                guard case .header(let header) = row else {
                    return nil
                }
                return SidebarDropRules.accepts(header.section, from: source.section, directness: source.directness, mayMove: mayMove) ? nil : header.section
            })
        applyDragAlpha()
    }

    private func finishDrag(cancelled: Bool) {
        let source = dragSource
        endDrag()
        guard cancelled, let source, let index = rows.firstIndex(where: { $0.id == .room(source.room, source.section) }) else { return }
        FormKit.window(of: table)?.makeFirstResponder(table)
        cursorRoom = (source.room, source.section)
        restoreSelection()
        table.scrollRowToVisible(index)
    }

    /// Exercises native data-source validation using a private pasteboard in a suite window.
    private func localDrag(phase: String, row: Int) -> String? {
        switch phase {
        case "feedback": return dropFeedback.line.isHidden ? "hidden" : "line"
        case "begin":
            guard rows.indices.contains(row), tableView(table, pasteboardWriterForRow: row) != nil else { return nil }
            return dragSource?.room.rawValue
        case "move":
            guard rows.indices.contains(row), let source = dragSource, let window = FormKit.window(of: table) else { return nil }
            table.scrollRowToVisible(row)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString(source.room.rawValue, forType: SidebarDragType.row)
            let frame = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: frame.midX, y: frame.minY), to: nil)
            let info = SuiteDraggingInfo(pasteboard: board, files: 1, location: point, window: window, sequence: 1, source: table)
            let answer = tableView(table, validateDrop: info, proposedRow: row, proposedDropOperation: .above)
            return answer == .move ? "move" : "refused"
        case "cancel":
            guard dragSource != nil else { return nil }
            finishDrag(cancelled: true)
            return "cancelled"
        default: return nil
        }
    }

    /// Ends the drag: every row back to full strength, no drop look.
    package func endDrag() {
        if dragSource != nil { requestFrame() }
        dragSource = nil
        refusingSections = []
        dropFeedback.hide()
        applyDragAlpha()
    }

    /// The opacity of `row` while a drag is under way: 50 percent for the lifted row and for a refusing section's
    /// header, rows and Add row; full otherwise.
    fileprivate func dragAlpha(of row: SidebarRow) -> CGFloat {
        guard let source = dragSource else {
            return 1
        }
        switch row {
        case .header(let header):
            return refusingSections.contains(header.section) ? 0.5 : 1
        case .room(let item, let section):
            return refusingSections.contains(section) || (item.id == source.room && section == source.section) ? 0.5 : 1
        case .add(let section):
            return refusingSections.contains(section) ? 0.5 : 1
        case .link, .divider:
            return 1
        }
    }

    /// Only a local conversation drag in an unfiltered list can introduce
    /// Starred. Once it exists its own heading accepts the drop.
    private var offersFirstStar: Bool {
        dragSource != nil && !filter.isOn && !rows.contains { $0.id == .header(.favourites) }
    }

    /// Sets the opacity of every row view the table holds.
    private func applyDragAlpha() {
        table.enumerateAvailableRowViews { view, index in
            if rows.indices.contains(index) {
                view.alphaValue = dragAlpha(of: rows[index])
                if let divider = view as? SidebarDividerRowView { divider.offersStar = offersFirstStar }
            }
        }
    }

    /// Where a drop at table row `row` with `operation` lands, when it comes from this list's own drag and the
    /// section there takes it.
    private func dropProposal(_ info: any NSDraggingInfo, row: Int, operation: NSTableView.DropOperation) -> SidebarDropProposal? {
        guard let source = dragSource, (info.draggingSource as AnyObject?) === table,
            info.draggingPasteboard.string(forType: SidebarDragType.row) == source.room.rawValue,
            let landing = landing(row: row, operation: operation, lifted: source),
            SidebarDropRules.accepts(landing.section, from: source.section, directness: source.directness, mayMove: rowsMayMove())
        else {
            return nil
        }
        let members = rows.indices.filter {
            rows[$0].section == landing.section || ($0 == landing.tableRow && rows[$0] == .divider)
        }
        guard let first = members.first, let last = members.last else {
            return nil
        }
        let sectionRect = table.rect(ofRow: first).union(table.rect(ofRow: last))
        var lineY: CGFloat?
        if SidebarDropRules.isOrdered(landing.section) {
            switch landing.place {
            case .before(let room):
                lineY = rows.indices.first { rows[$0].id == .room(room, landing.section) }.map { table.rect(ofRow: $0).minY }
            case .end:
                // Draw the line below the last room. An empty section uses just its heading's fill.
                lineY = members.last { rows[$0].item != nil }.map { table.rect(ofRow: $0).maxY }
            }
        }
        return SidebarDropProposal(
            drop: SidebarDrop(room: source.room, source: source.section, target: landing.section, place: landing.place),
            tableRow: landing.tableRow, operation: landing.operation, sectionRect: sectionRect, lineY: lineY)
    }

    /// The section and place under a drop at table row `row`: on a header, that section's end; above a room's row,
    /// before it in its section (past the lifted row itself); on or above an Add row, its
    /// section's end; above a header or below the last row, the end of the section above; the rule offers a first star.
    private func landing(row: Int, operation: NSTableView.DropOperation, lifted: SidebarDragSource)
        -> (section: SidebarSectionID, place: SidebarDropPlace, tableRow: Int, operation: NSTableView.DropOperation)?
    {
        if rows.indices.contains(row), case .divider = rows[row], offersFirstStar {
            return (.favourites, .end, row, .on)
        }
        if operation == .on, rows.indices.contains(row), case .header(let header) = rows[row] {
            return (header.section, .end, row, .on)
        }
        if rows.indices.contains(row), case .add(let section) = rows[row] {
            return (section, .end, row, .above)
        }
        if rows.indices.contains(row), case .room(_, let section) = rows[row] {
            var next = row
            while rows.indices.contains(next), case .room(let item, let nextSection) = rows[next], nextSection == section {
                if item.id != lifted.room {
                    return (section, .before(item.id), row, .above)
                }
                next += 1
            }
            return (section, .end, row, .above)
        }
        let above = row - 1
        guard rows.indices.contains(above), let section = rows[above].section else {
            return nil
        }
        return (section, .end, row, .above)
    }
}

