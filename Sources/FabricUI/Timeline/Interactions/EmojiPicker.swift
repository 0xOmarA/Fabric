package import AppKit
internal import FabricPresentation
internal import FabricStrings

/// Slack's emoji picker for a reaction (DESIGN.md C50, `message-actions/053`, `056`, `059`), anchored to the control it
/// came from (the hover bar's Add Reaction, the Add Reaction pill, the message menu's row) as Slack anchors it: a 344 pt
/// `menuCardFill` card with Slack's category strip, the search field ("Search all emoji"), Frequently used (the
/// account's recent reactions) and every category of `EmojiCatalog`, and a footer naming the emoji under the pointer.
/// Typing searches the emoji's names; Return chooses the first found; Escape, a click outside or a scroll outside close
/// it choosing none. Skin tones, GIFs and Add Emoji are Slack's own and not offered.
///
/// ```swift
/// EmojiPicker.show(from: addReactionButton, frequentlyUsed: recents) { key in if let key { react(key) } }
/// ```
@MainActor
package final class EmojiPicker {
    /// The picker showing in each window.
    private static var shown: [ObjectIdentifier: EmojiPicker] = [:]

    /// The picker's view.
    package let view: EmojiPickerView
    /// The window it shows in.
    private weak var window: NSWindow?
    /// Hears the choice, once.
    private var answer: ((String?) -> Void)?
    /// The outside-click monitor.
    private var monitor: Any?
    /// The responder before the picker took the keyboard.
    private weak var previousResponder: NSResponder?

    /// A picker in `window` answering `answer`.
    private init(window: NSWindow, frequentlyUsed: [String], answer: @escaping (String?) -> Void) {
        view = EmojiPickerView(frequentlyUsed: frequentlyUsed)
        self.window = window
        self.answer = answer
    }

    /// The picker showing in `window`, if one shows.
    package static func showing(in window: NSWindow?) -> EmojiPicker? {
        window.flatMap { shown[ObjectIdentifier($0)] }
    }

    /// Shows the picker from `anchor` (from `rect` of it when given): under it where it fits in the window, above it
    /// otherwise, its leading edge at the anchor's and kept 8 pt inside the window. Nil when the anchor has no window.
    @discardableResult
    package static func show(from anchor: NSView, rect: NSRect? = nil, frequentlyUsed: [String], answer: @escaping (String?) -> Void) -> EmojiPicker? {
        guard let window = FormKit.window(of: anchor), let content = window.contentView else {
            return nil
        }
        showing(in: window)?.close(choosing: nil)
        let picker = EmojiPicker(window: window, frequentlyUsed: frequentlyUsed, answer: answer)
        picker.view.onChoose = { [weak picker] key in picker?.close(choosing: key) }
        picker.view.onCancel = { [weak picker] in picker?.close(choosing: nil) }
        content.addSubview(picker.view, positioned: .above, relativeTo: nil)
        picker.isShown = true
        picker.view.frame = frame(of: picker.view.fittingSize, from: content.convert(rect ?? anchor.bounds, from: anchor), in: content)
        picker.view.layoutSubtreeIfNeeded()
        picker.previousResponder = window.firstResponder
        window.makeFirstResponder(picker.view.searchField)
        picker.monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak picker] event in
            guard let picker, event.windowNumber == window.windowNumber else {
                return event
            }
            if picker.view.bounds.contains(picker.view.convert(event.locationInWindow, from: nil)) {
                return event
            }
            picker.close(choosing: nil)
            return nil
        }
        shown[ObjectIdentifier(window)] = picker
        return picker
    }

    /// The frame of a picker of `size` from `anchor` (both in `content`'s coordinates).
    package static func frame(of size: NSSize, from anchor: NSRect, in content: NSView) -> NSRect {
        let bounds = content.bounds
        let flipped = content.isFlipped
        let roomBelow = flipped ? bounds.maxY - anchor.maxY : anchor.minY - bounds.minY
        let below = roomBelow >= size.height + 12
        var y: CGFloat
        if flipped {
            y = below ? anchor.maxY + 4 : anchor.minY - 4 - size.height
        } else {
            y = below ? anchor.minY - 4 - size.height : anchor.maxY + 4
        }
        var x = anchor.minX
        x = min(max(x, bounds.minX + 8), bounds.maxX - 8 - size.width)
        y = min(max(y, bounds.minY + 8), bounds.maxY - 8 - size.height)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Whether the picker still shows.
    package private(set) var isShown = false

    /// Takes the picker down, answering `key` (nil: none chosen).
    package func close(choosing key: String?) {
        guard isShown else {
            return
        }
        isShown = false
        view.removeFromSuperview()
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        if let window {
            if Self.shown[ObjectIdentifier(window)] === self {
                Self.shown[ObjectIdentifier(window)] = nil
            }
            window.makeFirstResponder(previousResponder)
        }
        let listener = answer
        answer = nil
        listener?(key)
    }
}

/// The picker's card: the category strip, the search field, the grid of sections and the footer.
@MainActor
package final class EmojiPickerView: NSView, NSTextFieldDelegate {
    /// The card's width (DESIGN 2.5 `reactionPicker`).
    package static let width: CGFloat = 344
    /// The card's height.
    package static let height: CGFloat = 420
    /// The category strip's height.
    static let stripHeight: CGFloat = 40
    /// The footer's height.
    static let footerHeight: CGFloat = 40

    /// The search field.
    package let searchField = FirstClickTextField()
    /// The grid.
    package let grid = EmojiGridView()
    /// The grid's scroll view.
    package let scroll = NSScrollView()
    /// The observation of the grid scrolling, which re-decides the hovered emoji under a still pointer.
    private var scrollObservation: NotificationObservation?
    /// Where the pointer is, in window coordinates; a test sets it, else the window's pointer.
    package var pointerSource: (() -> CGPoint?)?
    /// The Frequently used emoji.
    private let frequentlyUsed: [String]
    /// Hears an emoji chosen.
    var onChoose: (String) -> Void = { _ in }
    /// Hears Escape.
    var onCancel: () -> Void = {}

    /// A picker card offering `frequentlyUsed` first.
    package init(frequentlyUsed: [String]) {
        self.frequentlyUsed = frequentlyUsed
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        identifier = NSUserInterfaceItemIdentifier("fabric.emoji-picker")
        wantsLayer = true
        shadow = MenuCardLayout.shadow()
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = FabricFont.font(size: 15, weight: .regular, design: .standard)
        searchField.textColor = FabricColor.color(.bodyText)
        searchField.placeholderAttributedString = NSAttributedString(
            string: L10n.reactionPickerSearch(),
            attributes: [.font: FabricFont.font(size: 15, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.metaText)])
        searchField.delegate = self
        // An Accessibility confirm (VoiceOver, Voice Control, any client by process id) chooses as Return does, from the
        // words the field holds however they got there. AppKit's own confirm of a field being edited sent no action and
        // answered no (row K6: "thumbs" and Confirm reacted with nothing), so the field answers it itself.
        searchField.target = self
        searchField.action = #selector(searchConfirmed(_:))
        searchField.onConfirm = { [weak self] in self?.chooseFirstFound() }
        searchField.setVoiceOverLabel(L10n.reactionPickerSearch())
        addSubview(searchField)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = grid
        addSubview(scroll)
        grid.onChoose = { [weak self] key in self?.onChoose(key) }
        grid.onHover = { [weak self] _ in self?.needsDisplay = true }
        grid.show(sections(for: ""))
        // A scroll (wheel, momentum, a section chosen in the strip, a search) moves the emoji under a pointer that may
        // not have: the hovered emoji is the one under it now, or none (`ListPointerLight`'s rule for the lists).
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.gridScrolled()
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.reactionPickerLabel())
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The card's size.
    package override var fittingSize: NSSize {
        NSSize(width: Self.width, height: Self.height)
    }

    /// The grid scrolled: the hovered emoji follows where the pointer is now.
    private func gridScrolled() {
        let point: CGPoint?
        if let pointerSource {
            point = pointerSource()
        } else if let window = FormKit.window(of: self) {
            point = window.mouseLocationOutsideOfEventStream
        } else {
            point = nil
        }
        grid.pointerIsAt(point)
    }

    /// The sections shown for `query`: the found emoji under "Search results" while searching; otherwise Frequently used
    /// and every category.
    func sections(for query: String) -> [EmojiGridView.Section] {
        let catalog = EmojiCatalog.shared
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            return [EmojiGridView.Section(title: L10n.reactionPickerResults(), emoji: catalog.search(trimmed))]
        }
        let frequent = frequentlyUsed.map { EmojiCatalog.Emoji(key: $0, name: catalog.name(of: $0) ?? $0) }
        let categories = catalog.sections.map { EmojiGridView.Section(title: Self.title(of: $0.category), emoji: $0.emoji) }
        return (frequent.isEmpty ? [] : [EmojiGridView.Section(title: L10n.reactionPickerFrequentlyUsed(), emoji: frequent)]) + categories
    }

    /// Searches for `query`, as typing in the field does.
    package func search(_ query: String) {
        searchField.stringValue = query
        grid.show(sections(for: query))
        scroll.contentView.scroll(to: .zero)
        needsDisplay = true
    }

    /// The sections shown.
    package var shownSections: [EmojiGridView.Section] {
        grid.sections
    }

    /// Chooses `key`, as a click on it does.
    package func choose(_ key: String) {
        onChoose(key)
    }

    /// The title of `category`, in Slack's words.
    static func title(of category: EmojiCatalog.Category) -> String {
        switch category {
        case .smileys: L10n.reactionPickerSmileys()
        case .nature: L10n.reactionPickerNature()
        case .food: L10n.reactionPickerFood()
        case .activity: L10n.reactionPickerActivity()
        case .travel: L10n.reactionPickerTravel()
        case .objects: L10n.reactionPickerObjects()
        case .symbols: L10n.reactionPickerSymbols()
        case .flags: L10n.reactionPickerFlags()
        }
    }

    /// The strip's symbols: Frequently used, then each category's (DESIGN 2.8, "Picker categories").
    static let stripSymbols: [SymbolName] = [.clock, .fabricFaceSmiling, .leaf, .forkKnife, .sportscourt, .car, .lightbulb, .heart, .flag]

    /// The strip's cells' frames.
    private var stripCells: [NSRect] {
        let count = CGFloat(Self.stripSymbols.count)
        let cell = (bounds.width - 16) / count
        return (0..<Self.stripSymbols.count).map { NSRect(x: 8 + CGFloat($0) * cell, y: 4, width: cell, height: Self.stripHeight - 8) }
    }

    /// The search field's box.
    private var searchBox: NSRect {
        NSRect(x: 12, y: Self.stripHeight + 12, width: bounds.width - 24, height: 36)
    }

    /// Lays out the field and the grid.
    package override func layout() {
        super.layout()
        let box = searchBox
        searchField.frame = NSRect(x: box.minX + 34, y: box.midY - 10, width: box.width - 44, height: 20)
        let top = box.maxY + 8
        scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(bounds.height - top - Self.footerHeight, 0))
        grid.frame.size.width = scroll.contentSize.width
        grid.relayout()
    }

    /// Draws the card, the strip, the field's box and the footer.
    package override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = 8
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        FabricColor.color(.menuCardFill).setFill()
        card.fill()
        let quiet = FabricColor.color(.metaText)
        for (index, cell) in stripCells.enumerated() {
            guard let image = FabricSymbol.image(SymbolUse(Self.stripSymbols[index], 15)) else {
                continue
            }
            let size = image.size
            let frame = NSRect(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2, width: size.width, height: size.height)
            let tinted = NSImage(size: size, flipped: false) { rect in
                image.draw(in: rect)
                quiet.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        FabricColor.color(.hairline).setFill()
        NSRect(x: 0, y: Self.stripHeight, width: bounds.width, height: 1).fill()
        let box = NSBezierPath(roundedRect: searchBox.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        FabricColor.color(.controlEdge).setStroke()
        box.lineWidth = 1
        box.stroke()
        if let glass = FabricSymbol.image(SymbolUse(.magnifyingglass, 14)) {
            let size = glass.size
            let frame = NSRect(x: searchBox.minX + 12, y: searchBox.midY - size.height / 2, width: size.width, height: size.height)
            let tinted = NSImage(size: size, flipped: false) { rect in
                glass.draw(in: rect)
                quiet.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let footer = NSRect(x: 0, y: bounds.height - Self.footerHeight, width: bounds.width, height: Self.footerHeight)
        FabricColor.color(.hairline).setFill()
        NSRect(x: 0, y: footer.minY, width: bounds.width, height: 1).fill()
        if let hovered = grid.hovered {
            let emoji = NSAttributedString(string: hovered.key, attributes: [.font: FabricFont.emoji(size: 22)])
            let size = emoji.size()
            emoji.draw(at: NSPoint(x: 12, y: footer.midY - size.height / 2))
            let name = NSAttributedString(
                string: ":" + hovered.name.replacingOccurrences(of: " ", with: "_") + ":",
                attributes: [.font: FabricFont.font(size: 13, weight: .bold, design: .standard), .foregroundColor: FabricColor.color(.bodyText)])
            let nameSize = name.size()
            name.draw(at: NSPoint(x: 12 + size.width + 8, y: footer.midY - nameSize.height / 2))
        }
        FabricColor.color(.hairline).setStroke()
        card.lineWidth = 1
        card.stroke()
    }

    /// The category strip takes the first click from another app, as the grid and the search field do.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// A click on the strip scrolls the grid to its section.
    package override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = stripCells.firstIndex(where: { $0.contains(point) }) else {
            return
        }
        search("")
        let title = index == 0 ? L10n.reactionPickerFrequentlyUsed() : Self.title(of: EmojiCatalog.Category.allCases[index - 1])
        if let y = grid.top(of: title) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(grid.frame.height - scroll.contentSize.height, 0))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    /// Typing searches.
    package func controlTextDidChange(_ notification: Notification) {
        grid.show(sections(for: searchField.stringValue))
        scroll.contentView.scroll(to: .zero)
        needsDisplay = true
    }

    /// Escape closes the picker choosing none; Return chooses the first emoji shown.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            chooseFirstFound()
            return true
        default:
            return false
        }
    }

    /// The search field's action, which an Accessibility confirm sends: what Return does.
    @objc private func searchConfirmed(_ sender: NSTextField) {
        chooseFirstFound()
    }

    /// Chooses the first emoji the field's words find, read from the field now: a value an Accessibility client set
    /// reaches no text-change notification, so the grid may still show the words before it.
    private func chooseFirstFound() {
        if let first = sections(for: searchField.stringValue).first(where: { !$0.emoji.isEmpty })?.emoji.first {
            onChoose(first.key)
        }
    }

    /// An Accessibility cancel (VoiceOver's Escape, any client's AXCancel) closes the picker choosing none, as Escape does.
    override package func accessibilityPerformCancel() -> Bool {
        onCancel()
        return true
    }
}

/// The picker's grid: each section's title, then its emoji in rows of eight 36 pt cells.
@MainActor
package final class EmojiGridView: NSView {
    /// One titled run of emoji.
    package struct Section: Sendable, Equatable {
        /// The title.
        package let title: String
        /// The emoji.
        package let emoji: [EmojiCatalog.Emoji]
    }

    /// The columns.
    static let columns = 8
    /// A cell's side.
    static let cell: CGFloat = 36
    /// A section title's height.
    static let titleHeight: CGFloat = 28
    /// The grid's leading inset.
    static let inset: CGFloat = 12

    /// The sections shown.
    package private(set) var sections: [Section] = []
    /// Each section's title top.
    private var tops: [CGFloat] = []
    /// The emoji's accessibility elements, built once per layout and kept while the grid shows them: an assistive
    /// application asks each element for its role, name, frame and actions after it was listed, so an element made
    /// afresh for each listing is gone by then and reads as nothing (an empty grid to VoiceOver).
    private var cellElements: [EmojiCellElement] = []
    /// The emoji under the pointer.
    package private(set) var hovered: EmojiCatalog.Emoji?
    /// Hears an emoji chosen.
    var onChoose: (String) -> Void = { _ in }
    /// Hears the hovered emoji change.
    var onHover: (EmojiCatalog.Emoji?) -> Void = { _ in }
    /// The pointer tracking area.
    private var tracking: NSTrackingArea?

    /// Drawn from the top.
    package override var isFlipped: Bool {
        true
    }

    /// Shows `sections`.
    func show(_ sections: [Section]) {
        self.sections = sections
        hovered = nil
        relayout()
    }

    /// Measures the sections and sizes the grid to them.
    func relayout() {
        var y: CGFloat = 0
        tops = sections.map { section in
            let top = y
            let rows = (section.emoji.count + Self.columns - 1) / Self.columns
            y += Self.titleHeight + CGFloat(rows) * Self.cell
            return top
        }
        setFrameSize(NSSize(width: frame.width, height: y + 8))
        cellElements = sections.enumerated().flatMap { index, section -> [EmojiCellElement] in
            section.emoji.enumerated().map { position, emoji in
                EmojiCellElement(
                    grid: self, key: emoji.key, label: emoji.name,
                    frame: NSRect(
                        x: Self.inset + CGFloat(position % Self.columns) * Self.cell,
                        y: tops[index] + Self.titleHeight + CGFloat(position / Self.columns) * Self.cell, width: Self.cell, height: Self.cell))
            }
        }
        needsDisplay = true
    }

    /// The top of the section titled `title`.
    func top(of title: String) -> CGFloat? {
        sections.firstIndex { $0.title == title }.map { tops[$0] }
    }

    /// The emoji at `point`, if one is there.
    package func emoji(at point: NSPoint) -> EmojiCatalog.Emoji? {
        for (index, section) in sections.enumerated() {
            let gridTop = tops[index] + Self.titleHeight
            let rows = (section.emoji.count + Self.columns - 1) / Self.columns
            guard point.y >= gridTop, point.y < gridTop + CGFloat(rows) * Self.cell else {
                continue
            }
            let column = Int((point.x - Self.inset) / Self.cell)
            let row = Int((point.y - gridTop) / Self.cell)
            let position = row * Self.columns + column
            guard column >= 0, column < Self.columns, section.emoji.indices.contains(position) else {
                return nil
            }
            return section.emoji[position]
        }
        return nil
    }

    /// Draws the titles and the visible rows of emoji.
    package override func draw(_ dirtyRect: NSRect) {
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: FabricFont.font(size: 13, weight: .bold, design: .standard), .foregroundColor: FabricColor.color(.metaText),
        ]
        let emojiFont = FabricFont.emoji(size: 22)
        for (index, section) in sections.enumerated() {
            let top = tops[index]
            let rows = (section.emoji.count + Self.columns - 1) / Self.columns
            guard top <= dirtyRect.maxY, top + Self.titleHeight + CGFloat(rows) * Self.cell >= dirtyRect.minY else {
                continue
            }
            NSAttributedString(string: section.title, attributes: titleAttributes).draw(at: NSPoint(x: Self.inset + 2, y: top + 7))
            for (position, emoji) in section.emoji.enumerated() {
                let cell = NSRect(
                    x: Self.inset + CGFloat(position % Self.columns) * Self.cell, y: top + Self.titleHeight + CGFloat(position / Self.columns) * Self.cell,
                    width: Self.cell, height: Self.cell)
                guard cell.intersects(dirtyRect) else {
                    continue
                }
                if emoji == hovered {
                    FabricColor.color(.rowHover).setFill()
                    NSBezierPath(roundedRect: cell.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6).fill()
                }
                let glyph = NSAttributedString(string: emoji.key, attributes: [.font: emojiFont])
                let size = glyph.size()
                glyph.draw(at: NSPoint(x: cell.midX - size.width / 2, y: cell.midY - size.height / 2))
            }
        }
    }

    /// Tracks the pointer for the hover fill and the footer.
    package override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer moved over the grid.
    package override func mouseMoved(with event: NSEvent) {
        pointerIsAt(event.locationInWindow)
    }

    /// The pointer left the grid.
    package override func mouseExited(with event: NSEvent) {
        pointerIsAt(nil)
    }

    /// The pointer is at `point` (window coordinates), or off the grid: the emoji under it where it shows (inside the
    /// grid's visible part) is the hovered one, else none. Its own moves and the picker's scroll both decide through
    /// here, so an emoji the grid scrolled away from a still pointer loses its fill.
    package func pointerIsAt(_ point: CGPoint?) {
        let under = point.flatMap { point -> EmojiCatalog.Emoji? in
            let local = convert(point, from: nil)
            guard visibleRect.contains(local) else {
                return nil
            }
            return emoji(at: local)
        }
        guard under != hovered else {
            return
        }
        hovered = under
        needsDisplay = true
        onHover(under)
    }

    /// A press on an emoji chooses it on release.
    package override func mouseDown(with event: NSEvent) {}

    /// The first click from another app chooses an emoji at once, as the message box and the sidebar rows take theirs
    /// (owner, 2026-11-13: a person arriving from another app had to click twice).
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// The release chooses the emoji under it.
    package override func mouseUp(with event: NSEvent) {
        if let emoji = emoji(at: convert(event.locationInWindow, from: nil)) {
            onChoose(emoji.key)
        }
    }

    /// The grid reads as a list of emoji to VoiceOver; each emoji is a button named by its name: the same elements on
    /// every listing until the grid shows other emoji.
    package override func accessibilityChildren() -> [Any]? {
        cellElements
    }

    /// The grid is an element itself, so the emoji it lists are served under it, the parent each of them names; a grid
    /// that was no element had its emoji listed by the scroll area around it, which they did not name.
    package override func isAccessibilityElement() -> Bool {
        true
    }

    /// A group of emoji.
    package override func accessibilityRole() -> NSAccessibility.Role? {
        .group
    }

    /// Named as the composer's grid is.
    package override func accessibilityLabel() -> String? {
        L10n.emojiPickerLabel()
    }
}

/// One emoji of the grid as an accessibility element: a button named by the emoji's name, pressed to choose it.
/// `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass; assistive applications call it on
/// the main thread, where pressing reaches the grid.
package nonisolated final class EmojiCellElement: NSAccessibilityElement {
    /// The grid.
    private weak var grid: EmojiGridView?
    /// The emoji.
    private let key: String
    /// Where the grid draws the emoji, in the grid's own coordinates (flipped: from its top).
    package let rect: NSRect

    /// The element of `key` named `label`, drawn at `frame` in `grid`.
    init(grid: EmojiGridView, key: String, label: String, frame: NSRect) {
        self.grid = grid
        self.key = key
        rect = frame
        super.init()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityParent(grid)
    }

    /// The emoji's frame on the screen, where the grid draws it now: converted by the grid itself, which is flipped and
    /// scrolls. A frame handed over in the parent's space was read from the grid's bottom, so after a search a client's
    /// press and VoiceOver's outline landed on the section title above the emoji (row A16: a real click on 👍 chose
    /// nothing).
    override package func accessibilityFrame() -> NSRect {
        let grid = grid
        let rect = rect
        return MainActor.assumeIsolated {
            guard let grid, let window = FormKit.window(of: grid) else {
                return .zero
            }
            return window.convertToScreen(grid.convert(rect, to: nil))
        }
    }

    /// Enabled: an element of the app's own (no view) answers false by default, which VoiceOver reads as "dimmed"
    /// around controls that work.
    override package func isAccessibilityEnabled() -> Bool {
        true
    }

    /// Pressing the emoji chooses it.
    package override func accessibilityPerformPress() -> Bool {
        let grid = grid
        let key = key
        return MainActor.assumeIsolated {
            grid?.onChoose(key)
            return grid != nil
        }
    }
}

/// The picker's search field: a field that carries a value set through Accessibility into its editor
/// (`AccessibleTextField`), and that takes the first click from another app, so a person arriving from another app types
/// at once (owner, 2026-11-13).
package final class FirstClickTextField: AccessibleTextField {
    /// What an Accessibility confirm does, when the field's owner gives it something to do.
    var onConfirm: (@MainActor () -> Void)?

    /// A confirm has something to do while the owner gave it something, or the field has an action.
    override package var confirms: Bool {
        onConfirm != nil || super.confirms
    }

    /// The first click from another app reaches the field.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// An Accessibility confirm (VoiceOver, Voice Control, any client's AXConfirm) does what Return does, once the
    /// request has been answered (`TimelineMessageElement.afterAnswering`): choosing closes the picker, and a request
    /// whose element went away while it waited is reported as failed although it acted.
    package override func accessibilityPerformConfirm() -> Bool {
        guard let onConfirm else {
            return super.accessibilityPerformConfirm()
        }
        TimelineMessageElement.afterAnswering(onConfirm)
        return true
    }

    /// A request from an assistive application out of process, as AppKit hands it over: Confirm does what Return does
    /// (`accessibilityPerformConfirm`); every other request goes on as AppKit's. AppKit sends a client's AXConfirm here,
    /// and for a text field being edited it neither sent the field's action nor called `accessibilityPerformConfirm`, so
    /// "thumbs" and Confirm chose nothing (row K6). Deprecated with AppKit's method, which it overrides.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request; overridden, never called")
    nonisolated override package func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        let confirmed = action == .confirm && MainActor.assumeIsolated { onConfirm != nil && accessibilityPerformConfirm() }
        if !confirmed {
            super.accessibilityPerformAction(action)
        }
    }

    /// Confirm is offered while the field has something to do on it.
    package override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        selector == #selector(accessibilityPerformConfirm) ? onConfirm != nil || super.isAccessibilitySelectorAllowed(selector) : super.isAccessibilitySelectorAllowed(selector)
    }
}
