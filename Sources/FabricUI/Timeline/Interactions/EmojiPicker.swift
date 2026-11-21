package import AppKit
package import FabricComponents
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
    package static let width = ReactionPickerChromeLayout.size.width
    /// The card's height.
    package static let height = ReactionPickerChromeLayout.size.height

    /// The search field.
    package let searchField = ReactionSearchField()
    /// The grid.
    package let grid = EmojiGridView()
    /// The grid's scroll view.
    package let scroll = NSScrollView()
    /// The shared card and field borders behind the native controls.
    private let chrome = ReactionPickerChrome(
        searchSymbol: FabricSymbol.image(SymbolUse(.magnifyingglass, ReactionPickerChromeLayout.searchSymbolSize))) {
        ReactionPickerChrome.Ink(
            fill: FabricColor.color(.menuCardFill), edge: FabricColor.color(.hairline), searchEdge: FabricColor.color(.controlEdge),
            symbol: FabricColor.color(.metaText))
    }
    /// The native category selection and mark.
    package let categoryStrip = EmojiPickerView.makeCategories()
    /// The current 24 pt preview, name and generated shortcode.
    package let footer = ReactionPickerFooter(
        glyphFont: FabricFont.emoji(size: ReactionPickerFooter.glyphPointSize),
        nameFont: FabricFont.font(size: ReactionPickerFooter.namePointSize, weight: .semibold, design: .standard),
        shortcodeFont: FabricFont.font(size: ReactionPickerFooter.shortcodePointSize, weight: .regular, design: .standard),
        nameInk: FabricColor.color(.bodyText), shortcodeInk: FabricColor.color(.metaText))
    /// The canonical shortcodes also used by the composer, indexed by the same normalized key as the grid.
    private static let shortcodes = Dictionary(
        EmojiTable.entries.map { (EmojiCatalog.bare($0.emoji), $0.shortcode) }, uniquingKeysWith: { first, _ in first })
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
        addSubview(chrome)
        addSubview(categoryStrip)
        addSubview(footer)
        categoryStrip.onChoose = { [weak self] title in self?.showSection(title) }
        searchField.style(
            placeholder: L10n.reactionPickerSearch(),
            font: FabricFont.font(size: ReactionPickerChromeLayout.searchPointSize, weight: .regular, design: .standard),
            ink: FabricColor.color(.bodyText), placeholderInk: FabricColor.color(.metaText))
        searchField.delegate = self
        // An Accessibility confirm (VoiceOver, Voice Control, any client by process id) chooses as Return does, from the
        // words the field holds however they got there. AppKit's own confirm of a field being edited sent no action and
        // answered no (row K6: "thumbs" and Confirm reacted with nothing), so the field answers it itself.
        searchField.target = self
        searchField.action = #selector(searchConfirmed(_:))
        searchField.onConfirm = { [weak self] in
            TimelineMessageElement.afterAnswering { self?.chooseFirstFound() }
        }
        searchField.setVoiceOverLabel(L10n.reactionPickerSearch())
        addSubview(searchField)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = grid
        addSubview(scroll)
        grid.onChoose = { [weak self] key in self?.onChoose(key) }
        grid.onPreview = { [weak self] shown in self?.showPreview(shown) }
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
        showVisibleCategory()
    }

    /// Selects the category that owns the first complete heading in the viewport.
    private func showVisibleCategory() {
        let isSearching = !searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        categoryStrip.showActive(isSearching ? nil : grid.visibleSection(in: scroll.contentView.bounds))
    }

    /// Supplies the readable display name and actual composer shortcode to the footer.
    private func showPreview(_ entry: ReactionEmojiGrid.Emoji?) {
        footer.show(entry.map {
            ReactionPickerFooter.Content(
                glyph: $0.key, name: EmojiNames.titleCased(EmojiNames.shortName(of: $0.key) ?? $0.name),
                shortcode: Self.shortcodes[EmojiCatalog.bare($0.key)])
        })
    }

    /// The sections shown for `query`: the found emoji under "Search results" while searching; otherwise Frequently used
    /// and every category.
    func sections(for query: String) -> [EmojiGridView.Section] {
        let catalog = EmojiCatalog.shared
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            return [EmojiGridView.Section(title: L10n.reactionPickerResults(), emoji: catalog.search(trimmed).map(Self.presentation))]
        }
        let frequent = frequentlyUsed.map { ReactionEmojiGrid.Emoji(key: $0, name: catalog.name(of: $0) ?? $0) }
        let categories = catalog.sections.map { EmojiGridView.Section(title: Self.title(of: $0.category), emoji: $0.emoji.map(Self.presentation)) }
        return (frequent.isEmpty ? [] : [EmojiGridView.Section(title: L10n.reactionPickerFrequentlyUsed(), emoji: frequent)]) + categories
    }

    /// Projects only the key and display name the native grid needs.
    private static func presentation(_ entry: EmojiCatalog.Emoji) -> ReactionEmojiGrid.Emoji {
        .init(key: entry.key, name: entry.name)
    }

    /// Searches for `query`, as typing in the field does.
    package func search(_ query: String) {
        searchField.stringValue = query
        grid.show(sections(for: query), previewsFirst: !query.trimmingCharacters(in: .whitespaces).isEmpty)
        scroll.contentView.scroll(to: .zero)
        showVisibleCategory()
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

    /// Makes the native row of equally placed icon buttons.
    private static func makeCategories() -> ReactionPickerCategories {
        let titles = [L10n.reactionPickerFrequentlyUsed()] + EmojiCatalog.Category.allCases.map(Self.title(of:))
        let items = zip(titles, stripSymbols).map { title, symbol in
            StripItem(id: title, title: title, image: FabricSymbol.image(SymbolUse(symbol, ReactionPickerChromeLayout.categorySymbolSize)))
        }
        return ReactionPickerCategories(
            items: items, icon: FabricColor.color(.metaText), tint: FabricColor.color(ThemeColourRole.tabUnderline),
            underlineHeight: FabricMetric[.tabUnderline])
    }

    /// Lays out the native components using the same frames the card draws.
    package override func layout() {
        super.layout()
        let layout = ReactionPickerChromeLayout(bounds: bounds)
        chrome.frame = bounds
        categoryStrip.frame = layout.categories
        footer.frame = layout.footer
        searchField.frame = layout.search
        scroll.frame = layout.scroll
        grid.frame.size.width = scroll.contentSize.width
        grid.relayout()
        showVisibleCategory()
    }

    /// The card takes the first click, like its native field and buttons.
    package override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// Reveals the chosen section, clearing a search whose results hid it.
    private func showSection(_ title: String) {
        search("")
        if let y = grid.top(of: title) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, max(grid.frame.height - scroll.contentSize.height, 0))))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        showVisibleCategory()
    }

    /// Typing searches.
    package func controlTextDidChange(_ notification: Notification) {
        let query = searchField.stringValue
        grid.show(sections(for: query), previewsFirst: !query.trimmingCharacters(in: .whitespaces).isEmpty)
        scroll.contentView.scroll(to: .zero)
        showVisibleCategory()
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

/// The native reaction grid in Fabric's locale and window.
package final class EmojiGridView: ReactionEmojiGrid {
    /// Supplies Fabric's fonts, colours and frame conversion to the kit grid.
    package init() {
        super.init(
            label: L10n.emojiPickerLabel(), font: FabricFont.emoji(size:),
            titleAttributes: {
                [.font: FabricFont.font(size: ReactionEmojiGridLayout.titlePointSize, weight: .semibold, design: .standard),
                    .foregroundColor: FabricColor.color(.metaText)]
            },
            selectionInk: { FabricColor.color(.rowHover) },
            screenFrame: { view, rect in
                guard let window = FormKit.window(of: view) else { return .zero }
                return window.convertToScreen(view.convert(rect, to: nil))
            })
    }

    /// The picker constructs the grid in code.
    package required init?(coder: NSCoder) { nil }
}

/// The reaction grid's native accessibility cell.
package typealias EmojiCellElement = ReactionEmojiCellElement
