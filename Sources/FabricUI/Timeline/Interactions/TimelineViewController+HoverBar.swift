package import AppKit
package import FabricComponents
internal import FabricPlatform
package import FabricCore
package import FabricPresentation
internal import FabricRichText
internal import FabricSync
internal import FabricTextLayout

/// The card's hover bar and the rows' interactions (DESIGN.md C51 to C54): the timeline places its one bar at the
/// hovered row's top trailing corner, within the visible list. It shows the first three of the window's recent
/// reactions (the account's `m.recent_emoji`, then Slack's defaults), keeps the bar while the pointer is over the row
/// or the bar, and hands the bar's cells and the rows' interactions to the app with the timeline they came from.
///
/// Which message the pointer hovers is decided in one place, `pointerPlace(at:crossing:)`, from where the pointer is: the
/// bar's whole area belongs to the message it shows for, so the part of it over the row before never hovers that row;
/// a diagonal move towards that overhang can briefly keep the strip in reach. The rows and the bar each report the
/// pointer's place. The answer must not depend on the order AppKit sends their enter and exit events in.
extension TimelineViewController {
    /// The least room the hover bar's tooltips keep from the window's edge.
    static let hoverBarTooltipEdgeRoom: CGFloat = 25.5

    /// Adds the bar above the scroll view, hidden.
    func installHoverBar(in container: NSView) {
        hoverBar.isHidden = true
        hoverBar.onCell = { [weak self] cell, anchor in
            self?.hoverCellChosen(cell, anchor: anchor)
        }
        hoverBar.onPointer = { [weak self] crossing, point in
            self?.pointerCrossed(crossing == .entered ? .enteredBar : .leftBar, at: point)
        }
        // Slack sets the hover bar's tooltips above it, kept further in from the window's edge than other tooltips.
        hoverBar.tooltipPlacement = TooltipPlacement(.above, edgeRoom: Self.hoverBarTooltipEdgeRoom)
        container.addSubview(hoverBar)
    }

    /// The row the pointer entered or left, or that became or stopped being keyboard-selected.
    package func hoverChanged(_ row: TimelineRowView, hovering: Bool) {
        if hovering {
            hoverLooks.add(row)
            guard let item = row.item, inlineEdit?.item != item.id else {
                return
            }
            guard HoverBarCells.offersBar(item) else {
                hideHoverBar()
                return
            }
            if let shown = hoveredRow, shown !== row {
                shown.setHovering(false)
            }
            hoveredItem = item.id
            readReaders(of: item)
            placeHoverBar()
        } else if hoveredItem == row.item?.id, menuItem != row.item?.id {
            hideHoverBar()
        }
    }

    /// The pointer entered `row` at `point` (window coordinates).
    package func pointerEntered(_ row: TimelineRowView, at point: CGPoint) {
        pointerCrossed(.entered(row), at: point)
    }

    /// The pointer left `row` at `point` (window coordinates).
    package func pointerLeft(_ row: TimelineRowView, at point: CGPoint) {
        pointerCrossed(.left(row), at: point)
    }

    /// The pointer moved to `point` (window coordinates) inside `row`: the hover changes only if what the pointer is
    /// over changed, as it does when something that covered the list (a modal, a card) went away under it.
    package func pointerMoved(in row: TimelineRowView, to point: CGPoint) {
        pointerCrossed(nil, at: point)
    }

    /// The pointer crossed into or out of a row or the bar at `point`: the hover follows the pointer's place. While a
    /// message menu card shows, the card covers the transcript and the pointer only crosses rows on its way to the card's
    /// items: the place is kept and applied when the card goes, and the menu's row keeps its hover and the bar (Slack's
    /// do, `message-actions/015`).
    private func pointerCrossed(_ crossing: PointerCrossing?, at point: CGPoint) {
        let previous = pointerReport?.point
        pointerReport = PointerReport(point: point, crossing: crossing)
        guard scrollHoverRest == nil else { return }
        defer { resumeAfterAction(at: point) }
        let reach = clickReach(at: point)
        let place = pointerPlace(at: point, crossing: crossing, reach: reach)
        guard crossing != nil || place != pointerOver || hoverApproach != nil else { return }
        if reach == .list, menuItem == nil, case .row(let next) = place, next != hoveredItem,
            let previous, approachingBar(from: previous, to: point)
        {
            return
        }
        cancelApproach()
        pointerOver = place
        if menuItem == nil {
            applyPointer(place, lingers: reach != .elsewhere)
        }
    }

    /// The upper part of the bar projects into the preceding message. On a diagonal path the
    /// pointer can cross that message a few frames before reaching the bar. Keep it only while
    /// heading into the bar's near edge, with a short deadline if the pointer stops in the gap.
    private func approachingBar(from previous: CGPoint, to point: CGPoint) -> Bool {
        guard case .row(let current) = pointerOver, current == hoveredItem, !hoverBar.isHidden, !selectionDragging else { return false }
        if previous == point { return hoverApproach != nil }
        let bar = hoverBar.convert(hoverBar.bounds, to: nil)
        let right = view.userInterfaceLayoutDirection != .rightToLeft
        let remaining = right ? bar.minX - point.x : point.x - bar.maxX
        let travel = right ? point.x - previous.x : previous.x - point.x
        let rise = point.y - previous.y
        guard remaining > 0, remaining <= 160, point.y >= bar.midY, point.y < bar.maxY,
            travel > abs(rise), rise * remaining <= travel * (bar.maxY - point.y + 2)
        else { return false }
        cancelApproach()
        let clock = OpenedClock.continuous(of: environment.animationTime ?? .system)
        let deadline = clock.now.advanced(by: MotionToken.hoverBarLinger.duration)
        hoverApproach = tasks.spawnCancellable { [weak self] in
            do { try await clock.sleep(until: deadline) } catch { return }
            guard let self, !Task.isCancelled else { return }
            hoverApproach = nil
            guard hoveredItem == current, pointerReport?.point == point, menuItem == nil else { return }
            pointerCrossed(nil, at: point)
        }
        return true
    }

    /// Drops the pending pointer path once the toolbar is reached or the target changes.
    private func cancelApproach() {
        hoverApproach?.cancel()
        hoverApproach = nil
    }

    /// Don't light up each message passing under a still pointer. Re-hit the final position once, when
    /// the wheel comes to rest. Keyboard selection, a menu, and a programmatic jump retain their own rules.
    func pausePointerHoverWhileScrolling() {
        cancelApproach()
        liveActionAnchor = nil
        guard menuItem == nil, table.rowsHeight > scrollView.contentView.bounds.height else { return }
        if scrollHoverRest == nil, table.selectedRow < 0 {
            pointerOver = .nothing
            applyPointer(.nothing, lingers: false)
        }
        scrollHoverRest?.cancel()
        let clock = OpenedClock.continuous(of: environment.animationTime ?? .system)
        let deadline = clock.now.advanced(by: Self.scrollerRest)
        scrollHoverRest = tasks.spawnCancellable { [weak self] in
            do {
                try await clock.sleep(until: deadline)
            } catch { return }
            guard let self, !Task.isCancelled else { return }
            scrollHoverRest = nil
            guard menuItem == nil, !selectionDragging, table.selectedRow < 0, pointerReport != nil,
                let point = pointerLocation()
            else { return }
            pointerReport = PointerReport(point: point, crossing: nil)
            let place = pointerPlace(at: point, crossing: nil)
            pointerOver = place
            applyPointer(place, lingers: false)
            followLinkUnderPointer()
        }
    }

    /// A delayed hit test belongs to the conversation that started the gesture.
    func resetScrollHover() {
        liveActionAnchor = nil
        scrollHoverRest?.cancel()
        scrollHoverRest = nil
    }

    /// The rows moved under a pointer that did not move (a scroll, the list following new messages): the bar has been
    /// placed over its row's new position, and the hover goes to what is under the pointer now, the bar's message while
    /// the pointer is still over the bar; the shown replies bars follow too. Only while the pointer is over the
    /// transcript.
    func pointerRested() {
        guard scrollHoverRest == nil, let over = pointerOver, over != .nothing, let point = pointerLocation() else {
            return
        }
        cancelApproach()
        pointerReport = PointerReport(point: point, crossing: nil)
        let place = pointerPlace(at: point, crossing: nil)
        // Applied when the place changed, or when the row under the pointer is a view that lost its hover look (reloaded
        // under it): otherwise every row is already as the place says, and a frame of the scroll touches none.
        let lostLook: Bool =
            if case .row(let id) = place, let row = rowView(under: point), row.item?.id == id { !row.hovering } else { false }
        let changed = place != pointerOver || lostLook
        pointerOver = place
        if changed, menuItem == nil {
            // A pane opening or rows moving can leave the stationary pointer outside the
            // transcript. The grace period is only for the pointer crossing a gap by hand.
            applyPointer(place, lingers: false)
        }
        followPointerInBar()
        // Only the rows on screen: a replies bar scrolled out of sight is under no pointer.
        let shown = table.rows(in: scrollView.contentView.documentVisibleRect)
        for index in shown.location..<NSMaxRange(shown) {
            HoverWork.rowVisits += 1
            if let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView, !row.repliesBar.isHidden {
                row.repliesBar.pointerIsAt(point)
            }
        }
    }

    /// The bar's cells draw their hover fill where the pointer was last reported, after the bar moved or showed under
    /// a pointer that may not have moved.
    private func followPointerInBar() {
        let point = hoverBar.isHidden ? nil : pointerReport?.point
        let followed = BarFollow(frame: hoverBar.frame, point: point, cells: hoverBar.cells, disabled: hoverBar.disabled)
        // Nothing moved since the last time: the cells' fill already follows the pointer, and no hit test is needed.
        guard followed != barFollowed else {
            return
        }
        barFollowed = followed
        hoverBar.pointerIsAt(point)
    }

    /// The rows were updated: the bar shows its message's cells as the message now has them (a reaction the account
    /// gave arrived and draws pressed, one it took back no longer does), or goes when the message offers none.
    func refreshHoverBar() {
        if hoveredItem != nil {
            placeHoverBar()
        }
    }

    /// Only a reachable control can interrupt following the newest message. Moving over ordinary
    /// text, a keyboard highlight, and a stale hover behind a sheet all leave the live edge alone.
    func actionUnderPointer(at position: CGPoint? = nil) -> TimelineRowID? {
        guard let hoveredItem, let point = position ?? pointerLocation(), menuItem == nil,
            scrollHoverRest == nil, !selectionDragging,
            case .view(let hit) = view.windowHit(at: point)
        else { return nil }
        if !hoverBar.isHidden, hit.isDescendant(of: hoverBar) { return hoveredItem }
        guard let row = hoveredRow, hit.isDescendant(of: row) else { return nil }
        if hit.isDescendant(of: row.repliesBar) || row.pills.buttons.contains(where: { hit.isDescendant(of: $0) }) {
            return hoveredItem
        }
        return nil
    }

    /// The rows were applied immediately and the new-messages pill counted them. Follow once
    /// when the pointer leaves, unless the person has begun reading or acting on the message.
    private func resumeAfterAction(at point: CGPoint) {
        guard let held = liveActionAnchor, !applyingUpdate, menuItem == nil,
            actionUnderPointer(at: point) != held.row else { return }
        liveActionAnchor = nil
        guard abs(held.origin - scrollView.contentView.bounds.minY) < 0.5, shownHoldsNewest,
            !isLiveScrolling, !selectionDragging, !isPinnedToLiveEdge else { return }
        scrollToLiveEdge()
        hideJumpPill()
    }

    /// Window updates need not be posted between a row move and the next displayed frame.
    private func dismissBarTooltip() {
        if let target = Tooltips.shared.target, target.isDescendant(of: hoverBar) {
            Tooltips.shared.dismiss()
        }
    }

    /// Where the pointer is, in window coordinates, while the window tracks it (its key window); a test sets
    /// `pointerSource` instead.
    private func pointerLocation() -> CGPoint? {
        if let pointerSource {
            return pointerSource()
        }
        guard let window = FormKit.window(of: view), window.isVisible else {
            return nil
        }
        return SuiteTrackingLocation.point(in: window) ?? window.mouseLocationOutsideOfEventStream
    }

    /// What the pointer at `point` (window coordinates) is over, for the hover. A message is hovered only where a click
    /// would reach it: where the window's hit test lands on the bar, the bar's message, whose whole area belongs to it;
    /// where it lands in the list, the row under the pointer; anywhere else, nothing, as where a modal's scrim, a card,
    /// a pill or anything else that takes the click lies over the list. `crossing` is the enter or exit that reported
    /// the point, which settles a point on the edge of what it crossed: entering the bar or a row puts the pointer in
    /// it, leaving one puts it out of it.
    func pointerPlace(at point: CGPoint, crossing: PointerCrossing?) -> PointerPlace {
        pointerPlace(at: point, crossing: crossing, reach: clickReach(at: point))
    }

    /// `pointerPlace(at:crossing:)` for a point whose click reach is already known.
    private func pointerPlace(at point: CGPoint, crossing: PointerCrossing?, reach: ClickReach) -> PointerPlace {
        guard reach != .elsewhere, reach != .outside else {
            return .nothing
        }
        // Tracking areas can be replaced or extend past an unclipped view. A stale entry
        // must not steal the hover, nor a stale exit drop a button a click would still reach.
        if reach == .bar || (crossing == .enteredBar && !hoverBar.isHidden && hoverBar.bounds.contains(hoverBar.convert(point, from: nil))) {
            return .bar
        }
        if case .entered(let row) = crossing, row.bounds.contains(row.convert(point, from: nil)), let id = row.item?.id,
            index(of: id).map({ !isCoveredByUnreadLanding($0) }) == true
        {
            return .row(id)
        }
        let left: TimelineRowView? = if case .left(let row) = crossing { row } else { nil }
        guard let row = rowView(under: point), let id = row.item?.id,
            row !== left || row.bounds.insetBy(dx: 0.5, dy: 0.5).contains(row.convert(point, from: nil))
        else {
            return .nothing
        }
        return .row(id)
    }

    /// What a click at `point` (window coordinates) would reach, by the window's own hit test: the bar, the list (a
    /// row, its parts, the inline editor, the scroller), or something else lying over them or beside them. Outside a
    /// window, nothing covers the list.
    private func clickReach(at point: CGPoint) -> ClickReach {
        let hit: NSView
        switch view.windowHit(at: point) {
        case .outsideWindow: return .list
        case .nothing: return .outside
        case .view(let found): hit = found
        }
        if !hoverBar.isHidden, hit.isDescendant(of: hoverBar) {
            return .bar
        }
        return hit.isDescendant(of: scrollView) ? .list : .elsewhere
    }

    /// The row view under `point` (window coordinates) in the shown part of the list.
    private func rowView(under point: CGPoint) -> TimelineRowView? {
        let clip = scrollView.contentView
        guard clip.bounds.contains(clip.convert(point, from: nil)) else {
            return nil
        }
        let index = table.row(at: table.convert(point, from: nil))
        guard index >= 0, !isCoveredByUnreadLanding(index) else {
            return nil
        }
        return table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
    }

    /// Gives the hover to what the pointer is over: the bar's row or the row under it takes the hover look and the bar,
    /// and every other row loses its hover look; over nothing, every row loses it, and the bar goes with its row's. A
    /// keyboard-selected row's bar, which no pointer hover gave, stays. The bar lingers (`hoverBarLinger`) after the
    /// pointer leaves the row and the bar, but not when something that takes the click lies under the pointer (a scrim,
    /// a pill: `lingers` false), since nothing under it is hovered.
    private func applyPointer(_ place: PointerPlace, afterLinger: Bool = false, lingers: Bool = true) {
        if place == .nothing, lingers, !afterLinger, let id = hoveredItem, hoveredRow?.hovering == true, !hoverBar.isHidden {
            guard hoverExit == nil else { return }
            let clock = OpenedClock.continuous(of: environment.animationTime ?? .system)
            hoverExit = tasks.spawnCancellable { [weak self] in
                try? await clock.sleep(for: MotionToken.hoverBarLinger.duration)
                guard !Task.isCancelled, let self else { return }
                hoverExit = nil
                guard hoveredItem == id, pointerOver == .nothing, menuItem == nil else { return }
                applyPointer(.nothing, afterLinger: true)
            }
            return
        }
        hoverExit?.cancel()
        hoverExit = nil
        watchPointerOnBar(place == .bar)
        let target: TimelineRowView?
        switch place {
        case .bar: target = hoverBar.isHidden ? nil : hoveredRow
        case .row(let id): target = shownRow(of: id)
        case .nothing: target = nil
        }
        if let target {
            if !target.hovering {
                target.setHovering(true)
            } else if hoveredItem != target.item?.id {
                hoverChanged(target, hovering: true)
            }
        }
        // Only the rows that took a hover look (each passes `hoverChanged` as it does), not every loaded row.
        for row in hoverLooks.allObjects {
            HoverWork.rowVisits += 1
            if row !== target, row.hovering {
                row.setHovering(false)
            }
            if !row.hovering {
                hoverLooks.remove(row)
            }
        }
    }

    /// While the pointer is read as over the bar, looks at the real cursor every `barLeaveCheck` and, once it has left
    /// the bar, decides the hover again as the bar's exit would: AppKit reports no exit from a bar that appeared under
    /// a pointer already over it, and the bar stayed over its message after the pointer left the messages (V2N-23, K27
    /// 1127-124821-2e84). `watching` false stops the look.
    private func watchPointerOnBar(_ watching: Bool) {
        guard watching else {
            barWatch?.cancel()
            barWatch = nil
            return
        }
        guard barWatch == nil else {
            return
        }
        let clock = OpenedClock.continuous(of: environment.animationTime ?? .system)
        barWatch = tasks.spawnCancellable { [weak self] in
            while !Task.isCancelled {
                try? await clock.sleep(for: Self.barLeaveCheck)
                guard !Task.isCancelled, let self, self.pointerOver == .bar, !self.hoverBar.isHidden else {
                    break
                }
                guard let point = self.pointerLocation(), !self.hoverBar.convert(self.hoverBar.bounds, to: nil).contains(point) else {
                    continue
                }
                self.barWatch = nil
                self.pointerCrossed(.leftBar, at: point)
                return
            }
            self?.barWatch = nil
        }
    }

    /// How often the real cursor is looked at while the pointer is read as over the bar.
    static let barLeaveCheck = Duration.milliseconds(200)

    /// The loaded row view of `id`.
    private func shownRow(of id: TimelineRowID) -> TimelineRowView? {
        guard let index = index(of: id) else {
            return nil
        }
        return table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
    }

    /// Opens `row`'s message menu, or `supplied` (a secondary click's, `TimelineRowView.contextMenu(for:)`), as Slack's
    /// card (C65) from `anchor`: the row keeps its hover look for as long as the card shows, and the bar shows with More
    /// pressed when `pressingMore`, as Slack's do (`message-actions/015`, `001`). False when the row has no menu.
    @discardableResult
    package func openMessageMenu(
        of row: TimelineRowView, from anchor: NSView, placement: MenuCard.Placement, menu supplied: NSMenu? = nil, pressingMore: Bool = true
    ) -> Bool {
        guard let item = row.item, let menu = supplied ?? row.messageMenu() else {
            return false
        }
        if !row.hovering {
            row.setHovering(true)
        }
        menuItem = item.id
        hoverBar.pressMore(pressingMore)
        guard let card = MenuCard.show(menu, from: anchor, placement: placement, onClose: { [weak self] _ in self?.messageMenuClosed() }) else {
            messageMenuClosed()
            return false
        }
        menuCard = card
        menuCardItem = item.id
        menuCardTimeline = model?.key
        menuGrowth = row.messageMenuGrowth(of: menu)
        return true
    }

    /// Opens the message menu of the shown row `id` as Slack's card from `anchor` (the thread card's ⋯ opens its root's),
    /// kept by this timeline so it closes with its conversation and its message (`closeMenuCard`). False when the row is
    /// not shown or offers nothing.
    @discardableResult
    package func openMessageMenuCard(of id: TimelineRowID, from anchor: NSView, supplement: (NSMenu) -> Void = { _ in }) -> Bool {
        // An event's ID finds an own message named by its transaction; the card belongs to the row's own name.
        let id = TimelineItem.row(id, in: displayed)?.id ?? id
        guard let menu = messageMenu(of: id) else { return false }
        supplement(menu)
        guard let card = MenuCard.show(menu, from: anchor, onClose: { [weak self] _ in self?.itemMenuClosed() }) else {
            return false
        }
        menuCard = card
        menuCardItem = id
        menuCardTimeline = model?.key
        menuGrowth = itemMenuGrowth(of: id, menu: menu)
        return true
    }

    /// Closes the message menu card this timeline opened, if one shows: its conversation was replaced or hidden, or its
    /// message left the transcript.
    package func closeMenuCard() {
        menuCard?.close(.cancelled)
    }

    /// The card `openMessageMenuCard` opened closed.
    private func itemMenuClosed() {
        menuCard = nil
        menuCardItem = nil
        menuCardTimeline = nil
        menuGrowth = nil
    }

    /// A secondary click on `row` at `point`: its message menu opens there.
    package func openMessageMenu(of row: TimelineRowView, at point: NSPoint) -> Bool {
        if let item = row.item, HoverBarCells.isDeletedRoot(item) {
            return openDeletedRootMenu(of: row, from: row, placement: .at(point), pressingMore: false)
        }
        return openMessageMenu(of: row, from: row, placement: .at(point))
    }

    /// A secondary click's menu opens as the More card at the pointer, More itself not pressed (H14).
    package func openContextMenu(_ menu: NSMenu, of row: TimelineRowView, at point: NSPoint) -> Bool {
        if let item = row.item, HoverBarCells.isDeletedRoot(item) {
            return openDeletedRootMenu(of: row, from: row, placement: .at(point), pressingMore: false)
        }
        return openMessageMenu(of: row, from: row, placement: .at(point), menu: menu, pressingMore: false)
    }

    /// Opens a deleted root's menu once its thread's notification choice is read, that choice last, as Slack's menu
    /// ends with Turn off notifications for replies; without one the menu opens as it is.
    @discardableResult
    private func openDeletedRootMenu(of row: TimelineRowView, from anchor: NSView, placement: MenuCard.Placement, pressingMore: Bool) -> Bool {
        guard let item = row.item, let root = item.shownEvent, let key = model?.key else {
            return false
        }
        let actions = environment.actions
        tasks.spawn { [weak self, weak row, weak anchor] in
            let follow = await actions.repliesNotificationItem(root: root, in: key)
            guard let self, let row, let anchor, row.item?.id == item.id, self.model?.key == key else {
                return
            }
            let menu = row.messageMenu() ?? NSMenu()
            if let follow {
                menu.addItem(follow)
            }
            guard !menu.items.isEmpty else {
                return
            }
            self.openMessageMenu(of: row, from: anchor, placement: placement, menu: menu, pressingMore: pressingMore)
        }
        return true
    }

    /// The message menu card closed: More is no longer pressed, and the hover is decided again where the pointer was last
    /// reported, now that the card no longer covers the list: the menu's row keeps it only while the pointer is over the
    /// row or its bar, and a row the pointer went into meanwhile takes it.
    private func messageMenuClosed() {
        menuItem = nil
        menuCard = nil
        menuCardItem = nil
        menuCardTimeline = nil
        menuGrowth = nil
        hoverBar.pressMore(false)
        let place = pointerReport.map { pointerPlace(at: $0.point, crossing: $0.crossing) } ?? .nothing
        pointerOver = place
        applyPointer(place)
    }

    /// Places the bar over the hovered row, or hides it when the row left the list or its visible part. The row is found
    /// by item and measured by the table, so a reload of the rows (a restyle, an update) keeps the bar over its message.
    func placeHoverBar() {
        guard let hoveredItem else { return }
        guard !selectionDragging else {
            // A selection drag runs over the messages: the strip would cover what it selects (B-130).
            hideHoverBar()
            return
        }
        guard let index = displayed.firstIndex(where: { $0.id == hoveredItem }) else {
            hideHoverBar()
            return
        }
        let rowInTable = table.rect(ofRow: index)
        /// The clip view that defines the list's viewport.
        let clip = scrollView.contentView
        guard rowInTable.intersects(clip.documentVisibleRect), !isCoveredByUnreadLanding(index) else {
            hideHoverBar()
            return
        }
        let item = displayed[index]
        let wanted = HoverBarCells.cells(for: item, context: rowContext, recents: environment.reactions.barList)
        guard !wanted.cells.isEmpty else {
            hideHoverBar()
            return
        }
        let inset = FabricMetric[.hoverBarInset]
        let height = TimelineHoverBar.height
        let width = TimelineHoverBar.width(of: wanted.cells)
        let rowRect = view.convert(rowInTable, from: table)
        let visible = view.convert(clip.bounds, from: clip).intersection(view.bounds)
        let flipped = view.isFlipped
        let rowTopOffset = flipped ? rowRect.minY - visible.minY : visible.maxY - rowRect.maxY
        // Under a top inset (the thread card's) the bar keeps Slack's margin under the viewport's top.
        let floor = topInset > 0 ? ThreadCardTokens.hoverBarTop : 0
        let top = max(
            Self.hoverBarTopOffset(rowTopOffset: rowTopOffset, rise: FabricMetric[.hoverBarRise], maximumOffset: visible.height - height), floor)
        let y = flipped ? visible.minY + top : visible.maxY - top - height
        let mirror = LayoutMirror(view)
        let x = mirror.x(view.bounds.maxX - inset - width, width: width)
        // One bar for every message (the owner's report of 2026-11-24): its full set at the trailing edge, rising over the
        // row above as Slack's does, whatever text lies under it; it shows in one frame, with no fade (DECISIONS, Motion).
        guard width <= visible.width else {
            dismissBarTooltip()
            hoverBar.isHidden = true
            followPointerInBar()
            return
        }
        let frame = CGRect(x: x, y: y, width: width, height: height)
        if hoverBar.frame != frame || hoverBar.cells != wanted.cells { dismissBarTooltip() }
        hoverBar.show(wanted.cells, disabled: wanted.disabled, selected: HoverBarCells.given(wanted.cells, on: item))
        hoverBar.frame = frame
        hoverBar.reveal(fade: 0)
        followPointerInBar()
    }

    /// Places the bar's top below the viewport's top, measured downwards. The maximum offset keeps its bottom visible.
    static func hoverBarTopOffset(rowTopOffset: CGFloat, rise: CGFloat, maximumOffset: CGFloat) -> CGFloat {
        min(max(rowTopOffset - rise, 0), max(maximumOffset, 0))
    }

    /// Takes the bar away.
    func hideHoverBar() {
        dismissBarTooltip()
        cancelApproach()
        hoverExit?.cancel()
        hoverExit = nil
        hoverBar.isHidden = true
        hoveredItem = nil
    }

    /// The row view the bar shows over, while its row is on screen: found by item, so the bar stays over its message
    /// when the rows are reloaded (a restyle, an update).
    var hoveredRow: TimelineRowView? {
        guard let hoveredItem, let index = displayed.firstIndex(where: { $0.id == hoveredItem }) else {
            return nil
        }
        return table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
    }

    /// A cell of the bar was chosen: the emoji toggle their reaction, Add Reaction opens the picker from the cell, Reply,
    /// Reply in Thread and Forward act as the row's actions, More opens the message menu card from the cell.
    package func hoverCellChosen(_ cell: TimelineHoverBar.Cell, anchor: NSView) {
        liveActionAnchor = nil
        guard let row = hoveredRow, let item = row.item else {
            return
        }
        switch cell {
        case .emoji(let key): interact(.toggleReaction(key), on: item, anchor: anchor)
        case .addReaction: interact(.addReaction, on: item, anchor: anchor)
        case .reply: perform(.reply, on: item)
        case .replyToThread:
            // A deleted root's cell opens its thread, as its replies bar does.
            interact(.openThread, on: item, anchor: anchor)
        case .replyInThread, .viewThread: perform(.replyInThread, on: item)
        case .forward: perform(.forward, on: item)
        case .openInConversation:
            // Only the Threads tab's bar offers it; the transcript already shows the message.
            break
        case .more:
            // Clear of the bar, which stays whole while its menu shows (the owner's decision of 2026-11-24).
            let placement = MenuCard.Placement.belowBar(hoverBar.convert(hoverBar.bounds, to: nil))
            if HoverBarCells.isDeletedRoot(item) {
                openDeletedRootMenu(of: row, from: anchor, placement: placement, pressingMore: true)
            } else {
                openMessageMenu(of: row, from: anchor, placement: placement, menu: row.messageMenu(leaving: Self.barActions(hoverBar.cells)))
            }
        }
    }

    /// The actions the bar's `cells` offer, which its More menu leaves to the bar as Slack's does.
    package static func barActions(_ cells: [TimelineHoverBar.Cell]) -> Set<TimelineRowAction> {
        Set(cells.compactMap { cell -> TimelineRowAction? in
            switch cell {
            case .addReaction: .react
            case .reply: .reply
            case .replyInThread, .viewThread, .replyToThread: .replyInThread
            case .forward: .forward
            case .emoji, .openInConversation, .more: nil
            }
        })
    }

    /// What the rows offer on `item` in this timeline's room, whether or not it is shown here (a Pins card's menu).
    package func offeredActions(for item: TimelineItem) -> [TimelineRowAction] {
        TimelineRowAction.available(for: item, in: rowContext)
    }

    /// The message menu (C65) of the shown row `id`, built from its item, so it exists whether or not the row is
    /// scrolled into view and has a row view (the thread card's ⋯ opens the root's while the card shows its newest
    /// replies); nil when the row is not shown or offers nothing.
    package func messageMenu(of id: TimelineRowID) -> NSMenu? {
        guard let model, let item = TimelineItem.row(id, in: displayed) else {
            return nil
        }
        let actions = TimelineRowAction.available(for: item, in: rowContext)
        let timeline = model.key
        let menu =
            MessageMenu.menu(of: actions, target: self, selector: #selector(itemMenuAction(_:))) { ItemMenuChoice(action: $0, item: item, timeline: timeline) }
            ?? NSMenu()
        addReceipts(to: menu, for: item)
        return menu.items.isEmpty ? nil : menu
    }

    /// The growth of `menu`, the message menu of the shown row `id` (`messageMenu(of:)`): it gains, as its last group,
    /// what the room's rules allow when they are read while it shows (DESIGN.md C65).
    func itemMenuGrowth(of id: TimelineRowID, menu: NSMenu) -> MessageMenuGrowth? {
        guard let model, let item = displayed.first(where: { $0.id == id }) else {
            return nil
        }
        let timeline = model.key
        return MessageMenuGrowth(
            item: id, menu: menu, offered: TimelineRowAction.available(for: item, in: rowContext), rulesRead: rowContext.room.rulesRead,
            target: self, selector: #selector(itemMenuAction(_:))
        ) { ItemMenuChoice(action: $0, item: item, timeline: timeline) }
    }

    /// The room's rules were read while a message menu card shows: the menu gains what they allow (DESIGN.md C65).
    func menuGainsWhatTheRulesAllow() {
        for growth in [menuGrowth, contextMenuGrowth].compactMap(\.self) {
            guard let item = displayed.first(where: { $0.id == growth.item }) else {
                continue
            }
            growth.rulesArrived(offering: TimelineRowAction.available(for: item, in: rowContext))
        }
    }

    /// A row's system context menu opened: it follows the room's rules while it shows.
    package func messageMenuOpened(_ growth: MessageMenuGrowth) {
        contextMenuGrowth = growth
    }

    /// A row's system context menu closed.
    package func messageMenuClosed(_ growth: MessageMenuGrowth) {
        if contextMenuGrowth === growth {
            contextMenuGrowth = nil
        }
    }

    /// Adds the More actions menu's last section for `item` (owner 2026-11-08): the delivery row on the account's own
    /// message with, under it once read, who cannot read it (this Mac withheld its key from their devices), then the Seen by
    /// row, whose readers are read from the store now and filled in when the read lands (a
    /// receipt that arrives while the menu stays open is not followed). The message's sender never counts as a reader.
    package func addReceipts(to menu: NSMenu, for item: TimelineItem) {
        let today = rowContext.today
        let times = model?.formatter ?? .current
        guard let section = MessageMenuReceipts.append(to: menu, item: item, times: times, today: today) else {
            return
        }
        if section.delivery != nil, let sent = item.shownEvent, let model {
            openReceipts = section
            let actions = environment.actions
            let key = model.key
            let verify = { actions.perform(.verifyThisMac, on: item, in: key) }
            tasks.spawn {
                section.showUnreadable(await model.unreadable(of: sent), verifyThisMac: verify)
            }
        }
        guard section.seenBy != nil else {
            return
        }
        guard let event = MessageMenuReceipts.seenEvent(of: item), let model else {
            section.leaveOutSeenBy()
            return
        }
        let sender = TimelineRowHeader.header(of: item.content)?.sender
        openReceipts = section
        let fill = { [weak self] (read: SeenBy) in
            let seen = sender.map(read.excluding) ?? read
            guard let self else {
                return
            }
            if case .readers(let readers) = seen {
                self.environment.people?.wantForMenu(
                    Set(readers.prefix(MessageMenuReceipts.namedReaders).compactMap(\.avatar).map { PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.rowPixels) }))
            }
            section.fill(
                seen, times: times, today: today, target: self, selector: #selector(self.seenByPersonChosen(_:)), photos: self.environment.people?.images ?? [:],
                showAll: SeenByShowAll(event: event, sender: sender, action: #selector(self.showAllSeenBy(_:)), target: self))
        }
        let early = hoverReaders.flatMap { $0.event == event ? $0.seen : nil }
        if let early {
            fill(early)
        }
        tasks.spawn { [weak self] in
            let read = await model.readers(of: event)
            self?.hoverReaders = (event, read)
            if read != early {
                fill(read)
            }
        }
    }

    /// Reads the readers of the message `item` shows ahead of its menu, so the menu does not open on "Seen by" and change.
    func readReaders(of item: TimelineItem) {
        guard let event = MessageMenuReceipts.seenEvent(of: item), hoverReaders?.event != event, let model else {
            return
        }
        tasks.spawn { [weak self] in
            let read = await model.readers(of: event)
            self?.hoverReaders = (event, read)
        }
    }

    /// "Show All 76" of a Seen by list was chosen: the Seen by sheet opens with everyone who has read the message, loaded
    /// from the store a page at a time; a person chosen there opens their profile card once the sheet is closed. Nothing
    /// is sent and nothing is marked read.
    @objc func showAllSeenBy(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? SeenByShowAll, let model else {
            return
        }
        showSeenBy(box.event, excluding: box.sender, count: box.count, model: model)
    }

    /// Opens the same reader sheet from a focused message (and for the design renders, which draw it).
    package func showSeenBy(_ event: EventId, excluding user: UserId?) {
        guard let model else { return }
        tasks.spawn { [weak self, weak model] in
            guard let model else { return }
            guard let readers = await model.readerOrder(of: event, excluding: user), let self, self.model === model else {
                return
            }
            self.showSeenBy(event, excluding: user, count: readers.count, model: model)
        }
    }

    /// Presents the reader sheet for the given message.
    private func showSeenBy(_ event: EventId, excluding excluded: UserId?, count: Int?, model: TimelineModel) {
        let sheet = SeenBySheetController(
            count: count, times: model.formatter, today: rowContext.today, photos: environment.people?.images ?? [:],
            source: SeenBySheetController.Source(
                order: { await model.readerOrder(of: event, excluding: excluded) }, names: { readers in await model.named(readers) },
                changes: { model.receiptChanges() }))
        sheet.wantPhotos = { [weak self] wanted in self?.environment.people?.wantForSheet(wanted) }
        sheet.onCancel = { [weak self, weak sheet] in
            guard let sheet else {
                return
            }
            self?.dismissSeenBy(sheet)
        }
        sheet.openPerson = { [weak self, weak sheet] user in
            if let sheet {
                self?.dismissSeenBy(sheet)
            }
            self?.open(.mention(.user(user)))
        }
        presentSeenBy(sheet)
        tasks.spawn {
            await sheet.open()
        }
    }

    /// Shows the Seen by sheet over the timeline's window, or through `showsSeenBy` where a test holds it.
    func presentSeenBy(_ sheet: SeenBySheetController) {
        seenBySheetShowing = sheet
        if let showsSeenBy {
            showsSeenBy(sheet)
        } else {
            sheet.fit(to: FormKit.window(of: view))
            presentSheet(sheet)
        }
    }

    /// Closes the Seen by sheet.
    package func dismissSeenBy(_ sheet: SeenBySheetController) {
        guard seenBySheetShowing === sheet else {
            return
        }
        seenBySheetShowing = nil
        sheet.stopFollowing()
        environment.people?.wantForSheet([])
        if showsSeenBy == nil {
            dismiss(sheet)
        }
    }

    /// A person of a Seen by list was chosen: their profile opens, as a click on their name in a message does.
    @objc func seenByPersonChosen(_ sender: NSMenuItem) {
        guard let person = sender.representedObject as? SeenByPerson else {
            return
        }
        open(.mention(.user(person.user)))
    }

    /// An item of a menu `messageMenu(of:)` built was chosen.
    /// It acts only while the timeline shows the conversation the menu was opened in: a menu that outlived it (opened in
    /// one room, chosen after another took its place) does nothing rather than pair a message of one room with another.
    @objc func itemMenuAction(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? ItemMenuChoice, model?.key == choice.timeline else {
            return
        }
        perform(choice.action, on: choice.item)
    }

    /// Return or Space on the selected message (3.8.5): Return on a thread root opens its thread in the thread card,
    /// Return and Space on an image or a video open it in the media viewer (C71), Space on other media opens it in its
    /// viewer; false for any other row, so Space types into the composer.
    func selectionKey(_ key: TranscriptKey) -> Bool {
        guard let model, displayed.indices.contains(table.selectedRow) else {
            return false
        }
        let item = displayed[table.selectedRow]
        switch key {
        case .return:
            // Return toggles inline playback when autoplay is off. Space opens the viewer.
            if let row = table.rowView(atRow: table.selectedRow, makeIfNecessary: false) as? TimelineRowView, row.visibleMediaBox?.togglePlayback() == true {
                return true
            }
            if case .media(let media) = item.content, media.kind == .image || media.kind == .video {
                environment.actions.openRow(item, in: model.key)
                return true
            }
            guard let header = TimelineRowHeader.header(of: item.content), case .root = header.thread,
                model.key.thread != .thread(root: header.event)
            else {
                return false
            }
            environment.actions.interact(.openThread, on: item, in: model.key, anchor: nil)
            return true
        case .space:
            if let row = table.rowView(atRow: table.selectedRow, makeIfNecessary: false) as? TimelineRowView, row.textView.hasCoveredSpoiler {
                // Space on a message with a hidden spoiler reveals it, as VoiceOver's Reveal Spoiler does.
                row.revealSpoilers()
                return true
            }
            guard case .media = item.content else {
                return false
            }
            environment.actions.openRow(item, in: model.key)
            return true
        }
    }

    /// Hands a row's interaction to the app with this timeline; Show Original first scrolls to the original when this
    /// timeline shows it.
    package func interact(_ interaction: RowInteraction, on item: TimelineItem, anchor: NSView?) {
        guard let model else {
            return
        }
        if case .showOriginal(let event) = interaction, let row = jumpRow(of: event) {
            willFollowOriginal(event, model.key)
            jumpToReplyOriginal(event, row: row, select: anchor == nil && table.selectedRow >= 0)
            return
        }
        environment.actions.interact(interaction, on: item, in: model.key, anchor: anchor)
    }
}

/// What reported the pointer's place: it entered or left a row, or the bar.
package enum PointerCrossing: Equatable {
    /// It entered the row.
    case entered(TimelineRowView)
    /// It left the row.
    case left(TimelineRowView)
    /// It entered the bar.
    case enteredBar
    /// It left the bar.
    case leftBar
}

/// The last place the pointer was reported at, with the crossing that reported it (nil for a move or a rest), which the
/// timeline decides again from when what covered the list goes.
struct PointerReport {
    /// Where, in window coordinates.
    let point: CGPoint
    /// The enter or exit that reported it.
    let crossing: PointerCrossing?
}

/// What the bar's cells last followed the pointer at: the bar's frame and cells and the pointer's place.
struct BarFollow: Equatable {
    /// The bar's frame.
    let frame: CGRect
    /// The pointer's place, nil when the bar is hidden or no pointer was reported.
    let point: CGPoint?
    /// The cells shown.
    let cells: [TimelineHoverBar.Cell]
    /// The cells disabled, whose buttons are built again when they change.
    let disabled: Set<TimelineHoverBar.Cell>
}

/// What a click at the pointer would reach.
enum ClickReach {
    /// The hover bar.
    case bar
    /// The list: a row or anything inside the scroll view.
    case list
    /// Something else that takes the click: an overlay, a pill, another part of the window.
    case elsewhere
    /// Nothing of the window: the pointer left it, so nothing covers the list and the bar may linger.
    case outside
}

/// What the pointer is over, for the hover.
package enum PointerPlace: Equatable {
    /// The bar, whose whole area belongs to the message it shows for.
    case bar
    /// The row of this item.
    case row(TimelineRowID)
    /// Neither: outside the list, or where no row is.
    case nothing
}

/// A message menu item's action, the item it acts on and the timeline the menu was opened in.
private final class ItemMenuChoice: NSObject {
    /// The action.
    let action: TimelineRowAction
    /// The item.
    let item: TimelineItem
    /// The timeline (account, room and thread) shown when the menu was built.
    let timeline: TimelineKey

    /// A choice of `action` on `item`, opened in `timeline`.
    init(action: TimelineRowAction, item: TimelineItem, timeline: TimelineKey) {
        self.action = action
        self.item = item
        self.timeline = timeline
    }
}

extension TimelineViewController {
    /// The row of `event` as this card shows it; nil when it does not.
    package func displayedItem(of event: EventId) -> TimelineItem? {
        TimelineItem.row(.item(.event(event)), in: displayed)
    }

    /// What Slack's "Delete message" modal shows of `event` (C68): its row's sender, time and one line of its words, in
    /// the rows' locale; nil when this card does not show it.
    package func messagePreview(of event: EventId) -> MessagePreview? {
        guard let item = TimelineItem.row(.item(.event(event)), in: displayed), let header = TimelineRowHeader.header(of: item.content) else {
            return nil
        }
        return MessagePreview(
            sender: TimelineText.sender(header.senderLabel).revealForDisplay(), senderID: header.sender.rawValue, time: header.time,
            dated: CardTimeLabel.text(time: header.time, day: header.day, today: rowContext.today, locale: rowContext.locale),
            stamp: CardTimeLabel.stamp(time: header.time, day: header.day, today: rowContext.today, locale: rowContext.locale),
            text: TimelineText.summary(of: item.content, context: rowContext))
    }

    /// The row view of `id` while the table has it loaded, to anchor a picker or a menu to.
    package func shownRowView(of id: TimelineRowID) -> NSView? {
        guard let index = index(of: id) else {
            return nil
        }
        return table.rowView(atRow: index, makeIfNecessary: false)
    }
}
