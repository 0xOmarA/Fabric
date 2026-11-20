package import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricPresentation
internal import FabricStrings

/// The details sheet's Members tab (DESIGN.md 3.13.5): Slack's Find members field over one view-based `NSTableView`, so
/// thousands of members scroll, with Add People first, the partial-list line, and the groups under their 28 pt headers.
/// Typing in the field asks `onFind` for the members it finds. Member rows are 60 pt with
/// 28 pt side insets: the 36 pt avatar, the name in 15 pt Bold with "(you)", the seal and the presence dot after it as
/// Slack's member list sets them on one line (the status message is the row's tooltip and VoiceOver reads it), the role
/// trailing; hover adds the `rowHover` fill and the 26 pt ⋯ button, the
/// role moving before it, as the pointer moves over a row (a tracking area over the visible rows, and again as the list
/// scrolls under a still pointer), with the pointing hand; the row the keyboard selected shows the same fill and its ⋯.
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
package final class DetailsMembersView: NSView {
    /// How close to the last loaded row a row must appear for the next page to be asked for.
    package static let pagingMargin = 20
    /// Slack's Find members field (`channel-header/041`), above the list.
    package let findField = DetailsFindField()
    /// Asks for the members the find field's text finds; empty text lists every member.
    package var onFind: (@MainActor (String) -> Void)?
    /// The filter line's click while the tab lists only the people with devices that are not verified: list everyone.
    package var onShowEveryone: (@MainActor () -> Void)?
    /// The scroll view.
    package let scrollView = NSScrollView()
    /// The member table.
    package let table = NSTableView()
    /// The rows shown.
    package private(set) var rows: [DetailsMemberListRow] = []
    /// The row whose hover is shown, if any.
    package private(set) var hoveredRow: Int?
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
    /// Shows the ⋯'s menu under it and returns once the menu closed: `NSMenu.popUp`; a test records the call instead, as
    /// no test runs a menu's tracking loop.
    package var present: @MainActor (NSMenu, CGPoint, NSView) -> Void = { menu, point, view in
        menu.popUp(positioning: nil, at: point, in: view)
    }
    /// The pointing hand over a hovered row, through the system cursor or a test's recorder.
    package let cursor = PointerCursor()

    /// An empty Members tab whose rows send `command`.
    package init(command: @escaping @MainActor (DetailsCommand) -> Void) {
        self.command = command
        super.init(frame: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: 400))
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("member"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.usesAutomaticRowHeights = false
        table.allowsTypeSelect = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.setAccessibilityLabel(L10n.memberListLabel())
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 8, left: 0, bottom: DetailsMetrics.bodyFoot, right: 0)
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

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `content`'s rows. When the rows are the same people in the same places (a presence report, a status
    /// message, a name or role changed), only the rows that changed are drawn again, in place: the table is not
    /// reloaded, so every other row, the hover under a still pointer and its ⋯ button stay. When people joined, left or
    /// moved the table is reloaded and the hover goes to the row now under the pointer.
    package func show(_ content: DetailsMembersContent) {
        let next = content.rows
        let moreChanged = content.more != more
        more = content.more
        guard next != rows else {
            return
        }
        let old = rows
        rows = next
        if Self.sameSlots(old, next) {
            if moreChanged {
                askedForMore = false
            }
            for index in next.indices where next[index] != old[index] {
                redraw(row: index)
            }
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
        } else {
            hoveredRow = nil
            table.reloadData()
        }
        if let pointer {
            hover(at: pointer)
        }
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
            (table.rowView(atRow: index, makeIfNecessary: false) as? DetailsMemberRowView)?.isHovered = index == row
            (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? DetailsMemberCell)?.isHovered = index == row
        }
    }

    /// The find field at the top, as Slack's: 17 pt under the tabs' edge, 36 pt tall, 28 pt from either side; the table
    /// fills the rest from 8 pt under it.
    override package func layout() {
        super.layout()
        let top = DetailsFindField.top
        let inset = DetailsMetrics.sideInset
        let field = CGRect(x: inset, y: top, width: max(bounds.width - 2 * inset, 0), height: DetailsFindField.height)
        findField.frame = isFlipped ? field : CGRect(x: field.minX, y: bounds.height - field.maxY, width: field.width, height: field.height)
        let listTop = top + DetailsFindField.height + DetailsFindField.gap
        let list = CGRect(x: 0, y: listTop, width: bounds.width, height: max(bounds.height - listTop, 0))
        scrollView.frame = isFlipped ? list : CGRect(x: 0, y: 0, width: list.width, height: list.height)
        table.tableColumns.first?.width = bounds.width
    }

    /// A click on a member row sends `.member`; Add People sends `.invitePeople`.
    @objc private func rowClicked(_ sender: Any?) {
        activate(row: table.clickedRow)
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
        onFind?(findField.stringValue)
    }
}

/// The table's rows and views.
extension DetailsMembersView: NSTableViewDataSource, NSTableViewDelegate {
    /// The rows shown.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    /// Each row's height from its kind.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows.indices.contains(row) ? rows[row].height : DetailsMetrics.memberRow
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
        let view = DetailsMemberRowView()
        view.isHovered = row == hoveredRow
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
        case .loadingAll: return DetailsLineCell(text: L10n.detailsLoadingAllMembers(), font: DetailsType.meta, top: 2)
        case .filterLine:
            let line = DetailsLineCell(text: L10n.trustMembersFilterLine(), font: DetailsType.meta, top: 2)
            line.setAccessibilityRole(.button)
            line.setAccessibilityLabel(L10n.trustMembersFilterLine())
            return line
        case .header(let kind, let count): return DetailsLineCell(text: "\(kind.title) · \(count.formatted())", font: DetailsType.groupHeader, top: 8)
        case .pendingInvite(let invite):
            return DetailsPendingInviteCell(invite: invite) { [weak self] in
                self?.command(.revokeInvite(invite.id))
            }
        case .member(let member):
            let cell = DetailsMemberCell(member: member) { [weak self] in
                self?.command(.member(member.id))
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
            cell.isHovered = row == hoveredRow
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
                cell?.showPhoto(image)
            }
        }
        picture.observe(uri, pixels: pixels, from: avatars)
    }
}

/// A member row's background: the `rowHover` fill while hovered, and while the keyboard selected the row in the focused
/// list (3.13.18: arrows move through the rows), inset 12 pt with radius 8; a keyboard-selected member shows its ⋯.
final class DetailsMemberRowView: NSTableRowView {
    /// Whether the row is hovered.
    var isHovered = false {
        didSet { needsDisplay = true }
    }

    /// Whether the keyboard's selection is on the row: selected in the list while the list has focus.
    var isFocused: Bool {
        isSelected && isEmphasized
    }

    /// The selection moved onto or off the row: its fill and its ⋯ follow.
    override var isSelected: Bool {
        didSet { focusChanged() }
    }

    /// The list took or lost focus: the selected row's fill and ⋯ follow.
    override var isEmphasized: Bool {
        didSet { focusChanged() }
    }

    /// Draws the fill again and shows or hides the member's ⋯.
    private func focusChanged() {
        needsDisplay = true
        (numberOfColumns > 0 ? view(atColumn: 0) as? DetailsMemberCell : nil)?.isFocused = isFocused
    }

    /// The hover fill.
    override func drawBackground(in dirtyRect: NSRect) {
        guard isHovered || isFocused else {
            return
        }
        let appearance = DesignAppearance(effectiveAppearance)
        FabricColor.resolved(.rowHover, in: appearance).color.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 12, dy: 2), xRadius: 8, yRadius: 8).fill()
    }

    /// No selection drawing: focus shows through the ring.
    override func drawSelection(in dirtyRect: NSRect) {}
}

/// The Add People row (3.13.5), as Slack's Add people: a 36 pt tile in Slack's light blue (`mentionOtherFill`), radius
/// 8, with Slack's outline person-plus 20 pt wide in `link`, then "Add People" in 15 pt Bold.
final class DetailsAddPeopleCell: NSView {
    /// The tile.
    private let tile = NSView()
    /// The symbol.
    private let glyph = NSImageView()
    /// The words.
    private let words = detailsLabel(L10n.detailsAddPeople(), font: DetailsType.addPeople)
    /// The element VoiceOver reads and presses (`RowPressTarget`): a press on the cell itself answers failure out of
    /// process although it acts.
    let pressTarget = RowPressTarget()

    /// The row.
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.memberRow))
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 8
        tile.layer?.cornerCurve = .continuous
        glyph.image = DetailsGlyphs.personPlus()
        addSubview(tile)
        tile.addSubview(glyph)
        addSubview(words)
        words.hideFromVoiceOver()
        glyph.hideFromVoiceOver()
        pressTarget.install(in: self)
        pressTarget.read = { L10n.detailsAddPeople() }
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The tile at the 24 pt inset, the words 12 pt after it.
    override func layout() {
        super.layout()
        let side = DetailsMetrics.memberAvatar
        tile.frame = CGRect(x: DetailsMetrics.sideInset, y: (bounds.height - side) / 2, width: side, height: side)
        glyph.frame = CGRect(x: (side - 20) / 2, y: (side - 18) / 2, width: 20, height: 18)
        words.sizeToFit()
        words.frame = CGRect(x: tile.frame.maxX + 12, y: (bounds.height - words.frame.height) / 2, width: words.frame.width, height: words.frame.height)
        let appearance = DesignAppearance(effectiveAppearance)
        tile.layer?.backgroundColor = FabricColor.resolved(.mentionOtherFill, in: appearance).color.cgColor
        glyph.contentTintColor = FabricColor.resolved(.link, in: appearance).color
        words.textColor = FabricColor.resolved(.nameText, in: appearance).color
    }

    /// Colours follow the appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// A line of the Members tab: a group header in 13 pt Semibold `metaText` with its count, or the partial-list line.
final class DetailsLineCell: NSView {
    /// The words.
    private let words: NSTextField
    /// The words' distance from the row's top.
    private let top: CGFloat

    /// A line of `text` in `font`, `top` from the row's top.
    init(text: String, font: NSFont, top: CGFloat) {
        words = detailsLabel(text, font: font)
        self.top = top
        super.init(frame: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.groupHeader))
        addSubview(words)
        words.hideFromVoiceOver()
        let target = RowPressTarget()
        target.install(in: self)
        target.role = .staticText
        target.read = { text }
    }

    /// Lines are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The words at the 24 pt inset.
    override func layout() {
        super.layout()
        words.sizeToFit()
        words.frame = CGRect(x: DetailsMetrics.sideInset, y: top, width: bounds.width - 2 * DetailsMetrics.sideInset, height: words.frame.height)
        words.textColor = FabricColor.resolved(.metaText, in: DesignAppearance(effectiveAppearance)).color
    }

    /// Colours follow the appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// A member row (3.13.5).
final class DetailsMemberCell: NSView {
    /// The member.
    private(set) var member: DetailsMember
    /// How many times the cell was given a member: once when made, once more for each `update(_:)` (tests count the rows
    /// a change drew again).
    private(set) var configurationCount = 1
    /// The avatar.
    private let avatar = AvatarView(side: DetailsMetrics.memberAvatar, surface: .card)
    /// The name, "(you)", the seal and the presence.
    private let name = detailsLabel("", font: DetailsType.memberName)
    /// The role.
    private let role = detailsLabel("", font: DetailsType.meta)
    /// The hover ⋯ button.
    let more = DetailsPillButton(symbol: .ellipsis, title: nil)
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
    private let openMenu: @MainActor () -> Void
    /// The member menu, built when the ⋯ or a right-click asks for it; nil where none is offered.
    var memberMenu: @MainActor () -> NSMenu? = { nil }
    /// Shows the ⋯'s menu under it (`NSMenu.popUp`).
    var present: @MainActor (NSMenu, CGPoint, NSView) -> Void = { _, _, _ in }
    /// The area over the seal after a verified member's name, carrying its tooltip ("Ava Chen is verified", 3.14.5).
    let sealTip = NSView()
    /// The element VoiceOver reads and presses for the member (`RowPressTarget`): its press opens the member, as a click
    /// does; the ⋯ beside it is a button of its own.
    let pressTarget = RowPressTarget()
    /// What VoiceOver reads for the member ("Ava Chen, you, Away, Admin").
    private(set) var spoken = ""
    /// Approve and Decline on a person asking to join, as the member's answers allow.
    let requestButtons = DetailsRequestButtons()
    /// What Approve (true) and Decline (false) do.
    var answer: @MainActor (Bool) -> Void = { _ in }

    /// A row of `member` whose ⋯ calls `menu`.
    init(member: DetailsMember, menu: @escaping @MainActor () -> Void) {
        self.member = member
        self.openMenu = menu
        super.init(frame: CGRect(x: 0, y: 0, width: DetailsMetrics.sheetWidth, height: DetailsMetrics.memberRow))
        avatar.show(member.avatar)
        more.target = self
        more.action = #selector(moreClicked(_:))
        requestButtons.onAnswer = { [weak self] approve in self?.answer(approve) }
        for view in [avatar, name, role, more, requestButtons, sealTip] as [NSView] {
            addSubview(view)
        }
        sealTip.setAccessibilityElement(false)
        pressTarget.install(in: self)
        pressTarget.role = .cell
        pressTarget.read = { [weak self] in self?.spoken }
        describe()
    }

    /// Shows `next`, the same person with new presence, status, name or role, in place: the photo shown stays unless the
    /// person's avatar changed.
    func update(_ next: DetailsMember) {
        let old = member
        member = next
        configurationCount += 1
        if next.avatar != old.avatar || next.photo != old.photo {
            avatar.show(next.avatar)
        }
        describe()
        needsLayout = true
    }

    /// The role, the tooltip and what VoiceOver reads, from the member.
    private func describe() {
        toolTip = member.detail
        role.stringValue = member.role ?? ""
        requestButtons.show(member.answers, name: member.name)
        more.setVoiceOverLabel(L10n.detailsMemberMore(name: UserText(member.name)))
        more.toolTip = more.accessibilityLabel()
        sealTip.toolTip = member.isVerified ? L10n.trustPersonVerified(name: UserText(member.name)) : nil
        spoken = ([member.name] + (member.isYou ? [L10n.detailsYou()] : []) + (member.isVerified ? [L10n.detailsVerified()] : [])
            + (member.hasDeviceWithoutKeys ? [L10n.trustMemberHasUnverifiedDevice()] : []) + member.spokenDetail
            + [member.role].compactMap { $0 }).joined(separator: ", ")
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The ⋯ button: the member menu under it, or the person page where no menu is offered.
    @objc private func moreClicked(_ sender: Any?) {
        guard let menu = memberMenu() else {
            openMenu()
            return
        }
        present(menu, CGPoint(x: 0, y: more.isFlipped ? more.bounds.maxY + 4 : -4), more)
    }

    /// A right-click (or a control-click) on the member opens the member menu (3.13.5).
    override func menu(for event: NSEvent) -> NSMenu? {
        memberMenu()
    }

    /// Shows the member's photo in place of the monogram.
    func showPhoto(_ image: CGImage) {
        avatar.show(.photo(image))
    }

    /// The name with "(you)" in its own Bold ink, the seal in `accent`, and the presence after them, as Slack's member
    /// list sets them: an 8 pt `presenceOnline` dot, or a ring for Away.
    private func nameString(in appearance: DesignAppearance) -> NSAttributedString {
        let ink = FabricColor.resolved(.nameText, in: appearance).color
        let string = NSMutableAttributedString(string: member.name, attributes: [.font: DetailsType.memberName, .foregroundColor: ink])
        if member.isYou {
            string.append(NSAttributedString(string: " \(L10n.detailsYou())", attributes: [.font: DetailsType.memberName, .foregroundColor: ink]))
        }
        if member.isVerified, let seal = FabricSymbol.image(SymbolUse(.checkmarkSealFill, 13)) {
            let attachment = NSTextAttachment()
            attachment.image = seal
            attachment.bounds = CGRect(x: 0, y: -2, width: 14, height: 14)
            string.append(NSAttributedString(string: " "))
            string.append(NSAttributedString(attachment: attachment))
            string.addAttribute(.foregroundColor, value: FabricColor.resolved(.accent, in: appearance).color, range: NSRange(location: string.length - 1, length: 1))
        }
        if case .presence(let mark)? = member.presence?.mark {
            let attachment = NSTextAttachment()
            attachment.image = Self.presenceImage(mark, in: appearance)
            attachment.bounds = CGRect(x: 0, y: 0, width: 8, height: 8)
            string.append(NSAttributedString(string: "  ", attributes: [.font: DetailsType.memberName]))
            string.append(NSAttributedString(attachment: attachment))
        }
        return string
    }

    /// Slack's presence after a name: a filled `side` pt circle in `presenceOnline`, or a 1.6 pt `metaText` ring, with
    /// `leading` pt of clear space before it.
    static func presenceImage(_ mark: PresenceMark, in appearance: DesignAppearance, side: CGFloat = 8, leading: CGFloat = 0) -> NSImage {
        let online = FabricColor.resolved(.presenceOnline, in: appearance).color
        let away = FabricColor.resolved(.metaText, in: appearance).color
        return NSImage(size: CGSize(width: leading + side, height: side), flipped: false) { _ in
            let rect = CGRect(x: leading, y: 0, width: side, height: side)
            switch mark {
            case .online:
                online.setFill()
                NSBezierPath(ovalIn: rect).fill()
            case .away:
                away.setStroke()
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 0.8, dy: 0.8))
                ring.lineWidth = 1.6
                ring.stroke()
            }
            return true
        }
    }

    /// The avatar at the 24 pt inset, the name on its one line 12 pt after it, centred on the row, the role trailing
    /// (before the ⋯ while hovered).
    override func layout() {
        super.layout()
        let appearance = DesignAppearance(effectiveAppearance)
        let inset = DetailsMetrics.sideInset
        let side = DetailsMetrics.memberAvatar
        avatar.frame = CGRect(x: inset, y: (bounds.height - side) / 2, width: side, height: side)
        let showsMore = isHovered || isFocused
        more.isHidden = !showsMore
        var trailing = bounds.width - inset
        if showsMore {
            let moreSide = DetailsMetrics.memberMore
            more.frame = CGRect(x: trailing - moreSide, y: (bounds.height - moreSide) / 2, width: moreSide, height: moreSide)
            trailing = more.frame.minX - 10
        }
        trailing = requestButtons.place(trailing: trailing, rowHeight: bounds.height)
        role.textColor = FabricColor.resolved(.metaText, in: appearance).color
        role.sizeToFit()
        role.isHidden = role.stringValue.isEmpty
        if !role.isHidden {
            role.frame = CGRect(x: trailing - role.frame.width, y: (bounds.height - role.frame.height) / 2, width: role.frame.width, height: role.frame.height)
            trailing = role.frame.minX - 12
        }
        let leading = avatar.frame.maxX + 12
        name.attributedStringValue = nameString(in: appearance)
        name.sizeToFit()
        let width = max(trailing - leading, 0)
        name.frame = CGRect(x: leading, y: ((bounds.height - name.frame.height) / 2).rounded(), width: min(name.frame.width, width), height: name.frame.height)
        placeSealTip()
    }

    /// Lays the seal's tooltip area over the seal the name draws (the name's words, "(you)" and a space before it); none
    /// for a person not verified or a seal cut off by a short row.
    private func placeSealTip() {
        guard member.isVerified else {
            sealTip.isHidden = true
            return
        }
        var before = member.name
        if member.isYou {
            before += " \(L10n.detailsYou())"
        }
        let width = NSAttributedString(string: before + " ", attributes: [.font: DetailsType.memberName]).size().width
        // A label's words start 2 pt in (its line fragment padding).
        let seal = CGRect(x: name.frame.minX + 2 + width, y: name.frame.minY, width: 14, height: name.frame.height).integral
        sealTip.isHidden = seal.maxX > name.frame.maxX + 0.5
        sealTip.frame = seal
    }

    /// Colours follow the appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }
}

/// Slack's Find members field (`channel-header/041`, measured at 1.2x): 36 pt tall with 8 pt corners and a 1 pt
/// `controlEdge` on `cardBackground`; the magnifier's 12.5 pt of ink 12.5 pt in, the 15 pt words 37.5 pt in, their cap
/// height centred on the field, the placeholder in `bodyText` at 85 percent (Slack's measures #3B3B3B at its darkest,
/// darker than `metaText`) and the typed text in `bodyText`.
package final class DetailsFindField: NSSearchField {
    /// The field's top under the tabs' edge.
    package static let top: CGFloat = 17
    /// The field's height.
    package static let height: CGFloat = 36
    /// The space between the field and the list's first row.
    package static let gap: CGFloat = 8
    /// The corner radius.
    static let radius: CGFloat = 8
    /// The words' inset from the leading edge.
    static let textInset: CGFloat = 37.5
    /// The magnifier's inset from the leading edge.
    static let glyphInset: CGFloat = 11.5
    /// The magnifier, 12.5 pt of ink as Slack's.
    static let glyph = SymbolUse(.magnifyingglass, 13.5)
    /// How far the words sit under the line's centre, so their cap height centres on the field as Slack's does.
    static let textDrop: CGFloat = 1.5
    /// The placeholder's share of `bodyText`.
    static let placeholderAlpha: CGFloat = 0.85
    /// The placeholder, kept to draw in the field's colours.
    private var placeholder = ""

    /// An empty field.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 520, height: Self.height))
        let searchCell = DetailsFindFieldCell(textCell: "")
        cell = searchCell
        searchCell.field = self
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        focusRingType = .exterior
        font = DetailsType.row
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        identifier = NSUserInterfaceItemIdentifier("fabric.details.findMembers")
        applyColours()
    }

    /// Fields are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The placeholder string, drawn in `bodyText` at `placeholderAlpha`.
    override package var placeholderString: String? {
        get { placeholder }
        set {
            placeholder = newValue ?? ""
            applyColours()
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The typed text's and the placeholder's colours in the field's appearance.
    private func applyColours() {
        let appearance = DesignAppearance(effectiveAppearance)
        textColor = FabricColor.resolved(.bodyText, in: appearance).color
        placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [.font: DetailsType.row, .foregroundColor: FabricColor.resolved(.bodyText, in: appearance).withAlpha(Self.placeholderAlpha).color])
        needsDisplay = true
    }

    /// The fill, the edge and the magnifier, then the text over them.
    override package func draw(_ dirtyRect: NSRect) {
        let appearance = DesignAppearance(effectiveAppearance)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        FabricColor.resolved(.cardBackground, in: appearance).color.setFill()
        shape.fill()
        FabricColor.resolved(.controlEdge, in: appearance).color.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        if let symbol = FabricSymbol.image(Self.glyph) {
            let glyph = BandSearchField.tinted(symbol, FabricColor.resolved(.bodyText, in: appearance).color)
            let size = glyph.size
            let rect = CGRect(x: Self.glyphInset, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        super.draw(dirtyRect)
    }

    /// The focus ring hugs the rounded field.
    override package func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).fill()
    }

    /// The ring's bounds.
    override package var focusRingMaskBounds: NSRect {
        bounds
    }
}

/// The find field's cell: the text after the magnifier, one line high and centred, and no search button.
final class DetailsFindFieldCell: AccessibleSearchFieldCell {
    /// The text between the glyph and the cancel button.
    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        let font = font ?? DetailsType.row
        let line = (font.ascender - font.descender + font.leading).rounded(.up)
        let cancel = cancelButtonRect(forBounds: rect)
        let inset = DetailsFindField.textInset - 2.5
        let trailing = cancel.isEmpty ? rect.maxX - 10 : cancel.minX - 4
        return NSRect(
            x: rect.minX + inset, y: rect.minY + ((rect.height - line) / 2).rounded() + DetailsFindField.textDrop, width: max(trailing - rect.minX - inset, 0),
            height: line)
    }

    /// The editor of a click sits where the placeholder is drawn.
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: searchTextRect(forBounds: controlView.bounds), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    /// The editor of focus moved into the field sits where the placeholder is drawn.
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(
            withFrame: searchTextRect(forBounds: controlView.bounds), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }

    /// No search button: the field draws the glyph.
    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        .zero
    }

    /// The cancel button, 16 pt, 10 pt from the trailing edge.
    override func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        NSRect(x: rect.maxX - 26, y: rect.minY + ((rect.height - 16) / 2).rounded(), width: 16, height: 16)
    }
}
