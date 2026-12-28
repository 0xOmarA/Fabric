package import AppKit
package import FabricComponents
package import FabricCore
internal import FabricPresentation
internal import FabricStrings

/// The details sheet's Members tab (DESIGN.md 3.13.5): Slack's Find members field over one view-based `NSTableView`, so
/// thousands of members scroll, with Add People first, the partial-list line, and the groups under their 28 pt headers.
/// Typing in the field asks `onFind` for the members it finds. Member rows are 60 pt with
/// 28 pt side insets: the 36 pt avatar, the name in 15 pt Bold with "(you)", the seal and the presence dot after it as
/// Slack's member list sets them on one line (the status message is the row's tooltip and VoiceOver reads it), the role
/// trailing and aligned before the reserved 26 pt ⋯ slot. Hover adds the fill and button, also when the list scrolls
/// under a still pointer. The row the keyboard selected shows the same fill and ⋯.
/// The ⋯ and a right-click on a member open the member menu `memberMenu` builds. A click or Return on a member sends
/// `.member`. Members' photos come from `avatars`
/// as their rows appear. A long list is paged: when a row within `pagingMargin` of the last loaded one appears and more
/// follow, the view asks `onNearEnd` once for the next page.
///
/// ```swift
/// let members = DetailsMembersView { command in sheet.handle(command) }
/// members.onNearEnd = { feed.loadMore() }
/// members.show(DetailsMembersContent(addPeople: true, partial: false, groups: groups))
/// ```
package final class DetailsMembersView: DetailsMembersSurface {
    /// How close to the last loaded row a row must appear for the next page to be asked for.
    package static let pagingMargin = 20
    /// Slack's Find members field (`channel-header/041`), above the list.
    package let findField = DetailsFindField()
    private var shownFilter: MemberFilter?
    /// An explicit arrow choice may arrive before the matching rows, followed immediately by Return.
    private var findChoice: (index: Int?, open: Bool)?
    /// Asks for the members the find field's text finds; empty text lists every member.
    package var onFind: (@MainActor (String) -> Void)?
    /// The filter line's click while the tab lists only the people with devices that are not verified: list everyone.
    package var onShowEveryone: (@MainActor () -> Void)?
    /// Repeats a recoverable local list read.
    package var onRetry: (@MainActor () -> Void)?
    /// The current first-read placeholder or failure.
    private var feedback = DetailsMembersContent.Feedback.none
    /// The skeleton for a read that passes the delay.
    package private(set) var loadingRow: SkeletonView?
    /// The inline weather line while a read failed.
    package private(set) var readFailure: InlineNoticeView?
    /// One result line for a settled query with no matching members.
    package private(set) var noMatches: InlineNoticeView?
    package let scrollView: DetailsScrollView
    package let table: NSTableView
    package private(set) var rows: [DetailsMemberListRow] = []
    /// The row whose hover is shown, if any.
    package private(set) var hoveredRow: Int?
    /// Invitation actions awaiting the server in this Members view.
    private var revokingInvitations: Set<String> = []
    /// The row with an active pointer press.
    private var pressedRow: Int?
    /// A member cell never shown, which measures request rows (`requestHeight(of:)`).
    private var measuringCell: DetailsMemberCell?
    /// The column width the request rows were last measured at.
    private var requestsMeasuredAt: CGFloat?
    /// Asks for the next page of members.
    package var onNearEnd: (@MainActor () -> Void)?
    /// Where members' photos come from; none draws monograms only.
    package var avatars: (any RoomAvatarImages)? {
        didSet {
            if oldValue !== avatars {
                releasePhotos()
                photos.removeAll()
            }
        }
    }
    /// Whether more members follow the rows shown.
    private var more = false
    /// Whether the next page was asked for since the rows last changed.
    private var askedForMore = false
    /// The photos delivered so far, by URI, so a row made again shows its photo at once.
    private var photos: [MxcUri: CGImage] = [:]
    /// The photo subscriptions of the rows the table holds, each released when its row leaves the table or the tab ends.
    private var pictureObservations: [ObjectIdentifier: PersonPicture] = [:]
    /// The pointer's tracking area.
    private var tracking: NSTrackingArea?
    /// Where the pointer was last seen over the tab, in the tab's coordinates, while it is over it.
    private var pointer: CGPoint?
    /// Follows the list's scrolling, so the hover moves with a still pointer.
    private var scrollObservation: NotificationObservation?
    /// What a row asks.
    private let command: @MainActor (DetailsCommand) -> Void
    /// The member menu of a member (3.13.5), built by the window when a member's ⋯ or a right-click on the member asks for
    /// it; nil, or a builder answering nil, offers none, and the ⋯ then opens the person page.
    package var memberMenu: (@MainActor (UserId) -> NSMenu?)?
    /// Shows a member's menu as the window's menu card, as every menu of the window opens (an AppKit pop-up showed nothing
    /// from VoiceOver in a window that is not active): under the ⋯, trailing edges aligned, or with its corner at `point`
    /// of the table for a row whose ⋯ does not show; a test may record the call instead.
    package var present: @MainActor (NSMenu, CGPoint, NSView) -> Void = { menu, point, view in
        if view is NSTableView {
            MenuCard.show(menu, from: view, placement: .at(view.convert(point, to: nil)))
        } else {
            MenuCard.show(menu, from: view, placement: .belowTrailing)
        }
    }
    /// The pointing hand over a hovered row, through the system cursor or a test's recorder.
    package let cursor = PointerCursor()

    /// An empty Members tab whose rows send `command`.
    package init(command: @escaping @MainActor (DetailsCommand) -> Void) {
        self.command = command
        let table = MemberPressTable()
        self.table = table
        scrollView = DetailsScrollView(rows: table, alwaysOverlay: true)
        super.init(inset: DetailsMetrics.sideInset)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("member"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.usesAutomaticRowHeights = false
        table.allowsTypeSelect = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.memberAt = { [weak self] index in
            guard let self, self.rows.indices.contains(index), case .member(let member) = self.rows[index] else { return nil }
            return AnyHashable(member.id)
        }
        table.heldRowChanged = { [weak self] in self?.showPress(atRow: $0) }
        table.pointerDragged = { [weak self] point in
            guard let self else { return }
            self.hover(at: self.convert(point, from: nil))
        }
        table.openMember = { [weak self] in self?.activate(row: $0) }
        table.focusChanged = { [weak table] focused in
            table?.enumerateAvailableRowViews { view, _ in
                (view as? MemberRowView)?.listFocused = focused
            }
        }
        table.moveToSearch = { [weak self] row in
            guard let self, row >= 0, !self.rows.indices.prefix(row).contains(where: { self.tableView(self.table, shouldSelectRow: $0) }),
                let window = FormKit.window(of: self)
            else { return false }
            return window.makeFirstResponder(self.findField)
        }
        table.setAccessibilityLabel(L10n.memberListLabel())
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: MemberLookupFieldMetrics.gap, left: 0, bottom: DetailsMetrics.bodyFoot, right: 0)
        scrollView.contentView.postsBoundsChangedNotifications = true
        addSubview(scrollView)
        findField.delegate = self
        findField.placeholderString = L10n.detailsFindMembers()
        findField.setVoiceOverLabel(L10n.detailsFindMembers())
        addSubview(findField)
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scrollView.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.scrolled()
        }
    }

    /// Shows `content`'s rows. When the rows are the same people in the same places (a presence report, a status
    /// message, a name or role changed), only the rows that changed are drawn again, in place: the table is not
    /// reloaded, so every other row, the hover under a still pointer and its ⋯ button stay. When people joined, left or
    /// moved the table is reloaded and the hover goes to the row now under the pointer.
    package func show(_ content: DetailsMembersContent) {
        shownFilter = content.filter
        if case .failed = content.feedback { findChoice = nil }
        defer { followFindChoice() }
        applyFeedback(content.feedback)
        let next = content.rows
        let moreChanged = content.more != more
        more = content.more
        guard next != rows else {
            return
        }
        let old = rows
        let previousIndex = table.selectedRow
        let selected = old.indices.contains(previousIndex) ? DetailsMemberListSlot(old[previousIndex]) : nil
        let wasVisible = selected != nil && table.visibleRect.intersects(table.rect(ofRow: previousIndex))
        rows = next
        (table as? MemberPressTable)?.checkHeldMember()
        if Self.sameSlots(old, next) {
            if moreChanged {
                askedForMore = false
            }
            let changed = next.indices.filter { next[$0] != old[$0] }
            for index in changed {
                redraw(row: index)
            }
            noteHeights(of: changed)
            return
        }
        askedForMore = false
        if let change = Self.keptInOrder(old, next) {
            // People came or went (Find members narrowed or widened, someone joined or left) and everyone else kept their
            // place: only their rows are taken out or put in, so every other row keeps its view, its photo and its pixels
            // in every frame (the owner, 18 November: "the app seems to be full of these flickers").
            // The hovered row keeps its look in its kept view: the hover follows it to its new place, so the pointer's
            // next reading moves it from there.
            let hovered = hoveredRow.flatMap { old.indices.contains($0) ? DetailsMemberListSlot(old[$0]) : nil }
            table.beginUpdates()
            table.removeRows(at: change.removed, withAnimation: [])
            table.insertRows(at: change.inserted, withAnimation: [])
            table.endUpdates()
            hoveredRow = hovered.flatMap { slot in next.indices.first { DetailsMemberListSlot(next[$0]) == slot } }
            for index in change.changed {
                redraw(row: index)
            }
            noteHeights(of: Array(change.changed))
        } else {
            hoveredRow = nil
            table.reloadData()
        }
        if let selected {
            if let row = next.firstIndex(where: { DetailsMemberListSlot($0) == selected }) {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                if wasVisible { table.scrollRowToVisible(row) }
            } else {
                table.deselectAll(nil)
            }
        }
        if let pointer {
            hover(at: pointer)
        }
    }

    /// The name of the invitation `token` while the sheet shows it and the account may cancel it, none while it is being
    /// cancelled.
    package func cancellableInvitation(_ token: String) -> String? {
        guard let (_, invite) = invitationRow(token), invite.revocable, !revokingInvitations.contains(token) else {
            return nil
        }
        return invite.name
    }

    /// Holds the named invitation's action until its state write resolves or the invitation disappears.
    package func beginRevokingInvitation(_ token: String) -> String? {
        guard let (row, invite) = invitationRow(token), invite.revocable, revokingInvitations.insert(token).inserted else {
            return nil
        }
        updateRevokingInvitation(atRow: row, pending: true)
        return invite.name
    }

    /// Restores Revoke after the server refuses the write.
    package func endRevokingInvitation(_ token: String) {
        guard revokingInvitations.remove(token) != nil, let (row, _) = invitationRow(token) else { return }
        updateRevokingInvitation(atRow: row, pending: false)
    }

    /// Finds the invitation this sheet actually shows, independently of the table's reuse.
    private func invitationRow(_ token: String) -> (Int, DetailsPendingInvite)? {
        for (row, item) in rows.enumerated() {
            if case .pendingInvite(let invite) = item, invite.id == token { return (row, invite) }
        }
        return nil
    }

    /// Updates the native control in place. Rows created on scroll know the same state.
    private func updateRevokingInvitation(atRow row: Int, pending: Bool) {
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? DetailsPendingInviteCell
        cell?.showRevoking(pending)
    }

    /// Applies list feedback independently of row identity and scrolling.
    private func applyFeedback(_ next: DetailsMembersContent.Feedback) {
        guard feedback != next else {
            return
        }
        feedback = next
        loadingRow?.removeFromSuperview()
        loadingRow = nil
        readFailure?.removeFromSuperview()
        readFailure = nil
        noMatches?.removeFromSuperview()
        noMatches = nil
        if case .failed(let canRetry) = next {
            let retry = canRetry ? StateAction(title: L10n.detailsTryAgain()) { [weak self] in self?.onRetry?() } : nil
            let line = makeInlineRetryNotice(sentence: L10n.detailsMembersReadFailed(), retry: retry, appearance: DesignAppearance(effectiveAppearance))
            readFailure = line
            addSubview(line)
        }
        if next == .noMatches {
            let clear = StateAction(title: L10n.detailsClearMemberSearch()) { [weak self] in self?.clearMemberSearch() }
            let line = makeInlineRetryNotice(
                sentence: L10n.detailsNoMatchingMembers(), retry: clear, appearance: DesignAppearance(effectiveAppearance), showsMarker: false)
            noMatches = line
            addSubview(line)
        }
        needsLayout = true
    }

    /// Measures the list state in the same column as Find members.
    private func layoutFeedback(in field: CGRect, top: CGFloat) -> CGFloat {
        if feedback == .loading, loadingRow?.frame.width != field.width {
            loadingRow?.removeFromSuperview()
            let row = SkeletonView.detailsRow(width: field.width)
            addSubview(row)
            loadingRow = row
        }
        let line = readFailure ?? noMatches
        let feedbackView = (loadingRow as NSView?) ?? line
        guard let shown = feedbackView else {
            return top
        }
        let height = line?.height(forWidth: field.width) ?? shown.frame.height
        let y = isFlipped ? top : bounds.height - top - height
        shown.frame = CGRect(x: field.minX, y: y, width: field.width, height: height)
        return top + height + MemberLookupFieldMetrics.gap
    }

    /// What turns `old` into `next` when the rows both hold keep their order: the rows of `old` to take out, the rows of
    /// `next` to put in, and the rows of `next` that both hold with new content (presence, status, a group's count).
    /// Nil when a kept row moved past another, or a row is listed twice, which the table then reloads.
    static func keptInOrder(_ old: [DetailsMemberListRow], _ next: [DetailsMemberListRow]) -> (removed: IndexSet, inserted: IndexSet, changed: [Int])? {
        let oldSlots = old.map(DetailsMemberListSlot.init)
        let nextSlots = next.map(DetailsMemberListSlot.init)
        let oldSet = Set(oldSlots)
        let nextSet = Set(nextSlots)
        guard oldSet.count == oldSlots.count, nextSet.count == nextSlots.count,
            oldSlots.filter(nextSet.contains) == nextSlots.filter(oldSet.contains)
        else {
            return nil
        }
        let oldRows = Dictionary(uniqueKeysWithValues: zip(oldSlots, old))
        return (
            removed: IndexSet(oldSlots.indices.filter { !nextSet.contains(oldSlots[$0]) }),
            inserted: IndexSet(nextSlots.indices.filter { !oldSet.contains(nextSlots[$0]) }),
            changed: next.indices.filter { index in oldRows[nextSlots[index]].map { $0 != next[index] } ?? false }
        )
    }

    /// Whether `old` and `next` hold the same people and lines in the same places, whatever their presence, status,
    /// names or counts.
    static func sameSlots(_ old: [DetailsMemberListRow], _ next: [DetailsMemberListRow]) -> Bool {
        old.count == next.count
            && zip(old, next).allSatisfy { pair in
                switch pair {
                case (.member(let before), .member(let after)): before.id == after.id
                case (.header(let before, _), .header(let after, _)): before == after
                case (.addPeople, .addPeople), (.loadingAll, .loadingAll), (.filterLine, .filterLine): true
                case (.pendingInvite(let before), .pendingInvite(let after)): before == after
                default: false
                }
            }
    }

    /// Measures the member rows at `indexes` again after they took new content in place: a request's answers or reason
    /// arriving change how its reason wraps, and the row grows or shrinks with it in the same frame (C-112: the row kept
    /// the height measured before Approve and Decline took their room, and cut the reason short).
    private func noteHeights(of indexes: [Int]) {
        let members = IndexSet(indexes.filter { index in
            guard rows.indices.contains(index), case .member = rows[index] else {
                return false
            }
            return true
        })
        guard !members.isEmpty else {
            return
        }
        RowHeightChange.commit { table.noteHeightOfRows(withIndexesChanged: members) }
    }

    /// Draws row `row` again for its new content: a member's cell takes the member in place, a line is made again; a row
    /// the table has not made yet is made with its new content when it appears.
    private func redraw(row: Int) {
        guard let view = table.view(atColumn: 0, row: row, makeIfNecessary: false) else {
            return
        }
        guard case .member(let member) = rows[row], let cell = view as? DetailsMemberCell else {
            table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
            return
        }
        let photo = cell.member.photo
        cell.update(member)
        if member.photo != photo {
            showPhoto(of: member, in: cell)
        }
    }

    /// The pointer moves over the rows: the hover follows it.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer entered the tab.
    override package func mouseEntered(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
    }

    /// The pointer moved.
    override package func mouseMoved(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
    }

    /// The pointer left the tab: no row is hovered.
    override package func mouseExited(with event: NSEvent) {
        pointer = nil
        showHover(atRow: nil)
        cursor.leave()
    }

    /// The list scrolled under the still pointer: the hover moves to the row now under it.
    private func scrolled() {
        guard let pointer else {
            return
        }
        hover(at: pointer)
    }

    /// Hovers the row under `point` (the tab's coordinates): a member row or Add People, else none.
    private func hover(at point: CGPoint) {
        // Only where a click would reach the list (`receivesClick(at:)`): never under a modal's scrim or a card's layer.
        let inside = bounds.contains(point) && receivesClick(at: convert(point, to: nil))
        pointer = inside ? point : nil
        let row = table.row(at: convert(point, to: table))
        guard inside, rows.indices.contains(row) else {
            showHover(atRow: nil)
            cursor.leave()
            return
        }
        switch rows[row] {
        case .member, .addPeople, .filterLine:
            showHover(atRow: row)
            cursor.follow(.pointingHand)
        case .header, .loadingAll, .pendingInvite:
            showHover(atRow: nil)
            cursor.leave()
        }
    }

    /// Shows the hover of row `row` (the pointer over it, or keyboard focus on its ⋯), or none.
    package func showHover(atRow row: Int?) {
        let old = hoveredRow
        guard row != old else {
            return
        }
        hoveredRow = row
        for index in [old, row].compactMap({ $0 }) where rows.indices.contains(index) {
            (table.rowView(atRow: index, makeIfNecessary: false) as? MemberRowView)?.isHovered = index == row
        }
    }

    /// Gives the held face to the active member while leaving the hover target in place.
    private func showPress(atRow row: Int?) {
        let previous = pressedRow
        guard row != previous else { return }
        pressedRow = row
        for index in [previous, row].compactMap({ $0 }) where rows.indices.contains(index) {
            let view = table.rowView(atRow: index, makeIfNecessary: false) as? MemberRowView
            view?.isPressed = index == row
        }
    }

    /// The find field at the top, as Slack's: 17 pt under the tabs' edge, 36 pt tall, 28 pt from either side; the table
    /// fills the rest from 8 pt under it. A new width measures the requests' wrapped reasons again, in the same frame.
    override package func layout() {
        super.layout()
        fitMembers(find: findField, results: scrollView, feedbackBottom: layoutFeedback(in:top:))
        let width = bounds.width
        if table.tableColumns.first?.width != width {
            table.tableColumns.first?.width = width
        }
        // The column follows the table by itself, so the requests are measured again whenever the width they were
        // measured at is not the column's.
        guard let measured = table.tableColumns.first?.width, measured != requestsMeasuredAt else {
            return
        }
        requestsMeasuredAt = measured
        let requests = IndexSet(rows.indices.filter { if case .member(let member) = rows[$0] { member.request?.reason != nil } else { false } })
        if !requests.isEmpty {
            RowHeightChange.commit { table.noteHeightOfRows(withIndexesChanged: requests) }
        }
    }

    /// The height of `member`'s request row at the table's width, measured on a cell kept for measuring.
    private func requestHeight(of member: DetailsMember) -> CGFloat {
        let cell = measuringCell ?? DetailsMemberCell(member: member, menu: {})
        measuringCell = cell
        cell.update(member)
        let width = table.tableColumns.first?.width ?? bounds.width
        requestsMeasuredAt = width
        return cell.fittingHeight(width: width)
    }

    /// A click on a member row sends `.member`; Add People sends `.invitePeople`.
    @objc private func rowClicked(_ sender: Any?) {
        activate(row: table.clickedRow)
    }

    /// Clears the typed filter, asks for the full list and puts focus back on Find members.
    private func clearMemberSearch() {
        findChoice = nil
        findField.stringValue = ""
        findField.currentEditor()?.string = ""
        applyFeedback(.none)
        onFind?("")
        FormKit.window(of: self)?.makeFirstResponder(findField)
    }

    /// Return on the selected row acts as a click; the menu key or Control-Return opens the selected member's menu.
    override package func keyDown(with event: NSEvent) {
        if Self.asksForMenu(event) {
            openMenu(ofRow: table.selectedRow)
            return
        }
        if event.specialKey == .carriageReturn || event.specialKey == .enter {
            activate(row: table.selectedRow)
            return
        }
        super.keyDown(with: event)
    }

    /// Whether `event` asks for the focused row's menu: the menu key of a PC keyboard, or Control-Return.
    static func asksForMenu(_ event: NSEvent) -> Bool {
        if event.specialKey == .menu {
            return true
        }
        let control = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.control)
        return control && (event.specialKey == .carriageReturn || event.specialKey == .enter)
    }

    /// Opens the member menu of row `row` under its ⋯ (shown on the keyboard's row), or under the row when it does not
    /// show; nothing for a row that is not a member or a member with no menu.
    private func openMenu(ofRow row: Int) {
        guard rows.indices.contains(row), case .member(let member) = rows[row], let menu = memberMenu?(member.id) else {
            return
        }
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? DetailsMemberCell
        cell?.layoutSubtreeIfNeeded()
        if let more = cell?.more, !more.isHidden {
            present(menu, CGPoint(x: 0, y: more.isFlipped ? more.bounds.maxY + 4 : -4), more)
        } else {
            let rect = table.rect(ofRow: row)
            present(menu, CGPoint(x: rect.minX + DetailsMetrics.sideInset, y: table.isFlipped ? rect.maxY : rect.minY), table)
        }
    }

    /// The member menu of `user` as VoiceOver actions (3.13.18): each item by its title, a submenu's items as "Role,
    /// Admin"; each action does what choosing the item does. Reading them builds the menu and sends nothing.
    func menuActions(of user: UserId) -> [NSAccessibilityCustomAction]? {
        guard let menu = memberMenu?(user) else {
            return nil
        }
        var actions: [NSAccessibilityCustomAction] = []
        func add(_ menu: NSMenu, prefix: String?) {
            for (index, item) in menu.items.enumerated() where !item.isSeparatorItem && item.isEnabled {
                if let submenu = item.submenu {
                    add(submenu, prefix: item.title)
                    continue
                }
                guard item.action != nil else {
                    continue
                }
                let name = prefix.map { "\($0), \(item.title)" } ?? item.title
                actions.append(
                    NSAccessibilityCustomAction(name: name) {
                        // The action holds the menu it was read from, so its item's act runs when VoiceOver asks.
                        guard menu.items.indices.contains(index) else {
                            return false
                        }
                        menu.performActionForItem(at: index)
                        return true
                    })
            }
        }
        add(menu, prefix: nil)
        return actions
    }

    /// Sends what row `row` does.
    private func activate(row: Int) {
        guard rows.indices.contains(row) else {
            return
        }
        switch rows[row] {
        case .addPeople: command(.invitePeople)
        case .member(let member): command(.member(member.id))
        case .filterLine: onShowEveryone?()
        case .header, .loadingAll, .pendingInvite: break
        }
    }
}

/// The find field's typing.
extension DetailsMembersView: NSSearchFieldDelegate {
    /// Each change of the text asks for the members it finds.
    package func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSSearchField === findField else {
            return
        }
        findChoice = nil
        if feedback == .noMatches {
            applyFeedback(.none)
        }
        onFind?(findField.stringValue)
    }

    package func controlTextDidEndEditing(_ notification: Notification) {
        findChoice = nil
    }

    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === findField, !textView.hasMarkedText() else { return false }
        if case .failed = feedback { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
            if selector == #selector(NSResponder.insertTab(_:)), !rows.contains(where: { if case .member = $0 { true } else { false } }) {
                return false
            }
            findChoice = ((findChoice?.index ?? -1) + 1, false)
        case #selector(NSResponder.insertNewline(_:)):
            guard !MemberFilter(findField.stringValue).isEmpty else { return false }
            findChoice = (findChoice?.index, true)
        default: return false
        }
        followFindChoice()
        return true
    }

    /// A lone match can open directly. For two people with the same name, show the choice first.
    private func followFindChoice() {
        guard let choice = findChoice, shownFilter == MemberFilter(findField.stringValue) else { return }
        findChoice = nil
        guard !isHiddenOrHasHiddenAncestor, let window = FormKit.window(of: self),
            let editor = findField.currentEditor() as? NSTextView, window.firstResponder === editor, !editor.hasMarkedText()
        else { return }
        let results = rows.indices.filter { if case .member = rows[$0] { true } else { false } }
        guard !results.isEmpty, window.makeFirstResponder(table) else { return }
        let row = results[min(choice.index ?? 0, results.count - 1)]
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        if choice.open, choice.index != nil || (results.count == 1 && !more && !rows.contains(.loadingAll)) {
            activate(row: row)
        }
    }
}

/// The table's rows and views.
extension DetailsMembersView: NSTableViewDataSource, NSTableViewDelegate {
    package func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    /// Each row's height from its kind; a request with a reason as tall as its wrapped reason needs (C-110).
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else {
            return DetailsMetrics.memberRow
        }
        if case .member(let member) = rows[row], member.request?.reason != nil {
            return requestHeight(of: member)
        }
        return rows[row].height
    }

    /// Only member rows and Add People can be selected.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard rows.indices.contains(row) else {
            return false
        }
        switch rows[row] {
        case .addPeople, .member, .filterLine: return true
        case .header, .loadingAll, .pendingInvite: return false
        }
    }

    /// Group headers are group rows, not members.
    package func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        false
    }

    /// The row view: the hover fill.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let identifier = MemberRowView.Variant.details.reuseIdentifier
        let view = tableView.makeView(withIdentifier: identifier, owner: nil) as? MemberRowView ?? MemberRowView(.details)
        view.listFocused = FormKit.window(of: tableView)?.firstResponder === tableView
        view.isHovered = row == hoveredRow
        view.isPressed = row == pressedRow
        return view
    }

    /// The cell of each row kind; a row near the end of the loaded ones asks for the next page.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else {
            return nil
        }
        if more, !askedForMore, row >= rows.count - Self.pagingMargin {
            askedForMore = true
            onNearEnd?()
        }
        switch rows[row] {
        case .addPeople:
            let cell = DetailsAddPeopleCell()
            cell.pressTarget.press = { [weak self] in
                self?.command(.invitePeople)
                return self != nil
            }
            return cell
        case .loadingAll: return DetailsLineCell(text: L10n.detailsLoadingAllMembers(), font: DetailsType.memberCoverage, placement: .notice)
        case .filterLine:
            let line = DetailsLineCell(text: L10n.trustMembersFilterLine(), font: DetailsType.meta, placement: .notice)
            line.setAccessibilityRole(.button)
            line.setAccessibilityLabel(L10n.trustMembersFilterLine())
            return line
        case .header(let kind, let count):
            return DetailsLineCell(text: "\(kind.title) · \(count.formatted())", font: DetailsType.groupHeader, placement: .heading)
        case .pendingInvite(let invite):
            let cell = DetailsPendingInviteCell(invite: invite) { [weak self] in
                self?.command(.revokeInvite(invite.id))
            }
            cell.showRevoking(revokingInvitations.contains(invite.id))
            return cell
        case .member(let member):
            let open: @MainActor () -> Void = { [weak self] in self?.command(.member(member.id)) }
            let cell: DetailsMemberCell
            if let recycled = tableView.makeView(withIdentifier: DetailsMemberCell.reuseIdentifier, owner: nil) as? DetailsMemberCell {
                cell = recycled
                cell.rebind(member, menu: open)
            } else {
                cell = DetailsMemberCell(member: member, menu: open)
            }
            cell.memberMenu = { [weak self] in self?.memberMenu?(member.id) }
            cell.pressTarget.actions = { [weak self] in self?.menuActions(of: member.id) }
            cell.present = { [weak self] menu, point, view in self?.present(menu, point, view) }
            cell.pressTarget.press = { [weak self] in
                self?.command(.member(member.id))
                return self != nil
            }
            cell.answer = { [weak self] approve in
                self?.command(approve ? .approveRequest(member.id) : .declineRequest(member.id))
            }
            cell.isHovered = row == hoveredRow || row == pressedRow
            showPhoto(of: member, in: cell)
            return cell
        }
    }

    /// A row left the table: its photo subscription ends.
    package func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        guard let cell = rowView.view(atColumn: 0) as? DetailsMemberCell else { return }
        pictureObservations.removeValue(forKey: ObjectIdentifier(cell))?.cancel()
    }

    /// The photo subscriptions the tab holds (tests and diagnostics).
    package var photoSubscriptions: Int {
        pictureObservations.count
    }

    /// The tab ends (the sheet closes): every photo subscription its rows hold is released, which the table does not do
    /// for the rows it holds when it goes away.
    package func releasePhotos() {
        for picture in pictureObservations.values {
            picture.cancel()
        }
        pictureObservations.removeAll()
    }

    /// Typing a name selects the first match (AppKit type-select): a member's name, nothing for other rows.
    package func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard rows.indices.contains(row), case .member(let member) = rows[row] else {
            return nil
        }
        return member.name
    }
}

extension DetailsMembersView {
    /// Shows `member`'s photo in `cell`: at once when it was delivered before, else when it arrives.
    private func showPhoto(of member: DetailsMember, in cell: DetailsMemberCell) {
        let cellID = ObjectIdentifier(cell)
        pictureObservations.removeValue(forKey: cellID)?.cancel()
        guard let uri = member.photo else {
            return
        }
        if let image = photos[uri] {
            cell.showPhoto(image)
            return
        }
        guard let avatars else {
            return
        }
        let side = DetailsMetrics.memberAvatar
        let pixels = Int(max(convertToBacking(CGSize(width: side, height: side)).width, side * 2).rounded(.up))
        let picture = PersonPicture()
        pictureObservations[cellID] = picture
        picture.changed = { [weak self, weak cell] state in
            if let image = state.pixels {
                self?.photos[uri] = image
                if cell?.member.photo == uri { cell?.showPhoto(image) }
            }
        }
        picture.observe(uri, pixels: pixels, from: avatars)
    }
}

/// The Add People row (3.13.5), as Slack's Add people: a 36 pt tile in Slack's light blue (`mentionOtherFill`, lit with its row), radius
/// 4, with Slack's outline person-plus 20 pt wide in `link`, then "Add People" in 15 pt Bold.
package final class DetailsAddPeopleCell: DetailsMemberActionRow {
    /// The element VoiceOver reads and presses (`RowPressTarget`): a press on the cell itself answers failure out of
    /// process although it acts.
    let pressTarget = RowPressTarget()

    /// The row.
    init() {
        let words = detailsLabel(L10n.detailsAddPeople(), font: DetailsType.addPeople)
        super.init(inset: DetailsMetrics.sideInset, label: words) { native, lit in
            let appearance = DesignAppearance(native)
            return (FabricColor.resolved(lit ? .detailsAddPeopleTileHover : .mentionOtherFill, in: appearance).color, FabricColor.resolved(.link, in: appearance).color,
                    FabricColor.resolved(.bodyText, in: appearance).color)
        }
        words.hideFromVoiceOver()
        pressTarget.install(in: self)
        pressTarget.read = { L10n.detailsAddPeople() }
    }

}

/// A line of the Members tab: a group header in 13 pt Semibold `metaText` with its count, or the partial-list line.
package final class DetailsLineCell: DetailsListLabel {
    /// A heading or coverage notice, read through the table's accessible cell.
    init(text: String, font: NSFont, placement: Placement) {
        let words = detailsLabel(text, font: font)
        super.init(label: words, placement: placement, inset: DetailsMetrics.sideInset)
        words.textColor = FabricColor.color(.metaText)
        words.hideFromVoiceOver()
        let target = RowPressTarget()
        target.install(in: self)
        target.role = .staticText
        target.read = { text }
    }

}

/// A member row (3.13.5).
final class DetailsMemberCell: FlippedProgrammaticView {
    /// The component that fits the live row's portrait, identity and accessory slots.
    private let face: DetailsMemberRowFace
    private(set) var member: DetailsMember
    /// How many times the cell was given a member: once when made, once more for each `update(_:)` (tests count the rows
    /// a change drew again).
    private(set) var configurationCount = 1
    private let avatar: AvatarView
    private let role: NSTextField
    /// The hover ⋯ button.
    let more: DetailsPillButton
    /// Whether the row is hovered: the ⋯ shows.
    var isHovered = false {
        didSet { needsLayout = true }
    }
    /// Whether the keyboard's selection is on the row: the ⋯ shows, as it does on hover (3.13.18).
    var isFocused = false {
        didSet {
            if isFocused != oldValue {
                needsLayout = true
            }
        }
    }
    /// What the ⋯ does when no member menu is offered: the person page.
    private var openMenu: @MainActor () -> Void
    /// The only cells in this pool display a room member.
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("details.members.person")
    /// The member menu, built when the ⋯ or a right-click asks for it; nil where none is offered.
    var memberMenu: @MainActor () -> NSMenu? = { nil }
    /// Shows the ⋯'s menu under it (`NSMenu.popUp`).
    var present: @MainActor (NSMenu, CGPoint, NSView) -> Void = { _, _, _ in }
    /// The area over the seal after a verified member's name, carrying its tooltip ("Ava Chen is verified", 3.14.5).
    let sealTip: NSView
    /// The element VoiceOver reads and presses for the member (`RowPressTarget`): its press opens the member, as a click
    /// does; the ⋯ beside it is a button of its own.
    let pressTarget = RowPressTarget()
    /// What VoiceOver reads for the member ("Ava Chen, you, Away, Admin").
    private(set) var spoken = ""
    /// Approve and Decline on a person asking to join, as the member's answers allow.
    let requestButtons: DetailsRequestButtons
    /// What Approve (true) and Decline (false) do.
    var answer: @MainActor (Bool) -> Void = { _ in }

    /// A row of `member` whose ⋯ calls `menu`.
    init(member: DetailsMember, menu: @escaping @MainActor () -> Void) {
        let avatar = AvatarView(side: DetailsMetrics.memberAvatar, surface: .card)
        let role = detailsLabel("", font: DetailsType.meta)
        let more = DetailsPillButton(symbol: .ellipsis, title: nil, size: .member)
        let sealTip = NSView()
        let requestButtons = DetailsRequestButtons()
        self.member = member
        self.openMenu = menu
        self.avatar = avatar
        self.role = role
        self.more = more
        self.sealTip = sealTip
        self.requestButtons = requestButtons
        face = DetailsMemberRowFace(
            inset: DetailsMetrics.sideInset, portrait: avatar, name: detailsLabel("", font: DetailsType.memberName),
            detail: detailsLabel("", font: DetailsType.memberCoverage), time: detailsLabel("", font: DetailsType.memberCoverage),
            role: role, more: more, sealTip: sealTip, actions: requestButtons, fitActions: requestButtons.place)
        super.init(frame: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.memberRow))
        identifier = Self.reuseIdentifier
        addSubview(face)
        avatar.show(member.avatar)
        more.target = self
        more.action = #selector(moreClicked(_:))
        requestButtons.onAnswer = { [weak self] approve in self?.answer(approve) }
        pressTarget.install(in: self)
        pressTarget.role = .cell
        pressTarget.read = { [weak self] in self?.spoken }
        describe()
    }

    /// The table is giving this view to another row. Reset the picture even when two people
    /// share a monogram and update the fallback action alongside the exposed name.
    func rebind(_ next: DetailsMember, menu: @escaping @MainActor () -> Void) {
        isFocused = false
        openMenu = menu
        update(next, resetPhoto: true)
    }

    /// Shows `next`, the same person with new presence, status, name or role, in place: the photo shown stays unless the
    /// person's avatar changed.
    func update(_ next: DetailsMember, resetPhoto: Bool = false) {
        let old = member
        member = next
        configurationCount += 1
        if resetPhoto || next.avatar != old.avatar || next.photo != old.photo {
            avatar.show(next.avatar)
        }
        describe()
        needsLayout = true
    }

    /// The role, the tooltip and what VoiceOver reads, from the member.
    private func describe() {
        toolTip = member.detail
        role.stringValue = member.role ?? ""
        face.memberDetail.stringValue = member.request?.reason ?? ""
        // A request's reason wraps to three lines and its row grows to hold them (C-110).
        face.detailLines = member.request?.reason == nil ? 1 : 3
        face.memberTime?.stringValue = member.request?.time ?? ""
        if let request = member.request {
            toolTip = request.line
        }
        requestButtons.show(member.answers, name: member.name)
        more.setVoiceOverLabel(L10n.detailsMemberMore(name: UserText(member.name)))
        more.toolTip = more.accessibilityLabel()
        sealTip.toolTip = member.isVerified ? L10n.trustPersonVerified(name: UserText(member.name)) : nil
        if let request = member.request {
            let reason = request.reason.map { L10n.detailsMemberRequestReason(reason: UserText($0)) }
            spoken = [L10n.detailsMemberAskedToJoin(name: UserText(member.name)), reason, request.time].compactMap { $0 }.joined(separator: ", ")
            return
        }
        spoken = ([member.name] + (member.aside.map { [$0] } ?? []) + (member.isYou ? [L10n.detailsYou()] : []) + (member.isVerified ? [L10n.detailsVerified()] : [])
            + (member.hasDeviceWithoutKeys ? [L10n.trustMemberHasUnverifiedDevice()] : []) + member.spokenDetail
            + [member.role].compactMap { $0 }).joined(separator: ", ")
    }

    /// The row's height at `width`, its reason wrapped.
    func fittingHeight(width: CGFloat) -> CGFloat {
        face.fittingHeight(width: width)
    }

    /// A click anywhere on the member but its ⋯ and its request's Approve and Decline is the row's (B-83): the press
    /// travels to the Members table, which holds the row's pressed face until the release opens the person, rather than
    /// stopping at a label or the picture, which took no first click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else {
            return nil
        }
        return hit.isDescendant(of: more) || hit.isDescendant(of: requestButtons) ? hit : self
    }

    /// The row takes the first click: holding a member and opening their profile happen only on this Mac.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// Resolves the native identity colours again when the card's appearance changes.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// The ⋯ button: the member menu under it, or the person page where no menu is offered.
    @objc private func moreClicked(_ sender: Any?) {
        guard let menu = memberMenu() else {
            openMenu()
            return
        }
        present(menu, CGPoint(x: 0, y: more.isFlipped ? more.bounds.maxY + DetailsMemberRowMetrics.menuGap : -DetailsMemberRowMetrics.menuGap), more)
    }

    /// A right-click (or a control-click) on the member opens the member menu (3.13.5).
    override func menu(for event: NSEvent) -> NSMenu? {
        memberMenu()
    }

    /// Shows the member's photo in place of the monogram.
    func showPhoto(_ image: CGImage) {
        avatar.show(.photo(image))
    }

    /// Applies the room identity, notice and semantic colours before the kit fits their row.
    override func layout() {
        let appearance = DesignAppearance(effectiveAppearance)
        let ink = FabricColor.resolved(.bodyText, in: appearance).color
        let detail = FabricColor.resolved(.metaText, in: appearance).color
        let suffix = member.isYou ? L10n.detailsYou() : nil
        let seal = member.isVerified ? FabricSymbol.image(SymbolUse(.checkmarkSealFill, DetailsMemberRowMetrics.sealGlyph)) : nil
        let presence: (online: Bool, ink: NSColor)? = if case .presence(let mark)? = member.presence?.mark {
            (mark == .online, FabricColor.resolved(mark == .online ? .presenceOnline : .metaText, in: appearance).color)
        } else {
            nil
        }
        face.showName(member.name, suffix: suffix, aside: member.aside.map { ($0, detail) }, font: DetailsType.memberName, ink: ink,
                      seal: seal.map { ($0, FabricColor.resolved(.accent, in: appearance).color) }, presence: presence)
        face.memberDetail.textColor = detail
        face.memberTime?.textColor = detail
        role.textColor = detail
        more.isHidden = !isHovered && !isFocused
        face.frame = bounds
        face.needsLayout = true
        super.layout()
    }

    /// Resolves the palette before the kit draws a dot or ring in the shared inline slot.
    static func presenceImage(_ mark: PresenceMark, in appearance: DesignAppearance,
                              side: CGFloat = DetailsMemberRowMetrics.presence, leading: CGFloat = 0) -> NSImage {
        let ink = FabricColor.resolved(mark == .online ? .presenceOnline : .metaText, in: appearance).color
        return DetailsInlinePresence.image(filled: mark == .online, ink: ink, side: side, leading: leading)
    }
}

/// Slack's Find people field: its outline and magnifier, its grey placeholder, and its cyan edge, halo and light caret
/// while it has the keyboard.
package final class DetailsFindField: MemberLookupField {
    /// Gives the kit field its lookup cell and the details palette.
    package init() {
        super.init(editorFont: DetailsType.row, palette: { native in
            let appearance = DesignAppearance(native)
            let ink = FabricColor.resolved(.bodyText, in: appearance)
            return MemberLookupField.Palette(
                ink: ink.color, fill: FabricColor.resolved(.cardBackground, in: appearance).color,
                edge: FabricColor.resolved(.controlEdge, in: appearance).color,
                placeholder: FabricColor.resolved(.filesFieldPlaceholder, in: appearance).color,
                focus: FabricColor.resolved(.link, in: appearance).color,
                caret: FabricColor.resolved(.findFieldInk, in: appearance).color,
                glyph: FabricColor.resolved(.findFieldInk, in: appearance).color)
        }) { ink in
            FabricSymbol.image(SymbolUse(.magnifyingglass, DetailsHeaderTokens.membersSearchGlyph)).map { BandSearchField.tinted($0, ink) }
        }
        identifier = NSUserInterfaceItemIdentifier("fabric.details.findMembers")
    }

    /// The native cell is installed in code.
    package required init?(coder: NSCoder) { nil }
}

