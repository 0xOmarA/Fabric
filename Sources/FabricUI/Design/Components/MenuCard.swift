package import AppKit
internal import FabricCore
package import FabricComponents
internal import FabricPlatform
internal import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout

/// Slack's own menu card (DESIGN.md C65, `message-actions/015`, `018`, `026`), drawn in the window over its content as
/// Slack draws its menus, for an `NSMenu` built as any other menu is (its items' titles, symbols, key equivalents,
/// subtitles, submenus and actions): a 300 pt `menuCardFill` card with 4 pt corners, a 1 pt `hairline` edge and Slack's
/// shadow, 12 pt above its first row and below its last; 28 pt rows of Lato 15 in `menuCardText` with the item's symbol
/// at 20 pt 24 pt in and the title at 52 pt; the key hint right-aligned 24 pt in, in `menuCardMeta`, a single key as Slack
/// writes it ("E", "L", "delete", "⌘C"); separators full-width hairlines with 8 pt either side; the highlighted row
/// full-bleed `menuCardHighlight` with white text and symbol; a destructive item (`MenuCard.destructive`) in
/// `destructive` red; a section heading (`MenuCard.heading`) a 24 pt row of Lato 13 in `menuCardHeading`; the chosen one
/// of a section's options (`MenuCard.option`) in `link` ink after Slack's check. A row with a submenu shows Slack's
/// arrow in `menuCardHeading`, its hint ending where the arrow's 15 pt square starts, and opens its own card beside it
/// on hover or →. A menu of tiles (`MenuCard.tiles`) draws as Slack's Create menu instead (`AppKitMenuCardTiles`).
///
/// The card is a view of the window, so the window's renders show it. It takes the window's keyboard when it opens and
/// gives it back when it closes; while it shows, a local event monitor and the window give it the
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

    /// The identifier that marks a row to read, not to choose (why some people may not read a message, A125): drawn in
    /// body ink, its title and subtitle wrapped over the lines they need at the card's width, which it never widens.
    package static let information = NSUserInterfaceItemIdentifier("fabric.menu.information")

    /// The final action that stays visible when a long menu scrolls.
    package static let pinnedAction = NSUserInterfaceItemIdentifier("fabric.menu.pinned-action")

    /// The identifier that marks a section heading over the options after it (`headingItem(_:)`).
    package static let heading = NSUserInterfaceItemIdentifier("fabric.menu.heading")

    /// The identifier that marks a menu of tiles, drawn as Slack's Create menu (`AppKitMenuCardTiles`): a heading item
    /// (`headingItem(_:)`) heads it as Slack's "Create", and each `MenuCardTileItem` shows its image in its round tile
    /// with its subtitle under its title.
    package static let tiles = NSUserInterfaceItemIdentifier("fabric.menu.tiles")

    /// The identifier that marks one of a section's options, Slack's way of showing which one is chosen: the item whose
    /// state is on draws its title and subtitle in `link` ink after Slack's check, white on the highlight, instead of a
    /// trailing check mark.
    package static let option = NSUserInterfaceItemIdentifier("fabric.menu.option")

    /// Marks one of Slack's filter checkboxes (`makeCheckbox(_:)`): Slack's box where a symbol goes, ticked while the
    /// item's state is on, and no trailing check.
    package static let checkbox = NSUserInterfaceItemIdentifier("fabric.menu.checkbox")

    /// Marks a row opening a picker beside the card, as Slack's With people: drawn with a submenu's arrow, and no trailing
    /// check.
    package static let picker = NSUserInterfaceItemIdentifier("fabric.menu.picker")

    /// Marks Slack's filter menus (search's More and its submenus): 8 pt above the first row and below the last.
    package static let filters = NSUserInterfaceItemIdentifier("fabric.menu.filters")

    /// Makes `item` one of Slack's filter checkboxes (`checkbox`), its box ticked as its state is.
    package static func makeCheckbox(_ item: NSMenuItem) {
        item.identifier = checkbox
        item.image = SlackCheckboxView.menuImage(checked: item.state == .on)
    }

    /// Marks one of Slack's notification levels: an option (its state on when chosen) drawn with its 20 pt glyph, its
    /// subtitle under its title over two lines where it needs them; without one, a plain row as a row card's levels.
    package static let level = NSUserInterfaceItemIdentifier("fabric.menu.level")

    /// The template `glyph` at the leading edge of a symbol-wide box as tall as it, so a card draws it at its own size
    /// where Slack's message menu draws its 18 pt glyphs.
    package static func glyphImage(_ glyph: NSImage) -> NSImage {
        let size = glyph.size
        let image = NSImage(size: CGSize(width: max(AppKitMenuCardSurface.symbolSide, size.width), height: size.height), flipped: false) { _ in
            glyph.draw(in: CGRect(origin: .zero, size: size))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The template `glyph` centred in a symbol-sized square, so a card draws it at its own size where Slack's section
    /// menus draw their glyphs.
    package static func centredGlyphImage(_ glyph: NSImage) -> NSImage {
        let size = glyph.size
        let side = AppKitMenuCardSurface.symbolSide
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { _ in
            glyph.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Marks one of Slack's recent conversations (its History card): a taller row of the item's picture or template glyph
    /// and its title in bold.
    package static let recent = NSUserInterfaceItemIdentifier("fabric.menu.recent")

    /// Marks Slack's account header: the image as the photo, the title as the name, each subtitle line under it.
    package static let person = NSUserInterfaceItemIdentifier("fabric.menu.person")

    /// Marks Slack's workspace header: the account header with the address straight under the name and less below it.
    package static let workspace = NSUserInterfaceItemIdentifier("fabric.menu.workspace")

    /// Whether `item`'s row shows a submenu's arrow: it opens a submenu or a picker.
    package static func showsArrow(_ item: NSMenuItem) -> Bool {
        item.submenu != nil || item.identifier == picker
    }

    /// Whether `item` is drawn as one of Slack's headers, an account's or a workspace's.
    package static func isHeader(_ item: NSMenuItem) -> Bool {
        item.identifier == person || item.identifier == workspace
    }

    /// The identifier that marks Slack's status field: the item drawn as a bordered box with the smile before its title.
    package static let statusField = NSUserInterfaceItemIdentifier("fabric.menu.status-field")

    /// The side of the photo an account header (`person`) shows.
    package static var personAvatar: CGFloat { AppKitMenuCardSurface.personAvatar }

    /// Slack's card width, which a submenu keeps where its menu's `minimumWidth` asks for it, as Filter and sort's
    /// choices do.
    package static var width: CGFloat { AppKitMenuCardSurface.width }
    /// The narrowest card, as Slack's narrow submenus (Copy ›).
    package static var leastWidth: CGFloat { AppKitMenuCardSurface.leastWidth }

    /// A section heading, as Slack heads "Filter conversations by:": a 24 pt row of Lato 13 in `menuCardHeading`, which
    /// is never highlighted or chosen.
    package static func headingItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.identifier = heading
        item.isEnabled = false
        return item
    }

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
        /// Under `anchor` with no gap, the card's trailing edge at the anchor's, or over it where it does not fit below,
        /// as Slack opens its Add channels menu under the row's pill (the reference Slack, 2026-12-05).
        case flushBelowTrailing
        /// Under `anchor`, the card's leading edge at the anchor's (the rail's account tile, the list's scope name).
        case belowLeading
        /// Under a glyph button, 10 pt clear of it, the card's first title 4 pt inside the button's leading edge, where
        /// the glyph's ink starts, as Slack opens its sidebar header's gear menu.
        case belowGlyph
        /// Over `anchor`'s trailing part, its top just above the anchor's middle, or its bottom just below it where it
        /// does not fit below, as Slack opens a section heading's menu from its ⋮ button.
        case besideTrailing
        /// Clear of `anchor`'s trailing edge, its top at the anchor's top, or its bottom at the anchor's bottom where it does
        /// not fit below, as Slack opens its account menu beside the rail's own avatar.
        case besideAvatar
        /// Beside `anchor`'s trailing edge and 15 pt clear of it, its top at the anchor's top, raised only as far as it
        /// must be to end 10 pt above the window's bottom, as Slack opens its Create menu beside the rail's + (the
        /// reference Slack, 2026-12-05).
        case besideRail
        /// Over `anchor`, its bottom 4 pt above the anchor's top and its leading edge this far before the anchor's, or
        /// under it where it does not fit above, as Slack opens its message box's Paragraph menu.
        case aboveLeading(CGFloat)
        /// With its top-leading corner at this point of the window (a secondary click).
        case at(NSPoint)
        /// With its top-leading corner at this point of the window, which may lie over the title bar's foot, as Slack hangs
        /// its History card from the title bar's clock.
        case fromTitleBar(NSPoint)
        /// Clear of the hover bar whose frame in the window is this rectangle, as Slack opens a message's menu from its
        /// bar's ⋯ (the owner's decision of 2026-11-24): the card's trailing edge at the anchor's (the ⋯), its top the
        /// usual gap under the bar's bottom, or, where it does not fit below, its bottom the same gap above the bar's top;
        /// the bar stays whole and visible while its menu shows.
        case belowBar(CGRect)
    }

    /// The card showing in each window, so a second card closes the first.
    private static var shown: [ObjectIdentifier: MenuCard] = [:]

    /// How far a `besideRail` card stands clear of its anchor.
    private static let railGap: CGFloat = 15
    /// How far above the window's bottom a `besideRail` card ends at the lowest.
    private static let railLift: CGFloat = 10

    /// The card's view.
    package let view: MenuCardView
    /// The window it shows in.
    private weak var window: NSWindow?
    /// The keyboard and outside-click monitor.
    private var monitor: Any?
    /// Hears the card close, once.
    /// An optional second click on the menu trigger, handled after dismissal.
    package var doubleClickTrigger: ((NSPoint) -> Void)?
    private var onClose: ((CloseReason) -> Void)?
    /// The menu change observation.
    private var observation: NotificationObservation?
    /// The card and any submenu are placed once. Dismiss them when the anchor's window changes size or closes.
    private var windowChanges: NotificationObservation?

    /// A card of `menu` in `window`, at least `least` wide.
    private init(menu: NSMenu, window: NSWindow, least: CGFloat, onClose: @escaping (CloseReason) -> Void) {
        view = MenuCardView(menu: menu, least: least)
        self.window = window
        self.onClose = onClose
    }

    /// The card showing in `window`, if one shows.
    package static func showing(in window: NSWindow?) -> MenuCard? {
        window.flatMap { shown[ObjectIdentifier($0)] }
    }

    /// Shows `menu` as a card from `anchor` (DESIGN C65), at least `least` wide (Slack's 300 pt, or a narrower card of
    /// its own, as its Paragraph menu's 248); `onClose` hears it close. Nil when the anchor has no window or the menu has
    /// no item to show.
    @discardableResult
    package static func show(
        _ menu: NSMenu, from anchor: NSView, placement: Placement = .belowTrailing, least: CGFloat = MenuCard.width,
        onClose: @escaping (CloseReason) -> Void = { _ in }
    ) -> MenuCard? {
        guard let window = FormKit.window(of: anchor), let content = window.contentView, !MenuCardLayout.rows(of: menu).isEmpty else {
            return nil
        }
        // A window check's pick of an item of the menu a press builds takes the menu here, as it does at AppKit's pop-up.
        if MenuBuiltAtPress.offer(menu) != nil {
            return nil
        }
        showing(in: window)?.close(.cancelled)
        let card = MenuCard(menu: menu, window: window, least: least, onClose: onClose)
        card.view.owner = card
        if case .at = placement { card.view.isContextMenu = true }
        content.addSubview(card.view, positioned: .above, relativeTo: nil)
        card.content = content
        card.view.host = content
        card.isShown = true
        card.place(from: anchor, placement: placement)
        card.takeKeyboard()
        card.observe(menu)
        card.windowChanges = NotificationObservation(
            center: .default, names: [NSWindow.willCloseNotification, NSWindow.didResizeNotification], object: window, delivery: .duringPost
        ) { [weak card] in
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
    /// What had the keyboard when the card took it, given it back when the card closes.
    private weak var returnResponder: NSResponder?
    /// Selection and original text length for safely returning focus to a field after menu tracking.
    private var editorSelection: (range: NSRange, length: Int)?

    /// A field reclaiming the keyboard from a transient menu isn't a fresh click in the field.
    private(set) static weak var restoringFocus: NSResponder?

    /// Takes the window's keyboard, remembering the field or view that had it.
    private func takeKeyboard() {
        guard let window else { return }
        let current = window.firstResponder
        if let editor = current as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            returnResponder = field
            editorSelection = (editor.selectedRange(), editor.string.utf16.count)
        } else {
            returnResponder = current
        }
        window.makeFirstResponder(view)
    }

    /// A key the window was handed while the card shows, wherever its keyboard is: true when it was the card's.
    package func takeKey(_ event: NSEvent) -> Bool {
        isShown && event.type == .keyDown && view.key(event)
    }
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
        let hadKeyboard = window.map { $0.firstResponder === view } ?? false
        isShown = false
        view.closeSubmenu()
        view.leaveInPlaceSubmenu()
        view.removeFromSuperview()
        if hadKeyboard, let window {
            var back = returnResponder
            if let gone = back as? NSView, unsafe gone.window !== window { back = nil }
            let saved = Self.restoringFocus
            Self.restoringFocus = back
            defer { Self.restoringFocus = saved }
            if window.makeFirstResponder(back), let previous = editorSelection,
               let field = back as? NSControl, let editor = field.currentEditor() as? NSTextView,
               editor.string.utf16.count == previous.length, NSMaxRange(previous.range) <= previous.length {
                editor.setSelectedRange(previous.range)
            }
        }
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        observation?.cancel()
        observation = nil
        windowChanges?.cancel()
        windowChanges = nil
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
        // Closing takes a Back row out of a submenu shown in place: the item is found again by itself, not its index.
        let item = menu.items[index]
        close(.chosen)
        let now = menu.index(of: item)
        if now >= 0 {
            menu.performActionForItem(at: now)
        }
    }

    /// Places the card from `anchor`, kept 8 pt inside the window's content as macOS moves a menu that would leave the
    /// screen.
    /// The card opens at the control or point that opened it and flips up where it does not fit below, never over the
    /// title bar; only a card taller than the room under the title bar takes all of it and scrolls (the lead's decision
    /// of 2026-11-24 on the owner's report: the More menu opened at one place for every message).
    private func place(from anchor: NSView, placement: Placement) {
        guard let content, let bounds = placementBounds else {
            return
        }
        let size = view.fittedSize(in: bounds)
        let anchorFrame = content.convert(anchor.bounds, from: anchor)
        let flipped = content.isFlipped
        // The anchor's visual top and bottom edges, and a point `gap` lower on screen.
        let anchorTop = flipped ? anchorFrame.minY : anchorFrame.maxY
        let anchorBottom = flipped ? anchorFrame.maxY : anchorFrame.minY
        let lower = { (y: CGFloat, gap: CGFloat) in flipped ? y + gap : y - gap }
        var origin: NSPoint
        switch placement {
        case .besideLeading:
            let y = MenuCardViewport.openingY(downFrom: anchorTop, upTo: anchorBottom, height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: anchorFrame.minX - size.width, y: y)
        case .belowTrailing:
            let y = MenuCardViewport.openingY(
                downFrom: lower(anchorBottom, 4), upTo: lower(anchorTop, -4), height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: anchorFrame.maxX - size.width, y: y)
        case .flushBelowTrailing:
            let y = MenuCardViewport.openingY(downFrom: anchorBottom, upTo: anchorTop, height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: anchorFrame.maxX - size.width, y: y)
        case .belowLeading:
            let y = MenuCardViewport.openingY(
                downFrom: lower(anchorBottom, 4), upTo: lower(anchorTop, -4), height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: anchorFrame.minX, y: y)
        case .belowGlyph:
            let y = MenuCardViewport.openingY(
                downFrom: lower(anchorBottom, 10), upTo: lower(anchorTop, -10), height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: anchorFrame.minX + 4 - MenuCardLayout.titleInset(of: view.cardMenu), y: y)
        case .besideTrailing:
            let middle = (anchorTop + anchorBottom) / 2
            let y = MenuCardViewport.openingY(downFrom: lower(middle, -6), upTo: lower(middle, 6), height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: anchorFrame.midX + 6, y: y)
        case .besideAvatar:
            let y = MenuCardViewport.openingY(downFrom: anchorTop, upTo: anchorBottom, height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: anchorFrame.maxX + 12, y: y)
        case .besideRail:
            let y = flipped ? min(anchorTop, bounds.maxY - Self.railLift - size.height) : max(anchorTop - size.height, bounds.minY + Self.railLift)
            origin = NSPoint(x: anchorFrame.maxX + Self.railGap, y: y)
        case .aboveLeading(let lead):
            let y = MenuCardViewport.openingY(
                upTo: lower(anchorTop, -4), downFrom: lower(anchorBottom, 4), height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: anchorFrame.minX - lead, y: y)
        case .belowBar(let barInWindow):
            let bar = content.convert(barInWindow, from: nil)
            let barTop = flipped ? bar.minY : bar.maxY
            let barBottom = flipped ? bar.maxY : bar.minY
            let y = MenuCardViewport.openingY(
                downFrom: lower(barBottom, 4), upTo: lower(barTop, -4), height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: anchorFrame.maxX - size.width, y: y)
        case .at(let point):
            let local = content.convert(point, from: nil)
            let y = MenuCardViewport.openingY(downFrom: local.y, upTo: local.y, height: size.height, in: bounds, flipped: flipped)
            origin = NSPoint(x: local.x, y: y)
            if origin.x + size.width > bounds.maxX - MenuCardViewport.margin {
                origin.x = local.x - size.width
            }
        case .fromTitleBar(let point):
            // The content's layout ends at the title bar, so only the card's side is kept inside it.
            let local = content.convert(point, from: nil)
            let x = max(min(local.x, bounds.maxX - MenuCardViewport.margin - size.width), bounds.minX + MenuCardViewport.margin)
            view.frame = NSRect(x: x, y: flipped ? local.y : local.y - size.height, width: size.width, height: size.height)
            return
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
        let size = view.fittedSize(in: bounds)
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
            // A two-finger click can end a tentative scroll without moving the content.
            guard event.phase.intersection([.mayBegin, .cancelled]).isEmpty,
                  event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return nil }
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
            if event.type == .leftMouseDown, event.clickCount == 2 {
                doubleClickTrigger?(event.locationInWindow)
            }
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
    /// The shared card shadow used by the menu and the emoji picker.
    package static func shadow() -> NSShadow { AppKitMenuCardSurface.shadow() }

    /// The title font: Lato 15.
    package static var font: NSFont {
        FabricFont.font(size: 15, weight: .regular, design: .standard)
    }

    /// The key hint and subtitle font: Lato 13.
    package static var hintFont: NSFont {
        FabricFont.font(size: 13, weight: .regular, design: .standard)
    }

    /// Where `menu`'s titles start in its card: after the symbols' column when an item has a symbol, else at the plain
    /// inset, whose leading 24 pt hold a chosen option's check; after the tiles in a menu of tiles.
    package static func titleInset(of menu: NSMenu) -> CGFloat {
        if isTiles(menu) {
            return AppKitMenuCardTiles.titleInset
        }
        return hasSymbols(menu.items) ? AppKitMenuCardSurface.titleInset : AppKitMenuCardSurface.plainTitleInset
    }

    /// Whether any of `items` shows a symbol before its title; an account header's photo is not one.
    package static func hasSymbols(_ items: [NSMenuItem]) -> Bool {
        items.contains { $0.image != nil && !MenuCard.isHeader($0) }
    }

    /// Whether `menu` is a menu of tiles (`MenuCard.tiles`).
    package static func isTiles(_ menu: NSMenu) -> Bool {
        menu.identifier == MenuCard.tiles
    }

    /// The space above `menu`'s first row and below its last: Slack's 12 pt, none in a menu of tiles, whose heading and
    /// rows meet the card's edges.
    package static func padding(of menu: NSMenu) -> CGFloat {
        isTiles(menu) ? 0 : menu.identifier == MenuCard.filters ? AppKitMenuCardSurface.filterPadding : AppKitMenuCardSurface.padding
    }

    /// The rows of `menu` from the card's top: its shown items and separators, a separator never first, last or next to
    /// another. With the card's `width`, an information row (`MenuCard.information`) is as tall as its wrapped words; a
    /// heading (`MenuCard.heading`) is 24 pt. In a menu of tiles the heading is 44 pt, every other item 56 and a
    /// separator its 1 pt line.
    package static func rows(of menu: NSMenu, width: CGFloat? = nil) -> [MenuCardRow] {
        let textWidth = width.map { $0 - titleInset(of: menu) - AppKitMenuCardSurface.trailingInset }
        let tiles = isTiles(menu)
        let separatorHeight = tiles ? AppKitMenuCardTiles.separatorHeight : AppKitMenuCardSurface.separatorHeight
        var rows: [MenuCardRow] = []
        var y = padding(of: menu)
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
            let height: CGFloat =
                if tiles {
                    item.identifier == MenuCard.heading ? AppKitMenuCardTiles.headingHeight : AppKitMenuCardTiles.rowHeight
                } else if item.identifier == MenuCard.information, let textWidth {
                    AppKitMenuCardSurface.informationHeight(
                        title: words(of: item).title, subtitle: item.subtitle, width: textWidth, font: font, hintFont: hintFont)
                } else if item.identifier == MenuCard.heading {
                    AppKitMenuCardSurface.headingHeight
                } else if item.identifier == MenuCard.recent {
                    AppKitMenuCardSurface.recentRowHeight
                } else if item.identifier == MenuCard.workspace {
                    AppKitMenuCardSurface.workspaceHeight
                } else if item.identifier == MenuCard.person {
                    AppKitMenuCardSurface.personHeight(lines: item.subtitle.map { $0.split(separator: "\n").count } ?? 0)
                } else if item.identifier == MenuCard.statusField {
                    AppKitMenuCardSurface.fieldRowHeight
                } else if item.identifier == MenuCard.level, item.subtitle?.isEmpty != false {
                    AppKitMenuCardSurface.rowHeight
                } else if item.identifier == MenuCard.level {
                    AppKitMenuCardSurface.levelSubtitleWraps(item.subtitle, width: width ?? AppKitMenuCardSurface.width, hintFont: hintFont)
                        ? AppKitMenuCardSurface.levelTallRowHeight : AppKitMenuCardSurface.levelRowHeight
                } else {
                    item.subtitle?.isEmpty == false ? AppKitMenuCardSurface.subtitledRowHeight : AppKitMenuCardSurface.rowHeight
                }
            rows.append(MenuCardRow(kind: .item(index), frame: CGRect(x: 0, y: y, width: 0, height: height)))
            y += height
        }
        return rows
    }

    /// The card's height for `rows`, `padding` under the last (`padding(of:)`).
    package static func height(of rows: [MenuCardRow], padding: CGFloat = AppKitMenuCardSurface.padding) -> CGFloat {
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

    /// What a row shows at its trailing edge: the words after a tab in its title, else its key hint; then its badge (an
    /// account's unread count) and a check mark on the chosen item (the window's account), as the system's menu showed
    /// them. A chosen option (`MenuCard.option`) shows its check before its title instead.
    package static func trailing(of item: NSMenuItem) -> String? {
        let badge: String? = item.badge.flatMap { badge in
            if let words = badge.stringValue, !words.isEmpty { return words }
            return badge.itemCount > 0 ? badge.itemCount.formatted() : nil
        }
        let drawsOwnCheck = [MenuCard.option, MenuCard.level, MenuCard.checkbox, MenuCard.picker].contains(item.identifier)
        let check = item.state == .on && !drawsOwnCheck ? "✓" : nil
        let parts = [words(of: item).trailing ?? hint(of: item), badge, check].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "  ")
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

    /// The card's width for `menu`: Slack's 300 pt (a submenu's least 220, or the menu's own `minimumWidth` where that is
    /// more, as Slack's Filter and sort submenu keeps its 300), wider only for a title that would not fit; Slack's 360 pt
    /// for a menu of tiles, whose words end short with an ellipsis instead.
    package static func width(of menu: NSMenu, least: CGFloat) -> CGFloat {
        if isTiles(menu) {
            return max(least, menu.minimumWidth, AppKitMenuCardTiles.width)
        }
        let tiles = isTiles(menu)
        let fixed: Set<NSUserInterfaceItemIdentifier> = [MenuCard.information, MenuCard.person, MenuCard.workspace, MenuCard.statusField, MenuCard.level]
        let widest = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden && !($0.identifier.map(fixed.contains) ?? false) }.map { item -> CGFloat in
            let words = words(of: item)
            let hint = Self.trailing(of: item).map { max(measure($0, font: hintFont), AppKitMenuCardSurface.hintBoxWidth) + 12 } ?? 0
            let tail = hint + (MenuCard.showsArrow(item) ? AppKitMenuCardSurface.submenuArrowSlot : 0)
            let title = measure(words.title, font: item.identifier == MenuCard.heading ? hintFont : font)
            let leading =
                tiles ? AppKitMenuCardTiles.titleInset
                : AppKitMenuCardSurface.titleLeading(hasImage: item.image != nil && item.identifier != MenuCard.heading, indent: item.indentationLevel)
            return leading + title + tail + AppKitMenuCardSurface.trailingInset
        }.max() ?? 0
        return max(least, menu.minimumWidth, ceil(widest))
    }

    /// The width of `text` in `font`.
    static func measure(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// The card's view: draws the rows of its menu and handles the pointer and the keyboard.
@MainActor
package final class MenuCardView: FlippedProgrammaticView {
    /// The menu shown.
    package private(set) var cardMenu: NSMenu
    /// While a submenu shows in this card's place (no room beside it): the menu it replaced, the row it opened from, and
    /// the Back row and separator put at the submenu's top, which go when the card goes back or closes.
    private var inPlace: (parent: NSMenu, index: Int, added: [NSMenuItem])?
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
    /// A short diagonal across neighbouring rows can be the direct path into an open submenu.
    private var lastPointer: CGPoint?
    /// Identity of one pending move across rows toward an open submenu.
    private final class Passage {}
    /// The only delayed row change still eligible to replace the submenu.
    private var pendingHover: Passage?
    /// Schedules the short grace period for reaching a submenu, replaceable for deterministic tests.
    var scheduleHover: (TimeInterval, @escaping @MainActor () -> Void) -> Void = HoverDelay.schedule
    /// A secondary click can open a menu without making its window key.
    fileprivate var isContextMenu = false
    /// A prefix moves the highlight and never fires a menu action.
    private var typedPrefix = ""
    /// Time of the last character to distinguish a continuing prefix from a new search.
    private var lastTyped: TimeInterval = 0
    /// The rows' accessibility elements.
    private var elements: [MenuCardElement] = []

    /// The offset of the first list row, measured from the top of the flipped card.
    private var scrollOffset: CGFloat = 0
    /// The pinned separator or action in the unscrolled list.
    private var pinnedStart: CGFloat?
    /// Where the Back row and its separator end while a submenu is shown in place: they stay at the card's top.
    private var pinnedHead: CGFloat?
    /// The same viewport drives drawing, selection and accessibility.
    private var viewport: MenuCardViewport {
        MenuCardViewport(
            bounds: bounds, listHeight: listHeight, pinnedStart: pinnedStart, pinnedHead: pinnedHead, rowTops: rows.map(\.frame.minY))
    }
    /// The height of the whole list with its padding.
    private var listHeight: CGFloat {
        MenuCardLayout.height(of: rows, padding: MenuCardLayout.padding(of: cardMenu))
    }

    /// A card of `menu`.
    package init(menu: NSMenu, least: CGFloat = AppKitMenuCardSurface.width) {
        cardMenu = menu
        self.least = least
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("fabric.menu-card")
        AppKitMenuCardSurface.install(on: self, radius: MenuCardLayout.isTiles(menu) ? AppKitMenuCardTiles.cornerRadius : AppKitMenuCardSurface.cornerRadius)
        setAccessibilityElement(true)
        setAccessibilityRole(.menu)
        reload()
    }

    /// The least width of this card.
    private let least: CGFloat
    /// The card's fill: Slack's menu card's, or a select list's.
    package var fillRole: ColourRole = .menuCardFill {
        didSet { needsDisplay = true }
    }
    /// The highlighted row's band: Slack's menu card's, or a select list's.
    package var highlightRole: ColourRole = .menuCardHighlight {
        didSet { needsDisplay = true }
    }

    /// The card's size within `bounds`: its own where it fits, else as tall as `bounds` allows with the list's visible
    /// part ending between two rows, so a scrolling card never ends in part of a row.
    package func fittedSize(in bounds: CGRect) -> CGSize {
        let natural = fittingSize
        let fitted = MenuCardViewport.fittedSize(natural, in: bounds)
        let pinnedHeight = pinnedStart.map { listHeight - $0 } ?? 0
        let bottoms = rows.filter { row in pinnedStart.map { row.frame.minY < $0 } ?? true }.map(\.frame.maxY)
        return CGSize(
            width: fitted.width,
            height: MenuCardViewport.snappedHeight(fitted.height, natural: natural.height, rowBottoms: bottoms, pinnedHeight: pinnedHeight))
    }

    /// The card's size for its rows.
    package override var fittingSize: NSSize {
        NSSize(width: MenuCardLayout.width(of: cardMenu, least: least), height: listHeight)
    }

    /// Reads the menu's items again.
    package func reload() {
        rows = MenuCardLayout.rows(of: cardMenu, width: MenuCardLayout.width(of: cardMenu, least: least))
        pinnedStart = nil
        pinnedHead = nil
        if inPlace != nil, rows.count > 1, rows[0].kind == .item(0), rows[1].kind == .separator {
            pinnedHead = rows[1].frame.maxY
        }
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

    /// Passes native menu entries and the current viewport to the kit's C65 surface, in Slack's menu inks: titles in
    /// `menuCardText`, hints and subtitles in `menuCardMeta`, headings and submenu arrows in `menuCardHeading` and the
    /// chosen option in `link` after Slack's check, drawn at 0.8 as Slack draws its 20-unit check in a 16 px box; the
    /// arrow at 0.75, as Slack draws it in a 15 px one. A menu of tiles draws as Slack's Create menu: its heading in
    /// Lato Black 15 and `menuCardText`, titles in Lato Bold 15 and lines in Lato 13, both in `createMenuText`, hints in
    /// `menuCardMeta`, and a lit row under `createMenuWash`.
    package override func draw(_ dirtyRect: NSRect) {
        let look = AppKitMenuCardSurface.Look(
            font: MenuCardLayout.font, hintFont: MenuCardLayout.hintFont,
            chevronFont: FabricFont.font(size: 17, weight: .regular, design: .standard),
            fill: FabricColor.color(fillRole), edge: FabricColor.color(.hairline), highlight: FabricColor.color(highlightRole),
            selected: FabricColor.color(.menuCardHighlightText), body: FabricColor.color(.menuCardText), subtle: FabricColor.color(.menuCardMeta),
            destructive: FabricColor.color(.menuCardDestructive), heading: FabricColor.color(.menuCardHeading), chosen: FabricColor.color(.link),
            check: SlackGlyph.menuCheck.image(scale: SlackGlyph.menuCheckScale, label: ""),
            submenuArrow: SlackGlyph.submenuArrow.image(scale: SlackGlyph.submenuArrowScale, label: ""),
            nameFont: FabricFont.font(size: 15, weight: .black, design: .standard), name: FabricColor.color(.bodyText),
            fieldFill: FabricColor.color(.cardBackground), placeholder: FabricColor.color(.menuCardPlaceholder),
            fieldGlyph: IconOutline.statusSmile.image(side: 20), fieldEdge: FabricColor.color(.draftCardEdge),
            fieldEdgeLit: FabricColor.color(.menuCardFieldEdgeLit), presence: FabricColor.color(.directoryPresence),
            workspaceNameFont: FabricFont.font(size: 15, weight: .bold, design: .standard))
        let tiles: AppKitMenuCardTiles.Look? =
            MenuCardLayout.isTiles(cardMenu)
            ? AppKitMenuCardTiles.Look(
                headingFont: FabricFont.font(size: 15, weight: .black, design: .standard), titleFont: FabricFont.font(size: 15, weight: .bold, design: .standard),
                lineFont: MenuCardLayout.hintFont, heading: FabricColor.color(.menuCardText), text: FabricColor.color(.createMenuText),
                hint: FabricColor.color(.menuCardMeta), wash: FabricColor.color(.createMenuWash)) : nil
        let items = cardMenu.items
        AppKitMenuCardSurface.draw(frames: rows.map(\.frame), in: viewport, offset: scrollOffset,
                                   symbols: MenuCardLayout.hasSymbols(items), look: look, tiles: tiles) { row in
            guard case .item(let index) = rows[row].kind else { return nil }
            let item = items[index]
            let words = MenuCardLayout.words(of: item)
            return AppKitMenuCardSurface.Item(
                title: words.title, subtitle: item.subtitle, trailing: MenuCardLayout.trailing(of: item), image: item.image,
                isEnabled: item.isEnabled, isHighlighted: highlighted == index, isDestructive: item.isDrawnAsDestructive,
                hasSubmenu: MenuCard.showsArrow(item), isInformation: item.identifier == MenuCard.information,
                isHeading: item.identifier == MenuCard.heading, isChosen: (item.identifier == MenuCard.option || item.identifier == MenuCard.level) && item.state == .on,
                tile: (item as? MenuCardTileItem)?.tile.resolved(), isPerson: MenuCard.isHeader(item), isWorkspace: item.identifier == MenuCard.workspace,
                isField: item.identifier == MenuCard.statusField, isLevel: item.identifier == MenuCard.level,
                indent: item.indentationLevel, emphasis: item.cardEmphasis, isRecent: item.identifier == MenuCard.recent,
                titleRise: cardMenu.identifier == MenuCard.filters ? AppKitMenuCardSurface.filterTitleRise : 0,
                presence: item.representedObject as? AppKitMenuCardSurface.Presence)
        }
    }

    // MARK: Pointer

    /// Keeps a drag along a menu inside the menu even if the window is movable by its background.
    package override var mouseDownCanMoveWindow: Bool { false }

    /// Allows an enabled, non-destructive context action on the click that activates the window.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        guard rootCard.isContextMenu, let event, let index = item(at: convert(event.locationInWindow, from: nil)) else { return false }
        let item = cardMenu.items[index]
        return item.isEnabled && item.identifier != MenuCard.destructive
    }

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
        typedPrefix = ""
        parentCard?.cancelPassage()
        // The cards overlap by two points. Both tracking areas may receive a move there,
        // but only the frontmost menu owns the highlight.
        if submenuCard?.containsInCards(event.locationInWindow) == true {
            cancelPassage()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if lastPointer == point, pendingHover != nil { return }
        let previous = lastPointer
        cancelPassage()
        defer { lastPointer = point }
        let index = item(at: point)
        if let previous, let submenuCard, index != submenuCard.parentIndex,
           Self.headsIntoSubmenu(from: previous, to: point, submenu: convert(submenuCard.bounds, from: submenuCard)) {
            // If the pointer stops on this row, switch to it. Never delay a press, a key, or
            // a move down the list. Re-hit-test because a live menu may change under the pointer.
            let passage = Passage()
            pendingHover = passage
            scheduleHover(MotionToken.quick.seconds) { [weak self] in
                guard let self, self.pendingHover === passage else { return }
                self.pendingHover = nil
                self.highlight(self.item(at: point), opening: true)
            }
            return
        }
        highlight(index, opening: true)
    }

    /// Project this movement onto the near edge of the child, which can open on either side
    /// and can be shifted up to fit a short window. Allow a little imprecision at its corners.
    private static func headsIntoSubmenu(from start: CGPoint, to end: CGPoint, submenu: CGRect) -> Bool {
        let dx = end.x - start.x
        guard dx != 0 else { return false }
        let edge = submenu.midX > start.x ? submenu.minX : submenu.maxX
        let progress = (edge - start.x) / dx
        guard progress > 0 else { return false }
        let crossing = start.y + (end.y - start.y) * progress
        return crossing >= submenu.minY - 8 && crossing <= submenu.maxY + 8
    }

    /// Invalidates the previous diagonal approach before acting on a new destination.
    private func cancelPassage() {
        lastPointer = nil
        pendingHover = nil
    }

    /// The pointer left: the highlight goes, unless a submenu shows from it.
    package override func mouseExited(with event: NSEvent) {
        cancelPassage()
        if submenuCard == nil {
            highlight(nil, opening: false)
        }
    }

    /// A press chooses the row under the pointer on release.
    package override func mouseDown(with event: NSEvent) {
        guard pendingHover != nil else { return }
        cancelPassage()
        highlight(item(at: convert(event.locationInWindow, from: nil)), opening: true)
    }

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
            openSubmenu(of: enabled, inPlaceWithoutRoom: false)
        } else if submenuCard?.parentIndex != enabled {
            closeSubmenu()
        }
    }

    /// Chooses the item at `index`: a submenu opens; any other enabled item closes every card and runs.
    package func choose(_ index: Int) {
        guard cardMenu.items.indices.contains(index), cardMenu.items[index].isEnabled else {
            return
        }
        if let inPlace, cardMenu.items[index] === inPlace.added.first {
            goBack()
            return
        }
        if cardMenu.items[index].submenu != nil {
            highlight(index, opening: false)
            openSubmenu(of: index, inPlaceWithoutRoom: true)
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
    /// window, before its leading edge where it fits there, never over this card. Where it fits on neither side it
    /// opens in this card's place when chosen (`inPlaceWithoutRoom`), with a Back row first, and not on a hover (the
    /// owner's report of 2026-11-23: Seen by opened over the menu's labels and the rail).
    private func openSubmenu(of index: Int, inPlaceWithoutRoom: Bool) {
        guard let submenu = cardMenu.items[index].submenu, let content = host else {
            return
        }
        if submenuCard?.parentIndex == index {
            return
        }
        let bounds = rootCard.owner?.placementBounds ?? content.bounds
        let least = submenu.minimumWidth > 0 ? submenu.minimumWidth : AppKitMenuCardSurface.submenuWidth
        let width = MenuCardLayout.width(of: submenu, least: least)
        guard Self.besideRoom(for: width, beside: frame, in: bounds) != nil else {
            closeSubmenu()
            if inPlaceWithoutRoom {
                showInPlace(index)
            }
            return
        }
        closeSubmenu()
        let card = MenuCardView(menu: submenu, least: least)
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
        let size = card.fittedSize(in: bounds)
        let rowInContent = content.convert(viewport.drawn(row.frame, offset: scrollOffset), from: self)
        guard let x = Self.besideRoom(for: size.width, beside: frame, in: bounds) else {
            closeSubmenu()
            return
        }
        let top = content.isFlipped ? rowInContent.minY - AppKitMenuCardSurface.padding : rowInContent.maxY + AppKitMenuCardSurface.padding - size.height
        let preferred = NSPoint(x: x, y: top)
        card.frame = NSRect(origin: MenuCardViewport.origin(preferred, size: size, in: bounds), size: size)
        card.repositionSubmenu()
    }

    /// The x of a submenu card `width` wide beside a card at `frame`: after its trailing edge where that fits in `bounds`,
    /// else before its leading edge where that fits; nil where neither does without covering the card.
    static func besideRoom(for width: CGFloat, beside frame: CGRect, in bounds: CGRect) -> CGFloat? {
        let after = frame.maxX - AppKitMenuCardSurface.submenuOverlap
        if after + width <= bounds.maxX - MenuCardViewport.margin {
            return after
        }
        let before = frame.minX - width + AppKitMenuCardSurface.submenuOverlap
        return before >= bounds.minX + MenuCardViewport.margin ? before : nil
    }

    /// Shows the submenu of the row at `index` in this card's place, under a Back row that returns to this menu.
    private func showInPlace(_ index: Int) {
        guard inPlace == nil, let submenu = cardMenu.items[index].submenu else {
            return
        }
        closeSubmenu()
        let back = NSMenuItem(title: L10n.menuBack(), action: nil, keyEquivalent: "")
        back.image = FabricSymbol.image(SymbolUse(.chevronLeft, 13.5))
        back.isEnabled = true
        let separator = NSMenuItem.separator()
        submenu.insertItem(back, at: 0)
        submenu.insertItem(separator, at: 1)
        inPlace = (cardMenu, index, [back, separator])
        cardMenu = submenu
        scrollOffset = 0
        highlighted = nil
        highlightedItem = nil
        reload()
        highlight(0, opening: false)
        rootCard.owner?.menuChanged()
    }

    /// Returns from a submenu shown in place to the menu it replaced, its row highlighted.
    private func goBack() {
        guard let shown = inPlace else {
            return
        }
        leaveInPlaceSubmenu()
        reload()
        highlight(shown.index, opening: false)
        rootCard.owner?.menuChanged()
    }

    /// Puts back the menu a submenu shown in place replaced, and takes the Back row out of the submenu.
    func leaveInPlaceSubmenu() {
        guard let shown = inPlace else {
            return
        }
        for item in shown.added {
            let index = cardMenu.index(of: item)
            if index >= 0 {
                cardMenu.removeItem(at: index)
            }
        }
        cardMenu = shown.parent
        inPlace = nil
        scrollOffset = 0
        highlighted = nil
        highlightedItem = nil
    }

    /// Whether rows lie beyond the visible part of the list above and below it, which its fades and knob show (tests).
    package var scrollSigns: (above: Bool, below: Bool) {
        (viewport.hasMoreAbove(at: scrollOffset), viewport.hasMoreBelow(at: scrollOffset))
    }

    /// Whether a submenu shows in this card's place (tests).
    package var showsSubmenuInPlace: Bool {
        inPlace != nil
    }

    /// Closes the open submenu, and its own.
    package func closeSubmenu() {
        cancelPassage()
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

    /// The open card takes the keyboard, as Slack's menus do.
    override package var acceptsFirstResponder: Bool { owner?.isShown == true }

    /// A key sent to the card itself, not through the window's monitor, is handled as the monitor would.
    override package func keyDown(with event: NSEvent) {
        if !key(event) {
            super.keyDown(with: event)
        }
    }

    /// Handles a key while the card shows; true when it was the card's.
    package func key(_ event: NSEvent) -> Bool {
        cancelPassage()
        let back = event.keyCode == 123 || event.keyCode == 53
        if inPlace != nil, back {
            typedPrefix = ""
            goBack()
            return true
        }
        if let submenuCard, submenuCard.highlighted != nil || event.keyCode == 123 {
            if back {
                closeSubmenu()
                return true
            }
            return submenuCard.key(event)
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let typed = (event.charactersIgnoringModifiers ?? "").lowercased()
        let now = event.timestamp
        let plain = modifiers.isEmpty || modifiers == .shift
        let letter = typed.first.map { $0.isLetter || $0.isNumber } == true
        if !plain || now - lastTyped > 0.75 { typedPrefix = "" }
        if !typedPrefix.isEmpty, event.keyCode == 51 {
            typedPrefix.removeLast()
            lastTyped = now
            return true
        }
        if !letter && typed != " " { typedPrefix = "" }
        switch event.keyCode {
        case 53:  // Escape
            rootCard.owner?.close(.cancelled)
            return true
        case 115, 119: // Home, End
            highlight(event.keyCode == 115 ? enabledItems.first : enabledItems.last, opening: false)
            return true
        case 116, 121: // Page Up, Page Down
            movePage(down: event.keyCode == 121)
            return true
        case 125, 126:  // ↓, ↑
            let items = enabledItems
            guard !items.isEmpty else {
                return true
            }
            if modifiers == .command {
                highlight(event.keyCode == 125 ? items.last : items.first, opening: false)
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
        let deleteKey = event.keyCode == 51 || event.keyCode == 117
        // A letter can itself be a command. Once a title match has begun, the remaining
        // letters only refine the selection, even if one is another item's shortcut.
        if !typedPrefix.isEmpty {
            selectPrefix(typed, at: now)
            return true
        }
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
            if plain && letter {
                selectPrefix(typed, at: now)
                return true
            }
            return modifiers.isEmpty
        }
        choose(match)
        return true
    }

    /// Highlights a matching command by name without executing it.
    private func selectPrefix(_ typed: String, at time: TimeInterval) {
        let search = typedPrefix + typed
        let items = enabledItems
        func matches(_ index: Int, _ prefix: String) -> Bool {
            cardMenu.items[index].title.range(of: prefix, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
        if let index = items.first(where: { matches($0, search) }) {
            typedPrefix = search
            highlight(index, opening: false)
        } else if typedPrefix == typed, let highlighted, let current = items.firstIndex(of: highlighted) {
            let following = items.dropFirst(current + 1) + items.prefix(current + 1)
            if let index = following.first(where: { matches($0, typed) }) {
                highlight(index, opening: false)
            }
        }
        lastTyped = time
    }

    /// One page of actionable rows, keeping one row in common between successive pages.
    private func movePage(down: Bool) {
        let items = enabledItems
        guard !items.isEmpty else { return }
        let viewport = viewport
        let visible: [Int] = rows.compactMap { row in
            guard case .item(let index) = row.kind, cardMenu.items[index].isEnabled,
                  !viewport.visible(row.frame, offset: scrollOffset).isEmpty else { return nil }
            return index
        }
        guard let highlighted, let current = items.firstIndex(of: highlighted) else {
            highlight(down ? visible.last : visible.first, opening: false)
            return
        }
        let step = max(1, visible.count - 1)
        let next = min(items.count - 1, max(0, current + (down ? step : -step)))
        highlight(items[next], opening: false)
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
    /// Read the current frame and invoke the row on the main actor, without keeping a dismissed card alive.
    private let screenFrame: @MainActor () -> NSRect
    /// A press after the card is gone has no target.
    private let press: @MainActor () -> Bool
    /// The item's index in the card's menu.
    let index: Int

    /// The element of the item at `index` of `card`, titled `label`.
    @MainActor
    init(card: MenuCardView, index: Int, label: String, enabled: Bool) {
        self.index = index
        screenFrame = { [weak card] in
            ViewDrawnFrame.onScreen(card?.drawnFrame(ofItem: index) ?? .zero, of: card)
        }
        press = { [weak card] in
            guard let card else { return false }
            card.choose(index)
            return true
        }
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(label)
        setAccessibilityEnabled(enabled)
        setAccessibilityParent(card)
    }

    /// Where the card draws the item's row now, on the screen.
    package override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated(screenFrame)
    }

    /// Pressing the row chooses it.
    package override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated(press)
    }
}
