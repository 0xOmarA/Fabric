package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricRuntime
internal import FabricStrings
internal import FabricSync
internal import SwiftUI

/// The room list (ES 1.8.4): an `NSTableView` over a `RoomListModel` with fixed row heights, diffs by room ID with
/// moves inside one update, selection that follows the room, and reorders that wait for the user.
///
/// Moves wait while the list holds keyboard or accessibility focus (frozen until focus leaves or the user asks for a
/// refresh, then applied with one "Room list updated" announcement) and up to 2 s while only the pointer is over the
/// list (`RoomListReorderPolicy`); inserts, removals and badge updates always apply at once, in place. The account's
/// freshness is rendered as a status line, and while the store is being created it reads "Loading rooms" as each
/// committed skeleton segment's rooms appear (R2-PERFORMANCE-09).
///
/// ```swift
/// let list = RoomListViewController(environment: environment)
/// list.show(RoomListModel(account: key, reader: pool, feed: feed, scheduler: scheduler, freshness: board))
/// ```
package final class RoomListViewController: NSViewController, FrameClient {
    /// The height of the status line.
    package static let statusHeight: CGFloat = 22

    /// The window-wide services.
    private let environment: RoomListEnvironment
    /// The scroll view.
    private let scrollView = NSScrollView()
    /// The observation of the clip view's scrolling, ended with the controller.
    private var scrollObservation: NotificationObservation?
    /// The table.
    package let table = RoomListTableView(identifier: "rooms")
    /// The status line.
    private let status = RowTextView()
    /// The timer task of a pointer hold.
    private let tasks = ModelTasks()
    /// The list shown.
    package private(set) var model: RoomListModel?
    /// The rows the table shows.
    package private(set) var displayed: [RoomListItem] = []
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
    /// The status text shown, if any.
    package private(set) var statusText: String?
    /// The hover tracking area.
    private var tracking: NSTrackingArea?
    /// Counts for tests and diagnostics.
    package private(set) var statistics = RoomListViewStatistics()

    /// A controller over the window's services.
    package init(environment: RoomListEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the scroll view, the table and the status line.
    package override func loadView() {
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = table
        scrollView.contentView.postsBoundsChangedNotifications = true
        table.rowHeight = environment.density.rowHeight
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(L10n.roomListLabel())
        table.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: L10n.roomListUpdate()) { [weak self] in
                self?.refreshOrder()
                return true
            }
        ])
        table.onKeyboardFocus = { [weak self] focus in
            self?.policy.keyboard = focus
            self?.focusChanged()
        }
        let container = NSView()
        container.addSubview(status)
        container.addSubview(scrollView)
        view = container
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scrollView.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.scrolled()
        }
    }

    /// Frames the status line and the list, and tracks the pointer over the list.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let statusHeight = statusText == nil ? 0 : Self.statusHeight
        status.frame = NSRect(x: 0, y: view.bounds.height - statusHeight, width: view.bounds.width, height: statusHeight)
        scrollView.frame = NSRect(x: 0, y: 0, width: view.bounds.width, height: view.bounds.height - statusHeight)
        if let tracking {
            scrollView.removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        scrollView.addTrackingArea(area)
        tracking = area
    }

    /// Shows `model`'s list.
    package func show(_ model: RoomListModel) {
        guard self.model !== model else {
            return
        }
        self.model = model
        displayed = []
        pending = .none
        table.reloadData()
        requestFrame()
    }

    /// One frame: re-reads the model and applies its rows, holding or freezing moves as the policy says.
    package func frame(_ tick: FrameTick) {
        frameRequest = .idle
        guard let model else {
            return
        }
        let target = observedItems(of: model)
        showStatus(RoomListText.status(model.freshness))
        guard target != displayed else {
            pending = .none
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
        let decision: ReorderDecision =
            switch refresh {
            case .requested: .apply
            case .none: policy.decision(pendingSince: since, at: now)
            }
        refresh = .none
        switch decision {
        case .apply:
            apply(target)
            if case .frozen = pending {
                environment.poster.announce(L10n.roomListUpdated(), from: table)
                statistics.updateAnnouncements += 1
            }
            statistics.reorders += 1
            pending = .none
        case .hold(let until):
            apply(frozen)
            pending = .held(since: since)
            scheduleHold(until: until)
        case .freeze:
            apply(frozen)
            pending = .frozen(since: since)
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

    /// Keyboard or accessibility focus moved: frozen moves may apply.
    private func focusChanged() {
        requestFrame()
    }

    /// The items of the model, read under observation so the next change asks for a frame.
    private func observedItems(of model: RoomListModel) -> [RoomListItem] {
        withObservationTracking {
            _ = model.freshness
            return model.content.items
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.requestFrame()
            }
        }
    }

    /// Applies `list` in one update, keeping the selected room selected.
    private func apply(_ list: [RoomListItem]) {
        let selected = displayed.indices.contains(table.selectedRow) ? displayed[table.selectedRow].id : nil
        let diff = ListDiffer.diff(from: displayed, to: list)
        let plan = TableUpdatePlan(from: displayed.map(\.id), to: list.map(\.id), diff: diff)
        displayed = list
        restoringSelection = .restoring
        table.beginUpdates()
        plan.apply(to: table)
        table.endUpdates()
        for index in plan.updates {
            (table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView)?.configure(
                list[index], density: environment.density, locale: environment.locale, avatars: environment.avatars)
        }
        if let selected, let index = list.firstIndex(where: { $0.id == selected }), table.selectedRow != index {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        restoringSelection = .idle
        statistics.applications += 1
    }

    /// Shows the status line, or hides it while live.
    private func showStatus(_ text: String?) {
        guard text != statusText else {
            return
        }
        statusText = text
        status.show(text.map { [RowLine(text: $0, frame: NSRect(x: 12, y: 3, width: max(view.bounds.width - 24, 0), height: 16), style: .secondary)] } ?? [])
        status.setAccessibilityElement(text != nil)
        status.setAccessibilityRole(.staticText)
        status.setAccessibilityLabel(text)
        view.needsLayout = true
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
        let visible = scrollView.contentView.documentVisibleRect
        if table.bounds.height - visible.maxY < visible.height {
            model?.loadMore()
        }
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
        displayed.count
    }

    /// A reused, configured room row.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard displayed.indices.contains(row) else {
            return nil
        }
        let view = tableView.makeView(withIdentifier: RoomListRowView.reuseIdentifier, owner: nil) as? RoomListRowView ?? RoomListRowView()
        view.configure(displayed[row], density: environment.density, locale: environment.locale, avatars: environment.avatars)
        view.onAccessibilityFocus = { [weak self] focus in
            self?.rowAccessibilityFocus(focus)
        }
        return view
    }

    /// Rows have no cell views.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        nil
    }

    /// The type-select string of a row: its title.
    package func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        displayed.indices.contains(row) ? RoomListText.title(displayed[row].title, locale: environment.locale) : nil
    }

    /// A user's selection opens the room, saying whether the pointer or the keyboard chose it (which decides where
    /// keyboard focus goes, ES 1.8.7).
    package func tableViewSelectionDidChange(_ notification: Notification) {
        guard case .idle = restoringSelection, displayed.indices.contains(table.selectedRow) else {
            return
        }
        let origin: OpenOrigin = table.keyboardFocus == .focused ? .keyboard : .pointer
        environment.open(displayed[table.selectedRow].id, origin)
    }
}

/// The window-wide services of the room list.
package struct RoomListEnvironment {
    /// Where frames come from.
    package let scheduler: any FrameScheduling
    /// The continuous clock pointer holds are measured on.
    package let clock: any InstantClock
    /// Accessibility notifications.
    package let poster: any AccessibilityPosting
    /// The locale texts are formatted in.
    package let locale: Locale
    /// The row density.
    package let density: RoomListDensity
    /// Opens a room chosen in the list.
    package let open: (RoomId, OpenOrigin) -> Void
    /// The rooms' avatar images.
    package let avatars: any RoomAvatarImages

    /// An environment from its parts.
    package init(
        scheduler: any FrameScheduling, clock: any InstantClock, poster: any AccessibilityPosting, locale: Locale, density: RoomListDensity,
        avatars: any RoomAvatarImages, open: @escaping (RoomId, OpenOrigin) -> Void
    ) {
        self.scheduler = scheduler
        self.clock = clock
        self.poster = poster
        self.locale = locale
        self.density = density
        self.avatars = avatars
        self.open = open
    }
}

/// How a room was chosen.
nonisolated package enum OpenOrigin: Sendable, Equatable {
    /// A pointer click: focus moves to the room's composer.
    case pointer
    /// The keyboard inside the list: focus stays in the list.
    case keyboard
}

/// Counts of one room list view, so tests check the reorder rules with numbers.
nonisolated package struct RoomListViewStatistics: Sendable, Equatable {
    /// Updates applied to the table.
    package var applications = 0
    /// Updates that applied waiting moves.
    package var reorders = 0
    /// "Room list updated" announcements.
    package var updateAnnouncements = 0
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

/// Whether the controller restores the selection itself.
nonisolated private enum SelectionRestore {
    /// Selection changes are the user's.
    case idle
    /// The controller is restoring the selection after an update.
    case restoring
}
