package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricRuntime
internal import FabricStrings

/// Where the keyboard is in the new suggestions panel: nowhere, on a quick-filter chip, or on a selectable row.
nonisolated package enum SearchPanelSelection: Sendable, Hashable {
    /// Nothing selected (the focused, empty panel before an arrow).
    case none
    /// The chip at this place of the quick-filter row.
    case chip(Int)
    /// The selectable row at this place.
    case row(Int)
}

/// The suggestions panel of the owner's order on search ([C63], DESIGN.md 3.6.8.2), beside today's
/// `SearchSuggestionsView` until the lead switches: the same geometry and surface (a view over the window's content, 6 pt
/// under the field, at least 560 pt wide, up to 480 pt tall, radius 12, `floatingPillOpaque` with a `hairline` edge),
/// drawing `SearchPanelContent`: the quick-filter chips, section headers (Recent Searches with Clear), 32 pt rows, 52 pt
/// message rows, one-line notices and the key-hint footer.
///
/// The panel never becomes key: the field keeps focus and its `doCommand(by:)` moves the selection. The pointer selects
/// the row under it (`HoverTracker`), which opens and sends nothing; only a click acts. No part of the panel takes the
/// first click that only brings Fabric forward: every part is a plain view, which AppKit gives that click to the window
/// alone.
package final class SearchPanelView: NSView {
    /// Where people's photos come from: the account's, the sidebar's source; set by the window.
    package weak var avatars: (any RoomAvatarImages)?
    /// A row's height.
    package static let rowHeight: CGFloat = 32
    /// A message row's height: a 60 pt card and 3 pt above and below it.
    package static let messageRowHeight: CGFloat = 66
    /// A section header's height.
    package static let headerHeight: CGFloat = 24
    /// The quick-filter row's height: 28 pt chips with 8 pt above and below (Slack's, measured on `search/008`).
    package static let chipRowHeight: CGFloat = 44
    /// The panel's width where the window has room: Slack's, about 720 pt (`search/008`).
    package static let preferredWidth: CGFloat = 720
    /// The footer's height.
    package static let footerHeight: CGFloat = 28

    /// What the panel shows.
    package private(set) var content = SearchPanelContent.hidden
    /// Where the keyboard is.
    package private(set) var selection = SearchPanelSelection.none
    /// Called when a selectable row is clicked, with its index.
    package var rowClicked: (Int) -> Void = { _ in }
    /// Called when a chip is clicked.
    package var chipClicked: (SearchQuickFilter) -> Void = { _ in }
    /// Called when a recent search's cross is clicked.
    package var removeRecent: (String) -> Void = { _ in }
    /// Called when Recent Searches' Clear is clicked.
    package var clearRecents: () -> Void = {}
    /// Names a value as the panel draws it.
    package var label: (SearchValueOffer) -> String = { SearchPanelWords.value($0) }
    /// The query as its conversation names are shown, including queries saved earlier.
    var displayQuery: (String) -> String = { SearchConversationQuery($0, conversation: { _ in nil }).shown }
    /// The room to draw beside the query, when one conversation is named.
    var queryConversation: (String) -> SearchConversation? = { _ in nil }

    /// Updates query rows when a selected room's name arrives.
    func refreshQueryNames() {
        for view in rowViews {
            view.refreshQueryName()
        }
    }
    /// The panel's hover: the row under the pointer.
    package let hover: HoverTracker<SuggestionHoverTarget>
    /// The pointer's shape over the panel: the pointing hand over a row or a chip.
    package let pointerCursor = PointerCursor()

    /// The rounded, opaque surface.
    private let surface = FlippedClearView()
    /// Scrolls the rows past 480 pt.
    private let scroller = NSScrollView()
    /// The rows' container.
    private let rowsView = FlippedClearView()
    /// Every part stacked in the scroller, top to bottom.
    private var parts: [NSView] = []
    /// The chips' row, while it shows.
    package private(set) var chipRow: SearchPanelChipRow?
    /// The selectable rows' views, in order.
    package private(set) var rowViews: [SearchPanelRowView] = []
    /// The section headers, in order.
    package private(set) var headerViews: [SearchPanelHeaderView] = []
    /// The notices, in order.
    package private(set) var noticeViews: [SearchPanelNoticeView] = []
    /// The footer.
    package let footer = SearchPanelFooterView()
    /// The height of the first row, where the toolbar's field sits while it is the panel's first row (Slack's field and
    /// panel are one surface, `search/005` to `search/008`); 0 when the panel hangs under the field.
    package var fieldRowHeight: CGFloat = 0 {
        didSet {
            fieldRule.isHidden = fieldRowHeight == 0
            needsLayout = true
        }
    }
    /// The hairline under the field's row.
    private let fieldRule = NSView()
    /// Whether rows were just rebuilt under a resting pointer, which keep the keyboard's selection.
    private var rebuilding = false
    /// Follows the rows' scrolling.
    private var scrollObservation: NotificationObservation?

    /// An empty panel whose hover counts on `clock`.
    package init(clock: any InstantClock = TimeSourceInstantClock(.system)) {
        hover = HoverTracker(container: .searchSuggestions, clock: clock)
        super.init(frame: CGRect(x: 0, y: 0, width: SearchSuggestionsView.minimumWidth, height: 100))
        identifier = SearchIdentifier.suggestions
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowOpacity = 0.5
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        surface.wantsLayer = true
        surface.layer?.cornerRadius = SearchSuggestionsView.radius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.borderWidth = 1
        surface.layer?.masksToBounds = true
        addSubview(surface)
        scroller.drawsBackground = false
        scroller.contentView.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.documentView = rowsView
        surface.addSubview(scroller)
        surface.addSubview(footer)
        fieldRule.wantsLayer = true
        fieldRule.isHidden = true
        surface.addSubview(fieldRule)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(L10n.searchSuggestionsLabel())
        refreshColours()
        hover.element = { [weak self] point in self?.hoverTarget(at: point) }
        hover.elementKind = { target in
            switch target {
            case .none: .none
            case .row: .row
            case .photo: .fileItem
            }
        }
        hover.changed = { [weak self] _, target in self?.hoverChanged(to: target) }
        scroller.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroller.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.hover.recompute(.scroll)
        }
    }

    /// Panels are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Where the scrolled parts start: under the field's row and its hairline, if the field is the first row.
    private var partsTop: CGFloat {
        fieldRowHeight > 0 ? fieldRowHeight + 1 : 0
    }

    /// The scrolled parts' top inset: none under the chips, which carry their own, else 6 pt.
    private var partsInset: CGFloat {
        chipRow == nil ? 6 : 0
    }

    /// The scrolled parts' height with their insets at the panel's `width`: the quick filters wrap onto more lines in a
    /// narrow panel.
    private func partsHeight(width: CGFloat) -> CGFloat {
        parts.reduce(partsInset) { total, part in
            total + ((part as? SearchPanelChipRow)?.height(forWidth: width) ?? part.frame.height)
        } + 6
    }

    /// The panel's height at `width`: the field's row, its parts up to 480 pt, and the footer.
    package func contentHeight(width: CGFloat) -> CGFloat {
        partsTop + min(partsHeight(width: width), SearchSuggestionsView.maximumHeight) + (content.footer ? Self.footerHeight : 0)
    }

    /// The panel's height at its own width.
    package var contentHeight: CGFloat {
        contentHeight(width: bounds.width)
    }

    /// The narrowest the panel may be for what it shows: the quick-filter row in one line (Slack's panel is about 720 pt
    /// wide, `search/008`; 3.6.8.2's 560 pt minimum leaves its six chips clipped).
    package var neededWidth: CGFloat {
        max(Self.preferredWidth, chipRow?.neededWidth ?? 0)
    }

    /// Shows `content` with `selection`. A row, header, notice or chip row that stays (by its key: the conversation, the
    /// person, the message, the header) keeps its view and its place, and is drawn again only when what it shows changed,
    /// so typing a letter never blanks or redraws what stays (the owner's report of 2026-11-18: the panel flickered with
    /// every letter).
    package func show(_ content: SearchPanelContent, selection: SearchPanelSelection) {
        self.content = content
        var keptRows = Dictionary(rowViews.map { (SearchPanelRowView.key(of: $0.row), $0) }, uniquingKeysWith: { first, _ in first })
        var keptHeaders = Dictionary(headerViews.map { ($0.header, $0) }, uniquingKeysWith: { first, _ in first })
        var keptNotices = Dictionary(noticeViews.map { ($0.notice, $0) }, uniquingKeysWith: { first, _ in first })
        let keptChips = chipRow
        var next: [NSView] = []
        rowViews = []
        headerViews = []
        noticeViews = []
        chipRow = nil
        footer.isHidden = !content.footer
        guard !content.isHidden else {
            place(next)
            isHidden = true
            self.selection = .none
            rebuilt()
            return
        }
        if !content.chips.isEmpty {
            let row = keptChips.flatMap { $0.chips == content.chips ? $0 : nil } ?? SearchPanelChipRow(chips: content.chips)
            row.clicked = { [weak self] chip in self?.chipClicked(chip) }
            chipRow = row
            next.append(row)
        }
        for section in content.sections {
            if let header = section.header {
                let view = keptHeaders.removeValue(forKey: header) ?? SearchPanelHeaderView(header)
                view.clear = { [weak self] in self?.clearRecents() }
                headerViews.append(view)
                next.append(view)
            }
            if let notice = section.notice {
                let view = keptNotices.removeValue(forKey: notice) ?? SearchPanelNoticeView(notice)
                noticeViews.append(view)
                next.append(view)
            }
            for row in section.rows {
                let index = rowViews.count
                let view = keptRows.removeValue(forKey: SearchPanelRowView.key(of: row))
                    ?? SearchPanelRowView(row, label: label, avatars: avatars, displayQuery: displayQuery, queryConversation: queryConversation)
                view.show(row)
                view.pressed = { [weak self] in self?.rowClicked(index) }
                view.removePressed = { [weak self] in
                    if case .recentSearch(let query) = row {
                        self?.removeRecent(query)
                    }
                }
                rowViews.append(view)
                next.append(view)
            }
        }
        place(next)
        isHidden = false
        select(selection)
        needsLayout = true
        layoutSubtreeIfNeeded()
        rebuilt()
    }

    /// Moves the keyboard to `selection`, kept within what shows.
    package func select(_ selection: SearchPanelSelection) {
        let kept: SearchPanelSelection =
            switch selection {
            case .chip(let index) where content.chips.indices.contains(index): selection
            case .row(let index) where rowViews.indices.contains(index): selection
            case .none, .chip, .row: .none
            }
        self.selection = kept
        for (offset, view) in rowViews.enumerated() {
            view.selected = kept == .row(offset)
        }
        if case .chip(let index) = kept {
            chipRow?.selected = index
        } else {
            chipRow?.selected = nil
        }
        if case .row(let index) = kept {
            scrollToVisible(rowViews[index])
        }
    }

    /// Scrolls `view` into the visible rows.
    private func scrollToVisible(_ view: NSView) {
        guard scroller.documentVisibleRect.height > 0, !scroller.documentVisibleRect.contains(view.frame) else {
            return
        }
        view.scrollToVisible(view.bounds)
    }

    /// Decides the hover again for rows just built under a pointer that may not have moved, keeping the keyboard's
    /// selection.
    private func rebuilt() {
        rebuilding = true
        hover.recompute(.layout)
        rebuilding = false
    }

    /// The row or chip at `point` (window coordinates).
    private func hoverTarget(at point: CGPoint) -> SuggestionHoverTarget? {
        switch rowsView.windowHit(at: point) {
        case .view(let hit):
            guard hit.isDescendant(of: rowsView) else {
                return nil
            }
        case .nothing:
            return nil
        case .outsideWindow:
            break
        }
        if let row = rowViews.first(where: { $0.bounds.contains($0.convert(point, from: nil)) }) {
            return .row(ObjectIdentifier(row))
        }
        if let chipRow, let chip = chipRow.chipViews.first(where: { $0.bounds.contains($0.convert(point, from: nil)) }) {
            return .row(ObjectIdentifier(chip))
        }
        return nil
    }

    /// The hover moved to `target`: the hand over a row or a chip, and a row the pointer came over becomes the selected
    /// row (unless rows were just rebuilt under a resting pointer). Nothing opens.
    private func hoverChanged(to target: SuggestionHoverTarget?) {
        if target == nil {
            pointerCursor.leave()
        } else {
            pointerCursor.follow(.pointingHand)
        }
        guard !rebuilding, case .row(let id) = target else {
            return
        }
        if let index = rowViews.firstIndex(where: { ObjectIdentifier($0) == id }) {
            select(.row(index))
        } else if let index = chipRow?.chipViews.firstIndex(where: { ObjectIdentifier($0) == id }) {
            select(.chip(index))
        }
    }

    /// Stacks the parts and pins the footer.
    override package func layout() {
        super.layout()
        surface.frame = bounds
        let footerHeight = content.footer ? Self.footerHeight : 0
        fieldRule.frame = CGRect(x: 0, y: fieldRowHeight, width: bounds.width, height: 1)
        scroller.frame = CGRect(x: 0, y: partsTop, width: bounds.width, height: max(bounds.height - footerHeight - partsTop, 0))
        footer.frame = CGRect(x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        layer?.shadowPath = NSBezierPath(roundedRect: bounds, xRadius: SearchSuggestionsView.radius, yRadius: SearchSuggestionsView.radius).cgPath
        let width = scroller.contentSize.width
        rowsView.frame = CGRect(x: 0, y: 0, width: width, height: max(partsHeight(width: width), scroller.contentSize.height))
        var y = partsInset
        for part in parts {
            let height = (part as? SearchPanelChipRow)?.height(forWidth: width) ?? part.frame.height
            part.frame = CGRect(x: 0, y: y, width: width, height: height)
            y += height
        }
        hover.install(on: scroller)
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The surface's fill, edge and shadow.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            surface.layer?.backgroundColor = FabricColor.color(.floatingPillOpaque).cgColor
            surface.layer?.borderColor = FabricColor.color(.hairline).cgColor
            fieldRule.layer?.backgroundColor = FabricColor.color(.hairline).cgColor
            layer?.shadowColor = FabricColor.color(.mediaDim).cgColor
        }
    }

    /// Makes `next` the parts: the parts that went leave, the new ones are added, the ones that stay are not touched.
    private func place(_ next: [NSView]) {
        let staying = Set(next.map(ObjectIdentifier.init))
        for part in parts where !staying.contains(ObjectIdentifier(part)) {
            part.removeFromSuperview()
        }
        let present = Set(parts.map(ObjectIdentifier.init))
        for part in next where !present.contains(ObjectIdentifier(part)) {
            rowsView.addSubview(part)
        }
        parts = next
    }
}

/// The quick-filter row (Q17): 30 pt chips, 12 pt from the leading edge, 6 pt apart, 8 pt above and below; a group of
/// buttons to VoiceOver.
package final class SearchPanelChipRow: NSView {
    /// The chips, in order.
    package let chipViews: [SearchPanelChipView]
    /// The quick filters the chips show, in order.
    var chips: [SearchQuickFilter] {
        chipViews.map(\.chip)
    }
    /// Called when a chip is clicked.
    var clicked: (SearchQuickFilter) -> Void = { _ in }
    /// The chip the keyboard is on.
    var selected: Int? {
        didSet {
            showSelection()
        }
    }

    /// Marks the chip the keyboard is on.
    private func showSelection() {
        for chip in chipViews {
            chip.selected = chipViews.firstIndex { $0 === chip } == selected
        }
    }

    /// A row of `chips`.
    init(chips: [SearchQuickFilter]) {
        chipViews = chips.map(SearchPanelChipView.init)
        super.init(frame: CGRect(x: 0, y: 0, width: SearchSuggestionsView.minimumWidth, height: SearchPanelView.chipRowHeight))
        for chip in chipViews {
            chip.pressed = { [weak self] in self?.clicked(chip.chip) }
            addSubview(chip)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.searchQuickFiltersLabel())
    }

    /// Rows are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The row's width with every chip in one line.
    var neededWidth: CGFloat {
        chipViews.reduce(12) { $0 + $1.fittingWidth + 8 } - 8 + 12
    }

    /// The chips' frames in a row `width` wide: in one line where they fit, else wrapped onto the next line, 8 pt apart.
    func chipFrames(width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 12
        var y: CGFloat = 8
        for chip in chipViews {
            let chipWidth = chip.fittingWidth
            if x > 12, x + chipWidth > width - 12 {
                x = 12
                y += 28 + 8
            }
            frames.append(CGRect(x: x, y: y, width: chipWidth, height: 28))
            x += chipWidth + 8
        }
        return frames
    }

    /// The row's height in a row `width` wide: its lines of chips and 8 pt above and below.
    func height(forWidth width: CGFloat) -> CGFloat {
        (chipFrames(width: width).last?.maxY ?? 28) + 8
    }

    /// Places the chips.
    override package func layout() {
        super.layout()
        for (chip, frame) in zip(chipViews, chipFrames(width: bounds.width)) {
            chip.frame = frame
        }
    }
}

/// One quick-filter chip as Slack draws it (`search/008`): 28 pt tall, a 12 pt symbol, 6 pt, the words in 12.5 pt
/// regular, on a 1 pt `hairline` outline, radius 6; "More" is a 28 pt square with `plus`. The keyboard's chip is the
/// selected bar's blue with white ink.
package final class SearchPanelChipView: NSView {
    /// The chip.
    package let chip: SearchQuickFilter
    /// The symbol.
    private let glyph = NSImageView()
    /// The words.
    private let words = searchLabel(FabricFont.font(size: 12.5, weight: .regular, design: .standard))
    /// Called when clicked.
    var pressed: () -> Void = {}
    /// Whether the keyboard is on it.
    var selected = false {
        didSet { refreshColours() }
    }

    /// The chip of `chip`.
    init(_ chip: SearchQuickFilter) {
        self.chip = chip
        super.init(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        glyph.image = FabricSymbol.image(SymbolUse(SearchPanelWords.symbol(of: chip), 12))
        words.stringValue = SearchPanelWords.chip(chip)
        words.isHidden = chip == .more
        addSubview(glyph)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(chip == .more ? L10n.searchQuickMore() : SearchPanelWords.chip(chip))
        toolTip = chip == .more ? L10n.searchQuickMore() : nil
        refreshColours()
    }

    /// Chips are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The width the chip needs.
    var fittingWidth: CGFloat {
        guard chip != .more else {
            return 28
        }
        words.sizeToFit()
        return 10 + 14 + 6 + ceil(words.frame.width) + 10
    }

    /// Places the symbol and the words.
    override package func layout() {
        super.layout()
        if chip == .more {
            glyph.frame = CGRect(x: 7, y: 7, width: 14, height: 14)
            return
        }
        glyph.frame = CGRect(x: 10, y: 7, width: 14, height: 14)
        words.sizeToFit()
        words.frame = CGRect(x: 30, y: ((bounds.height - words.frame.height) / 2).rounded(), width: words.frame.width, height: words.frame.height)
    }

    /// The outline, fill and ink.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = selected ? CGColor.clear : FabricColor.color(.hairline).cgColor
            layer?.backgroundColor = selected ? FabricColor.color(.prefsNavSelected).cgColor : CGColor.clear
            let ink = selected ? FabricColor.color(.prefsNavSelectedText) : FabricColor.color(.bodyText)
            glyph.contentTintColor = ink
            words.textColor = ink
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The words and the symbol are the chip's, not targets of their own.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// A click writes the chip's clause.
    override package func mouseDown(with event: NSEvent) {
        pressed()
    }

    /// An Accessibility press acts as a click does.
    override package func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }
}

/// A section header: 12 pt Semibold `metaText`, 24 pt tall; Recent Searches has "Clear" trailing in 12 pt Semibold `link`.
package final class SearchPanelHeaderView: NSView {
    /// The header.
    package let header: SearchPanelHeader
    /// The title.
    private let title = searchLabel(FabricFont.font(size: 12, weight: .semibold, design: .standard))
    /// "Clear", for Recent Searches.
    package let clearLink: SearchPanelLinkView?
    /// Called when Clear is clicked.
    var clear: () -> Void = {}

    /// The header of `header`.
    init(_ header: SearchPanelHeader) {
        self.header = header
        clearLink = header == .recentSearches ? SearchPanelLinkView(title: L10n.searchClearRecentSearches()) : nil
        super.init(frame: CGRect(x: 0, y: 0, width: SearchSuggestionsView.minimumWidth, height: SearchPanelView.headerHeight))
        title.stringValue = SearchPanelWords.header(header)
        addSubview(title)
        if let clearLink {
            clearLink.pressed = { [weak self] in self?.clear() }
            addSubview(clearLink)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(title.stringValue)
        refreshColours()
    }

    /// Headers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Places the title and Clear.
    override package func layout() {
        super.layout()
        title.frame = CGRect(x: 12, y: 5, width: max(bounds.width / 2, 0), height: 16)
        if let clearLink {
            let size = clearLink.fittingSize
            clearLink.frame = CGRect(x: bounds.width - 12 - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        }
    }

    /// The title's ink.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            title.textColor = FabricColor.color(.metaText)
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }
}

/// A link of the panel ("Clear"): 12 pt Semibold `link`, a plain view, so the first click that only brings Fabric
/// forward never clears anything.
package final class SearchPanelLinkView: NSView {
    /// The words.
    private let words = searchLabel(FabricFont.font(size: 12, weight: .semibold, design: .standard))
    /// Called when clicked.
    var pressed: () -> Void = {}

    /// A link reading `title`.
    init(title: String) {
        super.init(frame: .zero)
        words.stringValue = title
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.link)
        setAccessibilityLabel(title)
        refreshColours()
    }

    /// Links are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The words' size.
    override package var fittingSize: NSSize {
        words.sizeToFit()
        return words.frame.size
    }

    /// Places the words.
    override package func layout() {
        super.layout()
        words.frame = bounds
    }

    /// The link's ink.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            words.textColor = FabricColor.color(.link)
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The words are the link's.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The hand over the link.
    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    /// A click acts.
    override package func mouseDown(with event: NSEvent) {
        pressed()
    }

    /// An Accessibility press acts as a click does.
    override package func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }
}

/// A one-line notice (S7, S8, S9): `exclamationmark.circle` and the sentence in `metaText`, never selectable.
package final class SearchPanelNoticeView: NSView {
    /// The notice.
    package let notice: SearchPanelNotice
    /// The symbol.
    private let glyph = NSImageView()
    /// The sentence.
    package let words = searchLabel(FabricFont.font(size: 13.5, weight: .regular, design: .standard))

    /// The view of `notice`.
    init(_ notice: SearchPanelNotice) {
        self.notice = notice
        super.init(frame: CGRect(x: 0, y: 0, width: SearchSuggestionsView.minimumWidth, height: SearchPanelView.rowHeight))
        glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkCircle, 13))
        words.stringValue = SearchPanelWords.notice(notice)
        addSubview(glyph)
        addSubview(words)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(words.stringValue)
        refreshColours()
    }

    /// Notices are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Places the symbol and the sentence.
    override package func layout() {
        super.layout()
        glyph.frame = CGRect(x: 14, y: bounds.height / 2 - 8, width: 16, height: 16)
        words.frame = CGRect(x: 42, y: bounds.height / 2 - 9, width: max(bounds.width - 54, 0), height: 18)
    }

    /// The ink.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            glyph.contentTintColor = FabricColor.color(.metaText)
            words.textColor = FabricColor.color(.metaText)
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }
}

/// The key-hint footer, 28 pt: `↑` `↓` "Select", `↩` "Open", `⇥` "Complete", each key a 16 pt `tileFill` keycap with 11
/// pt Semibold `metaText`, the words 11.5 pt `metaText`, over a `hairline` rule.
package final class SearchPanelFooterView: NSView {
    /// The keycaps and words, in order.
    private var parts: [(caps: [NSTextField], words: NSTextField)] = []
    /// The rule along the top.
    private let rule = NSView()

    /// A footer.
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: SearchSuggestionsView.minimumWidth, height: SearchPanelView.footerHeight))
        wantsLayer = true
        rule.wantsLayer = true
        addSubview(rule)
        let hints: [([String], String)] = [(["↑", "↓"], L10n.searchHintSelect()), (["↩"], L10n.searchHintOpen()), (["⇥"], L10n.searchHintComplete())]
        for (keys, text) in hints {
            let caps = keys.map { key -> NSTextField in
                let cap = searchLabel(FabricFont.font(size: 11, weight: .semibold, design: .standard))
                cap.stringValue = key
                cap.alignment = .center
                cap.wantsLayer = true
                cap.layer?.cornerRadius = 4
                addSubview(cap)
                return cap
            }
            let words = searchLabel(FabricFont.font(size: 11.5, weight: .regular, design: .standard))
            words.stringValue = text
            addSubview(words)
            parts.append((caps, words))
        }
        setAccessibilityElement(false)
        refreshColours()
    }

    /// Footers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The hints' words, in order (tests).
    package var hints: [String] {
        parts.map { ($0.caps.map(\.stringValue) + [$0.words.stringValue]).joined(separator: " ") }
    }

    /// Places the keycaps and words.
    override package func layout() {
        super.layout()
        rule.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        var x: CGFloat = 12
        let y = (bounds.height - 16) / 2
        for (caps, words) in parts {
            for cap in caps {
                cap.frame = CGRect(x: x, y: y, width: 16, height: 16)
                x += 16 + 3
            }
            x += 3
            words.sizeToFit()
            words.frame = CGRect(x: x, y: (bounds.height - words.frame.height) / 2, width: words.frame.width, height: words.frame.height)
            x += words.frame.width + 14
        }
    }

    /// The keycaps', words' and rule's colours.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            rule.layer?.backgroundColor = FabricColor.color(.hairline).cgColor
            for (caps, words) in parts {
                for cap in caps {
                    cap.layer?.backgroundColor = FabricColor.color(.tileFill).cgColor
                    cap.textColor = FabricColor.color(.metaText)
                }
                words.textColor = FabricColor.color(.metaText)
            }
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }
}

/// One selectable row of the new panel: a symbol, a 20 pt avatar or a glyph on a 20 pt tile, the words, and what trails
/// them (a clause, a user ID, a time, or the selected recent search's `xmark`); a message row is 52 pt with a 28 pt
/// avatar, the name in Bold, the context and time in `metaText`, and one line of body with its matches marked.
package final class SearchPanelRowView: NSView {
    /// Where a person's photo comes from (the sidebar's source), so a conversation shows the photo the sidebar shows.
    private weak var avatars: (any RoomAvatarImages)?
    /// The row.
    package private(set) var row: SearchPanelRow
    /// How many times the row's parts were set (tests: a row that stays the same is not drawn again).
    package private(set) var configurationCount = 0
    /// Names a value as the panel draws it.
    private let label: (SearchValueOffer) -> String
    /// The readable query (the row retains its original query for actions).
    private let displayQuery: (String) -> String
    /// The sidebar's facts for the room in a query row.
    private let queryConversation: (String) -> SearchConversation?
    /// The glyph drawn for a named room.
    package private(set) var conversationGlyph: SymbolName?
    /// The picture drawn for a direct conversation.
    package var conversationAvatar: AvatarContent? { showsAvatar ? avatar.content : nil }
    /// The tile behind a glyph.
    private let tile = NSView()
    /// The glyph or symbol.
    private let glyph = NSImageView()
    /// A person's or space's avatar.
    private let avatar: AvatarView
    /// A message's card: Slack's bordered, rounded rectangle around each recent message (`search/008`).
    package let card = NSView()
    /// The words.
    package let words = searchLabel(FabricFont.font(size: 13.5, weight: .regular, design: .standard))
    /// What trails the words: a clause, a user ID, a context.
    package let trailing = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))
    /// A message's time.
    private let time = searchLabel(FabricFont.font(size: 11.5, weight: .regular, design: .standard))
    /// A message's line of body.
    package let body = searchLabel(FabricFont.font(size: 13, weight: .regular, design: .standard))
    /// The selected recent search's cross, which removes it.
    package let remove = SearchPanelCrossView()
    /// The words before colouring.
    private var text = NSAttributedString()
    /// The body before colouring.
    private var bodyText = NSAttributedString()
    /// Whether the glyph sits on a tile.
    private var tiled = false
    /// Whether the leading part is an avatar.
    private var showsAvatar = false
    /// Called when the row is clicked.
    var pressed: () -> Void = {}
    /// Called when the cross is clicked.
    var removePressed: () -> Void = {} {
        didSet {
            remove.pressed = removePressed
        }
    }
    /// Whether the row is selected.
    package var selected = false {
        didSet {
            remove.isHidden = !(selected && isRecentSearch)
            refreshColours()
        }
    }

    /// The row of `row`, values named by `label`.
    init(
        _ row: SearchPanelRow, label: @escaping (SearchValueOffer) -> String, avatars: (any RoomAvatarImages)? = nil,
        displayQuery: @escaping (String) -> String = { SearchConversationQuery($0, conversation: { _ in nil }).shown },
        queryConversation: @escaping (String) -> SearchConversation? = { _ in nil }
    ) {
        self.avatars = avatars
        self.row = row
        self.label = label
        self.displayQuery = displayQuery
        self.queryConversation = queryConversation
        let isMessage = if case .message = row { true } else { false }
        avatar = AvatarView(side: isMessage ? 32 : 20, surface: .card)
        super.init(frame: CGRect(x: 0, y: 0, width: SearchSuggestionsView.minimumWidth, height: isMessage ? SearchPanelView.messageRowHeight : SearchPanelView.rowHeight))
        wantsLayer = true
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 5
        remove.image = FabricSymbol.image(SymbolUse(.xmark, 12))
        remove.isHidden = true
        remove.setAccessibilityElement(true)
        remove.setVoiceOverRole(.button)
        remove.setVoiceOverLabel(L10n.searchRemoveRecentSearch())
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.cornerCurve = .continuous
        card.layer?.borderWidth = 1
        card.isHidden = !isMessage
        for view in [card, tile, avatar, glyph, words, trailing, time, body, remove] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        apply()
    }

    /// Rows are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// What keeps a row's view while the text changes: the conversation, the person, the message, the recent search; the
    /// search-for row is one row whatever the text. A message keeps its own key, so a view's height never changes kind.
    package enum Key: Hashable {
        /// "Search for …", whatever the text.
        case query
        /// "Search in …", whatever the text.
        case queryIn
        /// A recent search.
        case recentSearch(String)
        /// A recent conversation.
        case recentConversation(RoomId)
        /// A conversation.
        case conversation(RoomId)
        /// A person.
        case person(UserId)
        /// A message.
        case message(EventId)
        /// Any other row, by itself.
        case other(SearchPanelRow)
    }

    /// The key of `row`.
    package static func key(of row: SearchPanelRow) -> Key {
        switch row {
        case .query: .query
        case .queryIn: .queryIn
        case .recentSearch(let query): .recentSearch(query)
        case .recentConversation(let conversation): .recentConversation(conversation.room)
        case .conversation(let conversation, _): .conversation(conversation.room)
        case .person(let person, _): .person(person.user)
        case .message(let preview): .message(preview.event)
        case .address, .filter, .modifier, .value: .other(row)
        }
    }

    /// Shows `row` in this view: its parts are set again only when it differs from the row shown.
    func show(_ row: SearchPanelRow) {
        guard row != self.row else {
            return
        }
        self.row = row
        apply()
    }

    /// Only these rows use the lookup of a previously stored query.
    func refreshQueryName() {
        switch row {
        case .recentSearch, .query: apply()
        default: break
        }
    }

    /// Sets every part from the row: what a row of another kind set is cleared first.
    private func apply() {
        configurationCount += 1
        tiled = false
        showsAvatar = false
        conversationGlyph = nil
        glyph.image = nil
        text = NSAttributedString()
        bodyText = NSAttributedString()
        trailing.stringValue = ""
        time.stringValue = ""
        configure(label: label)
        tile.isHidden = !tiled
        avatar.isHidden = !showsAvatar
        glyph.isHidden = showsAvatar
        remove.isHidden = !(selected && isRecentSearch)
        setAccessibilityRoleDescription(SearchPanelWords.kind(of: row))
        setAccessibilityLabel(SearchPanelWords.spoken(row, label: label, displayQuery: displayQuery))
        refreshColours()
        needsLayout = true
    }

    /// Whether the row is a recent search.
    private var isRecentSearch: Bool {
        if case .recentSearch = row { true } else { false }
    }

    /// The row's parts.
    private func configure(label: (SearchValueOffer) -> String) {
        let regular = FabricFont.font(size: 13.5, weight: .regular, design: .standard)
        let semibold = FabricFont.font(size: 13.5, weight: .semibold, design: .standard)
        func plain(_ string: String) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: regular])
        }
        switch row {
        case .recentSearch(let query):
            glyph.image = FabricSymbol.image(SymbolUse(.clock, 13))
            if let room = queryConversation(query) { conversationLead(room) }
            text = plain(displayQuery(query))
        case .recentConversation(let conversation):
            conversationLead(conversation)
            text = plain(conversation.name)
        case .conversation(let conversation, let query):
            conversationLead(conversation)
            text = SearchMarking.conversationName(
                conversation, query: query, attributes: [.font: regular], bold: regular, addressColour: FabricColor.color(.metaText))
        case .address(.openLink(let link)):
            glyph.image = FabricSymbol.image(SymbolUse(.link, 14, .semibold))
            text = plain(SearchWords.goTo(link))
        case .address(.openRoom(let alias)):
            glyph.image = FabricSymbol.image(SymbolUse(.number, 14, .semibold))
            text = plain(L10n.searchOpenAddress(address: alias.rawValue))
        case .address(.message(let user)):
            glyph.image = FabricSymbol.image(SymbolUse(.bubbleLeft, 14))
            text = plain(L10n.searchMessagePerson(user: user.rawValue))
        case .query(let query):
            glyph.image = FabricSymbol.image(SymbolUse(.magnifyingglass, 14, .semibold))
            if let room = queryConversation(query) { conversationLead(room) }
            let shown = displayQuery(query)
            text = Self.emphasised(L10n.searchForQuery(query: UserText(shown)), part: shown, regular: regular, bold: semibold)
        case .queryIn(_, let open):
            conversationLead(open.conversation.conversation)
            let name = SearchWords.conversationName(open.conversation.conversation)
            text = Self.emphasised(L10n.searchInConversation(conversation: UserText(name)), part: name, regular: regular, bold: semibold)
            trailing.stringValue = "in:\(name)"
        case .filter(let offer):
            switch offer {
            case .from(let person):
                glyph.image = FabricSymbol.image(SymbolUse(.personFill, 13))
                text = plain(L10n.searchFilterFromPerson(person: UserText(person.name)))
                trailing.stringValue = offer.clause
            case .inConversation(let conversation):
                conversationLead(conversation.conversation)
                let name = SearchWords.conversationName(conversation.conversation)
                text = plain(L10n.searchFilterInConversation(conversation: UserText(name)))
                trailing.stringValue = "in:\(name)"
            }
        case .person(let person, let query):
            showsAvatar = true
            avatar.show(.defaultAvatar(userID: person.user), photo: person.photo, from: avatars)
            text = SearchMarking.marked(person.name, marks: [query], attributes: [.font: semibold], bold: semibold)
            trailing.stringValue = person.user.rawValue
        case .message(let preview):
            showsAvatar = true
            if let user = preview.sender.user {
                avatar.show(.defaultAvatar(userID: user), photo: preview.sender.photo, from: avatars)
            }
            text = NSAttributedString(string: preview.sender.name, attributes: [.font: FabricFont.font(size: 13.5, weight: .bold, design: .standard)])
            trailing.stringValue = SearchPanelWords.context(preview.context)
            time.stringValue = preview.time
            let font = FabricFont.font(size: 13, weight: .regular, design: .standard)
            bodyText = SearchMarking.marked(Self.line(of: preview.body, marks: preview.marks), marks: preview.marks, attributes: [.font: font], bold: font)
        case .modifier(let modifier):
            glyph.image = FabricSymbol.image(SymbolUse(SearchPanelWords.symbol(of: modifier), 13))
            text = plain(SearchPanelWords.meaning(of: modifier))
            trailing.stringValue = modifier.syntax
        case .value(let modifier, let offer):
            switch offer {
            case .person(let person):
                showsAvatar = true
                avatar.show(.defaultAvatar(userID: person.user), photo: person.photo, from: avatars)
                text = NSAttributedString(string: person.name, attributes: [.font: semibold])
                trailing.stringValue = person.user.rawValue
            case .conversation(let conversation):
                conversationLead(conversation.conversation)
                text = plain(conversation.conversation.name)
            case .me, .date, .fixed:
                glyph.image = FabricSymbol.image(SymbolUse(SearchPanelWords.symbol(of: modifier), 13))
                text = plain(label(offer))
            }
        }
    }

    /// A conversation's leading part: its `number` or `lock` on a tile, or the person's or space's avatar.
    private func conversationLead(_ conversation: SearchConversation) {
        switch conversation.mark {
        case .publicRoom, .privateRoom:
            tiled = true
            let symbol: SymbolName = conversation.mark == .privateRoom ? .lock : .number
            conversationGlyph = symbol
            glyph.image = FabricSymbol.image(SymbolUse(symbol, 11, .semibold))
        case .person(let user), .group(let user):
            showsAvatar = true
            avatar.show(.defaultAvatar(userID: user), photo: conversation.photo, from: avatars)
        case .personNotKnown:
            showsAvatar = true
            avatar.show(.personNotKnown)
        case .space:
            showsAvatar = true
            avatar.show(.roomMonogram(roomID: conversation.room.rawValue, name: conversation.name))
        }
    }

    /// `text` with `part` in `bold`, the rest in `regular`.
    static func emphasised(_ text: String, part: String, regular: NSFont, bold: NSFont) -> NSAttributedString {
        let shown = NSMutableAttributedString(string: text, attributes: [.font: regular])
        let range = (text as NSString).range(of: part, options: .backwards)
        if range.location != NSNotFound {
            shown.addAttribute(.font, value: bold, range: range)
        }
        return shown
    }

    /// The body's one line, starting near the first match when it would fall far into the line (3.6.8.2 row 6).
    static func line(of body: String, marks: [String]) -> String {
        let flat = body.replacingOccurrences(of: "\n", with: " ")
        let query = marks.joined(separator: " ")
        guard let first = SearchSuggestionRules.matchedRanges(in: flat, query: query).first else {
            return flat
        }
        let offset = flat.distance(from: flat.startIndex, to: first.lowerBound)
        guard offset > 40 else {
            return flat
        }
        let start = flat.index(first.lowerBound, offsetBy: -12, limitedBy: flat.startIndex) ?? flat.startIndex
        return "…" + flat[start...]
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Places the parts.
    override package func layout() {
        super.layout()
        if case .message = row {
            // The card: 12 pt in from the panel's sides, 3 pt from its neighbours; inside it the 32 pt avatar 10 pt in,
            // the name and its context on the first line with the time at the right, the body's line under them.
            let box = bounds.insetBy(dx: 12, dy: 3)
            card.frame = box
            avatar.frame = CGRect(x: box.minX + 10, y: box.minY + (box.height - 32) / 2, width: 32, height: 32)
            let x = box.minX + 52
            time.sizeToFit()
            let timeWidth = ceil(time.frame.width)
            time.frame = CGRect(x: box.maxX - 12 - timeWidth, y: box.minY + 10, width: timeWidth, height: 16)
            words.sizeToFit()
            let nameWidth = min(ceil(words.frame.width), max(box.maxX - x - timeWidth - 24, 0) / 2)
            words.frame = CGRect(x: x, y: box.minY + 9, width: nameWidth, height: 18)
            trailing.frame = CGRect(x: words.frame.maxX + 8, y: box.minY + 11, width: max(time.frame.minX - words.frame.maxX - 16, 0), height: 16)
            body.frame = CGRect(x: x, y: box.minY + 31, width: max(box.maxX - x - 12, 0), height: 18)
            return
        }
        let centre = bounds.height / 2
        let lead = CGRect(x: 12, y: centre - 10, width: 20, height: 20)
        tile.frame = lead
        avatar.frame = lead
        glyph.frame = tiled ? lead.insetBy(dx: 3, dy: 3) : lead.insetBy(dx: 1, dy: 1)
        let x = lead.maxX + 10
        remove.frame = CGRect(x: bounds.width - 12 - 14, y: centre - 7, width: 14, height: 14)
        trailing.sizeToFit()
        let trailingWidth = min(ceil(trailing.frame.width), bounds.width / 3)
        let end = remove.isHidden ? bounds.width - 12 : remove.frame.minX - 8
        words.sizeToFit()
        let wordsWidth = min(ceil(words.frame.width), max(end - x - (trailingWidth > 0 ? trailingWidth + 8 : 0), 0))
        words.frame = CGRect(x: x, y: centre - 9, width: wordsWidth, height: 18)
        switch row {
        case .person, .value(_, .person):
            trailing.frame = CGRect(x: words.frame.maxX + 8, y: centre - 8, width: max(end - words.frame.maxX - 8, 0), height: 16)
        default:
            trailing.alignment = .right
            trailing.frame = CGRect(x: end - trailingWidth, y: centre - 8, width: trailingWidth, height: 16)
        }
    }

    /// The selected bar and the inks; a message's card shows its selection as a `tileFill` card in the usual inks, as
    /// Slack's cards do under the pointer.
    private func refreshColours() {
        if case .message = row {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = CGColor.clear
                card.layer?.borderColor = FabricColor.color(.hairline).cgColor
                card.layer?.backgroundColor = selected ? FabricColor.color(.tileFill).cgColor : CGColor.clear
                words.attributedStringValue = Self.inked(text, FabricColor.color(.nameText), selected: false)
                body.attributedStringValue = Self.inked(bodyText, FabricColor.color(.bodyText), selected: false)
                trailing.textColor = FabricColor.color(.metaText)
                time.textColor = FabricColor.color(.metaText)
            }
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = selected ? FabricColor.color(.prefsNavSelected).cgColor : CGColor.clear
            tile.layer?.backgroundColor = FabricColor.color(.tileFill).cgColor
            let ink = selected ? FabricColor.color(.prefsNavSelectedText) : FabricColor.color(.bodyText)
            let meta = selected ? FabricColor.color(.prefsNavSelectedText) : FabricColor.color(.metaText)
            glyph.contentTintColor = ink
            remove.contentTintColor = ink
            words.attributedStringValue = Self.inked(text, ink, selected: selected)
            body.attributedStringValue = Self.inked(bodyText, ink, selected: selected)
            trailing.textColor = meta
            time.textColor = meta
        }
    }

    /// `text` in `ink`, its marks' fill kept unless selected (the selected bar is white on blue), as today's rows draw it.
    static func inked(_ text: NSAttributedString, _ ink: NSColor, selected: Bool) -> NSAttributedString {
        let shown = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: shown.length)
        shown.addAttribute(.foregroundColor, value: ink, range: whole)
        if selected {
            shown.removeAttribute(.backgroundColor, range: whole)
        }
        return shown
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The parts are the row's, except the cross.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else {
            return nil
        }
        return hit === remove && !remove.isHidden ? remove : self
    }

    /// A click on the cross removes the recent search; anywhere else acts on the row.
    override package func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !remove.isHidden, remove.frame.insetBy(dx: -4, dy: -4).contains(point) {
            removePressed()
        } else {
            pressed()
        }
    }

    /// An Accessibility press acts on the row as a click does.
    override package func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }
}

/// The words of the new panel.
package enum SearchPanelWords {
    /// A chip's words.
    package static func chip(_ chip: SearchQuickFilter) -> String {
        switch chip {
        case .inConversation: L10n.searchQuickInConversation()
        case .fromMe: L10n.searchQuickFromMe()
        case .mentionsMe: L10n.searchQuickMentionsMe()
        case .hasLink: L10n.searchQuickHasLink()
        case .inThread: L10n.searchQuickInThread()
        case .more: L10n.searchQuickMore()
        }
    }

    /// A chip's symbol.
    static func symbol(of chip: SearchQuickFilter) -> SymbolName {
        switch chip {
        case .inConversation: .number
        case .fromMe: .personFill
        case .mentionsMe: .at
        case .hasLink: .link
        case .inThread: .textBubble
        case .more: .plus
        }
    }

    /// A modifier's symbol.
    static func symbol(of modifier: SearchPanelModifier) -> SymbolName {
        switch modifier {
        case .from: .personFill
        case .mentions: .at
        case .with: .person2
        case .in: .number
        case .has: .link
        case .is: .textBubble
        case .before, .after, .on, .during: .calendar
        case .type: .doc
        case .hasmy: .fabricFaceSmiling
        }
    }

    /// A modifier's meaning in the filter list.
    package static func meaning(of modifier: SearchPanelModifier) -> String {
        switch modifier {
        case .from: L10n.searchModifierFrom()
        case .mentions: L10n.searchModifierMentions()
        case .with: L10n.searchModifierWith()
        case .in: L10n.searchModifierIn()
        case .has: L10n.searchModifierHas()
        case .is: L10n.searchModifierIs()
        case .before: L10n.searchModifierBefore()
        case .after: L10n.searchModifierAfter()
        case .on: L10n.searchModifierOn()
        case .during: L10n.searchModifierDuring()
        case .type: L10n.searchModifierType()
        case .hasmy: L10n.searchModifierHasmy()
        }
    }

    /// A section header's title.
    package static func header(_ header: SearchPanelHeader) -> String {
        switch header {
        case .recentSearches: L10n.searchRecentSearches()
        case .recentConversations: L10n.searchRecentConversations()
        case .filters, .filterList: L10n.searchFiltersHeader()
        case .conversations: L10n.searchConversationsHeader()
        case .people: L10n.searchPeopleHeader()
        case .messages: L10n.searchMessagesHeader()
        }
    }

    /// A notice's sentence.
    package static func notice(_ notice: SearchPanelNotice) -> String {
        switch notice {
        case .noPerson(let name): L10n.searchNoPersonNamed(name: UserText(name))
        case .noConversation(let name): L10n.searchNoConversationNamed(name: UserText(name.hasPrefix("!") ? L10n.searchUnnamedConversation() : name))
        case .unreadableDate(let date): L10n.searchUnreadableDate(date: UserText(date))
        case .severalPeople(let name): L10n.searchSeveralPeople(name: UserText(name))
        case .missing(.to): L10n.searchMissingTo()
        case .missing(.isSaved), .missing(.hasStar): L10n.searchMissingSaved()
        case .missing(.creator): L10n.searchMissingCreator()
        case .prefixTooShort: L10n.searchPrefixTooShort()
        }
    }

    /// A value's words.
    package static func value(_ offer: SearchValueOffer) -> String {
        switch offer {
        case .me: L10n.searchValueMe()
        case .person(let person): person.name
        case .conversation(let conversation): SearchWords.conversationName(conversation.conversation.name, mark: conversation.conversation.mark)
        case .date(.today): L10n.searchDateToday()
        case .date(.yesterday): L10n.searchDateYesterday()
        case .date(.lastSevenDays): L10n.searchDateLastSevenDays()
        case .date(.lastThirtyDays): L10n.searchDateLastThirtyDays()
        case .date(.month(let year, let month)): monthName(year: year, month: month)
        case .date(.typed(let text)): text
        case .fixed(let value): fixed(value)
        }
    }

    /// A month's name in the person's language, with its year when it is not this year's.
    static func monthName(year: Int, month: Int) -> String {
        var calendar = Calendar.autoupdatingCurrent
        calendar.locale = .autoupdatingCurrent
        let names = calendar.standaloneMonthSymbols
        let name = names.indices.contains(month - 1) ? names[month - 1] : String(month)
        return calendar.component(.year, from: Date()) == year ? name : "\(name) \(year)"
    }

    /// A fixed value's words.
    static func fixed(_ value: SearchFixedOffer) -> String {
        switch value {
        case .link: L10n.searchHasLink()
        case .file: L10n.searchHasFile()
        case .image: L10n.searchHasImage()
        case .video: L10n.searchHasVideo()
        case .audio: L10n.searchHasAudio()
        case .poll: L10n.searchHasPoll()
        case .location: L10n.searchHasLocation()
        case .pin: L10n.searchHasPinned()
        case .reaction: L10n.searchHasReaction()
        case .thread: L10n.searchIsThread()
        case .dm: L10n.searchIsDirect()
        case .images: L10n.searchTypeImages()
        case .videos: L10n.searchTypeVideos()
        case .audioFiles: L10n.searchTypeAudio()
        case .documents: L10n.searchTypeDocuments()
        case .pdfs: L10n.searchTypePDFs()
        case .spreadsheets: L10n.searchTypeSpreadsheets()
        case .presentations: L10n.searchTypePresentations()
        case .archives: L10n.searchTypeArchives()
        case .code: L10n.searchTypeCode()
        }
    }

    /// A message preview's context: "in #design-review", "Thread in #design-review", "Direct message".
    static func context(_ context: SearchCardContext) -> String {
        switch context {
        case .room(let name, let mark): L10n.searchPreviewInConversation(conversation: UserText(SearchWords.conversationName(name, mark: mark)))
        case .thread: SearchWords.context(context)
        case .direct(let person): L10n.searchPreviewDirectWith(person: UserText(person))
        }
    }

    /// The kind VoiceOver reads after a row's words.
    package static func kind(of row: SearchPanelRow) -> String {
        switch row {
        case .recentSearch: L10n.searchKindRecentSearch()
        case .recentConversation, .conversation: L10n.searchKindConversation()
        case .address: L10n.searchKindAddress()
        case .query, .queryIn: L10n.searchKindSearch()
        case .filter, .modifier, .value: L10n.searchKindFilter()
        case .person: L10n.searchKindPerson()
        case .message: L10n.searchKindMessage()
        }
    }

    /// What VoiceOver reads for a row.
    package static func spoken(
        _ row: SearchPanelRow, label: (SearchValueOffer) -> String,
        displayQuery: (String) -> String = { SearchConversationQuery($0, conversation: { _ in nil }).shown }
    ) -> String {
        switch row {
        case .recentSearch(let query): displayQuery(query)
        case .recentConversation(let conversation), .conversation(let conversation, _): SearchWords.conversationName(conversation.name, mark: conversation.mark)
        case .address(.openLink(let link)): SearchWords.goTo(link)
        case .address(.openRoom(let alias)): L10n.searchOpenAddress(address: alias.rawValue)
        case .address(.message(let user)): L10n.searchMessagePerson(user: user.rawValue)
        case .query(let query): L10n.searchForQuery(query: UserText(displayQuery(query)))
        case .queryIn(_, let open):
            L10n.searchInConversation(conversation: UserText(SearchWords.conversationName(open.conversation.conversation)))
        case .filter(.from(let person)): L10n.searchFilterFromPerson(person: UserText(person.name))
        case .filter(.inConversation(let conversation)):
            L10n.searchFilterInConversation(conversation: UserText(SearchWords.conversationName(conversation.conversation)))
        case .person(let person, _): "\(person.name), \(person.user.rawValue)"
        case .message(let preview): [preview.sender.name, context(preview.context), preview.time, preview.body].joined(separator: ", ")
        case .modifier(let modifier): "\(meaning(of: modifier)), \(modifier.syntax)"
        case .value(_, let offer): label(offer)
        }
    }
}

/// The selected recent search's cross: an image that VoiceOver presses as a button; a click reaches it through its row,
/// which takes no first click.
package final class SearchPanelCrossView: NSImageView {
    /// Called when pressed.
    var pressed: () -> Void = {}

    /// The first click that only brings Fabric forward removes nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// A click is its row's, which removes the recent search.
    override package func mouseDown(with event: NSEvent) {
        pressed()
    }

    /// A press removes the recent search.
    override package func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }
}
