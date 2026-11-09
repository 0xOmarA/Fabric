package import AppKit
package import FabricCore
package import FabricPresentation
internal import SwiftUI

/// A row of the Settings pane list (DESIGN.md 3.24): the account rows, Add Account…, the hairline, then the eight panes.
nonisolated package enum SettingsListRow: Sendable, Hashable {
    /// A signed-in account's row.
    case account(AccountKey)
    /// The line under the account rows while the list of accounts cannot be read: the rows above are the last ones
    /// known (3.24).
    case accountsUnreadable
    /// The Add Account… command row, never selected.
    case addAccount
    /// The hairline between the accounts and the panes.
    case separator
    /// One of the eight panes.
    case pane(SettingsPaneKind)

    /// The list for `accounts`, in the registry's order (with the unreadable line under them while the list cannot be
    /// read, `readable` false), then the fixed panes (`settingsPaneListOrderIsFixed`).
    package static func rows(accounts: [SettingsAccount], readable: Bool = true) -> [SettingsListRow] {
        accounts.map { .account($0.key) } + (readable ? [] : [.accountsUnreadable]) + [.addAccount, .separator]
            + SettingsPaneKind.allCases.map { .pane($0) }
    }

    /// The row's height: 44 pt for an account and the unreadable line, 17 pt for the hairline (8, 1, 8), 32 pt otherwise.
    package var height: CGFloat {
        switch self {
        case .account, .accountsUnreadable: 44
        case .separator: 17
        case .addAccount, .pane: 32
        }
    }

    /// The pane-list row this row selects, or nothing for a command row, the unreadable line or the hairline.
    package var selectable: SettingsPaneRow? {
        switch self {
        case .account(let key): .account(key)
        case .pane(let kind): .pane(kind)
        case .addAccount, .separator, .accountsUnreadable: nil
        }
    }
}

/// The geometry of the pane list (3.24).
nonisolated package enum SettingsListMetrics {
    /// The sidebar's width.
    package static let width: CGFloat = 220
    /// The space between the modal header's hairline and the first row: Slack's first selection starts 16.5 pt under
    /// it (`preferences/003`), and a row's selection sits 2 pt inside the row.
    package static let top: CGFloat = 14
    /// The selection's inset from the sidebar's sides.
    package static let selectionInset: CGFloat = 10
    /// The contents' inset inside the selection: Slack's glyphs sit 9 pt inside its Preferences selection
    /// (`preferences/003`).
    package static let contentInset: CGFloat = 9
    /// The selection's corner radius.
    package static let selectionRadius: CGFloat = 6
    /// The selection's vertical inset inside a row, so selections of neighbouring rows never touch.
    package static let selectionGap: CGFloat = 2
    /// A pane row's symbol size: Slack's outline glyphs are 13 to 14 pt across (`preferences/003`).
    package static let symbolSize: CGFloat = 14
    /// An account row's avatar size.
    package static let avatarSize: CGFloat = 28
    /// The gap between the symbol or avatar and the text: a pane's name starts 31 pt inside the selection, its first
    /// letter 32 pt in, as Slack's do.
    package static let textGap: CGFloat = 8
    /// The hairline's inset at each end.
    package static let hairlineInset: CGFloat = 16
}

/// The Settings window's pane list (3.24): a view-based table in the system sidebar whose selection is Fabric's own
/// rounded `prefsNavSelected` fill. Choosing a row chooses it in the model at once; Add Account… runs its command and
/// keeps the selection.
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

    /// The scroll view and the table.
    override package func loadView() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: SettingsListMetrics.width, height: 400))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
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
        scroll.documentView = table
        view = scroll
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
        let (accounts, readable, badges, chosen) = withObservationTracking {
            (model.accounts, model.accountsReadable, model.badges, model.pane.row)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.stale = true
                self?.viewIfLoaded?.needsLayout = true
            }
        }
        let next = SettingsListRow.rows(accounts: accounts, readable: readable)
        if next != rows || accounts != self.accounts || badges != self.badges {
            rows = next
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

    /// A click on Add Account… opens sign-in and keeps the selection.
    @objc private func clicked(_ sender: Any?) {
        guard rows.indices.contains(table.clickedRow), rows[table.clickedRow] == .addAccount else {
            return
        }
        addAccount()
    }

    /// The number of rows.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    /// Each row's height.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rows.indices.contains(row) ? rows[row].height : 32
    }

    /// Only account and pane rows can be selected; Add Account… runs its command instead.
    package func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].selectable != nil
    }

    /// Fabric's own row view, which draws the rounded selection.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView = SettingsPaneRowView()
        rowView.keyState = keyState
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
            return SettingsAccountCell(account: account)
        case .accountsUnreadable:
            return SettingsNoteCell(text: SettingsCopy.accountsUnreadable)
        case .addAccount:
            return SettingsPaneCell(title: SettingsCopy.addAccount, symbol: .plusCircle, badge: nil, label: SettingsCopy.addAccount)
        case .separator:
            return SettingsSeparatorCell()
        case .pane(let kind):
            let badge = badges.badge(of: kind)
            return SettingsPaneCell(
                title: SettingsCopy.title(kind), symbol: SettingsCopy.symbol(kind), badge: badge, label: SettingsCopy.accessibilityLabel(kind, badge: badge))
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

/// The pane list's table.
package final class SettingsPaneTable: NSTableView {}

/// A row view that draws the chosen row as a rounded `prefsNavSelected` fill inset 10 pt from the sidebar's sides, the
/// unemphasised system fill while the window is not key, and `rowHover` under the pointer.
final class SettingsPaneRowView: NSTableRowView {
    /// Whether the pointer is over the row.
    private var hovering = false {
        didSet { needsDisplay = true }
    }

    /// The rounded rectangle the selection and hover fill.
    private var pill: NSRect {
        bounds.insetBy(dx: SettingsListMetrics.selectionInset, dy: SettingsListMetrics.selectionGap)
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

    /// The row's cells.
    private var cells: [SettingsRowCell] {
        subviews.compactMap { $0 as? SettingsRowCell }
    }

    /// The row's cell takes its state when added.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? SettingsRowCell)?.chosen = rowState
    }

    /// The selection is Fabric's flat fill, never blended with the sidebar's material.
    override var allowsVibrancy: Bool {
        false
    }

    /// Fabric draws the selection.
    override func drawSelection(in dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: pill, xRadius: SettingsListMetrics.selectionRadius, yRadius: SettingsListMetrics.selectionRadius)
        let fill: NSColor = emphasised ? FabricColor.color(.prefsNavSelected) : NSColor.unemphasizedSelectedContentBackgroundColor
        fill.setFill()
        path.fill()
    }

    /// Hover draws `rowHover` behind an unselected row.
    override func drawBackground(in dirtyRect: NSRect) {
        guard hovering, !isSelected else {
            return
        }
        FabricColor.color(.rowHover).setFill()
        NSBezierPath(roundedRect: pill, xRadius: SettingsListMetrics.selectionRadius, yRadius: SettingsListMetrics.selectionRadius).fill()
    }

    /// Tracks the pointer for hover.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    /// The pointer entered.
    override func mouseEntered(with event: NSEvent) {
        hovering = true
    }

    /// The pointer left.
    override func mouseExited(with event: NSEvent) {
        hovering = false
    }
}

/// How a row's cell is chosen.
enum SettingsRowState: Equatable {
    /// Not chosen.
    case none
    /// Chosen in the key window: `prefsNavSelectedText`, Semibold.
    case key
    /// Chosen in a window that is not key: the label colour on the unemphasised fill.
    case notKey
}

/// A cell of the pane list that colours itself for its row's selection.
class SettingsRowCell: NSTableCellView {
    /// The row's selection.
    var chosen = SettingsRowState.none {
        didSet {
            if chosen != oldValue {
                needsLayout = true
            }
        }
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The rows draw Fabric's roles at full strength: no vibrancy halo from the sidebar's material.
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
}

/// A pane row (and Add Account…): the 16 pt symbol in `metaText`, 10 pt, the name in `prefsNavRow`, a badge trailing.
final class SettingsPaneCell: SettingsRowCell {
    /// The symbol.
    private let symbol = NSImageView()
    /// The name.
    private let title = NSTextField(labelWithString: "")
    /// The badge.
    private let badge: SettingsBadge?
    /// The badge's view.
    private let badgeView = SettingsBadgeView()
    /// The symbol's name.
    private let symbolName: SymbolName
    /// The name's text.
    private let text: String

    /// A cell titled `title` with `symbol` and `badge`, read as `label`.
    init(title: String, symbol: SymbolName, badge: SettingsBadge?, label: String) {
        self.badge = badge
        symbolName = symbol
        text = title
        super.init(frame: .zero)
        self.symbol.imageScaling = .scaleNone
        self.title.lineBreakMode = .byTruncatingTail
        self.title.maximumNumberOfLines = 1
        self.title.setAccessibilityElement(false)
        self.symbol.setAccessibilityElement(false)
        badgeView.isHidden = badge == nil
        addSubview(self.symbol)
        addSubview(self.title)
        addSubview(badgeView)
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        setAccessibilityLabel(label)
    }

    /// Cells are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Lays the symbol, the name and the badge out and colours them for the row's state.
    override func layout() {
        super.layout()
        let left = SettingsListMetrics.selectionInset + SettingsListMetrics.contentInset
        let size = SettingsListMetrics.symbolSize
        symbol.image = FabricSymbol.image(SymbolUse(symbolName, size, .regular))
        symbol.contentTintColor = ink(.metaText)
        symbol.frame = NSRect(x: left, y: (bounds.height - size) / 2, width: size, height: size)
        var attributes = FabricFont.attributes(.prefsNavRow)
        attributes[.foregroundColor] = ink(.nameText)
        title.attributedStringValue = NSAttributedString(string: text, attributes: attributes)
        var right = bounds.width - SettingsListMetrics.selectionInset - 8
        if let badge {
            badgeView.show(badge, on: chosen)
            let badgeSize = badgeView.fittingSize
            right -= badgeSize.width
            badgeView.frame = NSRect(x: right, y: (bounds.height - badgeSize.height) / 2, width: badgeSize.width, height: badgeSize.height)
            right -= 6
        }
        let x = left + size + SettingsListMetrics.textGap
        let height = title.intrinsicContentSize.height
        title.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: max(0, right - x), height: height)
    }
}

/// An account row: the 28 pt avatar, 10 pt, the display name in `prefsNavAccount` over the user ID in
/// `prefsNavAccountDetail` (a guest's second line reads "Guest").
final class SettingsAccountCell: SettingsRowCell {
    /// The avatar.
    private let avatar = AvatarView(side: SettingsListMetrics.avatarSize, surface: .card)
    /// The name.
    private let name = NSTextField(labelWithString: "")
    /// The user ID or "Guest".
    private let detail = NSTextField(labelWithString: "")
    /// The account.
    private let account: SettingsAccount

    /// A row for `account`.
    init(account: SettingsAccount) {
        self.account = account
        super.init(frame: .zero)
        avatar.show(.defaultAvatar(userID: account.userId.rawValue))
        name.lineBreakMode = .byTruncatingTail
        detail.lineBreakMode = account.isGuest ? .byTruncatingTail : .byTruncatingMiddle
        for label in [name, detail] {
            label.maximumNumberOfLines = 1
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        addSubview(avatar)
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        setAccessibilityLabel(SettingsCopy.accessibilityLabel(account))
    }

    /// Cells are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Lays the avatar and the two lines out and colours them for the row's state.
    override func layout() {
        super.layout()
        let left = SettingsListMetrics.selectionInset + SettingsListMetrics.contentInset
        let side = SettingsListMetrics.avatarSize
        avatar.frame = NSRect(x: left, y: (bounds.height - side) / 2, width: side, height: side)
        var nameAttributes = FabricFont.attributes(.prefsNavAccount)
        nameAttributes[.foregroundColor] = ink(.nameText)
        name.attributedStringValue = NSAttributedString(string: SettingsCopy.name(of: account), attributes: nameAttributes)
        var detailAttributes = FabricFont.attributes(.prefsNavAccountDetail)
        detailAttributes[.foregroundColor] = ink(.metaText)
        detail.attributedStringValue = NSAttributedString(string: SettingsCopy.detail(of: account), attributes: detailAttributes)
        let x = left + side + SettingsListMetrics.textGap
        let width = max(0, bounds.width - SettingsListMetrics.selectionInset - 8 - x)
        let nameHeight = name.intrinsicContentSize.height
        let detailHeight = detail.intrinsicContentSize.height
        let top = (bounds.height - nameHeight - detailHeight) / 2
        name.frame = NSRect(x: x, y: top, width: width, height: nameHeight)
        detail.frame = NSRect(x: x, y: top + nameHeight, width: width, height: detailHeight)
    }
}

/// A line of `metaText` in the pane list, at the rows' inset, wrapping to two lines: what the list says while it cannot
/// read the accounts.
final class SettingsNoteCell: SettingsRowCell {
    /// The line.
    private let line = NSTextField(wrappingLabelWithString: "")
    /// Its text.
    private let text: String

    /// A cell reading `text`.
    init(text: String) {
        self.text = text
        super.init(frame: .zero)
        line.maximumNumberOfLines = 2
        line.setAccessibilityElement(false)
        addSubview(line)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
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
        let left = SettingsListMetrics.selectionInset + SettingsListMetrics.contentInset
        let width = max(0, bounds.width - left - SettingsListMetrics.selectionInset - 8)
        let height = min(line.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height, bounds.height)
        line.frame = NSRect(x: left, y: (bounds.height - height) / 2, width: width, height: height)
    }
}

/// The 1 pt `hairline` between the account rows and the panes, inset 16 pt at each end.
final class SettingsSeparatorCell: NSTableCellView {
    /// The hairline is drawn, not a view.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.hairline).setFill()
        let inset = SettingsListMetrics.hairlineInset
        NSRect(x: inset, y: (bounds.height - 1) / 2, width: bounds.width - inset * 2, height: 1).fill()
    }
}

/// A pane row's badge: the Agents count as a capsule in `accent` with white digits, the Privacy & Security dot as an
/// 8 pt `accent` dot; on the chosen row both turn `prefsNavSelectedText`.
final class SettingsBadgeView: NSView {
    /// The digits.
    private let digits = NSTextField(labelWithString: "")
    /// The badge shown.
    private var badge: SettingsBadge?
    /// The row's state.
    private var state = SettingsRowState.none

    /// An empty badge.
    init() {
        super.init(frame: .zero)
        digits.alignment = .center
        digits.setAccessibilityElement(false)
        addSubview(digits)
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
            var attributes = FabricFont.attributes(.prefsNavAccountDetail)
            attributes[.font] = FabricFont.font(size: 11, weight: .bold, design: .standard)
            attributes[.foregroundColor] = state == .key ? FabricColor.color(.prefsNavSelected) : FabricColor.color(.prefsNavSelectedText)
            digits.attributedStringValue = NSAttributedString(string: "\(count)", attributes: attributes)
            digits.isHidden = false
        } else {
            digits.isHidden = true
        }
        needsLayout = true
        needsDisplay = true
    }

    /// The pill's or dot's size.
    override var fittingSize: NSSize {
        switch badge {
        case .count:
            return NSSize(width: max(18, digits.intrinsicContentSize.width + 10), height: 18)
        case .dot: return NSSize(width: 8, height: 8)
        case nil: return .zero
        }
    }

    /// Centres the digits.
    override func layout() {
        super.layout()
        let text = digits.intrinsicContentSize
        digits.frame = NSRect(x: 0, y: (bounds.height - text.height) / 2, width: bounds.width, height: text.height)
    }

    /// The capsule or the dot.
    override func draw(_ dirtyRect: NSRect) {
        let fill: NSColor = state == .key ? FabricColor.color(.prefsNavSelectedText) : FabricColor.color(.accent)
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
}
