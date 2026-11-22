package import AppKit
internal import FabricCore
internal import FabricComponents
internal import FabricPresentation

/// Slack's own menu card (DESIGN.md C65, `message-actions/015`, `018`, `026`), drawn in the window over its content as
/// Slack draws its menus, for an `NSMenu` built as any other menu is (its items' titles, symbols, key equivalents,
/// subtitles, submenus and actions): a 300 pt `menuCardFill` card with 6 pt corners, a 1 pt `hairline` edge and Slack's
/// shadow, 12 pt above its first row and below its last; 28 pt rows of Lato 15 with the item's symbol at 20 pt 24 pt in
/// and the title at 52 pt; the key hint right-aligned 24 pt in, a single key as Slack writes it ("E", "L", "delete",
/// "⌘C"); separators full-width hairlines with 8 pt either side; the highlighted row full-bleed `menuCardHighlight` with
/// white text and symbol; a destructive item (`MenuCard.destructive`) in `destructive` red. A row with a submenu shows
/// Slack's chevron and opens its own card beside it on hover or →.
///
/// The card is a view of the window, so the window's renders show it. While it shows, a local event monitor gives it the
/// keyboard (↑ ↓ move, → ← open and close a submenu, Return chooses, Escape closes, an item's key chooses it) and
/// closes it on a click outside it or a scroll outside the card. The menu's items are read again when the menu says it changed (a Seen
/// by row filled in), so a card stays current while it shows.
///
/// ```swift
/// MenuCard.show(menu, from: moreButton, placement: .besideLeading) { reason in bar.pressMore(false) }
/// ```
@MainActor
package final class MenuCard {
    /// The identifier that marks a destructive item: its title draws in `destructive` red.
    package static let destructive = NSUserInterfaceItemIdentifier("fabric.menu.destructive")

    /// The final action that stays visible when a long menu scrolls.
    package static let pinnedAction = NSUserInterfaceItemIdentifier("fabric.menu.pinned-action")

    /// Why a card closed.
    package enum CloseReason: Sendable, Equatable {
        /// An item was chosen (its action runs after the card is gone).
        case chosen
        /// Escape, a click outside, a scroll, or the caller closed it.
        case cancelled
    }

    /// Where a card opens.
    package enum Placement: Sendable, Equatable {
        /// Beside `anchor`, the card's trailing edge at the anchor's leading edge and its top at the anchor's top, over the
        /// rest of the hover bar, as Slack opens its More actions menu from the bar's ⋮ (`message-actions/015`).
        case besideLeading
        /// Under `anchor`, the card's trailing edge at the anchor's (a header's ⋯)
        case belowTrailing
        /// With its top-leading corner at this point of the window (a secondary click).
        case at(NSPoint)
    }

    /// The card showing in each window, so a second card closes the first.
    private static var shown: [ObjectIdentifier: MenuCard] = [:]

    /// The card's view.
    package let view: MenuCardView
    /// The window it shows in.
    private weak var window: NSWindow?
    /// The keyboard and outside-click monitor.
    private var monitor: Any?
    /// Hears the card close, once.
    private var onClose: ((CloseReason) -> Void)?
    /// The menu change observation.
    private var observation: NotificationObservation?
    /// The window's closing, which closes the card: nothing it was opened on is shown any more.
    private var windowClosing: NotificationObservation?

    /// A card of `menu` in `window`.
    private init(menu: NSMenu, window: NSWindow, onClose: @escaping (CloseReason) -> Void) {
        view = MenuCardView(menu: menu)
        self.window = window
        self.onClose = onClose
    }

    /// The card showing in `window`, if one shows.
    package static func showing(in window: NSWindow?) -> MenuCard? {
        window.flatMap { shown[ObjectIdentifier($0)] }
    }

    /// Shows `menu` as a card from `anchor` (DESIGN C65); `onClose` hears it close. Nil when the anchor has no window or
    /// the menu has no item to show.
    @discardableResult
    package static func show(
        _ menu: NSMenu, from anchor: NSView, placement: Placement = .belowTrailing, onClose: @escaping (CloseReason) -> Void = { _ in }
    ) -> MenuCard? {
        guard let window = FormKit.window(of: anchor), let content = window.contentView, !MenuCardLayout.rows(of: menu).isEmpty else {
            return nil
        }
        showing(in: window)?.close(.cancelled)
        let card = MenuCard(menu: menu, window: window, onClose: onClose)
        card.view.owner = card
        content.addSubview(card.view, positioned: .above, relativeTo: nil)
        card.content = content
        card.view.host = content
        card.isShown = true
        card.place(from: anchor, placement: placement)
        card.observe(menu)
        card.windowClosing = NotificationObservation(center: .default, names: [NSWindow.willCloseNotification], object: window, delivery: .duringPost) { [weak card] in
            card?.close(.cancelled)
        }
        card.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) {
            [weak card] event in
            Self.routeLocalEvent(event, to: card)
        }
        shown[ObjectIdentifier(window)] = card
        AccessibilityNotificationIsland.post(.created, for: card.view)
        return card
    }

    /// Whether the card still shows.
    package private(set) var isShown = false
    /// The window's content view the card shows in.
    private weak var content: NSView?

    /// Uses the window's unobscured content for every menu level, in the overlay host's coordinates.
    fileprivate var placementBounds: CGRect? {
        guard let window, let content else { return nil }
        let band = (window as? ShellWindow)?.toolbarContent
        let toolbar: CGRect? = band.flatMap { $0.isHidden ? nil : content.convert($0.bounds, from: $0) }
        return MenuCardViewport.placementBounds(
            in: content.bounds, contentLayout: content.convert(window.contentLayoutRect, from: nil), toolbar: toolbar, flipped: content.isFlipped)
    }

    /// Takes the card down and tells the listener why.
    package func close(_ reason: CloseReason) {
        guard isShown else {
            return
        }
        isShown = false
        view.closeSubmenu()
        view.removeFromSuperview()
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        observation?.cancel()
        observation = nil
        windowClosing?.cancel()
        windowClosing = nil
        if let window, Self.shown[ObjectIdentifier(window)] === self {
            Self.shown[ObjectIdentifier(window)] = nil
        }
        let listener = onClose
        onClose = nil
        listener?(reason)
    }

    /// Chooses the item at `index` of `menu`: the card closes, then the item's action runs.
    package func choose(_ index: Int, of menu: NSMenu) {
        guard menu.items.indices.contains(index), menu.items[index].isEnabled, menu.items[index].submenu == nil else {
            return
        }
        close(.chosen)
        menu.performActionForItem(at: index)
    }

    /// Places the card from `anchor`, kept 8 pt inside the window's content as macOS moves a menu that would leave the
    /// screen.
    private func place(from anchor: NSView, placement: Placement) {
        guard let content, let bounds = placementBounds else {
            return
        }
        let size = MenuCardViewport.fittedSize(view.fittingSize, in: bounds)
        let anchorFrame = content.convert(anchor.bounds, from: anchor)
        var origin: NSPoint
        switch placement {
        case .besideLeading:
            let top = content.isFlipped ? anchorFrame.minY : anchorFrame.maxY - size.height
            origin = NSPoint(x: anchorFrame.minX - size.width, y: top)
        case .belowTrailing:
            let below = content.isFlipped ? anchorFrame.maxY + 4 : anchorFrame.minY - 4 - size.height
            origin = NSPoint(x: anchorFrame.maxX - size.width, y: below)
        case .at(let point):
            let local = content.convert(point, from: nil)
            origin = NSPoint(x: local.x, y: content.isFlipped ? local.y : local.y - size.height)
            if origin.x + size.width > bounds.maxX - MenuCardViewport.margin {
                origin.x = local.x - size.width
            }
        }
        view.frame = NSRect(origin: MenuCardViewport.origin(origin, size: size, in: bounds), size: size)
    }

    /// Follows `menu`'s changes (a row filled in, a list added), keeping the card's trailing top corner where it was.
    private func observe(_ menu: NSMenu) {
        let names: [Notification.Name] = [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification, NSMenu.didRemoveItemNotification]
        observation = NotificationObservation(center: .default, names: names, object: menu, delivery: .duringPost) { [weak self] in
            self?.menuChanged()
        }
    }

    /// Follows new rows and subtitles while keeping the highlighted item anchored inside the window.
    package func menuChanged() {
        guard let content, let bounds = placementBounds else { return }
        let old = view.frame
        let oldRowCentre = view.highlightedRowCentre
        view.reload()
        let size = MenuCardViewport.fittedSize(view.fittingSize, in: bounds)
        let top = content.isFlipped ? old.minY : old.maxY - size.height
        let preferred = NSPoint(x: old.maxX - size.width, y: top)
        let rowShift: CGFloat
        if let oldRowCentre, let rowCentre = view.highlightedRowCentre {
            rowShift = rowCentre - oldRowCentre
        } else {
            rowShift = 0
        }
        let origin = MenuCardViewport.updatedOrigin(preferred, size: size, in: bounds, rowShiftFromTop: rowShift, flipped: content.isFlipped)
        view.frame = NSRect(origin: origin, size: size)
        view.keepSelectionVisible()
        view.repositionSubmenu()
    }

    /// Preserves a consumed event's nil result while the card owns the local monitor.
    package static func routeLocalEvent(_ event: NSEvent, to card: MenuCard?) -> NSEvent? {
        guard let card else { return event }
        return card.handle(event)
    }

    /// Routes a monitored event: keys go to the card, a click outside every card closes it, a scroll goes to the card under the pointer or closes the menu.
    private func handle(_ event: NSEvent) -> NSEvent? {
        guard isShown, let window, event.windowNumber == window.windowNumber else {
            return event
        }
        switch event.type {
        case .keyDown:
            return view.key(event) ? nil : event
        case .scrollWheel:
            if let card = view.card(at: event.locationInWindow), card.scrollRows(by: event.scrollingDeltaY) {
                return nil
            }
            close(.cancelled)
            return event
        default:
            if view.containsInCards(event.locationInWindow) {
                return event
            }
            close(.cancelled)
            return nil
        }
    }
}

/// One row of a card: an item of the menu or a separator, with its frame.
nonisolated package struct MenuCardRow: Sendable, Equatable {
    /// What the row shows.
    package enum Kind: Sendable, Equatable {
        /// The item at this index of the menu.
        case item(Int)
        /// A separator.
        case separator
    }

    /// What the row shows.
    package let kind: Kind
    /// Its frame in the card (flipped, from the card's top).
    package let frame: CGRect
}

/// The geometry of Slack's menu card (`message-actions/015`, measured at its 2x scale).
@MainActor
package enum MenuCardLayout {
    /// Slack's shadow under its menu card and emoji picker: black at 18 percent, 12 pt blur, 4 pt down.
    @MainActor
    package static func shadow() -> NSShadow {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
        shadow.shadowOffset = NSSize(width: 0, height: -4)
        shadow.shadowBlurRadius = 12
        return shadow
    }

    /// The card's width, and the least a submenu's takes.
    package static let width: CGFloat = 300
    /// The least width of a submenu's card (the Seen by list).
    package static let submenuWidth: CGFloat = 220
    /// A row's height.
    package static let rowHeight: CGFloat = 28
    /// A row's height with a subtitle under its title.
    package static let subtitledRowHeight: CGFloat = 46
    /// The space above the first row and below the last.
    package static let padding: CGFloat = 12
    /// A separator's height: 8 pt, the 1 pt line, 8 pt.
    package static let separatorHeight: CGFloat = 17
    /// The symbol's leading inset and side.
    package static let symbolInset: CGFloat = 24
    /// The symbol's side.
    package static let symbolSide: CGFloat = 20
    /// Where a title starts when the menu has symbols.
    package static let titleInset: CGFloat = 52
    /// Where a title starts when the menu has none.
    package static let plainTitleInset: CGFloat = 24
    /// The key hint's trailing inset.
    package static let trailingInset: CGFloat = 24
    /// The card's corner radius.
    package static let cornerRadius: CGFloat = 6

    /// The title font: Lato 15.
    package static var font: NSFont {
        FabricFont.font(size: 15, weight: .regular, design: .standard)
    }

    /// The key hint and subtitle font: Lato 13.
    package static var hintFont: NSFont {
        FabricFont.font(size: 13, weight: .regular, design: .standard)
    }

    /// The rows of `menu` from the card's top: its shown items and separators, a separator never first, last or next to
    /// another.
    package static func rows(of menu: NSMenu) -> [MenuCardRow] {
        var rows: [MenuCardRow] = []
        var y = padding
        var pendingSeparator = false
        for (index, item) in menu.items.enumerated() where !item.isHidden {
            if item.isSeparatorItem {
                pendingSeparator = !rows.isEmpty
                continue
            }
            if pendingSeparator {
                rows.append(MenuCardRow(kind: .separator, frame: CGRect(x: 0, y: y, width: 0, height: separatorHeight)))
                y += separatorHeight
                pendingSeparator = false
            }
            let height = item.subtitle?.isEmpty == false ? subtitledRowHeight : rowHeight
            rows.append(MenuCardRow(kind: .item(index), frame: CGRect(x: 0, y: y, width: 0, height: height)))
            y += height
        }
        return rows
    }

    /// The card's height for `rows`.
    package static func height(of rows: [MenuCardRow]) -> CGFloat {
        (rows.last?.frame.maxY ?? 0) + padding
    }

    /// The title an item shows and the trailing words after a tab in its attributed title (a Seen by person's time).
    package static func words(of item: NSMenuItem) -> (title: String, trailing: String?) {
        let text = item.attributedTitle?.string ?? item.title
        let parts = text.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return (text, nil)
        }
        return (String(parts[0]), String(parts[1]))
    }

    /// The key hint of `item` as Slack writes it: a single key in capitals ("E"), the delete key as "delete", a command
    /// key as "⌘C"; nil for an item with none.
    package static func hint(of item: NSMenuItem) -> String? {
        let key = item.keyEquivalent
        guard !key.isEmpty else {
            return nil
        }
        let name = key == "\u{8}" || key == "\u{7F}" ? "delete" : key.uppercased()
        let modifiers = item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
        var prefix = ""
        if modifiers.contains(.control) { prefix += "⌃" }
        if modifiers.contains(.option) { prefix += "⌥" }
        if modifiers.contains(.shift) { prefix += "⇧" }
        if modifiers.contains(.command) { prefix += "⌘" }
        return prefix + name
    }

    /// The card's width for `menu`: Slack's 300 pt (a submenu's least 220), wider only for a title that would not fit.
    package static func width(of menu: NSMenu, least: CGFloat) -> CGFloat {
        let symbols = menu.items.contains { $0.image != nil }
        let leading = symbols ? titleInset : plainTitleInset
        let widest = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }.map { item -> CGFloat in
            let words = words(of: item)
            let trailing = [words.trailing, hint(of: item), item.submenu == nil ? nil : "›"].compactMap { $0 }.map { measure($0, font: hintFont) + 16 }.max() ?? 0
            return leading + measure(words.title, font: font) + trailing + trailingInset
        }.max() ?? 0
        return max(least, ceil(widest))
    }

    /// The width of `text` in `font`.
    static func measure(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// The card's view: draws the rows of its menu and handles the pointer and the keyboard.
@MainActor
package final class MenuCardView: NSView {
    /// The menu shown.
    package let cardMenu: NSMenu
    /// The card this view belongs to (a submenu's view belongs to its parent's card).
    weak var owner: MenuCard?
    /// The rows.
    package private(set) var rows: [MenuCardRow] = []
    /// The highlighted item's index in the menu, if any.
    package private(set) var highlighted: Int?
    /// The selected item's identity survives writes to the menu ahead of its current index.
    private var highlightedItem: NSMenuItem?

    /// The selected row's centre in the card, used to keep it under the pointer after a reload.
    var highlightedRowCentre: CGFloat? {
        guard let highlighted, let row = rows.first(where: { $0.kind == .item(highlighted) }) else { return nil }
        return viewport.drawn(row.frame, offset: scrollOffset).midY
    }
    /// The open submenu's card, beside its row.
    package private(set) var submenuCard: MenuCardView?
    /// The card this one is the submenu of.
    private weak var parentCard: MenuCardView?
    /// The window's content view the card shows in.
    weak var host: NSView?
    /// The pointer tracking area.
    private var tracking: NSTrackingArea?
    /// The rows' accessibility elements.
    private var elements: [MenuCardElement] = []

    /// The offset of the first list row, measured from the top of the flipped card.
    private var scrollOffset: CGFloat = 0
    /// The pinned separator or action in the unscrolled list.
    private var pinnedStart: CGFloat?
    /// The same viewport drives drawing, selection and accessibility.
    private var viewport: MenuCardViewport {
        MenuCardViewport(bounds: bounds, listHeight: MenuCardLayout.height(of: rows), pinnedStart: pinnedStart)
    }

    /// A card of `menu`.
    package init(menu: NSMenu, least: CGFloat = MenuCardLayout.width) {
        cardMenu = menu
        self.least = least
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("fabric.menu-card")
        wantsLayer = true
        layer?.cornerRadius = MenuCardLayout.cornerRadius
        layer?.masksToBounds = false
        shadow = MenuCardLayout.shadow()
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        reload()
    }

    /// The least width of this card.
    private let least: CGFloat

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The card's size for its rows.
    package override var fittingSize: NSSize {
        NSSize(width: MenuCardLayout.width(of: cardMenu, least: least), height: MenuCardLayout.height(of: rows))
    }

    /// Reads the menu's items again.
    package func reload() {
        rows = MenuCardLayout.rows(of: cardMenu)
        pinnedStart = nil
        if let last = rows.last, case .item(let index) = last.kind, cardMenu.items[index].identifier == MenuCard.pinnedAction {
            let preceding = rows.dropLast().last
            pinnedStart = preceding?.kind == .separator ? preceding?.frame.minY : last.frame.minY
        }
        if let highlightedItem {
            let index = cardMenu.index(of: highlightedItem)
            if highlightedItem.isEnabled, rows.contains(where: { $0.kind == .item(index) }) {
                highlighted = index
                if submenuCard?.cardMenu === highlightedItem.submenu {
                    submenuCard?.parentIndex = index
                } else {
                    closeSubmenu()
                }
            } else {
                highlighted = nil
                self.highlightedItem = nil
                closeSubmenu()
            }
        }
        elements = rows.compactMap { row in
            guard case .item(let index) = row.kind else {
                return nil
            }
            let item = cardMenu.items[index]
            return MenuCardElement(card: self, index: index, label: item.accessibilityLabel() ?? MenuCardLayout.words(of: item).title, enabled: item.isEnabled)
        }
        needsDisplay = true
    }

    /// Draws the card, its rows, the highlight and the separators.
    package override func draw(_ dirtyRect: NSRect) {
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: MenuCardLayout.cornerRadius, yRadius: MenuCardLayout.cornerRadius)
        FabricColor.color(.menuCardFill).setFill()
        card.fill()
        NSGraphicsContext.saveGraphicsState()
        card.addClip()
        let symbols = cardMenu.items.contains { $0.image != nil }
        let viewport = viewport
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: viewport.listClip).addClip()
        for row in rows where !viewport.isPinned(row.frame) {
            draw(row, in: viewport, symbols: symbols)
        }
        NSGraphicsContext.restoreGraphicsState()
        for row in rows where viewport.isPinned(row.frame) {
            draw(row, in: viewport, symbols: symbols)
        }
        NSGraphicsContext.restoreGraphicsState()
        FabricColor.color(.hairline).setStroke()
        card.lineWidth = 1
        card.stroke()
    }

    /// Draws a visible row without changing its text alignment when the viewport clips it.
    private func draw(_ row: MenuCardRow, in viewport: MenuCardViewport, symbols: Bool) {
        guard !viewport.visible(row.frame, offset: scrollOffset).isEmpty else { return }
        let rect = viewport.drawn(row.frame, offset: scrollOffset)
        switch row.kind {
        case .separator:
            FabricColor.color(.hairline).setFill()
            NSRect(x: rect.minX, y: rect.midY - 0.5, width: rect.width, height: 1).fill()
        case .item(let index):
            draw(cardMenu.items[index], index: index, in: rect, symbols: symbols)
        }
    }

    /// Draws one item's row.
    private func draw(_ item: NSMenuItem, index: Int, in rect: NSRect, symbols: Bool) {
        let lit = highlighted == index && item.isEnabled
        if lit {
            FabricColor.color(.menuCardHighlight).setFill()
            rect.fill()
        }
        let destructive = item.identifier == MenuCard.destructive
        let ink: NSColor =
            if lit { FabricColor.color(.onPrimary) } else if !item.isEnabled { FabricColor.color(.metaText) } else if destructive {
                FabricColor.color(.destructive)
            } else { FabricColor.color(.bodyText) }
        let quiet = lit ? FabricColor.color(.onPrimary) : FabricColor.color(.metaText)
        let lineTop = rect.minY + (MenuCardLayout.rowHeight - ceil(MenuCardLayout.font.ascender - MenuCardLayout.font.descender)) / 2
        if let image = item.image {
            let side = MenuCardLayout.symbolSide
            let slot = NSRect(x: MenuCardLayout.symbolInset, y: rect.minY + (MenuCardLayout.rowHeight - side) / 2, width: side, height: side)
            Self.draw(image, in: slot, tint: image.isTemplate ? ink : nil)
        }
        let leading = symbols ? MenuCardLayout.titleInset : MenuCardLayout.plainTitleInset
        let words = MenuCardLayout.words(of: item)
        let trailing = [words.trailing, MenuCardLayout.hint(of: item)].compactMap { $0 }.first
        var titleRight = rect.maxX - MenuCardLayout.trailingInset
        if item.submenu != nil {
            let chevron = NSAttributedString(string: "›", attributes: [.font: FabricFont.font(size: 17, weight: .regular, design: .standard), .foregroundColor: quiet])
            let size = chevron.size()
            chevron.draw(at: NSPoint(x: titleRight - size.width, y: rect.minY + (MenuCardLayout.rowHeight - size.height) / 2 - 1))
            titleRight -= size.width + 12
        }
        if let trailing {
            let hint = NSAttributedString(string: trailing, attributes: [.font: MenuCardLayout.hintFont, .foregroundColor: quiet])
            let size = hint.size()
            hint.draw(at: NSPoint(x: titleRight - size.width, y: rect.minY + (MenuCardLayout.rowHeight - size.height) / 2))
            titleRight -= size.width + 12
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let title = NSAttributedString(string: words.title, attributes: [.font: MenuCardLayout.font, .foregroundColor: ink, .paragraphStyle: paragraph])
        title.draw(with: NSRect(x: leading, y: lineTop, width: max(titleRight - leading, 0), height: ceil(MenuCardLayout.font.ascender - MenuCardLayout.font.descender) + 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            let under = NSAttributedString(string: subtitle, attributes: [.font: MenuCardLayout.hintFont, .foregroundColor: quiet, .paragraphStyle: paragraph])
            under.draw(with: NSRect(x: leading, y: rect.minY + 24, width: max(rect.maxX - MenuCardLayout.trailingInset - leading, 0), height: 18), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    /// Draws `image` in `slot`, a template image in `tint`.
    private static func draw(_ image: NSImage, in slot: NSRect, tint: NSColor?) {
        let fit = min(slot.width / max(image.size.width, 1), slot.height / max(image.size.height, 1))
        let scale = image.isTemplate ? min(fit, max(slot.width, slot.height) / max(image.size.width, image.size.height, 1)) : fit
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let frame = NSRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2, width: size.width, height: size.height)
        guard let tint else {
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return
        }
        let tinted = NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    // MARK: Pointer

    /// Tracks the pointer for the highlight.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer moved: the row under it is highlighted, and a row with a submenu opens it.
    package override func mouseMoved(with event: NSEvent) {
        highlight(item(at: convert(event.locationInWindow, from: nil)), opening: true)
    }

    /// The pointer left: the highlight goes, unless a submenu shows from it.
    package override func mouseExited(with event: NSEvent) {
        if submenuCard == nil {
            highlight(nil, opening: false)
        }
    }

    /// A press chooses the row under the pointer on release.
    package override func mouseDown(with event: NSEvent) {}

    /// The release chooses the row under it.
    package override func mouseUp(with event: NSEvent) {
        guard let index = item(at: convert(event.locationInWindow, from: nil)) else {
            return
        }
        choose(index)
    }

    /// The menu item under `point`, if one is.
    package func item(at point: NSPoint) -> Int? {
        let viewport = viewport
        for row in rows where viewport.visible(row.frame, offset: scrollOffset).contains(point) {
            if case .item(let index) = row.kind {
                return index
            }
        }
        return nil
    }

    /// Highlights `index` (none for nil), opening its submenu when `opening`.
    package func highlight(_ index: Int?, opening: Bool) {
        let enabled = index.flatMap { cardMenu.items.indices.contains($0) && cardMenu.items[$0].isEnabled ? $0 : nil }
        guard enabled != highlighted || (opening && enabled != nil && submenuCard == nil) else {
            return
        }
        highlighted = enabled
        highlightedItem = enabled.map { cardMenu.items[$0] }
        if !opening {
            keepSelectionVisible()
        }
        needsDisplay = true
        if enabled != nil {
            AccessibilityNotificationIsland.post(.selectedChildrenChanged, for: self)
        }
        if let enabled, opening, cardMenu.items[enabled].submenu != nil {
            openSubmenu(of: enabled)
        } else if submenuCard?.parentIndex != enabled {
            closeSubmenu()
        }
    }

    /// Chooses the item at `index`: a submenu opens; any other enabled item closes every card and runs.
    package func choose(_ index: Int) {
        guard cardMenu.items.indices.contains(index), cardMenu.items[index].isEnabled else {
            return
        }
        if cardMenu.items[index].submenu != nil {
            highlight(index, opening: true)
            submenuCard?.highlightFirst()
            return
        }
        rootCard.owner?.choose(index, of: cardMenu)
    }

    /// The card at the root of this one's submenus.
    private var rootCard: MenuCardView {
        parentCard?.rootCard ?? self
    }

    /// The index of the parent's row this card opened from.
    private var parentIndex: Int?

    /// Opens the submenu of the item at `index` beside its row: after the card's trailing edge where it fits in the
    /// window, before its leading edge otherwise.
    private func openSubmenu(of index: Int) {
        guard let submenu = cardMenu.items[index].submenu, let content = host else {
            return
        }
        if submenuCard?.parentIndex == index {
            return
        }
        closeSubmenu()
        let card = MenuCardView(menu: submenu, least: MenuCardLayout.submenuWidth)
        card.parentCard = self
        card.parentIndex = index
        card.host = content
        content.addSubview(card, positioned: .above, relativeTo: self)
        submenuCard = card
        repositionSubmenu()
    }

    /// Keeps an open submenu next to the same row as the parent content grows or moves.
    func repositionSubmenu() {
        guard let card = submenuCard, let index = card.parentIndex, let content = host,
            let row = rows.first(where: { $0.kind == .item(index) })
        else { return }
        let bounds = rootCard.owner?.placementBounds ?? content.bounds
        let size = MenuCardViewport.fittedSize(card.fittingSize, in: bounds)
        let rowInContent = content.convert(viewport.drawn(row.frame, offset: scrollOffset), from: self)
        var x = frame.maxX - 2
        if x + size.width > bounds.maxX - MenuCardViewport.margin {
            x = frame.minX - size.width + 2
        }
        let top = content.isFlipped ? rowInContent.minY - MenuCardLayout.padding : rowInContent.maxY + MenuCardLayout.padding - size.height
        let preferred = NSPoint(x: x, y: top)
        card.frame = NSRect(origin: MenuCardViewport.origin(preferred, size: size, in: bounds), size: size)
        card.repositionSubmenu()
    }

    /// Closes the open submenu, and its own.
    package func closeSubmenu() {
        submenuCard?.closeSubmenu()
        submenuCard?.removeFromSuperview()
        submenuCard = nil
    }

    /// Highlights the first enabled item.
    func highlightFirst() {
        highlight(enabledItems.first, opening: false)
    }

    /// The enabled items' indices, in order.
    private var enabledItems: [Int] {
        rows.compactMap { row in
            if case .item(let index) = row.kind, cardMenu.items[index].isEnabled { index } else { nil }
        }
    }

    /// Whether `point` (window coordinates) is over this card or one of its submenus.
    func containsInCards(_ point: NSPoint) -> Bool {
        card(at: point) != nil
    }

    /// The frontmost card under a window-relative point.
    func card(at point: NSPoint) -> MenuCardView? {
        if let submenu = submenuCard?.card(at: point) { return submenu }
        return bounds.contains(convert(point, from: nil)) ? self : nil
    }

    /// Consumes wheel input only in a scrollable card; short menus retain their usual scroll-to-dismiss behavior.
    @discardableResult
    func scrollRows(by delta: CGFloat) -> Bool {
        let viewport = viewport
        guard viewport.offset(.greatestFiniteMagnitude) > 0 else { return false }
        setScrollOffset(viewport.offset(scrollOffset - delta))
        return true
    }

    /// Fits the current offset and keeps the keyboard-selected row in the scrolling list.
    func keepSelectionVisible() {
        let viewport = viewport
        let selected = highlighted.flatMap { index in rows.first(where: { $0.kind == .item(index) }) }
        setScrollOffset(selected.map { viewport.offset(revealing: $0.frame, from: scrollOffset) } ?? viewport.offset(scrollOffset))
    }

    /// Moves rows and dismisses a submenu whose anchor has moved.
    private func setScrollOffset(_ value: CGFloat) {
        guard value != scrollOffset else { return }
        scrollOffset = value
        closeSubmenu()
        needsDisplay = true
    }

    // MARK: Keyboard

    /// Handles a key while the card shows; true when it was the card's.
    package func key(_ event: NSEvent) -> Bool {
        if let submenuCard, submenuCard.highlighted != nil || event.keyCode == 123 {
            if event.keyCode == 123 {
                closeSubmenu()
                return true
            }
            return submenuCard.key(event)
        }
        switch event.keyCode {
        case 53:  // Escape
            rootCard.owner?.close(.cancelled)
            return true
        case 125, 126:  // ↓, ↑
            let items = enabledItems
            guard !items.isEmpty else {
                return true
            }
            let position = highlighted.flatMap(items.firstIndex(of:))
            let next =
                switch (position, event.keyCode == 125) {
                case (nil, true): 0
                case (nil, false): items.count - 1
                case (let at?, true): min(at + 1, items.count - 1)
                case (let at?, false): max(at - 1, 0)
                }
            highlight(items[next], opening: false)
            return true
        case 124:  // →
            if let highlighted, cardMenu.items[highlighted].submenu != nil {
                choose(highlighted)
            }
            return true
        case 36, 76:  // Return, Enter
            if let highlighted {
                choose(highlighted)
            }
            return true
        default:
            break
        }
        let typed = (event.charactersIgnoringModifiers ?? "").lowercased()
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let deleteKey = event.keyCode == 51 || event.keyCode == 117
        guard
            let match = enabledItems.first(where: { index in
                let item = cardMenu.items[index]
                let key = item.keyEquivalent.lowercased()
                guard !key.isEmpty, item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == modifiers else {
                    return false
                }
                return key == typed || (deleteKey && (key == "\u{8}" || key == "\u{7f}"))
            })
        else {
            return modifiers.isEmpty
        }
        choose(match)
        return true
    }

    // MARK: Accessibility

    /// The rows as the card's accessibility children.
    package override func accessibilityChildren() -> [Any]? {
        elements
    }

    /// Where the row of the item at `index` is drawn, in the card's own (flipped) coordinates: across the card's width,
    /// at the row's height; zero when the card no longer shows that item.
    func drawnFrame(ofItem index: Int) -> NSRect {
        guard let row = rows.first(where: { $0.kind == .item(index) }) else {
            return .zero
        }
        let visible = viewport.visible(row.frame, offset: scrollOffset)
        return visible.isNull ? .zero : visible
    }

    /// The highlighted row, as VoiceOver's selected child.
    package override func accessibilitySelectedChildren() -> [Any]? {
        elements.filter { $0.index == highlighted }
    }

}

/// One row of a card as an accessibility element: a menu item named by its title, pressed to choose it, framed where the
/// card draws its row when a client asks (`ViewDrawnFrame`): a frame stored once in the flipped card's space was read
/// from the card's bottom, so a client's click at a row's middle met another row, and it stayed behind when the card
/// moved. `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass; assistive applications call
/// it on the main thread, where pressing reaches the card.
package nonisolated final class MenuCardElement: NSAccessibilityElement {
    /// The card.
    private weak var card: MenuCardView?
    /// The item's index in the card's menu.
    let index: Int

    /// The element of the item at `index` of `card`, titled `label`.
    init(card: MenuCardView, index: Int, label: String, enabled: Bool) {
        self.card = card
        self.index = index
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(label)
        setAccessibilityEnabled(enabled)
        setAccessibilityParent(card)
    }

    /// Where the card draws the item's row now, on the screen.
    package override func accessibilityFrame() -> NSRect {
        let card = card
        let index = index
        return MainActor.assumeIsolated {
            ViewDrawnFrame.onScreen(card?.drawnFrame(ofItem: index) ?? .zero, of: card)
        }
    }

    /// Pressing the row chooses it.
    package override func accessibilityPerformPress() -> Bool {
        let card = card
        let index = index
        return MainActor.assumeIsolated {
            card?.choose(index)
            return card != nil
        }
    }
}
