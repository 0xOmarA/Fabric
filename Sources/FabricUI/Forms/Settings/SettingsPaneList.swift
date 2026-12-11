package import AppKit
package import FabricComponents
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
    package static func rows(
        accounts: [SettingsAccount], readable: Bool = true, notices: [SignOutNotice] = [],
        panes: [SettingsPaneKind] = SettingsPaneKind.navigation(in: BuildIdentity.channel)
    ) -> [SettingsListRow] {
        accounts.map { .account($0.key) } + (readable ? [] : [.accountsUnreadable]) + notices.map { .signOutNotice($0) }
            + [.addAccount] + panes.map { .pane($0) }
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
    package static let width = AppKitSettingsNavigationTable.railWidth
    /// The space between the modal header's hairline and the first row: Slack's first selection starts 16 pt under it,
    /// and a row's selection sits 2 pt inside the row.
    package static let top = AppKitSettingsNavigationTable.topInset
    /// A row's height: Slack's 32 pt pitch.
    package static let rowHeight = SettingsRowPlate.Variant.navigationHeight
    /// The band under Add Account… that holds the hairline between the accounts and the panes: 8 pt, the 1 pt line, 8 pt.
    package static let hairlineBand = SettingsRowPlate.Variant.navigationDividerBand
    /// The selection's inset from the list's leading edge: Slack's 16 pt. Its trailing end is the list's own.
    package static let selectionInset = SettingsRowPlate.Variant.navigationInset
    /// The selection's vertical inset inside a row, so the 28 pt selections of neighbouring rows sit 4 pt apart.
    package static let selectionGap = SettingsRowPlate.Variant.verticalInset
    /// The selection's and the hover's corner radius: Slack's 4 pt (8 px at 2x).
    package static let selectionRadius = SettingsRowPlate.Variant.navigation.radius
    /// The 20 pt account photo is shared with the library's Add Account tile.
    package static let avatarSize = AppKitSettingsNavigationCell.pictureSide
    /// The keyboard focus ring's width and its inset inside the selection.
    package static let focusRing = SettingsRowPlate.Variant.selectedOutline
    /// Slack's focus look on Add Account…: the 1 pt `prefsNavFocusRing` line, inside a `prefsNavFocusHalo` halo of this
    /// width that runs out to the pill's edge (`channel-management/032`: a 7 px halo round a 2 px line at 2x;
    /// `channel-management/042`: 3 px and a fading pixel round a 1 px line at 1x).
    package static let focusHalo = SettingsRowPlate.Variant.commandHalo
    /// The focus line's width.
    package static let focusLine = SettingsRowPlate.Variant.commandLine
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
    package let table = SettingsPaneTable(frame: .zero)
    /// Opens the chosen pane when the compact list is the only column on screen.
    package var activateChoice: () -> Void = {}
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
    /// Whether the window under Settings is narrow enough that the pane rows leave out their glyphs, as Slack's do.
    private var narrow = false {
        didSet {
            guard narrow != oldValue else { return }
            table.enumerateAvailableRowViews { rowView, _ in
                (rowView.view(atColumn: 0) as? SettingsRowCell)?.hidesPaneSymbol = narrow
            }
        }
    }
    /// The widest window under Settings at which Slack hides its tab glyphs.
    static let narrowWidth: CGFloat = 1000
    /// The window under Settings whose resizes `underResize` follows.
    private weak var underWindow: NSWindow?
    /// The resizes of the window under Settings.
    private var underResize: NotificationObservation?
    /// The Settings window whose presentation `shown` follows.
    private weak var ownWindow: NSWindow?
    /// The Settings window showing, placed over the main window, or taking the keyboard.
    private var shown: NotificationObservation?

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

    /// Connects the shared rail's native table to the Settings model, actions and accessible name.
    override package func loadView() {
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked(_:))
        table.setAccessibilityLabel(SettingsCopy.paneList)
        table.pressAddAccount = { [weak self] in self?.addAccount() }
        table.pressChoice = { [weak self] in self?.activateChoice() }
        table.refreshChoices = { [weak self] in self?.refresh() }
        view = table.makeScrollView()
    }

    /// Follows the width of the window Settings sits over.
    override package func viewDidLayout() {
        super.viewDidLayout()
        updateNarrow()
    }

    /// Reads whether the window under Settings is narrow, and follows its resizes.
    private func updateNarrow() {
        guard let window = unsafe table.window else { return }
        if ownWindow !== window {
            ownWindow = window
            shown = NotificationObservation(center: .default, names: [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMoveNotification, NSWindow.didBecomeKeyNotification],
                object: window, delivery: .duringPost) {
                [weak self] in self?.updateNarrow()
            }
        }
        var under = window
        while let next = (under as? SheetWindow)?.presentedOver ?? under.sheetParent { under = next }
        if underWindow !== under {
            underWindow = under
            underResize = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: under, delivery: .duringPost) {
                [weak self] in self?.updateNarrow()
            }
        }
        narrow = under.contentLayoutRect.width <= Self.narrowWidth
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
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? SettingsRowCell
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
        table.committedChoice = chosen
        let next = SettingsListRow.rows(accounts: accounts, readable: readable, notices: notices, panes: model.navigationPanes)
        if next == rows, accounts == self.accounts, badges != self.badges {
            redraw(badgesChangedFrom: self.badges, to: badges)
        } else if next != rows || accounts != self.accounts || badges != self.badges {
            rows = next
            table.rows = next
            self.accounts = accounts
            self.badges = badges
            reloading = true
            table.reloadData()
            reloading = false
        }
        let index = rows.firstIndex { $0.selectable == chosen }
        if table.selectedRow != (index ?? -1) {
            reloading = true
            table.selectRowIndexes(index.map { IndexSet(integer: $0) } ?? IndexSet(), byExtendingSelection: false)
            reloading = false
        }
    }

    /// Draws again only the pane rows whose badge changed from `old` to `new`, keeping every other row's view and its
    /// hover (B-35: a count change reloaded the whole list).
    private func redraw(badgesChangedFrom old: SettingsBadges, to new: SettingsBadges) {
        badges = new
        let indexes = IndexSet(rows.indices.filter { index in
            if case .pane(let kind) = rows[index] { old.badge(of: kind) != new.badge(of: kind) } else { false }
        })
        guard !indexes.isEmpty, isViewLoaded else {
            return
        }
        reloading = true
        table.reloadData(forRowIndexes: indexes, columnIndexes: IndexSet(integer: 0))
        reloading = false
        // The row view is the row's accessibility element and keeps its own label, which the cell's reload leaves.
        for index in indexes {
            (table.rowView(atRow: index, makeIfNecessary: false) as? SettingsPaneRowView)?.read(as: rows[index], label: accessibilityLabel(of: rows[index]))
        }
    }

    /// A click on Add Account… opens sign-in and keeps the selection; a click on the hairline at its foot does nothing.
    @objc private func clicked(_ sender: Any?) {
        guard rows.indices.contains(table.clickedRow) else { return }
        let row = rows[table.clickedRow]
        if row.selectable != nil { activateChoice(); return }
        guard row == .addAccount else { return }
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
            let named = name != account.userId.rawValue
            let sharesName = accounts.contains { $0.key != key && SettingsCopy.name(of: $0) == name }
            let detail = account.isGuest || (named && sharesName) ? SettingsCopy.detail(of: account) : nil
            let avatar = AvatarView(side: SettingsListMetrics.avatarSize, surface: .card)
            avatar.show(photos[key].map(AvatarContent.photo) ?? .defaultAvatar(userID: account.userId))
            let cell = SettingsRowCell(.account(name, detail: detail, titleBreak: named ? .byTruncatingTail : .byTruncatingMiddle,
                                                 detailBreak: account.isGuest ? .byTruncatingTail : .byTruncatingMiddle, picture: avatar))
            cell.toolTip = account.userId.rawValue
            return cell
        case .accountsUnreadable:
            return SettingsRowCell(.note(SettingsCopy.accountsUnreadable))
        case .signOutNotice(let notice):
            return SettingsRowCell(notice: SettingsCopy.signOutNotice(of: notice.user.rawValue, kind: notice.kind),
                                   action: SettingsCopy.signOutNoticeButton(notice.kind)) { [weak self] in
                self?.model.pressSignOutNotice(notice.account, kind: notice.kind)
            }
        case .addAccount:
            let symbol = FabricSymbol.image(SymbolUse(.plus, AppKitSettingsNavigationCell.commandSymbolSize, .regular))
            return SettingsRowCell(.command(SettingsCopy.addAccount, symbol: symbol))
        case .pane(let kind):
            let symbol = Self.slackGlyph(kind)
                ?? FabricSymbol.image(SymbolUse(SettingsCopy.symbol(kind), AppKitSettingsNavigationCell.symbolSize, .regular))
            let badge = badges.badge(of: kind)
            let badgeView = badge.map { _ in SettingsCountBadgeView() }
            let cell = SettingsRowCell(.pane(SettingsCopy.title(kind), symbol: symbol, badge: badgeView)) { selection in
                if let badge { badgeView?.show(badge, onSelectedRow: selection == .key) }
            }
            cell.hidesPaneSymbol = narrow
            return cell
        }
    }

    /// Slack's own tab glyph for a pane Slack's Preferences shares, sized so its outline spans what Slack's does.
    static func slackGlyph(_ kind: SettingsPaneKind) -> NSImage? {
        switch kind {
        case .notifications: SlackComposerGlyph.prefsNotifications.image(side: 14.2)
        case .messagesAndMedia: SlackComposerGlyph.threads.image(side: 15)
        case .accessibility: SlackComposerGlyph.prefsAccessibility.image(side: 15)
        case .calls: SlackComposerGlyph.prefsCalls.image(side: 15)
        case .privacyAndSecurity: SlackComposerGlyph.prefsPrivacy.image(side: 14)
        case .advanced: SlackComposerGlyph.prefsAdvanced.image(side: 15)
        case .appearance: SlackComposerGlyph.prefsAppearance.image(side: 15)
        case .shortcuts, .agents, .storage, .sync, .softwareUpdates: nil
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
        table.committedChoice = model.pane.row
    }
}

/// The pane list's table: Up and Down move the selection to the previous or next account or pane row, and stop on Add Account…, a command row the keyboard rests on without choosing it (the selection stays and
/// the ring moves there), where Return or Space opens sign-in; its keyboard focus shows as a ring on the chosen row once
/// the keyboard brought it there (Tab into the list, or an arrow key), never after a click; VoiceOver reads it as a list,
/// "Settings sections", with one row per account, Add Account… and each pane. Its Accessibility children are AppKit's
/// own: an assistive application never gets the table's row views, only AppKit's element for each row, and a table
/// that answers its row views as children lists none from outside.
package final class SettingsPaneTable: AppKitSettingsNavigationTable {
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
    /// Applies pending model changes before a deferred accessibility choice resolves its row.
    fileprivate var refreshChoices: () -> Void = {}

    /// The pane shown in the form. AppKit can mark another table row provisionally while the mouse is held.
    var committedChoice: SettingsPaneRow? {
        didSet {
            guard oldValue != committedChoice else { return }
            enumerateAvailableRowViews { row, _ in
                (row as? SettingsPaneRowView)?.refreshChoice()
            }
        }
    }

    /// A choice whose mouse press is still being tracked by the native table.
    private(set) var heldChoice: SettingsPaneRow? {
        didSet {
            guard oldValue != heldChoice else { return }
            enumerateAvailableRowViews { row, _ in row.needsDisplay = true }
        }
    }

    /// Runs Add Account… for VoiceOver's press and the keyboard's Return or Space.
    package var pressAddAccount: () -> Void = {}
    /// Opens the current pane on Return, Space or an accessibility press in compact Settings.
    package var pressChoice: () -> Void = {}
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
            if presses, rows.indices.contains(selectedRow), rows[selectedRow].selectable != nil {
                pressChoice()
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

    /// A click drops the keyboard outline and shows any held choice while AppKit tracks the native release.
    override package func mouseDown(with event: NSEvent) {
        showsKeyboardFocus = false
        keyboardCommandRow = nil
        let index = row(at: convert(event.locationInWindow, from: nil))
        heldChoice = rows.indices.contains(index) ? rows[index].selectable : nil
        defer { heldChoice = nil }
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

    /// Chooses the account or pane by identity from the current rows. A removed choice does nothing.
    fileprivate func choose(row identity: SettingsPaneRow) {
        refreshChoices()
        guard let index = rows.firstIndex(where: { $0.selectable == identity }) else {
            return
        }
        keyboardCommandRow = nil
        selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        scrollRowToVisible(index)
        pressChoice()
    }

    /// The element that reads row `index` to an assistive application (`SettingsNavigationElement`), once AppKit has loaded
    /// the row: a reload's rows are loaded by the table's next layout, which an assistive read waits for too.
    package func element(ofRow index: Int) -> NSView? {
        layoutSubtreeIfNeeded()
        return (view(atColumn: 0, row: index, makeIfNecessary: false) as? SettingsRowCell)?.element
    }
}

/// A row view that draws the chosen row as a rounded `prefsNavSelected` fill from 16 pt in to the list's trailing
/// edge, the unemphasised system fill while the window is not key, `prefsNavHover` and the pointing hand under the
/// pointer on a row a click acts on, and the keyboard focus ring inside the chosen row's fill. It says what the row
/// reads, whether it is chosen and what a press does; its cell's element (`SettingsNavigationElement`) answers an assistive
/// application with it, since AppKit never shows a row view to one.
final class SettingsPaneRowView: NSTableRowView, SettingsNavigationReadingDelegate {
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
        SettingsRowPlate.Variant.navigation.frame(in: bounds)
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
        didSet { refreshChoice() }
    }

    /// Updates the selection plate and foreground together, including a provisional AppKit press.
    func refreshChoice() {
        cells.forEach { $0.chosen = rowState }
        needsDisplay = true
    }

    /// Whether this is the row matching the form currently open beside it.
    private var isCommittedChoice: Bool {
        guard let table, let row else { return isSelected }
        return row.selectable.map { $0 == table.committedChoice } ?? false
    }

    /// The selection the cells draw for.
    var rowState: AppKitSettingsNavigationCell.Selection {
        guard isCommittedChoice else {
            return .none
        }
        return emphasised ? .key : .notKey
    }

    /// Whether the keyboard focus ring shows on the row: it is chosen, the window is key and the table's keyboard focus
    /// came from the keyboard, unless the keyboard rests on Add Account…, which then draws the ring itself.
    var showsFocusRing: Bool {
        isCommittedChoice && emphasised && table?.showsKeyboardFocus == true && table?.keyboardCommandRow == nil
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
    var reading: SettingsNavigationReading {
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
            guard let identity = row?.selectable, table.rows.indices.contains(index), table.rows[index].selectable == identity else {
                return false
            }
            table.afterAnswering { [weak table] in
                table?.choose(row: identity)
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

    /// The list's roles are shared by the selected row and the standalone Add Account focus.
    private var platePalette: SettingsRowPlate.Palette {
        let appearance = DesignAppearance(effectiveAppearance)
        let hover = FabricColor.resolved(.prefsNavHover, in: appearance)
        let pressed = FabricColor.resolved(.rowHover, in: appearance).over(hover)
        return SettingsRowPlate.Palette(
            hover: hover.color, selected: FabricColor.color(.prefsNavChosen),
            inactive: .unemphasizedSelectedContentBackgroundColor, selectedFocus: FabricColor.color(.prefsNavSelectedText),
            commandHalo: FabricColor.color(.prefsNavFocusHalo), commandLine: FabricColor.color(.prefsNavFocusRing), pressed: pressed.color)
    }

    /// AppKit's provisional selection remains available to mouse tracking and accessibility.
    override func drawSelection(in dirtyRect: NSRect) {}

    /// The kit paints the committed pane and any held, hovered or keyboard-focused row.
    override func drawBackground(in dirtyRect: NSRect) {
        let held = row?.selectable.map { $0 == table?.heldChoice } ?? false
        let state = SettingsRowPlate.State.pick(
            chosen: isCommittedChoice, active: emphasised, hovered: hovering && takesClick,
            pressed: held, focused: showsFocusRing, command: showsCommandRing
        )
        SettingsRowPlate.draw(in: bounds, variant: .navigation, state: state, palette: platePalette)
        if row == .addAccount {
            SettingsRowPlate.drawNavigationDivider(in: bounds, flipped: isFlipped, ink: FabricColor.color(.hairline))
        }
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

/// Adapts the library's navigation content to AppKit's table and the Settings model's accessibility element.
final class SettingsRowCell: NSTableCellView {
    /// The row's accessible element, which describes the content or exposes its nested action.
    let element = SettingsNavigationElement()
    /// The library supplies all visible layout and state.
    private let contentView: AppKitSettingsNavigationCell
    /// The model pushes the row's current selection.
    var chosen: AppKitSettingsNavigationCell.Selection {
        get { contentView.selection }
        set { contentView.selection = newValue }
    }
    /// Whether a pane row leaves out its glyph.
    var hidesPaneSymbol: Bool {
        get { contentView.hidesPaneSymbol }
        set { contentView.hidesPaneSymbol = newValue }
    }
    /// The app owns the account's avatar identity.
    private let avatar: AvatarView?
    /// The account row's currently drawn picture.
    var picture: AvatarContent? { avatar?.content }
    /// The notice callback is executed only by its existing native button.
    private var press: (() -> Void)?

    /// A table cell containing the kit's row content.
    init(_ content: AppKitSettingsNavigationCell.Content, updateBadge: @escaping (AppKitSettingsNavigationCell.Selection) -> Void = { _ in }) {
        if case .account(_, _, _, _, let picture) = content {
            avatar = picture as? AvatarView
        } else {
            avatar = nil
        }
        contentView = AppKitSettingsNavigationCell(content, attributes: Self.attributes,
                                                   tileColour: { appearance in
                                                       FabricColor.resolved(.cardBackground, in: DesignAppearance(appearance)).color
                                                   }, updateBadge: updateBadge)
        super.init(frame: .zero)
        contentView.frame = bounds
        contentView.autoresizingMask = [.width, .height]
        addSubview(contentView)
        element.frame = bounds
        element.autoresizingMask = [.width, .height]
        addSubview(element)
        setAccessibilityElement(false)
    }

    /// The native sign-out action retains its position inside the row's accessibility element.
    convenience init(notice text: String, action title: String, press: @escaping () -> Void) {
        let button = ActionButtonView(frame: .zero)
        button.title = title
        button.bezelStyle = .push
        button.controlSize = .small
        button.setButtonType(.momentaryPushIn)
        self.init(.notice(text, button: button))
        self.press = press
        button.target = self
        button.action = #selector(pressed(_:))
        if let pressable = button.cell {
            pressable.setAccessibilityElement(true)
            pressable.setAccessibilityParent(element)
            element.controls = [pressable]
        }
    }

    /// Table cells are built in code.
    required init?(coder: NSCoder) { nil }

    /// Table cells use the library's top-left origin.
    override var isFlipped: Bool { true }

    /// The navigation rail's colours draw flat.
    override var allowsVibrancy: Bool { false }

    /// The notice's button remains a child of the row's element, as seen by VoiceOver.
    override func accessibilityChildren() -> [Any]? {
        press == nil ? super.accessibilityChildren() : [element]
    }

    /// Forwards the native action to the notice's model.
    @objc private func pressed(_ sender: Any?) { press?() }

    /// Maps the kit's content roles to the Settings design tokens and a single selection ink.
    private static func attributes(
        _ role: AppKitSettingsNavigationCell.Role, _ selection: AppKitSettingsNavigationCell.Selection, _ appearance: NSAppearance
    ) -> [NSAttributedString.Key: Any] {
        let text: TextRole
        let restingInk: ColourRole
        switch role {
        case .title: (text, restingInk) = (.prefsNavRow, .prefsNavText)
        case .account: (text, restingInk) = (.prefsNavAccount, .prefsNavText)
        case .detail: (text, restingInk) = (.prefsNavAccountDetail, .metaText)
        case .symbol: (text, restingInk) = (.prefsNavRow, .prefsNavGlyph)
        }
        let ink: ColourRole = switch selection {
        case .none: restingInk
        case .key: .prefsNavSelectedText
        case .notKey: .nameText
        }
        var attributes = FabricFont.attributes(text)
        attributes[.foregroundColor] = FabricColor.resolved(ink, in: DesignAppearance(appearance)).color
        return attributes
    }
}
