package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricStore
package import FabricPresentation
package import FabricRichText
internal import FabricStrings
internal import FabricSync
package import FabricRuntime
package import FabricTextLayout
internal import SwiftUI

/// The timeline of one room or thread (ES 1.8.5): an `NSTableView` over a `TimelineModel`, updated at most once per
/// frame with anchored updates, with heights measured off the main actor before rows are inserted.
///
/// At a frame the controller reads the model's rows; when they differ from what the table shows it first makes sure
/// every text row has a cached height at the current width (measuring the missing ones off-main and coming back at a
/// later frame), then applies the difference inside one `beginUpdates`/`endUpdates`: the first fully visible row keeps
/// its offset, a view pinned to the live edge stays pinned, and a focused row whose view was replaced gets focus
/// back on its new view with `focusedUIElementChanged` (C93, attack R1-P16). After each update and each scroll it
/// reports the visible rows to the attention publisher, asks for history near the window's ends, prepares the lines
/// of the rows about to be drawn and moves media interest with the viewport.
///
/// ```swift
/// let timeline = TimelineViewController(environment: environment)
/// timeline.show(TimelineModel(context: context, room: room, thread: .main))
/// ```
package final class TimelineViewController: ProgrammaticViewController, FrameClient {
    /// The fraction of a screen from the window's ends at which history is asked for.
    package static let paginationDistance: CGFloat = 1.5
    /// The distance from the bottom within which the view counts as pinned to the live edge.
    package static let liveEdgeSlack: CGFloat = 2

    /// The window-wide services.
    package let environment: TimelineEnvironment
    /// The room pane or thread card hosts this timeline. It owns the controller.
    package weak var actions: (any TimelineActionHandling)?
    package var typing: (NSEvent) -> TypingDisposition = { _ in .notHandled }
    /// What the rows' animated pictures play by. Tests can supply fixed surroundings before making rows.
    package lazy var tileAnimations = environment.animationTime.map { time in
        TileAnimationContext(time: time, options: environment.options, surroundings: .system)
    }
    package let scrollView: NSScrollView = TimelineScrollView()
    /// The transcript's scroller, shown only while the person scrolls or rests the pointer on it (`TimelineScroller`).
    package let scroller = TimelineScroller(frame: .zero)
    /// Hides the scroller once the person stopped scrolling and the pointer left its strip.
    var scrollerHide: ModelTask?
    /// Whether the pointer rests on the scroller's strip.
    var pointerOnScroller = false
    /// The observation of the clip view's scrolling, ended with the controller.
    private var scrollObservation: NotificationObservation?
    /// The cell that answers for a row when the reused cell AppKit hands back is still placed in a row view
    /// (`tableView(_:viewFor:row:)`).
    private var standInCell: TimelineRowCell?
    /// Tracks live scrolls through the gesture and its momentum.
    private var liveScrollObservations: [NotificationObservation] = []
    /// Whether the person is scrolling the list now (a live scroll: a gesture, the wheel, the scroller).
    package internal(set) var isLiveScrolling = false
    package let table = TimelineTableView()
    /// Build each glass jump control only when this timeline has something to jump to.
    private(set) var jumpPills: [JumpPillKind: NewMessagesCapsule] = [:]
    /// The bar over the top of the transcript while the conversation has unread messages (R10): "12 new messages since
    /// 9:14 AM", which scrolls to the New line, and Mark as Read. It says what the unread-above pill says, which gives way
    /// to it.
    package let unreadBar = UnreadSinceBar()
    /// What the bar says while the model counts messages unread (R10), whether or not it shows now: it gives way while
    /// the list shows the top of its history, which it would cover.
    var barSince: UnreadSince?
    /// The day the bar's time is written for.
    var barToday: DayStamp?
    /// The transcript-coloured cover that clears the resting banner's backdrop.
    let unreadInkCover = UnreadBannerCoverView(fill: FabricColor.color(.cardBackground))
    /// Whole preceding rows clipped within the settled unread landing.
    private var unreadLandingRows: Range<Int>?
    /// The clip's top where the list last came to rest by the app's own placing (the conversation's opening, a jump to a
    /// search result or a link, the newest end it follows), while the person has not scrolled since; nil once they do.
    /// While the list stays there, the unread bar's band is kept clear of ink as at the landing at the New line (A41: a
    /// conversation opened from a search result rested at its newest messages with a line printing through the bar).
    var placedAt: CGFloat?
    /// Whether the New line is to be scrolled to as soon as an update shows it: the bar's words were clicked while the
    /// window did not hold it, and the window moves to the first unread message.
    var pendingNewLine = false
    /// Whether the reader reached the New line and which highlighted messages were visible, for the up pills.
    var jumpTracker = JumpPillTracker()
    /// The up pills shown.
    var abovePills = AbovePills.none
    /// How many messages arrived below while the list was away from the live end.
    var unseenBelow = 0
    /// Only additions to a loaded newest page count as arrivals. A thread's latest page has its own
    /// sequence and never reaches the main room's live edge.
    var shownNewestPageLoaded = false
    /// Whether the rows shown hold the timeline's newest rows (the live end, or a thread's newest reply), which a viewport
    /// at the last row follows.
    var shownHoldsNewest = false
    /// The space kept free under the newest row, for what floats over the bottom of the card: the call capsule's 36 pt
    /// and 8 pt (DESIGN.md 3.25.2). A view pinned to the newest row stays pinned when it changes.
    package var bottomInset: CGFloat = 0 {
        didSet {
            guard bottomInset != oldValue, isViewLoaded else {
                return
            }
            relayOutKeepingThePin()
        }
    }
    /// The card's one hover bar (DESIGN.md C51), over the hovered or keyboard-selected message.
    package let hoverBar = TimelineHoverBar()
    /// The sticky date pill over the top of the list (DESIGN C45): the topmost visible day's, once its divider scrolled
    /// above the top.
    package let stickyDate: DatePillView = TimelineDatePill.makeView()
    /// Applies an existing date jump in the window that owns this transcript.
    package var onDatePillJump: (DatePillJump, TimelineModel) -> Void = { _, _ in }
    /// The new room’s first-day actions, for the live timeline only.
    package var onIntroSetup: (IntroSetup, TimelineModel) -> Void = { _, _ in }
    /// The day dividers whose pills are replaced by the sticky pill or covered by the unread bar.
    private var hiddenDividerPills = Set<TimelineRowID>()
    /// A closed thread can still hold an unfinished reply. Update only affected
    /// links, without reloading the transcript or changing a message's height.
    package var draftDestinations: Set<TimelineKey> = [] {
        didSet {
            guard let key = model?.key, key.thread == .main else { return }
            for draft in draftDestinations.symmetricDifference(oldValue) where draft.account == key.account && draft.room == key.room {
                guard case .thread(let root) = draft.thread, let index = index(of: .item(.event(root))),
                    let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else { continue }
                row.repliesBar.hasDraft = draftDestinations.contains(draft)
            }
        }
    }

    private func hasReplyDraft(_ item: TimelineItem) -> Bool {
        guard !draftDestinations.isEmpty, let key = model?.key, key.thread == .main,
            let root = item.shownEvent else { return false }
        return draftDestinations.contains(TimelineKey(account: key.account, room: key.room, thread: .thread(root: root)))
    }
    /// The root of the thread open beside this conversation, whose row takes Slack's highlight while it is open; the
    /// window sets it as it opens and closes the thread card.
    package var openThreadRoot: EventId? {
        didSet {
            if openThreadRoot != oldValue, isViewLoaded {
                liveActionAnchor = nil
                retintThreadRoots(oldValue, openThreadRoot)
            }
        }
    }
    /// What of `openThreadRoot`'s row the conversation keeps in place while the thread panel opens or closes beside it
    /// and the row re-wraps: the thing the person acted on (DECISIONS, Motion rule 5; the owner's report of 2026-11-24).
    /// The window sets it as it opens a thread, and closing uses the same.
    package var openThreadAnchor = ThreadRootAnchor.top

    /// Brings `root`'s row into view once, its top at a third of the visible height, when no part of it is visible, so
    /// a thread opened by the keyboard or from elsewhere holds a message the person can see. Answers whether it moved.
    @discardableResult
    package func bringThreadRootIntoView(_ root: EventId) -> Bool {
        guard let index = displayed.firstIndex(where: { $0.id == .item(.event(root)) }) else {
            return false
        }
        let visible = scrollView.contentView.documentVisibleRect
        let rect = table.rect(ofRow: index)
        guard !rect.intersects(visible) else {
            return false
        }
        scroll(toY: rect.minY - visible.height / 3)
        return true
    }

    /// What the account has that could bring an unreadable message's key (this Mac verified or not, key storage or not),
    /// which the window sets from the account's security overview: those rows name the remedy at once.
    package var undecryptableRemedies = UndecryptableRemedies.unknown {
        didSet {
            if undecryptableRemedies != oldValue, isViewLoaded {
                requestFrame()
            }
        }
    }
    /// The account whose server publishes a usable support contact for resource-limited sends.
    package var accountWithServerSupport: AccountKey? {
        didSet {
            if accountWithServerSupport != oldValue, isViewLoaded {
                requestFrame()
            }
        }
    }
    /// Checks for published support when a shown message has a resource limit without an administrator link.
    package var requestServerSupport: (TimelineKey) -> Void = { _ in }
    /// The presence of the one-to-one conversation's person, which the intro marks after their name (C29); the window
    /// sets it from the header's presence as each report arrives.
    package var introPresence: PresenceMark? {
        didSet {
            if introPresence != oldValue, isViewLoaded {
                requestFrame()
            }
        }
    }
    /// The row the hover bar shows over, which survives a reload of the rows.
    var hoveredItem: TimelineRowID?
    /// What the pointer is over as the last enter or exit reported it (`pointerPlace(at:crossing:)`); nil until the
    /// pointer first crossed into the transcript.
    var pointerOver: PointerPlace?
    /// A control under this point disappeared. A different message cannot inherit the stationary hover.
    var displacedActionPoint: CGPoint?
    /// Only while someone is aiming at a message control, with new messages arriving below.
    /// A scroll, send, or navigation takes precedence over resuming at the bottom.
    var liveActionAnchor: (row: TimelineRowID, origin: CGFloat)?
    /// The picker is above the transcript, so a pointer inside it no longer identifies the message.
    var reactionPickerItem: TimelineRowID?
    /// Pending removal after the pointer leaves the row and action strip.
    var hoverExit: ModelTask?
    /// Briefly keep the action strip when a diagonal approach crosses the row boundary first.
    var hoverApproach: ModelTask?
    /// One settling interval for wheel and momentum events. Content updates alone never start it.
    var scrollHoverRest: ModelTask?
    /// Looks at the real cursor while the pointer is read as over the bar (`watchPointerOnBar`).
    var barWatch: ModelTask?
    /// What the in-app driver reads of the hover (`TranscriptHoverProbe`).
    let hoverProbe = TranscriptHoverProbe(frame: .zero)
    /// Where the pointer was last reported, which the hover is decided again from when the message menu card goes.
    var pointerReport: PointerReport?
    /// The row views that took a hover look, weakly: the ones the hover takes it from again, never every loaded row.
    let hoverLooks = NSHashTable<TimelineRowView>.weakObjects()
    /// What the bar's cells last followed the pointer at, so an unchanged bar costs no hit test.
    var barFollowed: BarFollow?
    /// Where the pointer is, in window coordinates, in place of the window's pointer: tests set it, as no test moves the
    /// real pointer.
    package var pointerSource: (() -> CGPoint?)?
    /// Shows a reactions list from the view it springs from in place of the popover (tests hold it, so no popover reaches
    /// the screen); nil shows the transient popover (`showReactionsPopover`).
    package var presentReactions: (@MainActor (ReactionsListController, NSView) -> Void)?
    /// The reactions list's popover, while it shows.
    var reactionsPopover: CardPopover?
    /// Keep the open list attached to its reactions as the room moves.
    weak var reactionsSource: NSView?
    /// The row whose message menu card shows (C65): it keeps its hover look and the bar, ⋮ pressed, until the card goes.
    package internal(set) var menuItem: TimelineRowID?
    /// The message menu card showing, if one is.
    var menuCard: MenuCard?
    /// The Seen by sheet showing, while it shows (owner R4).
    package var seenBySheet: SeenBySheetController? {
        seenBySheetShowing
    }
    /// The Seen by sheet showing (`presentSeenBy`).
    var seenBySheetShowing: SeenBySheetController?
    /// An optional status shortcut on the newest message the account sent.
    package var showsMessageReceipts = false {
        didSet { if oldValue != showsMessageReceipts, isViewLoaded { updateMessageReceipt() } }
    }
    lazy var messageReceipt = MessageReceiptIndicator { [weak self] in self?.openMessageReceiptReaders() }
    var messageReceiptTarget: MessageReceiptTarget?
    var messageReceiptRow: Int?
    weak var messageReceiptHost: TimelineRowView?
    /// Shows the Seen by sheet; nil presents it as a sheet over the timeline's window (tests hold it instead).
    package var showsSeenBy: ((SeenBySheetController) -> Void)?
    /// The row whose message menu card shows: the hover's (`menuItem`) or the thread card's root (⋯ in its header).
    var menuCardItem: TimelineRowID?
    /// The conversation (account, room and thread) the message menu card was opened in, while one shows.
    var menuCardTimeline: TimelineKey?
    /// The open message menu card's menu, which gains what the room's rules allow when they are read while it shows.
    var menuGrowth: MessageMenuGrowth?
    /// The rows a drag selection covers in order, the one it started in first, while it spans more than one (B-130).
    var spanningSelection: [TimelineRowID] = []
    /// Whether a selection drag is under way: the hover strip stays away until it ends.
    var selectionDragging = false
    /// A row's system context menu while it shows, which gains what the room's rules allow when they are read.
    var contextMenuGrowth: MessageMenuGrowth?
    /// Where the user read before a restyle showed the timeline again from nothing (`keepReadingPlace(of:)`).
    var keptReading: KeptReading?
    /// A reading place Go › Back asked to put back at the next first display of its conversation.
    var pendingPlace: ReadingPlace?

    /// The model and number of the last jump to date the transcript centred.
    var centredDateLanding: (model: ObjectIdentifier, number: UInt64)?
    /// The root a thread card was opened from, shown first until the thread window's first read gives the live root
    /// (DESIGN.md 3.9: "the root when held"); nil in the conversation card.
    package var threadRoot: TimelineItem? {
        didSet { requestFrame() }
    }
    /// The thread card can identify the question once it has left the viewport.
    var threadRootAboveViewport: ((Bool) -> Void)?
    /// Room above the first row inside the scroll view: the thread card's top band, which its rows scroll under as
    /// Slack's thread pane does.
    package var topInset: CGFloat = 0 {
        didSet {
            guard topInset != oldValue else { return }
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets = NSEdgeInsets(top: topInset, left: 0, bottom: 0, right: 0)
        }
    }
    /// The tasks the controller owns: layout and preparation jobs, media states.
    let tasks: ModelTasks
    package private(set) var model: TimelineModel?
    /// Whether the rows are reported to the attention publisher: not while another tab of the conversation card covers
    /// them (Threads, Pins or Files, DESIGN.md 3.7.3), when nothing of the timeline is on screen to be seen.
    package private(set) var attention = TimelineAttention.reported
    /// The rows the table shows.
    package internal(set) var displayed: [TimelineItem] = [] {
        didSet {
            readMarkerIndex = displayed.firstIndex { $0.id == .readMarker }
            dayRows = displayed.indices.filter { Self.isDaySeparator(displayed[$0]) }
            if readMarkerIndex == nil, !readMarkerLabel.isHidden { readMarkerLabel.isHidden = true }
            displayedChanged()
        }
    }
    private var readMarkerIndex: Int?
    /// The two dividers surrounding the viewport change far less often than its scroll position.
    private(set) var dayRows: [Int] = []
    private var measuredDay: (item: DaySeparatorItem, today: TranscriptToday, locale: Locale, width: CGFloat, layout: DatePillLayout)?
    /// The New label extends into both neighboring rows. It draws above the table inside the scroll clip.
    let readMarkerLabel = RowTextView()
    /// Hears that the rows shown changed (the composer's upload row reads the card's own uploads from them).
    package var displayedChanged: @MainActor () -> Void = {}
    /// One event identity per opened group, so a prepended page can extend a group without closing it.
    private var expandedActivityRuns: Set<TimelineRowID> = []
    /// The summary to hold in the viewport during the next disclosure change.
    var activityRunAnchor: TimelineRowID?
    package var visibleThreadsChanged: (@MainActor ([EventId]) -> Void)?
    private var reportedThreadRoots: [EventId] = []
    /// Hears that a media tile changed so mounted reply previews can read the delivered pixels.
    package var mediaTileChanged: @MainActor (TimelineRowID) -> Void = { _ in }
    /// The message edited in place over its row, if any (DESIGN.md C61).
    var inlineEdit: InlineEditPlacement?
    /// An unfinished edit belongs only to its account, room and thread. Never discard a typed edit for capacity.
    package internal(set) var parkedEdits: [TimelineKey: InlineEditor] = [:]
    /// The table height and footer geometry of each shown row.
    var rowMeasurements: [TimelineRowID: TimelineRowMeasurement] = [:]
    /// The people and rooms whose name the pills learned since the rows were last applied: the rows naming them read anew.
    var renamedPending: Set<PillName> = []
    /// The width heights were computed for.
    var heightsWidth = MeasuredWidth.none
    /// The rows laid out on the main actor at a width the heights were not computed for (the rows on screen during a
    /// live resize), with that width; emptied when the heights are computed for a width.
    var laidOutAt: [TimelineRowID: LayoutWidth] = [:]
    /// The text style the shown rows were measured and typeset in; a restyle of the shared text layout (the text size,
    /// light and dark) lays every shown row out again in the new one.
    package internal(set) var shownStyle: StyleRevision?
    /// History state, freshness, names and locale of the rows shown.
    var rowContext: TimelineRowContext

    /// The current day the rows shown were configured against, from the environment's day reader (tests and
    /// diagnostics): the replies bar and the day dividers say "today" from it.
    package var shownToday: TranscriptToday {
        rowContext.today
    }

    /// The room's power rules the rows shown were configured with (tests and diagnostics).
    package var shownRoomCapabilities: RowRoomCapabilities {
        rowContext.room
    }
    /// The account's calls that ring, connect or run, by room, which the window keeps: the shown room's row of that
    /// call's start draws as live (`huddles/038`).
    package var liveCalls: [RoomId: CallID] = [:] {
        didSet {
            if liveCalls != oldValue {
                requestFrame()
            }
        }
    }

    /// The row of the call under way among `rows` of the timeline of `key`: the row of the start of the room's call
    /// that rings, connects or runs, matched by its call ID; none while that start is not loaded, so an older call's
    /// start never draws as live.
    static func liveCall(among rows: [TimelineItem], key: TimelineKey, live: [RoomId: CallID]) -> TimelineRowID? {
        guard let call = live[key.room] else {
            return nil
        }
        return rows.last { item in
            if case .call(let row) = item.content {
                return row.call == call && TimelineRowMetrics.isCallStart(row)
            }
            return false
        }?.id
    }

    /// Whether a frame is asked for.
    var frameRequest = ControllerFrameRequest.idle
    /// The off-main measurement job.
    private var layoutJob: ModelTask?
    /// The off-main preparation job.
    var prepareJob = JobState.idle
    /// Which row holds keyboard or accessibility focus.
    var focus = TimelineFocus.none
    /// The rows at least half visible, with their instants.
    var visibility = TimelineVisibility()
    /// The number of the update shown; history is asked for at most once per update.
    var revision: UInt64 = 0
    /// Whether the list draws what its model's first read gave, since `show` handed it that model (`noteFirstRows`).
    package private(set) var showsFirstRows = false
    /// Called once the list draws its model's first rows after `show` handed it a new model.
    package var firstRowsShown: () -> Void = {}
    /// Called after every update so a switch from a preview can show the destination when it is ready.
    package var firstScreenChanged: () -> Void = {}

    /// Keep the preview until local rows and any visible introduction are ready. An older gap may
    /// need a server round trip. Its progress belongs above the new rows, with the composer usable.
    package var firstScreenReady: Bool {
        guard showsFirstRows else { return false }
        if table.rowsHeight >= scrollView.contentView.bounds.height { return true }
        return rowContext.intro != .unknown || !displayed.contains(where: Self.showsIntro)
    }
    /// Called when the list's count of message rows (`messageRowCount`) goes from none to some or from some to none, and
    /// once for the first rows after `show` handed it a new model, with the room and the count: the suite report's
    /// measure of how long a conversation takes to show its messages and whether shown messages vanish.
    package var messageRowsChanged: (RoomId, Int) -> Void = { _, _ in }
    /// Whether the transcript draws its load state now (`TranscriptLoadState`: the waiting line or the failure), in place
    /// of rows not read yet.
    package var drawsLoading: Bool {
        loadState.state != .hidden
    }
    /// The count of message rows last passed to `messageRowsChanged` for the model shown; nil before its first.
    private var reportedMessageRows: Int?
    /// The window edge whose button was pressed last, until the update that moves the window on keeps the reader's
    /// place by it (`restore`).
    var pressedEdge: WindowEdge?
    /// The rows of the newest events beyond a window that does not reach them that the list has counted, for the
    /// new-messages pill (`followNewestBeyond`).
    var countedBeyond: Set<TimelineRowID>?
    /// The update at which older history was last asked for.
    var olderAsked = AskedAt.never
    /// The update at which newer rows were last asked for.
    var newerAsked = AskedAt.never
    /// The model's window read (`TimelineModel.windowReads`) the table's rows were last drawn from; nil until a frame drew
    /// one. Older and newer rows are asked for only from a table that shows the model's last read (`askForHistory`).
    var drawnReads: UInt64?
    /// The event Show Original last brought into view and chose (a jump to a thread reply, a click on a Threads card's
    /// reply); tests read it, as the selection it makes may move on.
    package private(set) var originalShown: EventId?
    /// The event Show Original asked this timeline to bring into view while its rows did not hold it yet; each update
    /// looks for it again and asks for older rows until it shows or none are left.
    package private(set) var pendingOriginal: EventId?
    /// How the requested message should land once its rows have been read.
    private var originalLanding = OriginalLanding.selection
    /// A reply jump through the rows already in this transcript.
    var replyJumpScroll: ReplyJumpScroll?

    /// The row chosen with a key can belong to a page that has not arrived yet.
    enum KeyboardLanding {
        case event(EventId)
        case latest
    }
    var keyboardLanding: KeyboardLanding?
    /// The main conversation keeps its jump and count clear of the transcript.
    /// An embedded thread has no tab row and uses its own capsule.
    package var offerLatest: ((_ earlierPage: Bool, _ newMessages: Int) -> Void)?
    /// The main transcript can also use that row for unread messages and mentions above.
    package weak var earlierHeader: ConversationHeaderView?
    package var willJumpToLatest: (TimelineKey) -> Void = { _ in }
    /// Records a local quote jump before scrolling changes the reading position.
    package var willFollowOriginal: (EventId, TimelineKey) -> Void = { _, _ in }
    /// Called when Show Original's event cannot be brought into view, and why: the timeline reached the oldest row it
    /// can show without it, or the older rows could not be loaded (DESIGN 3.8.6 keeps the two apart).
    package var onOriginalUnreachable: (EventId, OriginalUnreachable) -> Void = { _, _ in }
    /// Told after every update the list applied, once its rows and scroll position are final for the frame: tests judge
    /// each update a person would see, not only the one standing when they look.
    package var onApplied: () -> Void = {}

    /// Lets the composer refresh progress after rows arrive or move through the viewport.
    var uploadVisibilityChanged: () -> Void = {}
    /// Told after the list took the end of one of its own history requests and asked for history again from where it
    /// stands: tests order what follows a request's end, as `onApplied` lets them follow each update.
    package var onHistoryRequestEnded: () -> Void = {}
    /// Where gaps inside the window are filled from: the account's pagination controller.
    var history: (any PaginationRequesting)?
    /// The timeline's own requests for the gaps of the window, by gap.
    var gapRequests: [HistoryGap: PaginationActivity] = [:]
    private var deferredLoadingGap: HistoryGap?
    private let openingGapDelay = ModelTasks()
    /// The update at which each gap's last request began: a gap is asked for again only once the rows changed since.
    var gapAsked: [HistoryGap: UInt64] = [:]
    /// Whether an update is being applied: the table's scrolls meanwhile pass through positions the update then leaves, so
    /// history is asked for only from the position it ends at.
    var applyingUpdate = false
    private var layingOutViewport = false
    private var viewportMovedDuringLayout = false
    private var outgoingPaneTimeline: TimelineModel?
    private var deferredPaneLayout = false
    /// Notices the list swapping between two sets of rows on its own, and holds its history requests (`ListLoopAlarm`).
    var loopAlarm = ListLoopAlarm()
    /// The guards that fired for the conversations this transcript showed, each once, in the order they first fired: the
    /// test windows fail a test in which one fired that it did not say it expects.
    package private(set) var alarms: [TranscriptAlarm] = []
    /// Whether the list is held for swapping between two sets of rows on its own (tests and diagnostics).
    package var historyHeld: Bool {
        loopAlarm.held
    }

    /// Records that `alarm` fired, once.
    func raise(_ alarm: TranscriptAlarm) {
        if !alarms.contains(alarm) {
            alarms.append(alarm)
        }
    }
    /// Whether rows with a repeated identity were reported for the timeline shown.
    var repeatedRowsReported = false
    /// The ring around the message list while F6 or Tab has just given it the keyboard and no message is chosen yet, so a
    /// keyboard user sees where the keyboard went (N28F-5); a chosen message's own ring replaces it.
    package let keyboardArrivalRing = KeyFocusRingView(radius: MessageRowMark.focusRadius)
    /// What the transcript says about the linked message it was opened at while that message is not on screen.
    private(set) var loadedJumpStatus: TimelineJumpStatusView?
    package var jumpStatus: TimelineJumpStatusView {
        if let loadedJumpStatus { return loadedJumpStatus }
        let status = TimelineJumpStatusView(retryTitle: L10n.timelineJumpTryAgain(), ink: FabricColor.color(.metaText))
        loadedJumpStatus = status
        status.retry.target = self
        status.retry.action = #selector(retryJump(_:))
        view.addSubview(status, positioned: .above, relativeTo: loadState)
        status.frame = loadState.frame
        return status
    }
    /// The loading line waiting out `jumpLoadingGrace` before it shows, if any.
    var jumpLoadingReveal: ModelTask?
    /// The root of `jumpLoadingReveal`, apart from `tasks` as `loadStateDelay` is: a wait on the window's clock is no work
    /// of the timeline's, and only the frame that shows the message ends it early, so a wait for the timeline's tasks to
    /// end before the next frame (a test's settle, on a clock it does not move) would wait for that frame forever.
    let jumpLoadingDelay: ModelTasks
    /// What the conversation's transcript says while it has no row to show: its messages loading, or why they could not
    /// be loaded, with Retry (`TranscriptLoadState`).
    package let loadState = TranscriptLoadStateView(
        font: FabricFont.font(.prefsDescription), ink: FabricColor.color(.fixed(.metaText)), arcInk: { _ in FabricColor.color(.fixed(.metaText)) })
    /// C38's clear first 150 ms before the waiting line shows.
    let loadStateDelay = ModelTasks()
    /// The load state the transcript's model asks for, which `loadState` shows once its delay has passed.
    var wantedLoadState = TranscriptLoadState.hidden
    /// Whether this opening may show the waiting indicator while its first rows arrive.
    var showsOpeningIndicator = true
    /// Keep a standalone introduction complete when the bar shows a refusal or another decision.
    package var inviterAtActions: UserId? {
        didSet {
            if inviterAtActions != oldValue, model != nil { requestFrame() }
        }
    }
    /// Whether messages the model cannot bring itself may still arrive (the account is a member and sync delivers them):
    /// the host turns it off while the conversation shows an invitation or another standing in place of its composer,
    /// so a transcript with nothing to bring does not say it is loading.
    package var expectsArrivals = true {
        didSet {
            if expectsArrivals != oldValue {
                updateLoadStateForArrivals()
            }
        }
    }
    /// Says again what the transcript is waiting for, once whether messages may still arrive has changed.
    private func updateLoadStateForArrivals() {
        if let model {
            updateLoadState(of: model)
        }
    }
    /// The custom rotors, retained for the table.
    var rotorSet: TimelineRotors?
    /// Counts for tests and diagnostics.
    package internal(set) var statistics = TimelineViewStatistics()
    /// The Seen by section of the message menu open now, whose people take their pictures as they arrive.
    weak var openReceipts: MessageMenuReceipts?
    /// The hovered message's readers, read when the hover lands so its menu opens with Seen by already filled in.
    var hoverReaders: (event: EventId, seen: SeenBy)?
    /// The search result this timeline was opened at (3.6.5): its row flashes, then rests, its matched words marked.
    package internal(set) var searchJump: TimelineSearchJump?
    /// The number of the jump shown, so a flash that ends after another result was chosen changes nothing.
    var jumpNumber: UInt64 = 0

    /// A controller over the window's services.
    package init(environment: TimelineEnvironment) {
        self.environment = environment
        tasks = ModelTasks(taskActivity: environment.taskActivity)
        jumpLoadingDelay = ModelTasks(taskActivity: environment.taskActivity)
        rowContext = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: environment.textLayout.mentionNames, locale: environment.locale)
        super.init()
        environment.publisher.observeAttendance { [weak self] _ in
            self?.readingChanged()
        }
    }

    /// Whether the person may be reading the shown timeline: the window attended and no other tab over the transcript.
    var mayBeRead: Bool {
        environment.publisher.isAttended && attention == .reported
    }

    /// Tells the shown model whether the person may be reading it, so its New line holds only then (R10).
    private func readingChanged() {
        if !mayBeRead { environment.announcer.reset() }
        model?.windowReading(mayBeRead)
    }

    /// Builds the scroll view, the table and the pill.
    package override func loadView() {
        // Short conversations grow up from the box. A thread grows down from the question
        // under its header, keeping both the question and the reply control stationary.
        let clip = TimelineClipView()
        if environment.slot == .conversation {
            clip.rowsHeight = { [weak table] in
                guard let table, table.numberOfRows > 0 else { return nil }
                return table.rowsHeight
            }
        }
        scrollView.contentView = clip
        scrollView.hasVerticalScroller = true
        scrollView.verticalScroller = scroller
        scrollView.autohidesScrollers = true
        scrollView.scrollerInsets.top = TimelineScrollView.trackTop
        if let personal = scrollView as? TimelineScrollView {
            personal.personScrolled = { [weak self] points in
                self?.showScrollerForPerson()
                self?.pausePointerHoverWhileScrolling()
                if points != 0 { self?.askForHistory(scrollingBy: points) }
            }
            personal.pointerOnStrip = { [weak self] inside in
                guard let self else {
                    return
                }
                self.pointerOnScroller = inside
                if inside {
                    self.showScrollerForPerson()
                } else if self.scroller.showsForPerson {
                    self.hideScrollerAfterRest()
                }
            }
        }
        scrollView.drawsBackground = false
        scrollView.documentView = table
        readMarkerLabel.takesPointer = false
        readMarkerLabel.isHidden = true
        clip.addSubview(readMarkerLabel, positioned: .above, relativeTo: table)
        scrollView.contentView.postsBoundsChangedNotifications = true
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(L10n.timelineLabel())
        let rotors = TimelineRotors(timeline: self)
        rotorSet = rotors
        table.setAccessibilityCustomRotors(rotors.rotors)
        table.onTyping = { [weak self] event in
            self?.typing(event) ?? .notHandled
        }
        table.onSelectionKey = { [weak self] key in
            self?.selectionKey(key) ?? false
        }
        table.onInitialMessageKey = { [weak self, weak table = table] event in
            guard let table, ShellWindow.holding(table) != nil else { return false }
            return self?.enterByNavigationKey(event) ?? false
        }
        environment.media?.onTile = { [weak self] row, tile in
            self?.tileArrived(tile, for: row)
        }
        environment.people?.onPhoto = { [weak self] photo in
            self?.photoArrived(photo)
        }
        environment.previews?.onCards = { [weak self] row in
            self?.previewsChanged(for: row)
        }
        unreadBar.jump.target = self
        unreadBar.jump.action = #selector(jumpToNewLine(_:))
        unreadBar.markRead.target = self
        unreadBar.markRead.action = #selector(markConversationRead(_:))
        unreadBar.isHidden = true
        table.onEscape = { [weak self] in
            self?.escapeMarksRead() ?? false
        }
        table.onRowViewsKeepLeaving = { [weak self] in
            self?.raise(.rowViewsKeepLeaving)
        }
        table.onReadingScroll = { [weak self] in
            self?.replyJumpScroll = nil
            self?.placedAt = nil
            self?.model?.keepOpeningPosition()
        }
        table.onKeyboardFocus = { [weak self] focus in
            self?.keyboardFocusChanged(focus)
        }
        let container = TimelineResizeHost()
        container.onEndLiveResize = { [weak self] in
            self?.requestFrame()
        }
        container.addSubview(scrollView)
        keyboardArrivalRing.isHidden = true
        keyboardArrivalRing.setAccessibilityElement(false)
        container.addSubview(keyboardArrivalRing)
        unreadInkCover.isHidden = true
        container.addSubview(unreadInkCover)
        DatePillView.defaultMenuPresenter = Self.cardMenuPresenter
        stickyDate.menuSource = { [weak self] in self?.datePillActions() ?? [] }
        stickyDate.didCloseMenu = { [weak self] in self?.placeStickyDate() }
        container.addSubview(stickyDate)
        container.addSubview(loadState)
        installHoverBar(in: container)
        hoverProbe.timeline = self
        container.addSubview(hoverProbe)
        view = container
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scrollView.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.scrolled()
        }
        liveScrollObservations = [(NSScrollView.willStartLiveScrollNotification, true), (NSScrollView.didEndLiveScrollNotification, false)].map {
            name, scrolling in
            NotificationObservation(center: .default, names: [name], object: scrollView, delivery: .duringPost) { [weak self] in
                self?.liveScrollChanged(scrolling: scrolling)
            }
        }
    }

    /// A live gesture takes control from any automatic message landing.
    private func liveScrollChanged(scrolling: Bool) {
        isLiveScrolling = scrolling
        pausePointerHoverWhileScrolling()
        if scrolling {
            replyJumpScroll = nil
            placedAt = nil
            model?.keepOpeningPosition()
            loopAlarm.personActed()
        }
        placeUnreadLandingCover()
        placeStickyDate()
    }

    /// Frames the scroll view and the pill, and re-measures when the width changed. A list pinned to the newest message
    /// stays pinned when its height changes (the composer below it grows or shrinks, the window resizes), so the last
    /// message stays in view above the composer and new messages keep being followed.
    package override func viewDidLayout() {
        super.viewDidLayout()
        if let outgoingPaneTimeline, outgoingPaneTimeline === model {
            deferredPaneLayout = true
            return
        }
        guard !layingOutViewport else { return }
        deferredPaneLayout = false
        layingOutViewport = true
        let bounds = view.bounds
        let inset = min(bottomInset, bounds.height)
        let banner = unreadBannerSpace
        let frame = NSRect(x: bounds.minX, y: bounds.minY + inset, width: bounds.width, height: max(0, bounds.height - inset - banner))
        let resized = scrollView.frame.size != frame.size
        let pinned = resized && isPinnedToLiveEdge
        let keepActivity = pinned && readingPastIntro
        scrollView.frame = frame
        keyboardArrivalRing.frame = frame
        loadedJumpStatus?.frame = frame
        loadState.frame = frame
        if pinned {
            scrollView.tile()
            scrollToLiveEdge(keepingLastRow: keepActivity)
        }
        layoutJumpPill()
        placeStickyDate()
        if displayed.isEmpty, model != nil {
            requestFrame()
        } else if resized, case .known(let intro) = rowContext.intro, !intro.setup.isEmpty, intro.setupViewportHeight != frame.height {
            requestFrame()
        }
        widthMayHaveChanged()
        // The inline field caps its height against this viewport, even when only the height changed.
        if resized, inlineEdit != nil { applyInlineEditHeight(pinned: pinned, revealsEditor: false) }
        placeHoverBar()
        placeMessageReceipt()
        if resized { fitReactionsPopover() }
        layingOutViewport = false
        if viewportMovedDuringLayout {
            viewportMovedDuringLayout = false
            scrolled()
        } else if resized, !applyingUpdate, !displayed.isEmpty {
            if hoveredItem != nil { pointerRested() }
            // Rows a list that is not pinned to its newest row shows when it grows (a thread card opening) become visible
            // here, not by a scroll: their text is prepared and their media asked for now, so none shows an empty body.
            viewportChanged()
        }
    }

    /// A sidebar change can move the divider and replace the conversation in the same turn. Lay out the final
    /// transcript once. If the conversation stays, its existing rows still reflow before the window draws.
    package func changingPane(_ change: () -> Void) {
        guard outgoingPaneTimeline == nil, let model else {
            change()
            return
        }
        outgoingPaneTimeline = model
        change()
        outgoingPaneTimeline = nil
        finishPaneLayout()
    }

    private func finishPaneLayout() {
        guard deferredPaneLayout, !view.isHiddenOrHasHiddenAncestor else { return }
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
    }

    /// Lays the scroll view out again for a new bottom inset; a view pinned to the newest row stays pinned.
    private func relayOutKeepingThePin() {
        let pinned = isPinnedToLiveEdge
        let keepActivity = pinned && readingPastIntro
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        if pinned {
            scrollToLiveEdge(keepingLastRow: keepActivity)
        }
    }

    /// Shows `model`'s timeline, replacing the one shown (whose media interest is released at once); a warm room's rows
    /// show at the next frame. Gaps inside the window (the model itself fills the one at its top) are filled through
    /// `history`, the account's pagination controller.
    package func show(_ model: TimelineModel, history: any PaginationRequesting, showsOpeningIndicator: Bool = true) {
        let replaced = self.model !== model
        if self.model?.key != model.key { environment.announcer.reset() }
        if let open = menuCardTimeline, open != model.key {
            // A message's menu belongs to its conversation: none stays open over the next one (its items would act there).
            closeMenuCard()
        }
        if replaced, let sheet = seenBySheetShowing {
            // So does its Seen by sheet.
            dismissSeenBy(sheet)
        }
        if replaced {
            // And its reactions list.
            closeReactions()
            clearMessageReceipt()
        }
        self.model = model
        self.history = history
        if replaced {
            model.prepareForDisplay { [weak self, weak model] output in
                guard let self, let model, self.model === model else { return }
                await self.prepareIncomingText(output, in: model)
            }
            layoutJob?.cancel()
            layoutJob = nil
            expandedActivityRuns.removeAll()
            activityRunAnchor = nil
            self.showsOpeningIndicator = showsOpeningIndicator
            wantedLoadState = .hidden
            loadStateDelay.cancelAll()
            loadState.hide()
            openingGapDelay.cancelAll()
            deferredLoadingGap = nil
            resetScrollHover()
            stickyDate.show(.hidden)
            // A loading line waiting to show belongs to the timeline replaced, and so does a saved edit's editor waiting
            // for its row.
            jumpLoadingReveal?.cancel()
            jumpLoadingReveal = nil
            dropSavedInlineEdit()
            reportedMessageRows = nil
            showsFirstRows = false
            environment.media?.releaseAll()
            environment.inlineImages?.releaseAll()
            environment.people?.releaseAll()
            environment.previews?.releaseAll()
            gapRequests = [:]
            gapAsked = [:]
            loopAlarm = ListLoopAlarm()
            repeatedRowsReported = false
            let previousRows = displayed.count
            displayed = []
            reportedThreadRoots = []
            rowMeasurements = [:]
            visibility.reset()
            focus = .none
            pendingOriginal = nil
            replyJumpScroll = nil
            keyboardLanding = nil
            offerLatest?(false, 0)
            originalShown = nil
            olderAsked = .never
            newerAsked = .never
            drawnReads = nil
            pressedEdge = nil
            countedBeyond = nil
            shownNewestPageLoaded = false
            shownHoldsNewest = false
            hideJumpPill(animated: false)
            jumpTracker = JumpPillTracker()
            pendingNewLine = false
            placedAt = nil
            barSince = nil
            showAbovePills(.none, animated: false)
            searchJump = nil
            adoptExpectedPlace(for: model)
            if previousRows > 0 {
                // Retire rows through the table's reuse queue when changing conversations.
                table.removeRows(at: IndexSet(integersIn: 0..<previousRows), withAnimation: [])
            }
            readingChanged()
        }
        requestFrame()
    }

    /// A small live update used to spend one refresh discovering missing heights, then another
    /// discovering missing lines. Typeset just its changed rows in one pass before that first
    /// frame. Backfills, jumps and large catch-ups use the normal viewport-based layout.
    private func prepareIncomingText(_ output: TimelineOutput, in model: TimelineModel) async {
        guard !output.prewarm.isEmpty, isViewLoaded, !showsNoWindowRow, followsLiveEdge, let width = layoutWidth else { return }
        let changes = output.prewarm.map { output.items[$0] }
        let items = UnverifiedDeviceHold.collapsed(changes, shown: model.shownFromUnverifiedDevices)
        let layout = environment.textLayout
        await layout.prepare(layout.unprepared(items, in: model.key, width: width), in: model.key)
    }

    /// Prepares the small first page off the main actor while the person is still reading the current room.
    package func prepareOpening(_ opening: PreparedTimelineOpening, cardWidth: CGFloat? = nil) async {
        let openingWidth = if let cardWidth { layoutWidth(for: cardWidth) } else { layoutWidth }
        guard let width = openingWidth else { return }
        let layout = environment.textLayout
        let output = opening.window.value
        let items = output.threadRoot.map { [$0] + output.items } ?? output.items
        renamedPending.formUnion(
            layout.names.learn(people: Self.senderNames(in: items).merging(output.mentionedNames) { sender, _ in sender }).map(PillName.person))
        renamedPending.formUnion(layout.names.learn(aliases: output.mentionedRooms).map(PillName.room))
        await layout.prepare(layout.unprepared(items, in: opening.key, width: width), in: opening.key)
    }

    /// Reports the first few replies buttons the reader can now see after an opening or a scroll.
    func reportVisibleThreads() {
        guard let visibleThreadsChanged, attention == .reported else { return }
        let visible = table.rows(in: scrollView.contentView.documentVisibleRect)
        let roots = displayed.indices.clamped(to: visible.lowerBound..<visible.upperBound).lazy.compactMap { index -> EventId? in
            let item = self.displayed[index]
            guard case .root(let count, _)? = TimelineRowHeader.header(of: item.content)?.thread, count != .exact(0) else { return nil }
            return item.shownEvent
        }
        let next = Array(roots.prefix(3))
        guard next != reportedThreadRoots else { return }
        reportedThreadRoots = next
        visibleThreadsChanged(next)
    }

    /// Reports the rows again, or stops reporting them while another tab covers the timeline: set aside, the publisher
    /// is told no row is visible and every row's dwell starts again once the timeline is back, so a row left on screen
    /// under the Threads tab never counts as seen (PN 1.11.3). The model, the rows and the scroll position stay.
    package func setAttention(_ attention: TimelineAttention) {
        guard attention != self.attention else {
            return
        }
        self.attention = attention
        if attention != .reported { replyJumpScroll = nil }
        updateMessageReceipt()
        visibility.reset()
        reportVisibility()
        readingChanged()
    }

    /// Stops showing a timeline: every image interest and decoded image goes, inline images included (ES 1.8.5, C78; no
    /// viewport change would release them, since a hidden timeline never scrolls), focus is dropped and the attention publisher is told none
    /// is visible.
    package func hide() {
        environment.announcer.reset()
        closeMenuCard()
        if let sheet = seenBySheetShowing {
            dismissSeenBy(sheet)
        }
        closeReactions()
        clear()
    }

    /// Shows `model`, the conversation shown now, again from nothing in the text layout's current style (a change of
    /// appearance or text size): its rows are prepared and measured again, and a message's open menu card stays, since
    /// the conversation it was opened in still shows.
    package func showAgain(_ model: TimelineModel, history: any PaginationRequesting) {
        let showsOpeningIndicator = showsOpeningIndicator
        clear()
        show(model, history: history, showsOpeningIndicator: showsOpeningIndicator)
    }

    /// Recolours the visible rows in place before the next frame, preserving the reading position and media views.
    package func restyleAppearance() {
        layoutJob?.cancel()
        layoutJob = nil
        if let model, let width = layoutWidth, !view.isHiddenOrHasHiddenAncestor, !displayed.isEmpty {
            laidOutAt.removeAll(keepingCapacity: true)
            layOutRowsOnScreen(at: width, model: model)
        }
        requestFrame()
    }

    /// Drops the shown timeline's rows, images, focus and visibility, and tells the attention publisher none is visible.
    private func clear() {
        layoutJob?.cancel()
        layoutJob = nil
        resetScrollHover()
        stickyDate.show(.hidden)
        jumpLoadingReveal?.cancel()
        jumpLoadingReveal = nil
        dropSavedInlineEdit()
        model = nil
        clearMessageReceipt()
        displayed = []
        rowMeasurements = [:]
        visibility.reset()
        focus = .none
        pendingOriginal = nil
        replyJumpScroll = nil
        keyboardLanding = nil
        offerLatest?(false, 0)
        abovePills = .none
        earlierHeader?.offerEarlier(unread: nil, mentions: 0)
        originalShown = nil
        environment.media?.releaseAll()
        environment.inlineImages?.releaseAll()
        environment.people?.releaseAll()
        environment.previews?.releaseAll()
        table.reloadData()
        placeUnreadLandingCover()
        environment.publisher.timelineChanged(.none, in: environment.slot)
    }

    /// The history request a gap row of the window shows: the timeline's own, else the model's (tests and diagnostics).
    package func historyActivity(of gap: HistoryGap) -> PaginationActivity {
        gapRequests[gap] ?? model?.backward ?? .idle
    }

    /// Whether the off-main measurement of rows the model holds is under way: the table shows them once it ends, at the
    /// frame it asks for (tests and diagnostics). The typesetting of visible rows that follows a scroll is not counted:
    /// it changes no row, and asks for no frame when it ends.
    package var isPreparingRows: Bool {
        layoutJob != nil
    }

    /// The number of the timeline's own gap requests in flight (tests and diagnostics).
    package var gapRequestsInFlight: Int {
        gapRequests.values.filter { if case .loading = $0 { true } else { false } }.count
    }

    /// The column width text is laid out at, once the scroll view has been given a size; nil before, so nothing is
    /// measured at a width the user never sees.
    /// The width is taken as if the vertical scroller were shown, so a scroller appearing when the rows outgrow the
    /// viewport never changes it.
    package var layoutWidth: LayoutWidth? {
        layoutWidth(for: scrollView.frame.width)
    }

    /// The text width for a timeline of the given outer width, including room for its scroller.
    private func layoutWidth(for cardWidth: CGFloat) -> LayoutWidth? {
        let available = NSScrollView.contentSize(
            forFrameSize: NSSize(width: cardWidth, height: scrollView.frame.height), horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self,
            borderType: scrollView.borderType, controlSize: .regular, scrollerStyle: scrollView.scrollerStyle
        ).width
        guard available > 0 else {
            return nil
        }
        return try? LayoutWidth(points: Double(TimelineRowMetrics.textWidth(inTableOf: available)))
    }

    /// Draws the thread card's rows before it is presented: the restored reading place; or, once the thread's first read
    /// has answered, the root with every reply the store holds, the first screen typeset now on the main actor (one
    /// screen of rows), so the card's first frame is whole (the owner's report of 2026-11-24: the replies arrived after
    /// the card); or, while that read is still out, the root it was opened from alone.
    package func drawNow(restoring place: ReadingPlace? = nil) {
        if model !== outgoingPaneTimeline { finishPaneLayout() }
        if place == nil, let model, case .loading = model.content {
            draw(openingRoot: threadRoot, restoring: nil)
            return
        }
        draw(openingRoot: nil, restoring: place, firstScreenNow: true)
    }

    /// Measures the returning window and prepares the saved viewport while the old card still owns the timeline.
    package func prepareThreadReturn(_ model: TimelineModel, root: TimelineItem, to place: ReadingPlace, cardWidth: CGFloat) async {
        guard let width = layoutWidth(for: cardWidth) else {
            return
        }
        let (rows, _) = UniqueRows.firstOfEach(drawingRows(of: model, root: root))
        let layout = environment.textLayout
        _ = layout.names.learn(people: Self.senderNames(in: rows).merging(model.content.mentionedNames) { sender, _ in sender })
        await layout.measure(layout.unmeasured(rows, in: model.key, width: width), in: model.key)
        let screen = firstScreen(of: rows, width: width, model: model, restoring: place)
        await layout.prepare(layout.unprepared(screen, in: model.key, width: width), in: model.key)
    }

    /// Typesets a thread card's root now, on the main actor, while the card shows it alone as its thread's window is read
    /// (DESIGN.md 3.9, "the root when held"), rather than in a layout job that leaves the opened card's header over an
    /// empty list for a frame (the owner's report of 2026-11-18, "the app seems to be full of these flickers"). One row,
    /// whatever the thread's size; the replies, and the conversation, are typeset off the main actor as before (ES-B20).
    private func typesetAThreadsHeldRootNow(_ target: [TimelineItem], width: LayoutWidth, model: TimelineModel) {
        guard let root = threadRoot, showsNoWindowRow, target.map(\.id) == [root.id] else {
            return
        }
        let layout = environment.textLayout
        for row in layout.unprepared(target, in: model.key, width: width) {
            _ = layout.prepareNow(row, in: model.key)
        }
    }

    /// Measures and typesets the rows of this list's own box sends now, on the main actor: the box keeps a sent text
    /// until its row is drawn, so the row shows in the next frame rather than after the off-main layout jobs.
    private func typesetBoxSendsNow(_ target: [TimelineItem], width: LayoutWidth, model: TimelineModel) {
        let waiting = model.echoesAwaitingDraw
        guard !waiting.isEmpty else {
            return
        }
        let sends = target.filter { item in
            guard case .item(.outgoing(let transaction)) = item.id else { return false }
            return waiting.contains(transaction)
        }
        guard !sends.isEmpty else {
            return
        }
        let layout = environment.textLayout
        for row in layout.unmeasured(sends, in: model.key, width: width) {
            _ = layout.measureNow(row, in: model.key)
        }
        for row in layout.unprepared(sends, in: model.key, width: width) {
            _ = layout.prepareNow(row, in: model.key)
        }
    }

    /// One frame: re-reads the model and applies its rows, after measuring the ones without a height.
    package func frame(_ tick: FrameTick) {
        if case .pending = frameRequest { draw() }
        advanceReplyJump(on: tick)
        flashVisibleLanding()
    }

    /// Keep the new room and editor interactive while the first history request runs. A fast response must not
    /// flash a spinner above the messages. Longer requests and any failure still show on their own gap row.
    private func deferOpeningGapIfNeeded(in rows: [TimelineItem]) {
        guard !showsFirstRows, !showsOpeningIndicator, deferredLoadingGap == nil, rows.count > 1,
            let first = rows.first, case .gap(let gap) = first.content, let time = environment.animationTime else { return }
        deferredLoadingGap = gap.gap
        let clock = OpenedClock.continuous(of: time)
        openingGapDelay.spawn(tracked: time.activity, "timeline.openingGap") { [weak self] in
            guard (try? await clock.sleep(for: MotionToken.loadingDelay.duration)) != nil, let self else { return }
            self.deferredLoadingGap = nil
            if self.rowContext.deferredLoadingGap == gap.gap { self.requestFrame() }
        }
    }

    /// Draws the opening root immediately even if the live model already has replies, then schedules the live rows.
    private func draw(openingRoot: TimelineItem? = nil, restoring place: ReadingPlace? = nil, firstScreenNow: Bool = false) {
        frameRequest = .idle
        guard let model else {
            return
        }
        let (observed, today) = observedRows(of: model, openingRoot: openingRoot)
        let (target, repeated) = UniqueRows.firstOfEach(observed)
        if repeated > 0, !repeatedRowsReported {
            repeatedRowsReported = true
            raise(.repeatedRows)
            Log.ui.notice("the timeline left out \(repeated, privacy: .public) rows whose identity an earlier row has")
        }
        defer {
            centreDateLanding(of: model)
            updateJumpStatus(of: model)
            updateLoadState(of: model)
            followNewestBeyond(model)
            updateMessageReceipt()
            if openingRoot != nil {
                requestFrame()
            }
        }
        let serverSupportAvailable = accountWithServerSupport == model.key.account
        if !serverSupportAvailable, displayed != target, target.contains(where: { item in
            guard case .outgoing(let echo) = item.content else { return false }
            return SendingFixes.canUseServerSupport(echo)
        }) {
            requestServerSupport(model.key)
        }
        var context = TimelineRowContext(
            backward: model.backward, gaps: gapRequests, freshness: model.freshness, names: environment.textLayout.mentionNames,
            locale: environment.locale, capabilities: model.capabilities.current, room: .read(model.roomCapabilities.current),
            forwarding: model.forwardReach, thread: model.key.thread, today: today,
            intro: introForDisplay(model, among: target, today: today),
            liveCall: Self.liveCall(among: target, key: model.key, live: liveCalls),
            introPresence: introPresence, remedies: undecryptableRemedies, historyKeys: HistoryKeysLine.of(target, remedies: undecryptableRemedies),
            linkedRoom: model.key.room, serverSupportAvailable: serverSupportAvailable)
        deferOpeningGapIfNeeded(in: target)
        context.deferredLoadingGap = deferredLoadingGap
        guard let width = layoutWidth else {
            return
        }
        // The pills learn the names the rows' senders and mentioned people carry before the rows are measured: a name
        // changes a row's layout key, so a renamed row is measured and typeset off the main actor before it is shown,
        // and then read anew in place (owner report R14).
        renamedPending.formUnion(
            environment.textLayout.names.learn(people: Self.senderNames(in: target).merging(model.content.mentionedNames) { sender, _ in sender })
                .map(PillName.person))
        renamedPending.formUnion(environment.textLayout.names.learn(aliases: model.content.mentionedRooms).map(PillName.room))
        typesetAThreadsHeldRootNow(target, width: width, model: model)
        typesetBoxSendsNow(target, width: width, model: model)
        if place != nil || firstScreenNow {
            // The split may have resized since preparation. Finish at its actual width before a frame can show.
            let layout = environment.textLayout
            for row in layout.unmeasured(target, in: model.key, width: width) {
                _ = layout.measureNow(row, in: model.key)
            }
            let screen = firstScreen(of: target, width: width, model: model, restoring: place)
            for row in layout.unprepared(screen, in: model.key, width: width) {
                _ = layout.prepareNow(row, in: model.key)
            }
        }
        let missing = environment.textLayout.unmeasured(target, in: model.key, width: width)
        // The arriving rows' lines are asked for once every row is measured: finding the screen at the list's end reads
        // their heights, and a height read before it is measured would be measured now, on the main actor.
        let arriving = missing.isEmpty ? arrivingShownRows(of: target, width: width, model: model) : []
        // A shown row whose pills learned a name has a new layout key: its lines are typeset before it is read anew, so it
        // is never configured without its text. Only the rows on screen and near it, as after a restyle: a row further
        // away is typeset when it comes into view, and a first show typesets its first screen.
        let restyled = restyledVisibleRows(model: model) + arriving + renamedVisibleRows()
        guard missing.isEmpty, place != nil || firstScreenNow || firstScreenIsPrepared(target, width: width, model: model),
            environment.textLayout.unprepared(restyled, in: model.key, width: width).isEmpty
        else {
            startLayoutJob(target, missing: missing, width: width, model: model, restyled: restyled)
            return
        }
        // Each way on from here draws the model's rows as read now (an update, or the same rows kept).
        drawnReads = model.windowReads
        showUnreadBar(model.unreadSince, model: model, today: { if case .known(let day) = today { day } else { nil } }())
        if target.map(\.id) == displayed.map(\.id), target == displayed {
            activityRunAnchor = nil
            // A mentioned person's name arrived and the rows are the same: only the rows whose pills name them read anew,
            // in place (owner report R14).
            relayRenamed(renamedPending, width: width, model: model)
            renamedPending = []
            // The intro's height follows what it shows (a direct conversation's View Profile button, its encryption line).
            let introChanged = context.intro != rowContext.intro
            // An unreadable row's sentence follows the account's remedies, and its height with it.
            let remediesChanged = context.remedies != rowContext.remedies
            refreshContext(context)
            if measurementsNeedWidth(width) || isRestyled {
                refreshHeights(width: width, model: model)
            } else if introChanged || remediesChanged {
                // Only the rows that show the intro or a remedy take their new heights and drawing: every other row stays
                // as it is, never configured again (a read of the intro's facts or the account's remedies lands after
                // the rows, at any frame).
                refreshHeights(of: IndexSet(displayed.indices.filter { index in
                    (introChanged && Self.showsIntro(displayed[index]))
                        || (remediesChanged && Self.followsRemedies(displayed[index]))
                }), width: width, model: model)
            }
            /* A history request that ended without new rows (the thread's start reached) changes no row: Show Original
               looks again here, or it would wait for an update that never comes. */
            if let pendingOriginal {
                seekOriginal(pendingOriginal, asked: .again)
            }
            // The opening chose the first unread message after these very rows were shown (a short conversation's
            // newest page and its unread page are the same rows, so no update follows): the New line is placed now, as
            // an update that lands there places it (B46: once in twelve under load the list stayed at its end).
            if model.needsOpeningUnreadPlacement, let marker = displayed.firstIndex(where: { $0.content == .readMarker }) {
                scroll(toY: table.rect(ofRow: marker).minY - newLineRest)
                model.placedUnreadOpening()
                viewportChanged()
            }
            // A window that grew through stored rows that draw nothing changes no row either: the list asks beyond it
            // again, until it draws rows or the store holds no more (`TimelineModel.loadOlder()`).
            askForHistory()
            if openingRoot == nil {
                noteFirstRows(of: model)
            }
            if showsFirstRows {
                firstScreenChanged()
            }
            return
        }
        apply(target, context: context, width: width, model: model)
        if openingRoot == nil {
            noteFirstRows(of: model)
        }
        if showsFirstRows {
            firstScreenChanged()
        }
        noteMessageRows(of: model)
    }

    /// Passes the count of message rows to `messageRowsChanged` when it crosses zero, or for the model's first rows.
    private func noteMessageRows(of model: TimelineModel) {
        let count = Self.messageRowCount(of: displayed)
        let crossed: Bool =
            switch reportedMessageRows {
            case nil: count > 0
            case let reported?: (reported == 0) != (count == 0)
            }
        guard crossed else {
            return
        }
        reportedMessageRows = count
        messageRowsChanged(model.room, count)
    }

    /// The rows of `items` that show a message: text, media, a location, a poll, a call, a removed message or one that
    /// cannot be read yet.
    static func messageRowCount(of items: [TimelineItem]) -> Int {
        items.reduce(0) { count, item in
            switch item.content {
            case .message, .media, .location, .poll, .call, .redacted, .awaitingDecryption, .undecryptable, .fromUnverifiedDevice, .outgoing:
                count + 1
            case .windowEdge, .verificationRequest, .stateChange, .collapsedRun, .unsupported, .gap, .boundary, .daySeparator, .readMarker:
                count
            }
        }
    }

    /// Tells `firstRowsShown` once the list draws its model's first screen, the first time after `show` handed it that
    /// model: rows that fill the list's height, or all there is to read without the server (rows, or none for a
    /// conversation with nothing to show). The window lifts the picture it laid over the conversation pane while it
    /// switched conversations then, header and rows together. A window of stored rows that draws less than a screen while
    /// older rows are stored (a newest stretch of joins folded to one line) is not that screen yet: the list reads older
    /// rows through it first (row B41, 2026-11-18: a conversation opened again showed its folded line alone).
    private func noteFirstRows(of model: TimelineModel) {
        guard !showsFirstRows else {
            return
        }
        switch model.content {
        case .loading:
            return
        case .loaded(let loaded), .failedKeeping(let loaded, _):
            if case .stored = loaded.value.older, table.rowsHeight < scrollView.contentView.bounds.height {
                return
            }
        case .failed:
            break
        }
        showsFirstRows = true
        // A conversation with nothing to show applies no rows, so the intro would never start reading there; an
        // invitation's intro is all such a pane shows (A80). Starting it again is a no-op.
        model.rowsShown()
        firstRowsShown()
    }

    /// Counts the messages from others that arrived beyond a window that does not reach the newest rows (the reader reads
    /// older history, or pressed Show Older Messages): they raise the new-messages pill, and the window does not move.
    /// The rows beyond when the window first leaves the newest rows were seen before; only later ones count.
    func followNewestBeyond(_ model: TimelineModel) {
        // The loading frame of a jump has no snapshot yet. Taking that empty frame as
        // the baseline would announce the entire tail of stored history on first load.
        guard case .loaded = model.content else { return }
        guard !model.holdsNewestRows else {
            countedBeyond = nil
            return
        }
        let beyond = model.newestBeyond
        let ids = Set(beyond.map(\.id))
        guard let counted = countedBeyond else {
            countedBeyond = ids
            return
        }
        let arrived = beyond.filter { item in
            guard !counted.contains(item.id), let header = TimelineRowHeader.header(of: item.content), header.authorship == .others else {
                return false
            }
            switch item.content {
            case .message, .media: return true
            default: return false
            }
        }
        countedBeyond = counted.union(ids)
        if !arrived.isEmpty {
            showJumpPill(adding: arrived.count)
        }
    }

    /// Reads anew the rows whose pills name `rooms`, whose names the pills just learned (the room list arrived or renamed
    /// them), so a room pill shows its name once it is known.
    package func roomsRenamed(_ rooms: Set<FabricRichText.RoomOrAlias>) {
        guard !rooms.isEmpty else {
            return
        }
        renamedPending.formUnion(rooms.map(PillName.room))
        requestFrame()
    }

    /// Asks for one frame unless one is asked for.
    func requestFrame() {
        guard case .idle = frameRequest else {
            return
        }
        frameRequest = .pending
        environment.scheduler.requestFrame(for: self)
    }

    /// The model's rows and the current day, read under observation so the next change of either (an observable day
    /// reader moves at midnight) asks for a frame.
    private func observedRows(of model: TimelineModel, openingRoot: TimelineItem?) -> ([TimelineItem], TranscriptToday) {
        withObservationTracking {
            _ = model.backward
            _ = model.focus
            _ = model.dateJump
            _ = model.freshness
            _ = model.capabilities.current
            _ = model.roomCapabilities.current
            _ = model.forwardReach
            _ = model.intro?.state
            _ = model.unreadSince
            _ = environment.textLayout.style
            let rows = drawingRows(of: model, root: threadRoot, openingRoot: openingRoot)
            return (rows, environment.today.today())
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
    }

    /// The rows the model draws, including the thread root once and the folds for unverified devices.
    private func drawingRows(of model: TimelineModel, root: TimelineItem?, openingRoot: TimelineItem? = nil) -> [TimelineItem] {
        let rows: [TimelineItem] =
            switch model.thread {
            case .thread: openingRoot.map { [$0] } ?? ThreadCardRows.rows(model.rows, root: ThreadCardRows.root(model.threadRoot, opening: root))
            case .main: model.rows
            }
        let safe = UnverifiedDeviceHold.collapsed(rows, shown: model.shownFromUnverifiedDevices)
        guard !expandedActivityRuns.isEmpty else {
            return ReplyAdjacency.marked(safe)
        }
        return ReplyAdjacency.marked(safe.flatMap { item in
            guard case .collapsedRun(var run) = item.content, run.rows.contains(where: { expandedActivityRuns.contains($0.id) }) else {
                return [item]
            }
            run.expanded = true
            return [TimelineItem(id: item.id, content: .collapsedRun(run), placement: item.placement)] + run.rows
        })
    }

    /// Opens or closes the events beneath the summary the user pressed.
    package func toggleActivityRun(_ id: TimelineRowID) {
        guard let index = index(of: id), case .collapsedRun(let run) = displayed[index].content,
            let first = run.rows.first?.id
        else {
            return
        }
        if run.expanded {
            expandedActivityRuns.subtract(run.rows.map(\.id))
        } else {
            expandedActivityRuns.insert(first)
        }
        activityRunAnchor = id
        loopAlarm.personActed()
        requestFrame()
    }

    /// Whether the rows of the first screen have their lines while no row of the model's window is shown yet (a cold
    /// room shows after one read and the off-main layout of its visible rows, ES 1.8.5; a thread card's replies after
    /// the same, though the root it was opened from shows meanwhile, ES-B20); always true once the window's rows show.
    private func firstScreenIsPrepared(_ target: [TimelineItem], width: LayoutWidth, model: TimelineModel) -> Bool {
        guard showsNoWindowRow else {
            return true
        }
        return environment.textLayout.unprepared(firstScreen(of: target, width: width, model: model), in: model.key, width: width).isEmpty
    }

    /// Whether no row of the model's window is shown: nothing is, or a thread card shows only the root it was opened
    /// from while the thread's window is read (DESIGN.md 3.9, "the root when held"). The window's first rows then show
    /// as a cold room's do, their first screen typeset first, never as rows added to a shown list.
    var showsNoWindowRow: Bool {
        guard let root = threadRoot else {
            return displayed.isEmpty
        }
        return displayed.allSatisfy { $0.id == root.id }
    }

    /// The rows a first display shows: around its restored offset; centred on the message a timeline opened around
    /// (`LiveEdgePin.centering`) while none of its rows shows yet, so those rows, not the newest screen's, are typeset
    /// before its first frame and none shows without its text; or up from the live end, as the screen at the list's end
    /// an update fills once rows show.
    private func firstScreen(
        of target: [TimelineItem], width: LayoutWidth, model: TimelineModel, restoring place: ReadingPlace? = nil
    ) -> [TimelineItem] {
        let viewport = max(scrollView.contentSize.height, 1)
        if let place, !place.pinned, let anchor = place.anchors.first(where: { saved in target.contains { $0.id == saved.row } }),
            let index = target.firstIndex(where: { $0.id == anchor.row })
        {
            let offsets = rowTops(of: target, width: width, model: model)
            return Self.rows(of: target, at: offsets, top: offsets[index] - anchor.offset, viewport: viewport)
        }
        if place == nil, showsNoWindowRow, case .around(let event) = model.anchor, let index = target.firstIndex(where: { Self.shows(event, $0) }) {
            let offsets = rowTops(of: target, width: width, model: model)
            return Self.rows(of: target, at: offsets, top: (offsets[index] + offsets[index + 1] - viewport) / 2, viewport: viewport)
        }
        if place == nil, model.needsOpeningUnreadPlacement, let index = target.firstIndex(where: { $0.content == .readMarker }) {
            let offsets = rowTops(of: target, width: width, model: model)
            return Self.rows(of: target, at: offsets, top: offsets[index] - newLineRest, viewport: viewport)
        }
        var filled: CGFloat = 0
        var rows: [TimelineItem] = []
        for item in target.reversed() {
            guard filled < viewport else {
                break
            }
            filled += height(of: item, width: width, key: model.key)
            rows.append(item)
        }
        return rows
    }

    /// The top of each of `target`'s rows at `width`, then the foot of the last.
    private func rowTops(of target: [TimelineItem], width: LayoutWidth, model: TimelineModel) -> [CGFloat] {
        var offsets: [CGFloat] = [0]
        for item in target {
            offsets.append(offsets[offsets.count - 1] + height(of: item, width: width, key: model.key))
        }
        return offsets
    }

    /// The rows of `target`, their tops at `offsets`, that a viewport `viewport` high shows from `top`, kept within them.
    private static func rows(of target: [TimelineItem], at offsets: [CGFloat], top: CGFloat, viewport: CGFloat) -> [TimelineItem] {
        let top = min(max(top, 0), max(offsets[offsets.count - 1] - viewport, 0))
        return target.indices.compactMap { row in
            offsets[row + 1] >= top && offsets[row] <= top + viewport ? target[row] : nil
        }
    }

    /// A send from this composer that this update will show for the first time. Only such sends
    /// move a reader back to the latest message, never an incoming message or an outside send.
    func showsBoxSend(in target: [TimelineItem], model: TimelineModel) -> Bool {
        let waiting = model.echoesAwaitingDraw
        return !waiting.isEmpty && target.contains { item in
            guard case .item(.outgoing(let transaction)) = item.id else { return false }
            return waiting.contains(transaction)
        }
    }

    /// The rows of `target` an update inserts or changes where the person sees them: new or changed rows now on screen,
    /// and, while the list follows its newest row, the new or changed rows of the screen at its end. Their lines are
    /// typeset before the update applies, so a row that arrives or changes on screen never shows an empty body for a
    /// frame (owner 2026-11-17: a sent message's row drew its name with no text, then its text). The rule this keeps:
    /// an update changes only the rows whose content changed, and draws each in its new content at once.
    private func arrivingShownRows(of target: [TimelineItem], width: LayoutWidth, model: TimelineModel) -> [TimelineItem] {
        guard !showsNoWindowRow else {
            return []
        }
        // A jump or a send from history pins the next frame to a different screen.
        // Prepare that screen, including any kept rows whose lines are no longer cached.
        // The old viewport can be hundreds of messages away from the sent row.
        if model.holdsNewestRows && (model.needsLatestPlacement || (!followsLiveEdge && showsBoxSend(in: target, model: model))) {
            return firstScreen(of: target, width: width, model: model)
        }
        let shown = Dictionary(displayed.map { ($0.id, $0) }) { first, _ in first }
        let changed = target.filter { shown[$0.id] != $0 }
        guard !changed.isEmpty else {
            return []
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let range = table.rows(in: viewport)
        var seen = Set((range.lowerBound..<range.upperBound).compactMap { displayed.indices.contains($0) ? displayed[$0].id : nil })
        if followsLiveEdge {
            seen.formUnion(firstScreen(of: target, width: width, model: model).map(\.id))
        }
        return changed.filter { seen.contains($0.id) }
    }

    /// Whether the shared text layout was restyled since the shown rows were laid out.
    var isRestyled: Bool {
        !displayed.isEmpty && shownStyle != environment.textLayout.style.revision
    }

    /// The shown rows on screen and a screen around it whose pills name a person or room whose name the pills just learned.
    private func renamedVisibleRows() -> [TimelineItem] {
        guard !renamedPending.isEmpty, !displayed.isEmpty else {
            return []
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let range = table.rows(in: viewport.insetBy(dx: 0, dy: -viewport.height))
        let near = (range.lowerBound..<range.upperBound).compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }
        return Self.rows(mentioning: renamedPending, in: near).map { near[$0] }
    }

    /// The shown rows within a screen of the viewport once the text layout was restyled, whose lines in the new style
    /// are typeset before the rows are configured again, so none shows an empty body; none otherwise.
    private func restyledVisibleRows(model: TimelineModel) -> [TimelineItem] {
        guard isRestyled else {
            return []
        }
        let viewport = scrollView.contentView.documentVisibleRect
        let range = table.rows(in: viewport.insetBy(dx: 0, dy: -viewport.height))
        return (range.lowerBound..<range.upperBound).compactMap { displayed.indices.contains($0) ? displayed[$0] : nil }
    }

    /// Measures the rows of `target` without a height, and the first screen's lines while no row of the window is shown
    /// or the `restyled` rows' lines after a restyle, off the main actor; the next frame applies.
    private func startLayoutJob(
        _ target: [TimelineItem], missing: [TextRow], width: LayoutWidth, model: TimelineModel, restyled: [TimelineItem]
    ) {
        guard layoutJob == nil else {
            return
        }
        let layout = environment.textLayout
        let key = model.key
        statistics.layoutJobs += 1
        layoutJob = tasks.spawnCancellable { [weak self, weak model] in
            guard !Task.isCancelled else { return }
            // The small first page can prepare both lines and heights in a single pass.
            if self?.showsOpeningIndicator == false, self?.showsNoWindowRow == true, target.count <= 32 {
                await layout.prepare(layout.unprepared(target, in: key, width: width), in: key)
            } else {
                await layout.measure(missing, in: key)
            }
            guard !Task.isCancelled, let self, let model else {
                return
            }
            if self.showsNoWindowRow {
                let first = self.firstScreen(of: target, width: width, model: model)
                await layout.prepare(layout.unprepared(first, in: key, width: width), in: key)
            } else {
                // If we had to measure a burst of messages, we can locate the visible
                // ones now. Prepare their lines before requesting the display frame.
                let arriving = missing.isEmpty ? [] : self.arrivingShownRows(of: target, width: width, model: model)
                await layout.prepare(layout.unprepared(restyled + arriving, in: key, width: width), in: key)
            }
            guard !Task.isCancelled else { return }
            self.layoutJob = nil
            self.requestFrame()
        }
    }

    /// The height of `item`'s row at `width`; the intro's follows `intro` (the shown context's unless given); a row with an
    /// edit in place open is the edit's height. A text whose measurement is not cached (the cache let it go) is measured
    /// now, on the main actor, rather than taken as no text: a row given no text's height draws its text below itself.
    package func height(
        of item: TimelineItem, width: LayoutWidth, key: TimelineKey, intro: TranscriptIntroState? = nil, historyKeys: HistoryKeysLine?? = .none
    ) -> CGFloat {
        measure(of: item, width: width, key: key, intro: intro, historyKeys: historyKeys).height
    }

    /// Measures the row's height and reactions at the width the table will apply; the intro's follows `intro` and `today`
    /// (the shown context's unless given).
    func measure(
        of item: TimelineItem, width: LayoutWidth, key: TimelineKey, intro: TranscriptIntroState? = nil, today: TranscriptToday? = nil,
        historyKeys: HistoryKeysLine?? = .none, preparedHeight: Double? = nil, inserting: Bool = false
    ) -> TimelineRowMeasurement {
        if let edited = inlineEditHeight(of: item.id), var measured = rowMeasurements[item.id] {
            measured.height = edited
            return measured
        }
        let layout = environment.textLayout
        let text: Double
        if let measured = preparedHeight ?? layout.textHeight(of: item, in: key, width: width) {
            text = measured
        } else if let row = layout.textRow(for: item, width: width) {
            if inserting { statistics.unmeasuredInserts += 1 }
            raise(.measurementLost)
            text = layout.measureNow(row, in: key)
        } else {
            text = 0
        }
        // A message is never folded where it is read (owner 2026-11-24, DECISIONS "Folding"): the row is as tall as the
        // whole text in the first frame it is drawn.
        return TimelineRowMetrics.measure(
            of: item, textHeight: text, textWidth: CGFloat(width.points), intro: intro ?? rowContext.intro, locale: environment.locale,
            today: today ?? rowContext.today, previews: previewsHeight(of: item, textWidth: CGFloat(width.points)), historyKeys: (historyKeys ?? rowContext.historyKeys).flatMap { $0.row == item.id ? $0 : nil },
            scale: previewScale, pollVoting: Self.pollVoting(of: item, context: rowContext), thread: key.thread)
    }

    /// Whether the reader may vote in `item`'s poll, which its row is measured with: the choice marks a voter sees take
    /// room from the answers' words (N28F-2); `.denied` for any other row.
    static func pollVoting(of item: TimelineItem, context: TimelineRowContext) -> PollVoting {
        guard case .poll(let poll) = item.content else {
            return .denied
        }
        return PollCard.voting(of: poll, context: context)
    }

    /// The height of the link preview cards `item`'s row shows under its text in a column `textWidth` wide: zero without
    /// cards, so nothing is reserved while they load.
    func previewsHeight(of item: TimelineItem, textWidth: CGFloat) -> CGFloat {
        guard let cards = environment.previews?.cards(for: item.id), !cards.isEmpty else {
            return 0
        }
        return LinkPreviewCardLayout.height(of: cards, column: textWidth, scale: previewScale)
    }

    /// The sender and preview cards use the step nearest the transcript's body size.
    var previewScale: TranscriptScale {
        let points = environment.textLayout.style.textSize.points
        return TranscriptScale.allCases.min { abs(Double($0.bodyPointSize) - points) < abs(Double($1.bodyPointSize) - points) } ?? .standard
    }

    /// The link preview of one row arrived, or one card was hidden.
    func previewsChanged(for row: TimelineRowID) {
        guard let index = index(of: row) else { return }
        previewsChanged(in: IndexSet(integer: index))
    }

    /// Installs changed preview measurements together, keeping the reader's row or the pinned live end.
    func previewsChanged(in indices: IndexSet) {
        guard let model, let width = layoutWidth, !indices.isEmpty else { return }
        keepingReadingPlace(of: model) {
            for index in indices {
                let item = displayed[index]
                rowMeasurements[item.id] = measure(of: item, width: width, key: model.key)
            }
            RowHeightChange.commit {
                table.noteHeightOfRows(withIndexesChanged: indices)
                table.placeRowViews(afterUpdate: true)
                reconfigure(rows: indices)
            }
        }
        statistics.previewUpdates += indices.count
    }

    func configuration(at index: Int) -> TimelineRowConfiguration? {
        guard displayed.indices.contains(index), let model, let proposed = layoutWidth else {
            return nil
        }
        let item = displayed[index]
        let measurement = rowMeasurements[item.id]
        let width = measuredWidth(of: item.id, fallback: proposed)
        return TimelineRowConfiguration(
            item: item, prepared: environment.textLayout.preparedText(of: item, in: model.key, width: width),
            textHeight: environment.textLayout.textHeight(of: item, in: model.key, width: width) ?? 0,
            image: environment.media?.image(for: item.id), context: rowContext, handler: self, photos: environment.people?.images ?? [:],
            previews: environment.previews?.cards(for: item.id) ?? [], previewScale: previewScale, columnWidth: CGFloat(width.points),
            tile: mediaTile(of: item), measurement: measurement, motion: environment.options.options.motion)
    }

    /// The column whose height and child frames were installed for `row`.
    func measuredWidth(of row: TimelineRowID, fallback: LayoutWidth) -> LayoutWidth {
        rowMeasurements[row].flatMap { try? LayoutWidth(points: Double($0.textWidth)) } ?? fallback
    }

    /// Keeps the pictures the shown rows and intro want subscribed, and lets go of the others (C28).
    func followPeoplePhotos() {
        environment.people?.want(TimelinePeoplePhotos.wanted(by: displayed, intro: rowContext.intro))
    }

    /// A person's picture arrived: the loaded rows that show it take it, with no layout.
    private func photoArrived(_ photo: PersonPhoto) {
        let rows = IndexSet(
            displayed.indices.filter { index in
                let item = displayed[index]
                if TimelineRowMetrics.kind(of: item) == .intro {
                    if case .known(let intro) = rowContext.intro {
                        return intro.personAvatar == photo.uri
                    }
                    return false
                }
                return TimelinePeoplePhotos.photos(of: item).contains(photo.uri)
            })
        for index in rows {
            guard let view = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView, let configuration = configuration(at: index) else {
                continue
            }
            view.configure(configuration)
        }
        openReceipts?.showPhotos(environment.people?.images ?? [:])
        seenBySheetShowing?.showPhotos(environment.people?.images ?? [:])
    }

    /// A room's first-day actions or the direct conversation's other person, using the rows as a fallback.
    private func introForDisplay(_ model: TimelineModel, among rows: [TimelineItem], today: TranscriptToday) -> TranscriptIntroState {
        guard case .known(var intro) = model.intro?.state else { return .unknown }
        if let inviter = intro.invitation {
            intro.inviterShownByActions = inviter.user == inviterAtActions
        }
        if !intro.setup.isEmpty {
            if model.key.thread == .main, let created = intro.creation, today == .known(created.day) {
                intro.setup.removeAll { !$0.available(to: model.capabilities.current) }
                intro.setupViewportHeight = scrollView.frame.height
            } else {
                intro.setup = []
            }
            return .known(intro)
        }
        guard intro.isOneToOne, intro.person == nil else { return .known(intro) }
        let sender = rows.lazy.compactMap { TimelineRowHeader.header(of: $0.content) }.first { $0.authorship == .others }
        intro.person = sender?.sender
        intro.personAvatar = sender?.senderAvatar
        if case .named(let name)? = sender?.senderLabel {
            intro.personName = name
        }
        return .known(intro)
    }

    /// Scrolls to `event` and selects it, as Show Original does (DESIGN.md 3.9); while the rows do not hold it yet, it is
    /// kept and the next updates look for it again, asking for older rows (a thread card opens at its newest replies)
    /// until it shows. When neither the window holds it nor the timeline can bring an older row
    /// (`TimelineModel.olderRows`), the search ends and `onOriginalUnreachable` says why, rather than waiting for as long
    /// as the timeline is shown: not found once the timeline reached its first row, not loaded when the request for the
    /// older rows failed. Asked while that request stands failed, Show Original asks for them again first, and says they
    /// could not be loaded only when that request fails too.
    package func showOriginal(_ event: EventId, flash: Bool = false, animate: Bool = true, marks: [String] = []) {
        replyJumpScroll = nil
        // A search opens onto the match. Only a jump within the transcript
        // needs to travel from the reader's previous position.
        originalLanding = flash ? (animate && marks.isEmpty ? .animatedFlash : .flash(marks)) : .selection
        seekOriginal(event, asked: .byTheUser)
    }

    /// A card outside this transcript requested Edit. Use the live row once it arrives, including
    /// its current revision and room permissions. A new navigation cancels the request with the jump.
    package func editOriginal(_ event: EventId) {
        replyJumpScroll = nil
        originalLanding = .edit
        seekOriginal(event, asked: .byTheUser)
    }

    func stopSeekingOriginal() {
        pendingOriginal = nil
        originalLanding = .selection
    }

    /// Looks for Show Original's `event` as `showOriginal(_:)` says, `asked` by the user or again after an update.
    func seekOriginal(_ event: EventId, asked: OriginalSeek) {
        let target = TimelineRowID.item(.event(event))
        guard let index = jumpRow(of: event) ?? TimelineItem.index(ofRow: target, in: displayed) else {
            let held = model.map { TimelineItem.contains(row: target, in: $0.rows) } == true || threadRoot?.answers(to: target) == true
            if held {
                pendingOriginal = event
                return
            }
            switch model?.olderRows {
            case .coming?:
                pendingOriginal = event
                model?.loadOlder()
            case .failed? where asked == .byTheUser:
                pendingOriginal = event
                model?.retryOlder()
            case .failed?:
                pendingOriginal = nil
                onOriginalUnreachable(event, .notLoaded)
            case .none?, nil:
                pendingOriginal = nil
                onOriginalUnreachable(event, .notFound)
            }
            return
        }
        pendingOriginal = nil
        switch originalLanding {
        case .edit:
            let item = displayed[index]
            guard item.shownEvent == event, offeredActions(for: item).contains(.edit), !view.isHiddenOrHasHiddenAncestor else { return }
            perform(.edit, on: item)
        case .animatedFlash:
            jumpToReplyOriginal(event, row: index, select: true)
        case .flash, .selection:
            table.scrollRowToVisible(index)
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            if case .flash(let marks) = originalLanding { flashSearchResult(event, marks: marks) }
        }
        originalShown = event
    }

    private enum OriginalLanding {
        case selection
        /// Start editing the original message once its row becomes available.
        case edit
        case animatedFlash
        case flash([String])
    }

    /// Shows the newest rows (the pill, Conversation › Jump to Latest). Its name is not the menu's `jumpToLatest(_:)`,
    /// so the item reaches the window's menu router whatever has focus, never this controller first (DESIGN.md 3.29.10).
    @objc package func jumpToLatestRows(_ sender: Any?) {
        guard let model else { return }
        if !followsLiveEdge, !model.needsLatestPlacement { willJumpToLatest(model.key) }
        replyJumpScroll = nil
        model.jumpToLatest()
        // Scrolling to the end of an old page can request the next history page and
        // supersede the jump. Leave the text still until the live rows can be placed.
        if !model.needsLatestPlacement { scrollToLiveEdge() }
        hideJumpPill()
    }

    /// Centres the jump pills shown 8 pt under the top of the list, which is the header's hard edge [C62]: one row, the
    /// unread pill, the mentions pill and the new-below pill in that order, 8 pt apart.
    func layoutJumpPill() {
        guard isViewLoaded else {
            return
        }
        let gap = NewMessagesCapsule.gapBelowHeader
        if !unreadBar.isHidden {
            let clip = scrollView.contentView
            var viewport = view.convert(clip.bounds, from: clip).intersection(view.bounds)
            viewport.size.height += unreadBannerSpace
            unreadBar.frame = UnreadBannerClearance.frame(
                in: viewport, height: UnreadSinceBar.height, gap: gap, flipped: view.isFlipped)
        }
        // The pills sit under the bar while it shows.
        let below = unreadBar.isHidden ? gap : gap + UnreadSinceBar.height + TranscriptOverlayMetrics.gap
        let shown = visibleJumpPills
        let frames = TranscriptOverlayMetrics.jumpFrames(
            sizes: shown.map(\.intrinsicContentSize), in: view.bounds, top: below, flipped: view.isFlipped)
        for (pill, frame) in zip(shown, frames) {
            pill.frame = frame
        }
        placeUnreadLandingCover()
        // The sticky date pill gives way to the jump pills, which sit where it would.
        placeStickyDate()
    }

    /// Includes departing capsules until their visual has faded.
    private var visibleJumpPills: [NewMessagesCapsule] {
        guard !jumpPills.isEmpty else { return [] }
        return [JumpPillKind.unreadAbove, .mentionsAbove, .newBelow].compactMap { jumpPills[$0] }.filter { !$0.isHidden }
    }

    /// Shows the up pills of `pills`, each in the view only while it shows, and lays the row of pills out again.
    func showAbovePills(_ pills: AbovePills, animated: Bool = true) {
        abovePills = pills
        placeUnreadBar()
        // The bar says what the unread pill would, and scrolls to the same place.
        let unread = unreadBar.isHidden ? pills.unread : nil
        if let earlierHeader {
            earlierHeader.offerEarlier(unread: unread, mentions: pills.mentions.count)
        } else {
            show(.unreadAbove, count: unread, animated: animated)
            show(.mentionsAbove, count: pills.mentions.isEmpty ? nil : pills.mentions.count, animated: animated)
        }
        layoutJumpPill()
    }

    /// Shows the new count or lets the visual leave its reserved position before the strip recentres.
    private func show(_ kind: JumpPillKind, count: Int?, animated: Bool = true) {
        let pill: NewMessagesCapsule
        if let existing = jumpPills[kind] {
            pill = existing
        } else {
            guard let count else { return }
            pill = NewMessagesCapsule(count: count, kind: kind)
            pill.isHidden = true
            pill.button.target = self
            pill.button.action = switch kind {
            case .newBelow: #selector(jumpToLatestRows(_:))
            case .unreadAbove: #selector(jumpToNewLine(_:))
            case .mentionsAbove: #selector(jumpToMention(_:))
            }
            jumpPills[kind] = pill
        }
        if count == nil, pill.isOffered, Tooltips.shared.target === pill.button {
            Tooltips.shared.dismiss()
        }
        if let count {
            if pill.count != count { pill.update(count: count) }
            pill.offer(in: view, fade: animated ? MotionToken.quick.seconds : 0)
        } else if animated {
            let clock = environment.clock
            let deadline = clock.now().advanced(by: MotionToken.quick.duration)
            pill.withdraw(fade: MotionToken.quick.seconds, wait: { try await clock.sleep(until: deadline) }) { [weak self] in
                self?.layoutJumpPill()
            }
            if let window = FormKit.window(of: pill), window.firstResponder === pill.button {
                window.selectNextKeyView(pill.button)
            }
        } else {
            pill.removeImmediately()
        }
    }

    /// Works out the up pills from the rows shown and the visible ones (DESIGN C62).
    func updateAbovePills() {
        let visible = table.rows(in: scrollView.contentView.documentVisibleRect)
        guard !displayed.isEmpty, visible.length > 0 else {
            showAbovePills(.none)
            return
        }
        showAbovePills(jumpTracker.update(rows: displayed, visible: visible.location..<(visible.location + visible.length)))
    }

    /// The unread pill was clicked: the New line scrolls to the top of the list.
    /// The bar's words do the same; when the window does not hold the New line, it moves to the first unread message
    /// and the New line scrolls to the top as soon as it shows.
    @objc package func jumpToNewLine(_ sender: Any?) {
        replyJumpScroll = nil
        guard let marker = displayed.firstIndex(where: { $0.content == .readMarker }) else {
            if let model, model.unreadSince != nil {
                pendingNewLine = true
                model.showFirstUnread()
            }
            return
        }
        jumpTracker.reachNewLine()
        scroll(toY: table.rect(ofRow: marker).minY - newLineRest)
        updateAbovePills()
    }

    /// Keep the first unread message below its banner. A later jump from
    /// the header can use that space for the message just before the divider.
    package var newLineRest: CGFloat {
        if barSince != nil {
            if usesCompactUnreadBanner { return 8 }
            return UnreadBannerClearance.markerOffset(height: UnreadSinceBar.height, gap: NewMessagesCapsule.gapBelowHeader)
        }
        guard let marker = readMarkerIndex, marker > 0, marker < table.numberOfRows else { return 0 }
        let previous = table.rect(ofRow: marker - 1)
        return max(12, min(previous.height, floor(scrollView.contentView.bounds.height / 4)))
    }

    /// Short transcripts keep the banner above the scroll view so it cannot hide a message's first line.
    private var usesCompactUnreadBanner: Bool {
        isViewLoaded && view.bounds.height < 280
    }

    /// The banner's own row when the transcript is short.
    private var unreadBannerSpace: CGFloat {
        guard usesCompactUnreadBanner, !unreadBar.isHidden else { return 0 }
        return UnreadSinceBar.height + 2 * NewMessagesCapsule.gapBelowHeader
    }

    /// Shows the bar with `since`, or takes it out of the view when nil (nothing unread, Mark as Read pressed, a thread),
    /// and lays the bar and the pills out again when that changed.
    func showUnreadBar(_ since: UnreadSince?, model: TimelineModel, today: DayStamp?) {
        if case .main = model.thread {
            barSince = since
        } else {
            barSince = nil
        }
        barToday = today
        showAbovePills(abovePills)
    }

    /// The inline New line is enough for a short catch-up. Keep the jump and
    /// count for longer runs, offscreen markers and screen reader navigation.
    /// Use the full transcript height so the bar cannot affect its own fit.
    private var needsUnreadBanner: Bool {
        // The same jump would move from the banner into the tabs after the
        // read receipt. Give it its final home immediately.
        if abovePills.unread != nil, earlierHeader?.content?.tabs == .all, earlierHeader?.selectedTab == .messages {
            return environment.announcer.screenReaderRunning
        }
        guard shownHoldsNewest, let marker = readMarkerIndex, marker < table.numberOfRows else { return true }
        let row = table.rect(ofRow: marker)
        guard table.rowsHeight - row.minY + newLineRest <= view.bounds.height else { return true }
        let viewport = scrollView.contentView.documentVisibleRect
        let line = readMarkerLabelRect(for: row)
        return line.minY < viewport.minY || line.maxY > viewport.maxY || environment.announcer.screenReaderRunning
    }

    /// Never cover the very start of history, where nothing can scroll out from under the bar.
    private func placeUnreadBar() {
        let atTop = scrollView.contentView.documentVisibleRect.minY < UnreadSinceBar.cover(gap: NewMessagesCapsule.gapBelowHeader)
        guard let since = barSince, let model, !atTop, needsUnreadBanner else {
            guard !unreadBar.isHidden else {
                return
            }
            unreadBar.isHidden = true
            unreadBar.removeFromSuperview()
            if usesCompactUnreadBanner { view.needsLayout = true }
            placeUnreadLandingCover()
            return
        }
        unreadBar.show(since, formatter: model.formatter, today: barToday)
        guard unreadBar.isHidden else {
            return
        }
        unreadBar.isHidden = false
        if usesCompactUnreadBanner { view.needsLayout = true }
        if !unreadBar.isDescendant(of: view) {
            view.addSubview(unreadBar)
        }
        placeUnreadLandingCover()
    }

    /// Mark as Read on the bar: the conversation is marked read as Conversation › Mark as Read marks it while anything
    /// is unread, and the bar and the New line go at once, also when they stayed after everything was read.
    @objc package func markConversationRead(_ sender: Any?) {
        guard let model, case .main = model.thread, model.anythingUnread || model.showsUnreadStart else {
            return
        }
        let unread = model.anythingUnread
        model.markedRead()
        if unread {
            actions?.markRead(model.key)
        }
    }

    /// The conversation of this timeline was marked unread from one of its messages: the New line and the bar move to it
    /// with the store's next answer.
    package func conversationMarkedUnread() {
        model?.markedUnread()
    }

    /// Escape in the transcript with no message chosen marks the conversation read while it has unread messages or shows
    /// the New line (Slack's Escape, the lead's decision for R10); false when there is nothing to mark, so the key goes on.
    func escapeMarksRead() -> Bool {
        guard let model, case .main = model.thread, model.anythingUnread || model.showsUnreadStart else {
            return false
        }
        markConversationRead(nil)
        return true
    }

    /// The mentions pill was clicked: the nearest unseen highlighted message above scrolls to the middle and is selected.
    @objc package func jumpToMention(_ sender: Any?) {
        guard let nearest = abovePills.mentions.last, let row = index(of: nearest) else {
            return
        }
        replyJumpScroll = nil
        jumpTracker.see(nearest)
        scroll(toY: table.rect(ofRow: row).midY - scrollView.contentView.bounds.height / 2)
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        updateAbovePills()
    }

    /// The count the unread-above pill shows, or nil while it is hidden (tests and diagnostics).
    package var unreadAbovePillCount: Int? {
        unreadBar.isHidden ? abovePills.unread : nil
    }

    /// Shows the jump pill with `count` more messages below. The pill is in the view only while it shows, so nothing
    /// that walks the view tree finds a hidden glass view.
    func showJumpPill(adding count: Int) {
        unseenBelow += count
        if let offerLatest { offerLatest(!shownHoldsNewest, unseenBelow) }
        else {
            show(.newBelow, count: unseenBelow)
            layoutJumpPill()
        }
    }

    /// The count the jump pill shows, or nil while it is hidden (tests and diagnostics).
    package var jumpPillCount: Int? {
        unseenBelow > 0 ? unseenBelow : nil
    }

    /// Hides the jump pill and forgets the unseen count.
    func hideJumpPill(animated: Bool = true) {
        liveActionAnchor = nil
        unseenBelow = 0
        if let offerLatest { offerLatest(!shownHoldsNewest && !displayed.isEmpty, 0) }
        else {
            show(.newBelow, count: nil, animated: animated)
            layoutJumpPill()
        }
    }

    /// The table gained or lost keyboard focus: the selected row holds focus while it has it.
    private func keyboardFocusChanged(_ change: RowFocus) {
        defer { placeUnreadLandingCover() }
        loopAlarm.personActed()
        switch change {
        case .focused:
            let row = table.selectedRow
            if displayed.indices.contains(row) {
                focus = .keyboard(displayed[row].id)
            }
        case .unfocused:
            keyboardArrivalRing.isHidden = true
            if case .keyboard = focus {
                focus = .none
            }
        }
    }

    /// F6 or Tab has given the message list the keyboard: with no message chosen, its ring shows the list holds it.
    package func showKeyboardArrival() {
        guard table.keyboardFocus == .focused, !displayed.indices.contains(table.selectedRow) else {
            return
        }
        keyboardArrivalRing.isHidden = false
    }

    /// Hands a decoded image to its row's view, when loaded.
    private func tileArrived(_ tile: MediaTileState, for row: TimelineRowID) {
        mediaTileChanged(row)
        guard let index = index(of: row), let view = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else {
            return
        }
        view.showTile(MediaTileShown(tile, preview: mediaPreview(of: displayed[index])))
    }

    /// The blurred preview `item`'s picture message carries, when it is one and carries one.
    func mediaPreview(of item: TimelineItem) -> CGImage? {
        guard let media = environment.media, case .media(let message) = item.content else {
            return nil
        }
        return media.preview(for: item.id, of: message)
    }

    /// What `item`'s picture tile shows now: the picture, the preview, Load, or why not.
    func mediaTile(of item: TimelineItem) -> MediaTileShown? {
        environment.media?.shownTile(for: item)
    }

    /// The clip view scrolled: visibility, history, preparation and media follow the viewport, and the sticky date pill.
    func scrolled() {
        guard !applyingUpdate else { return }
        if layingOutViewport {
            viewportMovedDuringLayout = true
            return
        }
        if let held = liveActionAnchor, abs(held.origin - scrollView.contentView.bounds.minY) >= 0.5 {
            liveActionAnchor = nil
        }
        flashVisibleLanding()
        if isPinnedToLiveEdge {
            hideJumpPill()
        }
        placeUnreadLandingCover()
        placeHoverBar()
        placeMessageReceipt()
        if reactionsPopover != nil { fitReactionsPopover() }
        pointerRested()
        placeStickyDate()
        viewportChanged()
    }

    /// Tells the loaded rows of `closed` and `opened`, the roots whose threads closed and opened, whether they root the
    /// open thread.
    private func retintThreadRoots(_ closed: EventId?, _ opened: EventId?) {
        for root in [closed, opened].compactMap({ $0 }) {
            if let index = index(of: .item(.event(root))), let rowView = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView {
                rowView.thread = root == opened ? .openBeside : .closed
            }
        }
    }

    /// The person scrolled, or the pointer entered or left the scroller's strip: the scroller shows, and hides again
    /// `scrollerRest` after the last scroll once the pointer is off the strip, when AppKit's own overlay knob has faded.
    func showScrollerForPerson() {
        scroller.showsForPerson = true
        scrollerHide?.cancel()
        scrollerHide = nil
        if !pointerOnScroller {
            hideScrollerAfterRest()
        }
    }

    /// Hides the scroller `scrollerRest` from now, unless the pointer rests on its strip then or the person scrolls again.
    func hideScrollerAfterRest() {
        scrollerHide?.cancel()
        let clock = OpenedClock.continuous(of: environment.animationTime ?? .system)
        scrollerHide = tasks.spawnCancellable { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: Self.scrollerRest)
            } catch {
                return
            }
            guard let self, !self.pointerOnScroller else {
                return
            }
            self.scroller.showsForPerson = false
            self.scrollerHide = nil
        }
    }

    /// How long the scroller stays once the pointer leaves the pane, as Slack's.
    package static let scrollerRest = Duration.milliseconds(160)

    /// The topmost visible day's pill stays pinned under the top once its divider scrolled away, as Slack's.
    func placeStickyDate() {
        guard isViewLoaded else {
            return
        }
        let visible = scrollView.contentView.documentVisibleRect
        // The day is the one whose row lies under the stuck place, so a divider sticks the moment its pill reaches it.
        let probe = NSRect(x: visible.minX, y: visible.minY + stickyDate.metrics.stickyProbe, width: visible.width, height: 1)
        let first = table.rows(in: probe).location
        var placed: (separator: Int, top: CGFloat)?
        if displayed.indices.contains(first), let index = dayRows.lastIndex(where: { $0 <= first }) {
            let separator = dayRows[index]
            let next = index + 1 < dayRows.count ? dayRows[index + 1] : nil
            if let top = stickyDate.metrics.stickyTop(
                separatorTop: table.rect(ofRow: separator).minY, nextSeparatorTop: next.map { table.rect(ofRow: $0).minY }, viewportTop: visible.minY)
            {
                placed = (separator, top)
            }
        }
        let height = stickyDate.metrics.dividerHeight + 8
        let top = view.isFlipped ? scrollView.frame.minY : scrollView.frame.maxY - height
        let frame = NSRect(x: scrollView.frame.minX, y: top, width: scrollView.frame.width, height: height)
        if stickyDate.frame != frame { stickyDate.frame = frame }
        let stuck = placed.map { displayed[$0.separator].id }
        if let placed, case .daySeparator(let separator) = displayed[placed.separator].content, visibleJumpPills.isEmpty,
            unreadBar.isHidden
        {
            showStickyDate(stickyLayout(of: separator, top: placed.top))
        } else {
            stickyDate.show(.hidden)
        }
        var hidden = dividersUnderTopControls(in: visible)
        if !stickyDate.isHidden, let stuck {
            hidden.insert(stuck)
        }
        hidden.formUnion(dividersCutByViewport(in: visible))
        let changed = hiddenDividerPills.symmetricDifference(hidden)
        hiddenDividerPills = hidden
        for id in changed {
            if let row = index(of: id), let rowView = table.rowView(atRow: row, makeIfNecessary: false) as? TimelineRowView {
                rowView.dividerPillHidden = hidden.contains(id)
            }
        }
    }

    /// Covers the transcript through the last preceding row in the resting glass band.
    func placeUnreadLandingCover() {
        let clip = scrollView.contentView
        placeReadMarkerLabel()
        if usesCompactUnreadBanner {
            unreadLandingRows = nil
            unreadInkCover.isHidden = true
            return
        }
        unreadLandingRows = unreadLandingRange()
        guard let last = unreadLandingRows?.last else {
            placeUnreadBandCover()
            return
        }
        let height = table.rect(ofRow: last).maxY - clip.documentVisibleRect.minY
        let viewport = view.convert(clip.bounds, from: clip).intersection(view.bounds)
        unreadInkCover.frame = UnreadBannerClearance.coverFrame(in: viewport, height: height, flipped: view.isFlipped)
        unreadInkCover.isHidden = unreadInkCover.frame.isEmpty
        // The New line's label overhangs its row upwards into the covered band: the cover leaves it unpainted.
        if let marker = readMarkerIndex {
            unreadInkCover.notch = unreadLabelFrame(at: marker, in: unreadInkCover)
        } else {
            unreadInkCover.notch = .null
        }
    }

    /// The unread label straddles its one-point rule. Overlays above either adjacent row leave its ink visible.
    func unreadLabelFrame(at index: Int, in overlay: NSView) -> CGRect {
        let label = readMarkerLabelRect(for: table.rect(ofRow: index))
        return overlay.convert(label.insetBy(dx: -1, dy: -1), from: table)
    }

    private func readMarkerLabelRect(for row: CGRect) -> CGRect {
        let mirror = LayoutMirror(width: row.width, direction: table.userInterfaceLayoutDirection)
        return mirror(TimelineRowLines.newLineLabelFrame(width: row.width)).offsetBy(dx: row.minX, dy: row.minY)
    }

    func placeReadMarkerLabel() {
        guard !applyingUpdate else { return }
        guard let index = readMarkerIndex, index < table.numberOfRows else {
            readMarkerLabel.isHidden = true
            return
        }
        let clip = scrollView.contentView
        let row = table.rect(ofRow: index)
        let frame = clip.convert(readMarkerLabelRect(for: row), from: table)
        guard !frame.isEmpty, frame.intersects(clip.bounds) else {
            readMarkerLabel.isHidden = true
            return
        }
        if readMarkerLabel.frame != frame { readMarkerLabel.frame = frame }
        let direction = table.userInterfaceLayoutDirection
        if readMarkerLabel.userInterfaceLayoutDirection != direction { readMarkerLabel.userInterfaceLayoutDirection = direction }
        readMarkerLabel.show([TimelineRowLines.newLineLabel(width: row.width).placed(at: readMarkerLabel.bounds)])
        readMarkerLabel.isHidden = false
    }

    /// Where no landing cover applies (the person scrolled, or the list rests elsewhere) while the bar shows, covers only
    /// the band from the list's top to the bar's foot, hiding no row: a row cut by the bar no longer shows a sliver in the
    /// gap above it or through its glass (N28F-4); the rows below it draw as at any scrolling edge.
    private func placeUnreadBandCover() {
        // A row an assistive application focuses shows whole: no band over it.
        let assisted = if case .accessibility = focus { true } else { false }
        guard !unreadBar.isHidden, !assisted else {
            unreadInkCover.isHidden = true
            return
        }
        let clip = scrollView.contentView
        let viewport = view.convert(clip.bounds, from: clip).intersection(view.bounds)
        let band = NewMessagesCapsule.gapBelowHeader + UnreadSinceBar.height
        let frame = UnreadBannerClearance.coverFrame(in: viewport, height: band, flipped: view.isFlipped)
        let fragment = unreadPortraitFragment(below: frame)
        unreadInkCover.frame = UnreadBannerClearance.coverFrame(in: viewport, height: band + fragment, flipped: view.isFlipped)
        unreadInkCover.notch = .null
        unreadInkCover.isHidden = unreadInkCover.frame.isEmpty
    }

    /// At rest, a few pixels of a portrait under the banner can resemble part of the banner itself.
    /// Keep the extra cover local in height and leave the message and its text accessible.
    private func unreadPortraitFragment(below frame: CGRect) -> CGFloat {
        guard !isLiveScrolling, isPinnedToLiveEdge else { return 0 }
        let band = table.convert(frame, from: view)
        let row = table.row(at: CGPoint(x: band.midX, y: band.maxY))
        guard row >= 0, let card = table.rowView(atRow: row, makeIfNecessary: false) as? TimelineRowView,
            let portrait = card.visiblePortraitFrame else { return 0 }
        let portraitInTable = table.convert(portrait, from: card)
        let fragment = portraitInTable.maxY - band.maxY
        guard portraitInTable.minY < band.maxY, fragment > 0, fragment <= 8 else { return 0 }
        let under = CGRect(x: band.minX, y: band.maxY, width: band.width, height: fragment)
        return obscuresContent(under) ? 0 : fragment
    }

    /// How far below the bar's band a row under it may run and still be covered whole: a message line or two; a taller
    /// row (a picture, a poll's card, a long message) is left drawn.
    static let placedCoverReach: CGFloat = 48

    /// Whether `row` lies behind the resting banner and is absent from the visible ink.
    func isCoveredByUnreadLanding(_ row: Int) -> Bool {
        unreadLandingRows?.contains(row) == true
    }

    /// The native rows between the viewport top and its settled New line; where the list rests as the app placed it
    /// (`placedAt`) without its New line at rest, the rows under the bar and its gap. In both, a row that runs far below
    /// that band (a picture, a poll's card, a long message) is left drawn rather than hidden whole.
    private func unreadLandingRange() -> Range<Int>? {
        guard !unreadBar.isHidden, !isLiveScrolling else { return nil }
        let visible = scrollView.contentView.documentVisibleRect
        let marker = index(of: .readMarker)
        let landing = marker.flatMap { marker in
            UnreadBannerClearance.coveredBand(
                in: visible, markerTop: table.rect(ofRow: marker).minY, height: UnreadSinceBar.height,
                gap: NewMessagesCapsule.gapBelowHeader, atLiveEnd: isPinnedToLiveEdge)
        }
        let cover: CGRect
        var end = marker ?? displayed.count
        if let landing {
            cover = landing
        } else if let placedAt, abs(visible.minY - placedAt) <= 0.5 {
            let band = UnreadBannerClearance.markerOffset(height: UnreadSinceBar.height, gap: NewMessagesCapsule.gapBelowHeader)
            cover = CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: min(band, visible.height))
        } else {
            return nil
        }
        // A row that runs far below the band (a picture, a poll's card, a long message) is left drawn, whichever way the
        // list came to rest: covered whole, it left an empty band down to the New line (V2N-8, an ended poll's card).
        let reach = cover.maxY + Self.placedCoverReach
        let rows = table.rows(in: cover)
        if rows.length > 0, table.rect(ofRow: NSMaxRange(rows) - 1).maxY > reach {
            end = min(end, NSMaxRange(rows) - 1)
        }
        guard rows.length > 0, rows.location < end else { return nil }
        let covered = rows.location..<min(NSMaxRange(rows), end)
        if let focused = focus.row.flatMap(index(of:)), covered.contains(focused) {
            return nil
        }
        return covered
    }

    /// Reformat when the calendar context changes. Only the inline handoff, a resize or a direction
    /// change can move a given label within the pill view, whose font and metrics are fixed.
    private func stickyLayout(of separator: DaySeparatorItem, top: CGFloat) -> DatePillLayout {
        let today = rowContext.today
        let locale = rowContext.locale
        let width = stickyDate.bounds.width
        let label: String
        if let saved = measuredDay, saved.item == separator, saved.today == today, saved.locale == locale {
            if saved.width == width, saved.layout.frame.minY == top, saved.layout.direction == stickyDate.userInterfaceLayoutDirection {
                return saved.layout
            }
            label = saved.layout.label
        } else {
            label = DayDividerLabel.text(of: separator, today: today, locale: locale)
        }
        let layout = stickyDate.measure(label: label, top: top)
        measuredDay = (separator, today, locale, width, layout)
        return layout
    }

    /// Keep the day visible through a gesture. At rest, leave the message readable and clickable.
    private func showStickyDate(_ layout: DatePillLayout) {
        if !isLiveScrolling, scrollHoverRest == nil, !stickyDate.isInteracting {
            let plate = table.convert(layout.frame, from: stickyDate)
            if obscuresContent(plate) {
                stickyDate.show(.hidden)
                return
            }
        }
        stickyDate.showFloating(layout, material: .content, fadeSeconds: 0)
    }

    /// Draw the rule alone while either edge of the viewport cuts through a date button.
    private func dividersCutByViewport(in visible: NSRect) -> Set<TimelineRowID> {
        let metrics = stickyDate.metrics
        var hidden: Set<TimelineRowID> = []
        for edge in [visible.minY, visible.maxY] {
            let row = table.row(at: NSPoint(x: visible.midX, y: edge))
            guard displayed.indices.contains(row), Self.isDaySeparator(displayed[row]) else { continue }
            let top = table.rect(ofRow: row).minY + metrics.inlineTop
            if top < edge - 0.5, top + metrics.pillHeight > edge + 0.5 {
                hidden.insert(displayed[row].id)
            }
        }
        return hidden
    }

    /// An inline date can sit just below the point where it would stick, still partly under
    /// a jump button. Keep its rule and restore the date once its whole face clears the controls.
    private func dividersUnderTopControls(in visible: NSRect) -> Set<TimelineRowID> {
        var cover = unreadBar.isHidden ? 0 : UnreadSinceBar.cover(gap: NewMessagesCapsule.gapBelowHeader)
        for pill in visibleJumpPills {
            let bottom = table.convert(pill.bounds, from: pill).maxY - visible.minY
            cover = max(cover, bottom + TranscriptOverlayMetrics.gap)
        }
        guard cover > 0 else { return [] }
        let strip = NSRect(x: visible.minX, y: visible.minY, width: visible.width, height: cover)
        let rows = table.rows(in: strip)
        guard rows.length > 0 else {
            return []
        }
        return Set((rows.location..<NSMaxRange(rows)).compactMap { row in
            guard displayed.indices.contains(row), Self.isDaySeparator(displayed[row]),
                !stickyDate.metrics.inlineClearsCover(separatorTop: table.rect(ofRow: row).minY, viewportTop: visible.minY, cover: cover)
            else {
                return nil
            }
            return displayed[row].id
        })
    }

    /// Ignore the divider that a floating date replaces. Work in each visible row's coordinates
    /// so a long message only needs to check the lines that meet the overlay.
    private func obscuresContent(_ rect: NSRect) -> Bool {
        let rows = table.rows(in: rect)
        guard rows.length > 0 else { return false }
        for index in rows.lowerBound..<rows.upperBound {
            guard displayed.indices.contains(index), !Self.isDaySeparator(displayed[index]), !isCoveredByUnreadLanding(index) else { continue }
            // A jump can reach the destination before AppKit has mounted the
            // one or two rows under the date. Check those visible rows now.
            guard let row = table.rowView(atRow: index, makeIfNecessary: !applyingUpdate && !isLiveScrolling) as? TimelineRowView,
                  row.item?.id == displayed[index].id else { return true }
            let local = row.convert(rect, from: table)
            if row.overlayObstacles(in: local).contains(where: { $0.intersects(local) }) { return true }
            if let editor = row.inlineEditor, editor.convert(rect, from: table).intersects(editor.bounds) { return true }
        }
        return false
    }

    /// Whether `item` is a day divider.
    private static func isDaySeparator(_ item: TimelineItem) -> Bool {
        if case .daySeparator = item.content { true } else { false }
    }
}

/// The table's data and row views.
extension TimelineViewController: NSTableViewDataSource, NSTableViewDelegate {
    package func numberOfRows(in tableView: NSTableView) -> Int {
        displayed.count
    }

    /// A lookup: every row's height was computed before it was inserted.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        statistics.heightLookups += 1
        guard displayed.indices.contains(row), let measurement = rowMeasurements[displayed[row].id] else {
            return TimelineRowMetrics.compactHeight
        }
        return measurement.height
    }

    /// A reused row view of the row's kind, configured with precomputed values.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard let configuration = configuration(at: row) else {
            return nil
        }
        let identifier = TimelineRowMetrics.kind(of: configuration.item).reuseIdentifier
        let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? TimelineRowView ?? TimelineRowView()
        view.readMarkerLabelOverlaid = configuration.item.id == .readMarker
        view.textView.inlineImages = environment.inlineImages
        view.tileAnimations = tileAnimations
        view.configure(configuration)
        view.dividerPillHidden = hiddenDividerPills.contains(configuration.item.id)
        view.thread = openThreadRoot.map { configuration.item.answers(to: .item(.event($0))) } == true ? .openBeside : .closed
        view.repliesBar.hasDraft = hasReplyDraft(configuration.item)
        view.tableKeyboardFocus = table.keyboardFocus
        showJump(in: view, item: configuration.item)
        view.inlineEditor = inlineEdit?.item == configuration.item.id ? inlineEdit?.cover.editor : nil
        if configuration.item.id == menuItem {
            // A row reloaded while its message menu shows keeps its hover look (C65).
            view.setHovering(true)
        }
        statistics.rowConfigurations += 1
        return view
    }

    /// A row view left the table (scrolled away, or the rows were reloaded): its text's inline image interest goes with
    /// it at once (ES 1.8.5, C78), not when AppKit next reuses the view.
    package func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        (rowView as? TimelineRowView)?.leftTable()
    }

    /// A row view joined the table: a view AppKit brings back without configuring it again asks again for the inline
    /// images it released when it left.
    package func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        (rowView as? TimelineRowView)?.joinedTable()
        if row == messageReceiptRow { placeMessageReceipt() }
    }

    /// The row view draws everything; its one cell view, which draws nothing, is where Accessibility finds the message
    /// and its parts (`TimelineRowCell`).
    /// The cell AppKit asks for is the cell of `row`, also for a row it has no row view for (an assistive client walking
    /// rows that are not loaded): it answers from that row's view when the table has one, and otherwise with that row's
    /// own words (`TimelineMessageElement.standIn`), never from the row its reused cell served before (row K6).
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let reused = tableView.makeView(withIdentifier: TimelineRowCell.reuseIdentifier, owner: nil) as? TimelineRowCell ?? TimelineRowCell()
        // A cell placed in a row view still answers for that row: it is never made to answer for another; a spare does.
        let cell: TimelineRowCell
        if reused.placedIn == nil {
            cell = reused
        } else if let spare = standInCell, spare.placedIn == nil {
            cell = spare
        } else {
            cell = TimelineRowCell()
            standInCell = cell
        }
        if let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) as? TimelineRowView {
            cell.element.row = rowView
            cell.element.standIn = nil
        } else {
            cell.element.row = nil
            cell.element.standIn = displayed.indices.contains(row) ? TimelineRowDescription(item: displayed[row], context: rowContext) : nil
        }
        return cell
    }

    /// A pointer press selects no message (`TimelineSelection`); the arrow keys and assistive applications do.
    package func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
        TimelineSelection.allowed(proposedSelectionIndexes, pointer: table.pointer)
    }

    /// Keyboard focus follows the selected row while the table is first responder.
    package func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        if displayed.indices.contains(row) {
            keyboardArrivalRing.isHidden = true
        }
        defer { placeUnreadLandingCover() }
        guard displayed.indices.contains(row), table.keyboardFocus == .focused else {
            if case .keyboard = focus {
                focus = .none
            }
            return
        }
        focus = .keyboard(displayed[row].id)
    }
}

/// The window-wide services a timeline uses.
package struct TimelineEnvironment {
    /// Where frames come from.
    package let scheduler: any FrameScheduling
    /// Row text measurement and preparation.
    package let textLayout: TimelineTextLayout
    package let publisher: AttentionPublisher
    /// Which of the window's timelines this one is for the publisher: the conversation card's history, or the thread
    /// card's thread, whose seen rows the receipt gate receipts in that thread (PN 1.11.3, `threading.md`).
    package let slot: TimelineSlot
    /// The continuous clock visibility instants are read from.
    package let clock: any InstantClock
    /// New-message announcements.
    package let announcer: NewMessageAnnouncer
    /// Accessibility notifications.
    package let poster: any AccessibilityPosting
    /// Media interest of the viewport, when media is shown.
    package let media: TimelineMediaInterest?
    /// The inline pictures and custom emotes of the rows' text, when media is shown; without it their slots keep the
    /// placeholder.
    package let inlineImages: TimelineInlineImages?
    /// The locale lists are formatted in.
    package let locale: Locale
    /// Task tracking for the timeline and its previews.
    package let taskActivity: Activity
    /// Where day dividers read the current local day from (DESIGN C45).
    package let today: any TranscriptDayReading
    /// The people's pictures the rows show (C28), when pictures are shown; without it every person keeps the default
    /// avatar.
    package let people: TimelinePeoplePhotos?
    /// The window's quick reactions and the account's recent emoji in the picker.
    package let reactions: RecentReactions
    /// The accessibility display settings the timeline's own drawing follows (a search jump's flash fades at once under
    /// Reduce Motion): the window's, so a window built with fixed settings never reads this Mac's.
    package let options: DisplayOptionsSource
    /// The composition's clock and activity for animated media. Without them tiles keep their first frame.
    package let animationTime: TimeSource?
    /// The link previews of the rows (ES 1.5.8), when previews are shown; without it no row asks for one.
    package let previews: TimelineLinkPreviews?

    package init(
        scheduler: any FrameScheduling, textLayout: TimelineTextLayout, publisher: AttentionPublisher, clock: any InstantClock,
        announcer: NewMessageAnnouncer, poster: any AccessibilityPosting, media: TimelineMediaInterest?,
        inlineImages: TimelineInlineImages? = nil, locale: Locale,
        taskActivity: Activity = .current, today: any TranscriptDayReading = UnknownTranscriptDay(), people: TimelinePeoplePhotos? = nil,
        reactions: RecentReactions = RecentReactions(),
        options: DisplayOptionsSource = .shared, slot: TimelineSlot = .conversation, previews: TimelineLinkPreviews? = nil,
        animationTime: TimeSource? = nil
    ) {
        self.slot = slot
        self.previews = previews
        self.taskActivity = taskActivity
        self.today = today
        self.people = people
        self.reactions = reactions
        self.options = options
        self.animationTime = animationTime
        self.scheduler = scheduler
        self.textLayout = textLayout
        self.publisher = publisher
        self.clock = clock
        self.announcer = announcer
        self.poster = poster
        self.media = media
        self.inlineImages = inlineImages
        self.locale = locale
    }
}

/// Whether a timeline's rows are reported to the attention publisher.
nonisolated package enum TimelineAttention: Sendable, Equatable {
    /// Its visible rows are reported, as on screen.
    case reported
    /// Another tab covers it: it reports no row.
    case setAside
}

/// Why Show Original's event could not be brought into view (DESIGN 3.8.6 keeps not found and not loaded apart).
nonisolated package enum OriginalUnreachable: Sendable, Equatable {
    /// The timeline reached the oldest row it can show without it.
    case notFound
    /// The older rows could not be loaded: a history fill or a thread's first open failed, and can be tried again.
    case notLoaded
}

/// Who looks for Show Original's event: the user's Show Original, or an update looking again for the one asked.
nonisolated enum OriginalSeek: Sendable, Equatable {
    /// The user asked.
    case byTheUser
    /// An update looks again.
    case again
}

/// Counts of one timeline view, so tests check the update rules with numbers.
nonisolated package struct TimelineViewStatistics: Sendable, Equatable {
    /// Updates applied to the table.
    package var applications = 0
    /// Rows inserted without a measured height (zero by construction).
    package var unmeasuredInserts = 0
    /// Off-main measurement jobs started.
    package var layoutJobs = 0
    /// Row views configured.
    package var rowConfigurations = 0
    /// Changes of what the rows offer that the loaded rows took without being configured (`followActions`).
    package var contextsTaken = 0
    /// Focus re-posts after a replaced row view.
    package var focusReposts = 0
    /// History requests made by scrolling.
    package var olderRequests = 0
    /// Requests for gaps inside the window.
    package var gapRequests = 0
    /// Rows measured again because their link previews arrived or one was hidden.
    package var previewUpdates = 0
    /// Row heights the table asked for (a lookup each; tests count what one update costs).
    package var heightLookups = 0
    /// The anchored passes the last width change made over the rows on screen (`layOutRowsOnScreen`).
    package var widthPasses = 0
    /// The rows those passes laid out, each once: the rows on screen at the start of one of the passes.
    package var widthRowsLaidOut = 0
}

/// Whether the controller asked for a frame that has not run.
nonisolated enum ControllerFrameRequest {
    /// No frame is pending.
    case idle
    /// A frame was asked for.
    case pending
}

/// Whether an off-main job runs.
nonisolated enum JobState {
    /// None runs.
    case idle
    /// One runs; the next frame looks again when it ends.
    case running
}

/// The width heights were computed for.
nonisolated enum MeasuredWidth: Equatable {
    /// None yet.
    case none
    case width(LayoutWidth)
}

/// Which row holds focus, by identity.
nonisolated enum TimelineFocus: Equatable {
    /// No row.
    case none
    /// The table's selected row while the table is first responder.
    case keyboard(TimelineRowID)
    /// The row VoiceOver or another assistive application focused.
    case accessibility(TimelineRowID)

    /// The focused row, if any.
    var row: TimelineRowID? {
        switch self {
        case .none: nil
        case .keyboard(let row), .accessibility(let row): row
        }
    }
}

/// The update at which something was asked for.
nonisolated enum AskedAt: Equatable {
    /// Never.
    case never
    /// At this revision of the shown rows and this read of the model's window (`TimelineModel.windowReads`): a window
    /// read again that draws the same rows (it grew through rows that draw nothing) may be asked beyond again.
    case update(rows: UInt64, window: UInt64)
}

/// What of a thread root's row the conversation keeps in place while the thread panel opens or closes beside it.
package enum ThreadRootAnchor: Sendable {
    /// The replies line under the message, which a click on it opened the thread from: the row's bottom, the message's
    /// text re-wrapping above it.
    case repliesLine
    /// The message's top (and its top trailing corner, where the hover bar's Reply in Thread stands): the hover bar, the
    /// message menu, the keyboard, and openings from elsewhere.
    case top

    /// The row edge a held anchor keeps.
    var edge: RowEdge {
        switch self {
        case .repliesLine: .bottom
        case .top: .top
        }
    }
}
