package import AppKit
package import FabricAccount
package import FabricCore
package import FabricPresentation
internal import SwiftUI

/// A row of the Settings pane list (DESIGN.md 3.24): the account rows, a notice for each account signed out of this Mac
/// whose session the server still lists, Add Account… with the hairline drawn at its foot, then the eight panes. The
/// hairline is no row: AppKit lists every table row to an assistive application out of process as a row and a cell, so
/// a hairline row read as an empty row and cell (row K6).
nonisolated package enum SettingsListRow: Sendable, Hashable {
    /// A signed-in account's row.
    case account(AccountKey)
    /// The line under the account rows while the list of accounts cannot be read: the rows above are the last ones
    /// known (3.24).
    case accountsUnreadable
    /// The notice of a server sign-out (H-4): Fabric keeps trying (with Stop Trying), stopped, could not try or cannot end
    /// the session from this Mac (each with Dismiss); its words and its one button, never selected.
    case signOutNotice(SignOutNotice)
    /// The Add Account… command row, never selected, with the hairline between the accounts and the panes at its foot.
    case addAccount
    /// One of the eight panes.
    case pane(SettingsPaneKind)

    /// The list for `accounts`, in the registry's order (with the unreadable line under them while the list cannot be
    /// read, `readable` false), each sign-out notice of `notices`, then the fixed panes (`settingsPaneListOrderIsFixed`).
    package static func rows(accounts: [SettingsAccount], readable: Bool = true, notices: [SignOutNotice] = []) -> [SettingsListRow] {
        accounts.map { .account($0.key) } + (readable ? [] : [.accountsUnreadable]) + notices.map { .signOutNotice($0) }
            + [.addAccount] + SettingsPaneKind.allCases.map { .pane($0) }
    }

    /// The row's height: 44 pt for the unreadable line, 140 pt for a sign-out notice (the address, the longest sentence's
    /// six lines at the list's 173 pt measure and its button), Slack's 32 pt row pitch for every other row, accounts
    /// included, and for Add Account… the hairline's 17 pt (8, 1, 8) under its 32.
    package var height: CGFloat {
        switch self {
        case .signOutNotice: 140
        case .accountsUnreadable: 44
        case .addAccount: SettingsListMetrics.rowHeight + SettingsListMetrics.hairlineBand
        case .account, .pane: SettingsListMetrics.rowHeight
        }
    }

    /// The pane-list row this row selects, or nothing for a command row or a line of text.
    package var selectable: SettingsPaneRow? {
        switch self {
        case .account(let key): .account(key)
        case .pane(let kind): .pane(kind)
        case .addAccount, .accountsUnreadable, .signOutNotice: nil
        }
    }
}

/// The geometry of the pane list (3.24), measured on Slack's Preferences at 2x (`preferences/003`, `004`, `026`, `040`):
/// its selection runs from 16 to 221 pt across the modal, 28 pt tall on a 32 pt pitch, radius 4; its glyphs centre
/// 16.5 pt and its labels start 32 pt inside the selection, the labels' baseline 19 pt under the selection's top.
nonisolated package enum SettingsListMetrics {
    /// The list's width: Slack's selection ends 221 pt from the modal's leading edge, and the content column, on the
    /// same surface with no divider, starts there.
    package static let width: CGFloat = 221
    /// The space between the modal header's hairline and the first row: Slack's first selection starts 16 pt under it,
    /// and a row's selection sits 2 pt inside the row.
    package static let top: CGFloat = 14
    /// A row's height: Slack's 32 pt pitch.
    package static let rowHeight: CGFloat = 32
    /// The band under Add Account… that holds the hairline between the accounts and the panes: 8 pt, the 1 pt line, 8 pt.
    package static let hairlineBand: CGFloat = 17
    /// The selection's inset from the list's leading edge: Slack's 16 pt. Its trailing end is the list's own.
    package static let selectionInset: CGFloat = 16
    /// The selection's vertical inset inside a row, so the 28 pt selections of neighbouring rows sit 4 pt apart.
    package static let selectionGap: CGFloat = 2
    /// The selection's and the hover's corner radius: Slack's 4 pt (8 px at 2x).
    package static let selectionRadius: CGFloat = 4
    /// The centre of the glyph column from the selection's leading edge: Slack's glyphs centre 16.5 pt in.
    package static let glyphCentre: CGFloat = 16.5
    /// A pane row's symbol size: Slack's outline glyphs are 13 to 14 pt across and 13 pt tall.
    package static let symbolSize: CGFloat = 13
    /// An account row's avatar and Add Account…'s + tile: 20 pt, as Fabric's sidebar person rows draw theirs
    /// (`listRowAvatar`).
    package static let avatarSize: CGFloat = 20
    /// The + glyph inside Add Account…'s tile.
    package static let plusSize: CGFloat = 11
    /// Where the labels start from the selection's leading edge: Slack's first letters sit 32 to 33 pt in.
    package static let textInset: CGFloat = 32
    /// The labels' baseline from the row's top: 2 pt to the selection, then Slack's 19 pt.
    package static let baseline: CGFloat = 21
    /// The space between an account's name and its user ID.
    package static let detailGap: CGFloat = 6
    /// The badges' trailing inset inside the selection.
    package static let badgeInset: CGFloat = 8
    /// The keyboard focus ring's width and its inset inside the selection.
    package static let focusRing: CGFloat = 2
    /// Slack's focus look on Add Account…: the 1 pt `prefsNavFocusRing` line, inside a `prefsNavFocusHalo` halo of this
    /// width that runs out to the pill's edge (`channel-management/032`: a 7 px halo round a 2 px line at 2x;
    /// `channel-management/042`: 3 px and a fading pixel round a 1 px line at 1x).
    package static let focusHalo: CGFloat = 3
    /// The focus line's width.
    package static let focusLine: CGFloat = 1
}

/// The Settings window's pane list (3.24): a view-based table drawn flat on the window's card surface, with no
/// material, vibrancy or divider, whose selection is Slack's rounded `prefsNavSelected` fill. Choosing a row chooses
/// it in the model at once; Add Account… runs its command and keeps the selection.
///
/// ```swift
/// let list = SettingsPaneListController(model: settings) { openSignIn() }
/// ```
package final class SettingsPaneListController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    /// The window's navigation.
    package let model: SettingsModel
    /// Opens the sign-in window.
    private let addAccount: () -> Void
    /// The table.
    package let table = SettingsPaneTable()
    /// The rows shown.
    package private(set) var rows: [SettingsListRow] = []
    /// The accounts the rows show.
    private var accounts: [SettingsAccount] = []
    /// The badges the rows show.
    private var badges = SettingsBadges.none
    /// Each account's photo, once it arrived (the account's own `avatar_url`, drawn at the row's 20 pt): its row draws
    /// it; an account without one draws its generated picture (the owner's R6, 2026-11-17).
    private var photos: [AccountKey: CGImage] = [:]
    /// Whether a model change is waiting for the next layout.
    private var stale = true
    /// The window's key state: the window controller reports it as the window becomes and resigns key; a window not on
    /// screen yet draws as key, as it will be when it shows.
    package var keyState = WindowKeyState.key {
        didSet {
            guard keyState != oldValue else {
                return
            }
            table.enumerateAvailableRowViews { rowView, _ in
                (rowView as? SettingsPaneRowView)?.keyState = keyState
            }
        }
    }
    /// Whether the table is being reloaded, so the selection it reports is not a person's choice.
    private var reloading = false

    /// A list over `model`; Add Account… runs `addAccount`.
    package init(model: SettingsModel, addAccount: @escaping () -> Void) {
        self.model = model
        self.addAccount = addAccount
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The scroll view and the table, both clear over the window's surface.
    override package func loadView() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: SettingsListMetrics.width, height: 400))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: SettingsListMetrics.top, left: 0, bottom: 8, right: 0)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pane"))
        column.resizingMask = .autoresizingMask
        column.width = SettingsListMetrics.width
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.selectionHighlightStyle = .regular
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.setAccessibilityLabel(SettingsCopy.paneList)
        table.pressAddAccount = { [weak self] in self?.addAccount() }
        scroll.documentView = table
        view = scroll
    }

    /// Draws `next` as the accounts' photos: each account row whose photo changed is drawn again, keeping the selection;
    /// an account left out draws its generated picture.
    package func showPhotos(_ next: [AccountKey: CGImage]) {
        let changed = Set(next.keys).union(photos.keys).filter { next[$0] !== photos[$0] }
        guard !changed.isEmpty else {
            return
        }
        photos = next
        let indexes = IndexSet(rows.indices.filter { index in
            if case .account(let key) = rows[index] { changed.contains(key) } else { false }
        })
        guard !indexes.isEmpty, isViewLoaded else {
            return
        }
        reloading = true
        table.reloadData(forRowIndexes: indexes, columnIndexes: IndexSet(integer: 0))
        reloading = false
    }

    /// What the account row of `account` draws as its picture now, read from the row's own view (tests): nil when the
    /// list holds no row of it.
    package func drawnPicture(of account: AccountKey) -> AvatarContent? {
        guard let row = rows.firstIndex(of: .account(account)),
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? SettingsAccountCell
        else {
            return nil
        }
        return cell.picture
    }

    /// Applies the model's accounts, badges and chosen row before each layout.
    override package func viewWillLayout() {
        super.viewWillLayout()
        refresh()
    }

    /// Reads the model's rows and selection, reloading the table when they changed, and watches for the next change.
    package func refresh() {
        guard stale else {
            return
        }
        stale = false
        let (accounts, readable, notices, badges, chosen) = withObservationTracking {
            (model.accounts, model.accountsReadable, model.signOutNotices, model.badges, model.pane.row)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.stale = true
                self?.viewIfLoaded?.needsLayout = true
            }
        }
        let next = SettingsListRow.rows(accounts: accounts, readable: readable, notices: notices)
        if next != rows || accounts != self.accounts || badges != self.badges {
            rows = next
            table.rows = next
            self.accounts = accounts
            self.badges = badges
            reloading = true
            table.reloadData()
            reloading = false
        }
        let index = rows.firstIndex { $0.selectable == chosen }
        if let index, table.selectedRow != index {
            reloading = true
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            reloading = false
        }
    }

    /// A click on Add Account… opens sign-in and keeps the selection; a click on the hairline at its foot does nothing.
    @objc private func clicked(_ sender: Any?) {
        guard rows.indices.contains(table.clickedRow), rows[table.clickedRow] == .addAccount else {
            return
        }
        if let event = NSApplication.shared.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown {
            let point = table.convert(event.locationInWindow, from: nil)
            guard point.y < table.rect(ofRow: table.clickedRow).minY + SettingsListMetrics.rowHeight else {
                return
            }
        }
        addAccount()
    }

    /// The number of rows.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    /// Each row's height.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows.indices.contains(row) ? rows[row].height : SettingsListMetrics.rowHeight
    }

    /// Only account and pane rows can be selected; Add Account… runs its command instead.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].selectable != nil
    }

    /// Fabric's own row view, which draws the rounded selection and hover and is the row's accessibility element.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = SettingsPaneRowView()
        rowView.keyState = keyState
        rowView.table = table
        if rows.indices.contains(row) {
            rowView.read(as: rows[row], label: accessibilityLabel(of: rows[row]))
        }
        return rowView
    }

    /// The row's content.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else {
            return nil
        }
        switch rows[row] {
        case .account(let key):
            guard let account = accounts.first(where: { $0.key == key }) else {
                return nil
            }
            let name = SettingsCopy.name(of: account)
            return SettingsAccountCell(
                account: account, sharesName: accounts.contains { $0.key != key && SettingsCopy.name(of: $0) == name }, photo: photos[key])
        case .accountsUnreadable:
            return SettingsNoteCell(text: SettingsCopy.accountsUnreadable)
        case .signOutNotice(let notice):
            return SettingsNoticeCell(
                text: SettingsCopy.signOutNotice(of: notice.user.rawValue, kind: notice.kind), button: SettingsCopy.signOutNoticeButton(notice.kind)
            ) { [weak self] in
                self?.model.pressSignOutNotice(notice.account, kind: notice.kind)
            }
        case .addAccount:
            return SettingsAddAccountCell()
        case .pane(let kind):
            return SettingsPaneCell(title: SettingsCopy.title(kind), symbol: SettingsCopy.symbol(kind), badge: badges.badge(of: kind))
        }
    }

    /// What VoiceOver reads for `row`.
    private func accessibilityLabel(of row: SettingsListRow) -> String {
        switch row {
        case .account(let key): accounts.first { $0.key == key }.map(SettingsCopy.accessibilityLabel) ?? ""
        case .accountsUnreadable: SettingsCopy.accountsUnreadable
        case .signOutNotice(let notice): SettingsCopy.signOutNotice(of: notice.user.rawValue, kind: notice.kind)
        case .addAccount: SettingsCopy.addAccount
        case .pane(let kind): SettingsCopy.accessibilityLabel(kind, badge: badges.badge(of: kind))
        }
    }

    /// The person moved the selection: the model chooses the row at once.
    package func tableViewSelectionDidChange(_ notification: Notification) {
        guard !reloading, rows.indices.contains(table.selectedRow), let row = rows[table.selectedRow].selectable else {
            return
        }
        if row != model.pane.row {
            model.select(row)
        }
    }
}

/// The pane list's table: Up and Down move the selection to the previous or next account or pane row, and stop on Add Account…, a command row the keyboard rests on without choosing it (the selection stays and
/// the ring moves there), where Return or Space opens sign-in; its keyboard focus shows as a ring on the chosen row once
/// the keyboard brought it there (Tab into the list, or an arrow key), never after a click; VoiceOver reads it as a list,
/// "Settings sections", with one row per account, Add Account… and each pane. Its Accessibility children are AppKit's
/// own: an assistive application never gets the table's row views, only AppKit's element for each row, and a table
/// that answers its row views as children lists none from outside.
package final class SettingsPaneTable: NSTableView {
    /// The rows, so the keyboard and VoiceOver know which can be chosen. While the keyboard rests on Add Account…, it
    /// stays on Add Account… when the rows change (an account signs in or out above it), so the ring and Return never
    /// land on whichever row now holds its old place.
    package var rows: [SettingsListRow] = [] {
        didSet {
            if keyboardCommandRow != nil {
                keyboardCommandRow = rows.firstIndex(of: .addAccount)
            }
        }
    }
    /// Runs Add Account… for VoiceOver's press and the keyboard's Return or Space.
    package var pressAddAccount: () -> Void = {}
    /// Runs what an assistive application's press does once its call has been answered: choosing a pane or opening
    /// sign-in changes the windows while the call waits, and the Accessibility server then reports a press that acted
    /// as failed (AXError -25200). The main queue's next turn comes after that answer. Tests run the work when they
    /// choose.
    package var afterAnswering: (@escaping @MainActor () -> Void) -> Void = { work in
        DispatchQueue.main.async { work() }
    }
    /// The command row the keyboard rests on (Add Account…), which is never selected: it draws the keyboard's ring, and
    /// Return or Space presses it. Nil while the keyboard is on a chosen row. It follows Add Account… when the rows
    /// change.
    package private(set) var keyboardCommandRow: Int? {
        didSet {
            if keyboardCommandRow != oldValue {
                enumerateAvailableRowViews { rowView, _ in rowView.needsDisplay = true }
            }
        }
    }

    /// A list, as VoiceOver reads Slack's Preferences list: one row per account, Add Account… and each pane.
    override package func accessibilityRole() -> NSAccessibility.Role? {
        .list
    }
    /// Whether the table holds keyboard focus that the keyboard brought, which the chosen row draws as a ring.
    package private(set) var showsKeyboardFocus = false {
        didSet {
            if showsKeyboardFocus != oldValue {
                enumerateAvailableRowViews { rowView, _ in rowView.needsDisplay = true }
            }
        }
    }

    /// Up and Down move to the previous or next row the keyboard stops on; Return or Space on Add Account… presses it;
    /// every other key is the table's.
    override package func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            let presses = event.specialKey == .carriageReturn || event.specialKey == .enter || event.charactersIgnoringModifiers == " "
            if keyboardCommandRow != nil, presses {
                pressAddAccount()
                return
            }
            switch event.specialKey {
            case .upArrow?:
                step(by: -1)
                return
            case .downArrow?:
                step(by: 1)
                return
            default:
                break
            }
        }
        super.keyDown(with: event)
    }

    /// Moves to the nearest row in `direction` the keyboard stops on, and shows the keyboard focus there: a row that
    /// can be chosen is chosen; Add Account… takes the ring and leaves the selection as it was; at either end nothing
    /// moves.
    package func step(by direction: Int) {
        showsKeyboardFocus = true
        var index = keyboardCommandRow ?? (selectedRow < 0 ? (direction > 0 ? -1 : rows.count) : selectedRow)
        while true {
            index += direction
            guard rows.indices.contains(index) else {
                return
            }
            if rows[index].selectable != nil {
                keyboardCommandRow = nil
                selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                scrollRowToVisible(index)
                return
            }
            if rows[index] == .addAccount {
                keyboardCommandRow = index
                scrollRowToVisible(index)
                return
            }
        }
    }

    /// A click takes the keyboard focus ring away, as focus that a click brought shows none.
    override package func mouseDown(with event: NSEvent) {
        showsKeyboardFocus = false
        keyboardCommandRow = nil
        super.mouseDown(with: event)
    }

    /// Keyboard focus arriving by Tab (or Shift-Tab) shows the ring; focus that a click or the window's opening
    /// brought does not.
    override package func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            let event = NSApplication.shared.currentEvent
            showsKeyboardFocus = event?.type == .keyDown && event?.modifierFlags.contains(.command) == false
        }
        return accepted
    }

    /// Keyboard focus leaving takes the ring away.
    override package func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            showsKeyboardFocus = false
            keyboardCommandRow = nil
        }
        return accepted
    }

    /// Chooses the account or pane row at `index`, as a click does; any other row is not chosen.
    package func choose(row index: Int) -> Bool {
        guard rows.indices.contains(index), rows[index].selectable != nil else {
            return false
        }
        keyboardCommandRow = nil
        selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        scrollRowToVisible(index)
        return true
    }

    /// The element that reads row `index` to an assistive application (`SettingsRowElement`), once AppKit has loaded
    /// the row.
    package func element(ofRow index: Int) -> NSView? {
        (view(atColumn: 0, row: index, makeIfNecessary: false) as? SettingsRowCell)?.element
    }
}

/// A row view that draws the chosen row as a rounded `prefsNavSelected` fill from 16 pt in to the list's trailing
/// edge, the unemphasised system fill while the window is not key, `prefsNavHover` and the pointing hand under the
/// pointer on a row a click acts on, and the keyboard focus ring inside the chosen row's fill. It says what the row
/// reads, whether it is chosen and what a press does; its cell's element (`SettingsRowElement`) answers an assistive
/// application with it, since AppKit never shows a row view to one.
final class SettingsPaneRowView: NSTableRowView {
    /// Whether the pointer is over the row.
    private var hovering = false {
        didSet { needsDisplay = true }
    }
    /// The row it draws; none before the list hands it one, which neither fills nor reads.
    private var row: SettingsListRow?
    /// The table the row is in, for its keyboard focus and Add Account…'s press.
    weak var table: SettingsPaneTable?

    /// The pointer's shape over the row: the pointing hand over a row a click acts on.
    let cursor = PointerCursor()

    /// Whether a click on the row acts: an account, Add Account… and a pane do; the line under accounts that cannot be
    /// read and a notice take none, so they neither light nor show the hand.
    var takesClick: Bool {
        switch row {
        case .account?, .addAccount?, .pane?: true
        case .accountsUnreadable?, .signOutNotice?, nil: false
        }
    }

    /// The rounded rectangle the selection and hover fill.
    var pill: NSRect {
        let inset = SettingsListMetrics.selectionInset
        return NSRect(
            x: inset, y: SettingsListMetrics.selectionGap, width: max(0, bounds.width - inset),
            height: max(0, min(bounds.height, SettingsListMetrics.rowHeight) - 2 * SettingsListMetrics.selectionGap))
    }

    /// The window's key state, which the list hands every row: the selection is `prefsNavSelected` while the window is
    /// key and the unemphasised fill while it is not.
    var keyState = WindowKeyState.key {
        didSet {
            if keyState != oldValue {
                cells.forEach { $0.chosen = rowState }
                needsDisplay = true
            }
        }
    }

    /// Whether the selection draws as in a key window.
    private var emphasised: Bool {
        keyState == .key
    }

    /// The cells read the selection and key state to colour their text.
    override var isSelected: Bool {
        didSet { cells.forEach { $0.chosen = rowState } }
    }

    /// The selection the cells draw for.
    var rowState: SettingsRowState {
        guard isSelected else {
            return .none
        }
        return emphasised ? .key : .notKey
    }

    /// Whether the keyboard focus ring shows on the row: it is chosen, the window is key and the table's keyboard focus
    /// came from the keyboard, unless the keyboard rests on Add Account…, which then draws the ring itself.
    var showsFocusRing: Bool {
        isSelected && emphasised && table?.showsKeyboardFocus == true && table?.keyboardCommandRow == nil
    }

    /// Whether the keyboard rests on this row as the command row (Add Account…) in a key window.
    var showsCommandRing: Bool {
        guard emphasised, let table, table.showsKeyboardFocus, let row = table.keyboardCommandRow else {
            return false
        }
        return table.row(for: self) == row
    }

    /// The row's cells.
    private var cells: [SettingsRowCell] {
        subviews.compactMap { $0 as? SettingsRowCell }
    }

    /// The row's cell takes its state when added, and its element answers for this row.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if let cell = subview as? SettingsRowCell {
            cell.chosen = rowState
            cell.element.row = self
        }
    }

    /// A cell leaving the row stops answering for it.
    override func willRemoveSubview(_ subview: NSView) {
        if let cell = subview as? SettingsRowCell, cell.element.row === self {
            cell.element.row = nil
        }
        super.willRemoveSubview(subview)
    }

    /// Reads as `label`: an account or pane row, or Add Account…, which VoiceOver presses.
    /// The row view itself is no element (AppKit would never show it); its cell's element reads this.
    func read(as row: SettingsListRow, label: String) {
        self.row = row
        setAccessibilityElement(false)
        spoken = label
    }

    /// What the row reads: the account's name and address, Add Account…, the pane's name and badge, or the line
    /// under accounts that cannot be read.
    private(set) var spoken = ""

    /// What an assistive application reads the row as: a list row it chooses (account, pane), a command it presses (Add
    /// Account…) or a line of text (accounts unreadable, a notice); a row view not yet given a row is not read.
    var reading: SettingsRowReading {
        switch row {
        case .account?, .pane?: .choice
        case .addAccount?: .command
        case .accountsUnreadable?, .signOutNotice?: .text
        case nil: .none
        }
    }

    /// A press from an assistive application: an account or pane row is chosen, as a click chooses it; Add Account…
    /// opens sign-in. The pane changes after the press is answered, so the press never reads as failed.
    func press() -> Bool {
        guard let table else {
            return false
        }
        switch reading {
        case .choice:
            let index = table.row(for: self)
            guard index >= 0, table.rows.indices.contains(index), table.rows[index].selectable != nil else {
                return false
            }
            table.afterAnswering { [weak table] in
                _ = table?.choose(row: index)
            }
            return true
        case .command:
            table.afterAnswering { [weak table] in
                table?.pressAddAccount()
            }
            return true
        case .text, .none:
            return false
        }
    }

    /// The row draws flat colours: nothing it holds blends with what is behind it.
    override var allowsVibrancy: Bool {
        false
    }

    /// Fabric draws the selection, and the focus ring inside it.
    override func drawSelection(in dirtyRect: NSRect) {
        let radius = SettingsListMetrics.selectionRadius
        let fill: NSColor = emphasised ? FabricColor.color(.prefsNavSelected) : NSColor.unemphasizedSelectedContentBackgroundColor
        fill.setFill()
        NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius).fill()
        if showsFocusRing {
            let width = SettingsListMetrics.focusRing
            let ring = NSBezierPath(
                roundedRect: pill.insetBy(dx: width, dy: width), xRadius: max(radius - width, 1), yRadius: max(radius - width, 1))
            ring.lineWidth = width
            FabricColor.color(.prefsNavSelectedText).setStroke()
            ring.stroke()
        }
    }

    /// Hover draws `prefsNavHover` behind an unselected row; the keyboard resting on Add Account… draws Slack's focus
    /// look on its pill, since the row is never filled: a 1 pt `prefsNavFocusRing` line in a 3 pt `prefsNavFocusHalo`
    /// halo that reaches the pill's edge, so it reads as focus and never as a second selection beside the chosen row's
    /// fill (the selection's dark blue would also be under 3:1 on the dark card).
    override func drawBackground(in dirtyRect: NSRect) {
        let radius = SettingsListMetrics.selectionRadius
        if hovering, !isSelected, takesClick {
            FabricColor.color(.prefsNavHover).setFill()
            NSBezierPath(roundedRect: pill, xRadius: radius, yRadius: radius).fill()
        }
        if row == .addAccount {
            // The 1 pt `hairline` between the accounts and the panes, in the band at the row's foot, inset 16 pt at the
            // leading end as the selection is.
            FabricColor.color(.hairline).setFill()
            let band = SettingsListMetrics.hairlineBand
            let top = isFlipped ? SettingsListMetrics.rowHeight + (band - 1) / 2 : (band - 1) / 2
            let inset = SettingsListMetrics.selectionInset
            NSRect(x: inset, y: top, width: max(0, bounds.width - inset), height: 1).fill()
        }
        if showsCommandRing {
            Self.drawFocusLook(round: pill)
        }
    }

    /// Slack's focus look round `box` (C69, `SlackFocus`): the halo from the box's edge `focusHalo` inwards, its outer
    /// corners `focusHalo` rounder than the line's, then the 1 pt line just inside it at the selection's radius.
    static func drawFocusLook(round box: NSRect) {
        let radius = SettingsListMetrics.selectionRadius
        let halo = SettingsListMetrics.focusHalo
        let line = SettingsListMetrics.focusLine
        let inner = box.insetBy(dx: halo, dy: halo)
        let ring = NSBezierPath(roundedRect: box, xRadius: radius + halo, yRadius: radius + halo)
        ring.append(NSBezierPath(roundedRect: inner, xRadius: radius, yRadius: radius))
        ring.windingRule = .evenOdd
        FabricColor.color(.prefsNavFocusHalo).setFill()
        ring.fill()
        let stroke = NSBezierPath(roundedRect: inner.insetBy(dx: line / 2, dy: line / 2), xRadius: radius - line / 2, yRadius: radius - line / 2)
        stroke.lineWidth = line
        FabricColor.color(.prefsNavFocusRing).setStroke()
        stroke.stroke()
    }

    /// No separators between rows.
    override func drawSeparator(in dirtyRect: NSRect) {}

    /// Tracks the pointer for hover and the pointer's shape.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // Over the row's 32 pt only: the hairline's band under Add Account… takes no click, so it neither lights nor shows
        // the hand.
        let height = min(bounds.height, SettingsListMetrics.rowHeight)
        let rect = NSRect(x: 0, y: isFlipped ? 0 : bounds.height - height, width: bounds.width, height: height)
        addTrackingArea(NSTrackingArea(rect: rect, options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow], owner: self))
    }

    /// The pointer entered.
    override func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    /// The pointer left: a hand the row showed goes back to the arrow.
    override func mouseExited(with event: NSEvent) {
        hovering = false
        cursor.leave()
    }

    /// The pointer came over the row: the hand over a row a click acts on, the arrow over the others.
    override func cursorUpdate(with event: NSEvent) {
        cursor.follow(takesClick ? .pointingHand : .arrow)
    }

}

/// How an assistive application reads a row of the pane list.
enum SettingsRowReading: Equatable {
    /// A row it chooses: an account or a pane. Read as a list cell with its selected state; a press chooses it.
    case choice
    /// A command it presses: Add Account….
    case command
    /// A line it reads: the accounts cannot be read.
    case text
    /// Not read: a row view not yet given its row.
    case none
}

/// A row of the pane list as an assistive application gets it. AppKit never shows a table's row views to one: it
/// answers with an element of its own for each row and, inside it, one for each column's cell, which copies nothing
/// from a cell view that is no element and lists its element subview as its one child. So the row's cell holds this
/// view, the row's one element: its name, its selected state and its press, all answered by the row view it lies in
/// (`SettingsPaneRowView`). It draws nothing and takes no clicks.
final class SettingsRowElement: NSView {
    /// The row view this element answers for, set by the row view when the table places the cell in it.
    weak var row: SettingsPaneRowView?
    /// Controls of the row an assistive application reaches inside it: a sign-out notice's button (its cell). Every
    /// other row is read whole and has none.
    var controls: [Any] = []

    /// An element; the cell gives it its frame.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Framed from the top, as the cell is.
    override var isFlipped: Bool {
        true
    }

    /// Clicks, hover and drags reach the cell and row view under it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The row is read only while it says something.
    override func isAccessibilityElement() -> Bool {
        (row?.reading ?? .none) != .none
    }

    /// A list cell for an account or pane, a button for Add Account…, text for the line under accounts.
    override func accessibilityRole() -> NSAccessibility.Role? {
        switch row?.reading ?? .none {
        case .choice: .cell
        case .command: .button
        case .text: .staticText
        case .none: nil
        }
    }

    /// The row's name: the account's name and address, Add Account…, or the pane's name and badge.
    override func accessibilityLabel() -> String? {
        row?.spoken
    }

    /// Whether the row is the chosen account or pane.
    override func isAccessibilitySelected() -> Bool {
        row?.reading == .choice && row?.isSelected == true
    }

    /// An assistive application choosing the row chooses its pane, as a press does.
    override func setAccessibilitySelected(_ accessibilitySelected: Bool) {
        if accessibilitySelected, row?.isSelected == false {
            _ = row?.press()
        }
    }

    /// Choosing an account or pane row, or opening sign-in for Add Account….
    override func accessibilityPerformPress() -> Bool {
        row?.press() ?? false
    }

    /// The row is read whole, its name saying everything its cell shows, except for the controls it holds.
    override func accessibilityChildren() -> [Any]? {
        controls
    }
}

/// How a row's cell is chosen.
enum SettingsRowState: Equatable {
    /// Not chosen.
    case none
    /// Chosen in the key window: `prefsNavSelectedText`.
    case key
    /// Chosen in a window that is not key: the label colour on the unemphasised fill.
    case notKey
}

/// A cell of the pane list that colours itself for its row's selection and lays its parts out on Slack's lines: the
/// leading glyph, avatar or tile centred on the glyph column, the label from 32 pt inside the selection on the row's
/// baseline. The cell is no accessibility element; its one element (`element`) reads the row.
class SettingsRowCell: NSTableCellView {
    /// The row's selection.
    var chosen = SettingsRowState.none {
        didSet {
            if chosen != oldValue {
                needsLayout = true
            }
        }
    }
    /// The label.
    let title = NSTextField(labelWithString: "")
    /// The row's one element, filling the cell: what an assistive application reads, chooses and presses.
    let element = SettingsRowElement()

    /// An empty cell holding the label and the row's element. The cell is no element itself, so AppKit's cell element
    /// for the row stays empty and holds this element, which reads the row once (see `SettingsRowElement`).
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        addSubview(title)
        element.frame = bounds
        element.autoresizingMask = [.width, .height]
        addSubview(element)
        setAccessibilityElement(false)
    }

    /// The row's element reads the row whole, so none of the cell's other parts is read on its own.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview !== element {
            subview.hideFromVoiceOver()
        }
    }

    /// Cells are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The rows draw Fabric's roles flat.
    override var allowsVibrancy: Bool {
        false
    }

    /// The text colour role for the row's state.
    func ink(_ role: ColourRole) -> NSColor {
        switch chosen {
        case .none: FabricColor.color(role)
        case .key: FabricColor.color(.prefsNavSelectedText)
        case .notKey: FabricColor.color(.nameText)
        }
    }

    /// The selection's leading edge in the cell (the table's one column spans the row).
    var selectionLeading: CGFloat {
        SettingsListMetrics.selectionInset
    }

    /// The centre of the glyph column.
    var glyphCentre: CGPoint {
        CGPoint(x: selectionLeading + SettingsListMetrics.glyphCentre, y: SettingsListMetrics.rowHeight / 2)
    }

    /// Where the label starts.
    var textLeading: CGFloat {
        selectionLeading + SettingsListMetrics.textInset
    }

    /// Where the label ends: the selection's trailing end less the badges' inset.
    var textTrailing: CGFloat {
        bounds.width - SettingsListMetrics.badgeInset
    }

    /// `field` showing `text` in `role` and `colour`, laid out from `x` to at most `maxX` on the row's baseline; answers
    /// its trailing edge.
    @discardableResult
    func place(_ field: NSTextField, _ text: String, role: TextRole, colour: ColourRole, x: CGFloat, maxX: CGFloat) -> CGFloat {
        var attributes = FabricFont.attributes(role)
        attributes[.foregroundColor] = ink(colour)
        // One line set on the row's baseline: the role's line height would only add space above the text that the
        // field's baseline offset does not report, so the line keeps the font's own height.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = field.lineBreakMode
        attributes[.paragraphStyle] = paragraph
        let string = NSAttributedString(string: text, attributes: attributes)
        field.attributedStringValue = string
        let width = min(string.size().width.rounded(.up), max(0, maxX - x))
        field.frame = NSRect(x: x - Self.textPadding, y: 0, width: width + Self.textPadding * 2, height: field.intrinsicContentSize.height)
        field.frame.origin.y = (SettingsListMetrics.baseline - field.firstBaselineOffsetFromTop).rounded()
        return x + width
    }

    /// The space a label field draws inside its frame before its first letter.
    static let textPadding: CGFloat = 2
}

/// A pane row: its 13 pt symbol in `prefsNavGlyph`, the name in `prefsNavRow`, a badge trailing.
final class SettingsPaneCell: SettingsRowCell {
    /// The symbol.
    private let symbol = SettingsGlyphView()
    /// The badge.
    private let badge: SettingsBadge?
    /// The badge's view.
    private let badgeView = SettingsBadgeView()
    /// The symbol's name.
    private let symbolName: SymbolName
    /// The name's text.
    private let text: String

    /// A cell titled `title` with `symbol` and `badge`.
    init(title: String, symbol: SymbolName, badge: SettingsBadge?) {
        self.badge = badge
        symbolName = symbol
        text = title
        super.init(frame: .zero)
        self.symbol.imageScaling = .scaleNone
        badgeView.isHidden = badge == nil
        addSubview(self.symbol)
        addSubview(badgeView)
    }

    /// Cells are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Lays the symbol, the name and the badge out and colours them for the row's state.
    override func layout() {
        super.layout()
        let size = SettingsListMetrics.symbolSize + 4
        symbol.image = FabricSymbol.image(SymbolUse(symbolName, SettingsListMetrics.symbolSize, .regular))
        symbol.contentTintColor = ink(.prefsNavGlyph)
        symbol.frame = NSRect(x: glyphCentre.x - size / 2, y: glyphCentre.y - size / 2, width: size, height: size)
        var right = textTrailing
        if let badge {
            badgeView.show(badge, on: chosen)
            let badgeSize = badgeView.fittingSize
            right -= badgeSize.width
            badgeView.frame = NSRect(x: right, y: (bounds.height - badgeSize.height) / 2, width: badgeSize.width, height: badgeSize.height)
            right -= 6
        }
        place(title, text, role: .prefsNavRow, colour: .prefsNavText, x: textLeading, maxX: right)
    }
}

/// An account row in Slack's sidebar person-row language: the 20 pt avatar on the glyph column and the display name in
/// `prefsNavAccount`, whole where it fits, as Slack's person rows show a name alone. The user ID follows in
/// `prefsNavAccountDetail` on the same baseline only where another listed account has the same display name, so the two
/// are told apart (a guest's "Guest" always follows); the name keeps its whole width first and the user ID truncates in
/// the middle. An account with no display name shows its user ID once, as the name, truncated in the middle. The
/// tooltip is always the whole user ID.
final class SettingsAccountCell: SettingsRowCell {
    /// The avatar.
    private let avatar = AvatarView(side: SettingsListMetrics.avatarSize, surface: .card)
    /// The user ID or "Guest".
    private let detail = NSTextField(labelWithString: "")
    /// The account.
    private let account: SettingsAccount
    /// The line after the name, or nothing when the name is the user ID itself.
    private let detailText: String?

    /// A row for `account`, whose user ID follows its name when `sharesName` (another listed account has its display
    /// name), drawing `photo`, the account's own photo, or its generated picture while it has none.
    init(account: SettingsAccount, sharesName: Bool, photo: CGImage? = nil) {
        self.account = account
        let named = SettingsCopy.name(of: account) != account.userId.rawValue
        detailText = account.isGuest || (named && sharesName) ? SettingsCopy.detail(of: account) : nil
        super.init(frame: .zero)
        avatar.show(photo.map(AvatarContent.photo) ?? .defaultAvatar(userID: account.userId))
        title.lineBreakMode = named ? .byTruncatingTail : .byTruncatingMiddle
        detail.lineBreakMode = account.isGuest ? .byTruncatingTail : .byTruncatingMiddle
        detail.maximumNumberOfLines = 1
        detail.isHidden = detailText == nil
        addSubview(detail)
        addSubview(avatar)
        toolTip = account.userId.rawValue
    }

    /// Cells are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// What the avatar draws: the account's photo, or its generated picture.
    var picture: AvatarContent {
        avatar.content
    }

    /// The least width the user ID keeps beside a long name.
    static let detailMinimum: CGFloat = 56

    /// Lays the avatar, the name and the user ID out and colours them for the row's state.
    override func layout() {
        super.layout()
        let side = SettingsListMetrics.avatarSize
        avatar.frame = NSRect(x: glyphCentre.x - side / 2, y: glyphCentre.y - side / 2, width: side, height: side)
        let name = SettingsCopy.name(of: account)
        guard let detailText else {
            place(title, name, role: .prefsNavAccount, colour: .prefsNavText, x: textLeading, maxX: textTrailing)
            return
        }
        let detailWidth = NSAttributedString(string: detailText, attributes: FabricFont.attributes(.prefsNavAccountDetail)).size().width
        let nameRoom = textTrailing - textLeading - SettingsListMetrics.detailGap - min(detailWidth, Self.detailMinimum)
        let nameEnd = place(title, name, role: .prefsNavAccount, colour: .prefsNavText, x: textLeading, maxX: textLeading + nameRoom)
        place(detail, detailText, role: .prefsNavAccountDetail, colour: .metaText, x: nameEnd + SettingsListMetrics.detailGap, maxX: textTrailing)
    }
}

/// Add Account…, as Slack's sidebar draws its "Add channels" rows: a 20 pt rounded tile in `prefsNavHover` holding the
/// + glyph in `prefsNavGlyph` on the glyph column, then the label in `prefsNavRow`.
final class SettingsAddAccountCell: SettingsRowCell {
    /// The tile.
    private let tile = SettingsPlusTile()

    /// The cell.
    init() {
        super.init(frame: .zero)
        addSubview(tile)
    }

    /// Cells are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Lays the tile and the label out.
    override func layout() {
        super.layout()
        let side = SettingsListMetrics.avatarSize
        tile.frame = NSRect(x: glyphCentre.x - side / 2, y: glyphCentre.y - side / 2, width: side, height: side)
        place(title, SettingsCopy.addAccount, role: .prefsNavRow, colour: .prefsNavText, x: textLeading, maxX: textTrailing)
    }
}

/// Slack's + tile: a rounded square at the avatars' radius in the list's neutral hover grey (`prefsNavHover`) with the +
/// glyph centred in the list's glyph grey (`prefsNavGlyph`), never the plum-tinted `tileFill` and `metaText`.
final class SettingsPlusTile: NSView {
    /// The + glyph.
    private let glyph = SettingsGlyphView()

    /// The tile.
    init() {
        super.init(frame: .zero)
        glyph.image = FabricSymbol.image(SymbolUse(.plus, SettingsListMetrics.plusSize, .regular))
        glyph.imageScaling = .scaleNone
        glyph.contentTintColor = FabricColor.color(.prefsNavGlyph)
        glyph.hideFromVoiceOver()
        addSubview(glyph)
        setAccessibilityElement(false)
    }

    /// Tiles are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// The glyph fills the tile, centred.
    override func layout() {
        super.layout()
        glyph.frame = bounds
    }

    /// The tile draws flat.
    override var allowsVibrancy: Bool {
        false
    }

    /// The tile's fill.
    override func draw(_ dirtyRect: NSRect) {
        let radius = FabricMetric.avatarRadius(side: bounds.width)
        FabricColor.color(.prefsNavHover).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// A row's glyph: a template symbol tinted with its role and drawn flat, which an image view would otherwise let blend
/// with a material behind it; never read on its own.
final class SettingsGlyphView: NSImageView {
    /// The glyph draws flat.
    override var allowsVibrancy: Bool {
        false
    }

    /// Not an element: the row reads whole.
    override func isAccessibilityElement() -> Bool {
        false
    }
}

/// A line of `metaText` in the pane list, at the rows' inset, wrapping to two lines: what the list says while it cannot
/// read the accounts.
final class SettingsNoteCell: SettingsRowCell {
    /// The line.
    private let line = NSTextField(wrappingLabelWithString: "")
    /// Its text.
    private let text: String

    /// A cell reading `text` in at most `lines` lines.
    init(text: String, lines: Int = 2) {
        self.text = text
        super.init(frame: .zero)
        line.maximumNumberOfLines = lines
        addSubview(line)
    }

    /// Cells are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Lays the line out across the row.
    override func layout() {
        super.layout()
        var attributes = FabricFont.attributes(.prefsNavAccountDetail)
        attributes[.foregroundColor] = ink(.metaText)
        line.attributedStringValue = NSAttributedString(string: text, attributes: attributes)
        let left = textLeading
        let width = max(0, textTrailing - left)
        let height = min(line.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height, bounds.height)
        line.frame = NSRect(x: left, y: (bounds.height - height) / 2, width: width, height: height)
    }
}

/// A sign-out notice under the account rows (H-4): its words over its one button, Stop Trying or Dismiss, a push button of
/// the list's small size that a click and an assistive tool's press both reach.
final class SettingsNoticeCell: SettingsRowCell {
    /// The words.
    private let line = NSTextField(wrappingLabelWithString: "")
    /// The button.
    let button: NSButton
    /// The words' text.
    private let text: String
    /// What a press does.
    private let press: () -> Void

    /// A cell reading `text` with a button titled `button` that runs `press`.
    init(text: String, button title: String, press: @escaping () -> Void) {
        self.text = text
        self.press = press
        button = NSButton(title: title, target: nil, action: nil)
        super.init(frame: .zero)
        line.maximumNumberOfLines = 8
        button.bezelStyle = .push
        button.controlSize = .small
        button.target = self
        button.action = #selector(pressed(_:))
        addSubview(line)
        addSubview(button)
        // The row's element reads the words; the button's cell, which is what VoiceOver reads for a button
        // (`VoiceOverGroup.element(of:)`), is its own element inside it, so an assistive application finds and presses it.
        // The button view stays hidden, as the cell hides every part a row reads whole.
        if let pressable = button.cell {
            pressable.setAccessibilityElement(true)
            pressable.setAccessibilityParent(element)
            element.controls = [pressable]
        }
    }

    /// AppKit's element for the cell lists the row's element only; the button is listed inside it.
    override func accessibilityChildren() -> [Any]? {
        [element]
    }

    /// Cells are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// The button's press.
    @objc private func pressed(_ sender: Any?) {
        press()
    }

    /// Lays the words out from the row's top and the button under them.
    override func layout() {
        super.layout()
        var attributes = FabricFont.attributes(.prefsNavAccountDetail)
        attributes[.foregroundColor] = ink(.metaText)
        line.attributedStringValue = NSAttributedString(string: text, attributes: attributes)
        let left = textLeading
        let width = max(0, textTrailing - left)
        let buttonSize = button.fittingSize
        let textHeight = min(line.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height, max(0, bounds.height - buttonSize.height - 12))
        let top = isFlipped ? 4 : bounds.height - 4 - textHeight
        line.frame = NSRect(x: left, y: top, width: width, height: textHeight)
        let buttonY = isFlipped ? top + textHeight + 4 : top - 4 - buttonSize.height
        button.frame = NSRect(x: left - 6, y: buttonY, width: buttonSize.width, height: buttonSize.height)
    }
}

/// A pane row's badge, in Slack's own blues and never the system accent: the Agents count as a capsule in
/// `prefsNavSelected` with white digits (4.5:1 in both modes), the Privacy & security dot as an 8 pt `securityMark`
/// dot. On the chosen row both turn `prefsNavSelectedText`.
final class SettingsBadgeView: NSView {
    /// The font of the count digits.
    private static let countFont = FabricFont.font(size: 11, weight: .bold, design: .standard)
    /// The label used to measure the capsule's width.
    private let countLabel = NSTextField(labelWithString: "")
    /// The badge shown.
    private var badge: SettingsBadge?
    /// The row's state.
    private var state = SettingsRowState.none

    /// An empty badge.
    init() {
        super.init(frame: .zero)
        countLabel.alignment = .center
        setAccessibilityElement(false)
    }

    /// Badges are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `badge` for a row in `state`.
    func show(_ badge: SettingsBadge, on state: SettingsRowState) {
        self.badge = badge
        self.state = state
        if case .count(let count) = badge {
            // Keep the original label measurement for the capsule's width.
            var attributes = FabricFont.attributes(.prefsNavAccountDetail)
            attributes[.font] = Self.countFont
            countLabel.attributedStringValue = NSAttributedString(string: "\(count)", attributes: attributes)
        }
        needsDisplay = true
    }

    /// The pill's or dot's size.
    override var fittingSize: NSSize {
        switch badge {
        case .count:
            return NSSize(width: max(18, countLabel.intrinsicContentSize.width + 10), height: 18)
        case .dot: return NSSize(width: 8, height: 8)
        case nil: return .zero
        }
    }

    /// The badge draws flat.
    override var allowsVibrancy: Bool {
        false
    }

    /// Draws the dot or the capsule and its count.
    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor =
            switch (state, badge) {
            case (.key, _): FabricColor.color(.prefsNavSelectedText)
            case (_, .count): FabricColor.color(.prefsNavSelected)
            default: FabricColor.color(.securityMark)
            }
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()

        guard case .count = badge, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let role: ColourRole = state == .key ? .prefsNavSelected : .prefsNavSelectedText
        let ink = FabricColor.resolved(role, in: DesignAppearance(effectiveAppearance)).color
        let string = NSAttributedString(string: countLabel.stringValue, attributes: [.font: Self.countFont, .foregroundColor: ink])
        let line = CTLineCreateWithAttributedString(string)
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: bounds.midX - glyphBounds.midX, y: bounds.midY - Self.countFont.capHeight / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
