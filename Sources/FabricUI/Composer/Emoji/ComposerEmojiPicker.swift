package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings

/// Slack's emoji picker (DESIGN.md C50, `composer/033`, `message-actions/052`, `056`, `057`), opened by the message box's
/// and the edit's Emoji as a popover springing from the cell: a strip of section tabs, a search field with the focus, the
/// grid of every emoji under its section headings, and a footer previewing the hovered or keyboard-chosen emoji with its
/// `:name:` beside Skin Tone. Typing filters the grid to the emoji whose short names (or Unicode names) hold the text; ↓
/// and ↑ move the choice a row, ← and → a cell, Return chooses, Escape closes. A click on an emoji chooses it. Skin Tone
/// shows Slack's six hands; the tone picked is drawn in the grid and inserted, and kept as the boxes' one default.
///
/// The system draws the popover; Fabric sets no background or material on it (2.9). Off screen
/// (`SurfacePresentation.offscreen`) nothing is ordered and the recorder notes each show and close.
///
/// ```swift
/// let picker = EmojiPickerController(preferences: formatting, presentation: .onScreen)
/// picker.onChoose = { emoji in textView.insertText(emoji, replacementRange: textView.selectedRange()) }
/// picker.show(from: emojiButton)
/// ```
package final class EmojiPickerController: NSViewController, NSTextFieldDelegate, NSPopoverDelegate {
    /// The picker's size, Slack's (`reactionPicker`, SM55).
    package static let size = CGSize(width: EmojiGridLayout.metric(0), height: EmojiGridLayout.metric(1))

    /// Where the skin tone is kept.
    package let preferences: ComposerFormattingPreference
    /// Whether the popover goes on screen.
    private let presentation: SurfacePresentation
    /// Called with the emoji chosen, in the skin tone chosen; the picker closes first.
    package var onChoose: @MainActor (String) -> Void = { _ in }
    /// Called once the picker closed.
    package var onClose: @MainActor () -> Void = {}
    /// The popover on screen.
    private var popover: NSPopover?
    /// Whether the picker shows.
    package private(set) var isShown = false
    /// The picker's view, built with the controller.
    package let pickerView: ComposerEmojiPickerView

    /// A picker drawing in the tone `preferences` keep, shown as `presentation` says.
    package init(preferences: ComposerFormattingPreference, presentation: SurfacePresentation) {
        self.preferences = preferences
        self.presentation = presentation
        pickerView = ComposerEmojiPickerView(tone: preferences.skinTone)
        super.init(nibName: nil, bundle: nil)
        pickerView.search.delegate = self
        pickerView.onChoose = { [weak self] entry in
            self?.choose(entry)
        }
        pickerView.onTone = { [weak self] tone in
            self?.preferences.skinTone = tone
        }
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The picker's view.
    override package func loadView() {
        view = pickerView
    }

    /// Shows the picker springing from `anchor`, with the focus in its search field.
    package func show(from anchor: NSView) {
        loadViewIfNeeded()
        isShown = true
        pickerView.shortcutAction = { [weak self] command in self?.action(for: command) }
        switch presentation {
        case .onScreen:
            let popover = ComposerPickerPopover.make(content: self, size: Self.size, delegate: self)
            self.popover = popover
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: ComposerPickerPopover.upperEdge(of: anchor))
            FormKit.window(of: pickerView)?.makeFirstResponder(pickerView.search)
        case .offscreen(let recorder):
            recorder.recordShown(.emojiPicker)
        }
    }

    /// A command available while the emoji picker owns focus.
    package func action(for command: ShortcutCommand) -> (() -> Void)? {
        guard isShown, (FormKit.window(of: pickerView)?.firstResponder as? any NSTextInputClient)?.hasMarkedText() != true else { return nil }
        if let category = EmojiSection.allCases.first(where: { $0.shortcut.id == command.id }) {
            return { [weak self] in self?.pickerView.showCategory(category) }
        }
        if let tone = EmojiSkinTone.allCases.first(where: { $0.shortcut.id == command.id }) {
            return { [weak self] in self?.pickerView.pick(tone) }
        }
        let grid = pickerView.grid
        switch command.id {
        case ComposerPickerCommand.searchEmoji.shortcut.id:
            return { [weak self] in
                if let view = self?.pickerView { FormKit.window(of: view)?.makeFirstResponder(view.search) }
            }
        case ComposerPickerCommand.emojiUp.shortcut.id: return { grid.moveChoice(by: -EmojiGridLayout.columns) }
        case ComposerPickerCommand.emojiDown.shortcut.id: return { grid.moveChoice(by: EmojiGridLayout.columns) }
        case ComposerPickerCommand.emojiLeft.shortcut.id: return { grid.moveChoice(by: -1) }
        case ComposerPickerCommand.emojiRight.shortcut.id: return { grid.moveChoice(by: 1) }
        case ComposerPickerCommand.chooseEmoji.shortcut.id:
            guard let entry = grid.chosenEntry else { return nil }
            return { [weak self] in self?.choose(entry) }
        case ComposerPickerCommand.emojiTones.shortcut.id: return { [weak self] in self?.pickerView.toggleToneChooser(nil) }
        case ComposerPickerCommand.closeEmoji.shortcut.id: return { [weak self] in self?.close() }
        default: return nil
        }
    }

    /// Chooses `entry`: closes, then hands it on in the skin tone kept.
    package func choose(_ entry: EmojiEntry) {
        let emoji = entry.drawn(in: preferences.skinTone)
        close()
        onChoose(emoji)
    }

    /// Closes the picker; nothing is chosen.
    package func close() {
        guard isShown else {
            return
        }
        isShown = false
        switch presentation {
        case .onScreen:
            popover?.performClose(nil)
            popover = nil
        case .offscreen(let recorder):
            if recorder.isVisible(.emojiPicker) {
                recorder.recordHidden(.emojiPicker)
            }
        }
        onClose()
    }

    /// The popover closed on its own (a click outside, Escape).
    package func popoverDidClose(_ notification: Notification) {
        popover = nil
        guard isShown else {
            return
        }
        isShown = false
        onClose()
    }

    /// Each keystroke in the search field filters the grid.
    package func controlTextDidChange(_ notification: Notification) {
        pickerView.filter(pickerView.search.stringValue)
    }

    /// The search field took the focus: its edge shows Slack's focus colour.
    package func controlTextDidBeginEditing(_ notification: Notification) {
        pickerView.searchFocused(true)
    }

    /// The search field lost the focus.
    package func controlTextDidEndEditing(_ notification: Notification) {
        pickerView.searchFocused(false)
    }

    /// The search field's keys: ↑ ↓ move the choice a row, ← → a cell once one is chosen, Return chooses, Escape closes.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        return handle(commandSelector)
    }

    /// Carries out the search field's key `command`; whether the picker took it.
    package func handle(_ command: Selector) -> Bool {
        let grid = pickerView.grid
        switch command {
        case #selector(NSResponder.moveDown(_:)): grid.moveChoice(by: EmojiGridLayout.columns)
        case #selector(NSResponder.moveUp(_:)): grid.moveChoice(by: -EmojiGridLayout.columns)
        case #selector(NSResponder.moveRight(_:)) where grid.chosen != nil: grid.moveChoice(by: 1)
        case #selector(NSResponder.moveLeft(_:)) where grid.chosen != nil: grid.moveChoice(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            if let entry = grid.chosenEntry {
                choose(entry)
            }
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }
}

/// The picker's content: the section strip, the search field, the grid in its scroll view, the footer and Skin Tone's
/// chooser, laid out as Slack's (`composer/033`): a 41 pt strip, the field 36 pt tall 14 pt in and 14 pt under the strip,
/// the grid 10 pt under the field, and a 52 pt footer.
package final class ComposerEmojiPickerView: ComposerFlippedView {
    /// The strip's height.
    package static let stripHeight = EmojiGridLayout.metric(2)
    /// The footer's height.
    package static let footerHeight = EmojiGridLayout.metric(7)
    /// The field's and the grid's inset from the sides.
    package static let inset = ComposerEmojiFrames.inset
    /// The search field's height, Slack's.
    package static let searchHeight = ComposerEmojiFrames.searchHeight
    /// The field's corner radius, Slack's.
    package static let searchRadius = ComposerPickerText.searchRadius
    /// The underline of the section the grid shows, the sheets' tab underline.
    package static let underline: CGFloat = FabricMetric[.tabUnderline]

    /// One tab per section, in order.
    package private(set) var tabs: [IconButton] = []
    /// The underline under the tab of the section shown.
    package let tabUnderline = ComposerSurfacePlate(radius: 0) { (FabricColor.color(ThemeColourRole.tabUnderline), nil) }
    /// The hairline under the strip.
    private let stripRule = ComposerFillView(fill: .hairline, radius: 0)
    /// The search field's box.
    package let searchBox = ComposerFillView(fill: nil, radius: ComposerEmojiPickerView.searchRadius, edge: .pickerSearchEdge)
    /// The search field.
    package let search = AccessibleTextField(string: "")
    /// The grid's scroll view.
    private let scroll = NSScrollView()
    /// The grid's scrolling, which moves the tab underline to the section at its top.
    private var scrollObservation: NotificationObservation?
    /// The grid.
    package let grid: ComposerEmojiGridView
    /// The footer band.
    package let footer = ComposerFillView(fill: .pickerFooter, radius: 0)
    /// The previewed emoji.
    package let previewGlyph = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerEmojiFrames.previewGlyphSize, weight: .regular, design: .standard), ink: FabricColor.color(.bodyText))
    /// The previewed emoji's name.
    package let previewName = ComposerPickerText.label(font: FabricFont.font(.pickerFooterName), ink: FabricColor.color(.bodyText))
    /// The previewed emoji's `:name:`.
    package let previewShortcode = ComposerPickerText.label(font: FabricFont.font(.pickerFooterShortcode), ink: FabricColor.color(.metaText))
    /// Skin Tone: the hand in the tone kept, then its title.
    package let skinToneButton = ActionButtonView(frame: .zero)
    /// Skin Tone's chooser: Slack's six hands over the footer.
    package let toneChooser = ComposerFillView(fill: .cardBackground, radius: ComposerEmojiFrames.chooserRadius, edge: .hairline)
    /// The chooser's title.
    private let toneTitle = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerPickerText.detailSize, weight: .bold, design: .standard), ink: FabricColor.color(.bodyText),
        text: L10n.emojiPickerChooseSkinTone())
    /// The chooser's six hands, the default first.
    package private(set) var toneButtons: [NSButton] = []
    /// Shown in the grid's place when no emoji matches the search.
    package let noMatch = ComposerPickerText.label(
        font: FabricFont.font(.pickerFooterShortcode), ink: FabricColor.color(.metaText), centered: true, text: L10n.emojiPickerNoMatch())
    /// Sends an assigned key through the picker's controller.
    var shortcutAction: (ShortcutCommand) -> (() -> Void)? = { _ in nil }

    /// Handles keys directly in the emoji popover's own AppKit window.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let command = ComposerShortcuts.pickerCommands.first(where: { command in
            ShortcutBindings.shared.keys(for: command).contains { $0.matches(event) }
        }), let action = shortcutAction(command) {
            action()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Called with the emoji the user chose.
    var onChoose: @MainActor (EmojiEntry) -> Void = { _ in }
    /// Called with the skin tone the user picked.
    var onTone: @MainActor (EmojiSkinTone) -> Void = { _ in }
    /// The tab whose section the grid shows at its top.
    package private(set) var activeSection: EmojiSection = .smileysAndPeople

    /// A picker drawing its emoji in `tone`.
    init(tone: EmojiSkinTone) {
        grid = ComposerEmojiGridView(tone: tone)
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: EmojiGridLayout.metric(0), height: EmojiGridLayout.metric(1))))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.emojiPickerLabel())
        build()
        grid.show(EmojiGridLayout.sections())
        refreshTone(tone)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The parts.
    private func build() {
        for section in EmojiSection.allCases {
            let tab = IconButton(symbol: SymbolUse(Self.symbol(of: section), ComposerEmojiFrames.categoryGlyph), tint: .iconButtonGlyph, label: section.title, shape: .composer)
            tab.tag = section.rawValue
            tab.target = self
            tab.action = #selector(tabChosen(_:))
            tabs.append(tab)
            addSubview(tab)
        }
        addSubview(stripRule)
        addSubview(tabUnderline)
        ComposerPickerText.configureSearch(
            search, placeholder: L10n.emojiPickerSearch(), font: FabricFont.font(size: ComposerEmojiFrames.searchTextSize, weight: .regular, design: .standard),
            ink: FabricColor.color(.composerText), placeholderInk: FabricColor.color(.composerPlaceholder))
        searchBox.addSubview(search)
        addSubview(searchBox)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = grid
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.refreshActiveSection()
        }
        addSubview(scroll)
        noMatch.isHidden = true
        addSubview(noMatch)
        addSubview(footer)
        [previewGlyph, previewName, previewShortcode].forEach(footer.addSubview)
        skinToneButton.isBordered = false
        skinToneButton.target = self
        skinToneButton.action = #selector(toggleToneChooser(_:))
        footer.addSubview(skinToneButton)
        toneChooser.addSubview(toneTitle)
        for tone in EmojiSkinTone.allCases {
            let button = ComposerPickerText.toneChoice(
                tone.hand, font: FabricFont.font(size: ComposerEmojiFrames.toneChoiceSize, weight: .regular, design: .standard),
                name: tone.label, target: self, action: #selector(toneChosen(_:)))
            button.tag = tone.rawValue
            toneButtons.append(button)
            toneChooser.addSubview(button)
        }
        toneChooser.isHidden = true
        addSubview(toneChooser)
        grid.onChoose = { [weak self] entry in
            self?.onChoose(entry)
        }
        grid.onPreview = { [weak self] entry in
            self?.preview(entry)
        }
    }

    /// The tab symbol of `section` (DESIGN.md 2.8, Picker categories).
    private static func symbol(of section: EmojiSection) -> SymbolName {
        switch section {
        case .smileysAndPeople: .fabricFaceSmiling
        case .nature: .leaf
        case .foodAndDrink: .forkKnife
        case .travelAndPlaces: .car
        case .activity: .sportscourt
        case .objects: .lightbulb
        case .symbols: .heart
        case .flags: .flag
        }
    }

    /// Places the strip, the field, the grid, the footer and the chooser.
    override package func layout() {
        super.layout()
        let toneWidth = skinToneButton.attributedTitle.size().width.rounded(.up) + (skinToneButton.image?.size.width ?? 0) + ComposerEmojiFrames.toneButtonPadding
        let frames = ComposerEmojiFrames(
            size: bounds.size, stripHeight: Self.stripHeight, footerHeight: Self.footerHeight, underline: Self.underline,
            categories: tabs.count, selected: activeSection.rawValue, toneWidth: toneWidth, tones: toneButtons.count)
        for (tab, rect) in zip(tabs, frames.tabs) { tab.frame = rect }
        stripRule.frame = frames.tabRule
        tabUnderline.frame = frames.activeTab
        searchBox.frame = frames.searchBox
        search.frame = frames.search
        scroll.frame = frames.grid
        grid.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(grid.layout.height, scroll.contentSize.height))
        noMatch.frame = frames.empty
        footer.frame = frames.footer
        previewGlyph.frame = frames.glyph
        previewName.frame = frames.name
        previewShortcode.frame = frames.shortcode
        skinToneButton.frame = frames.tone
        toneChooser.frame = frames.chooser
        toneTitle.frame = frames.chooserTitle
        for (button, rect) in zip(toneButtons, frames.toneChoices) { button.frame = rect }
    }

    /// Filters the grid to the emoji `text` finds, the first one chosen; an empty text shows every section again.
    package func filter(_ text: String) {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        if wanted.isEmpty {
            grid.show(EmojiGridLayout.sections())
        } else {
            grid.show([EmojiGridSection(title: L10n.emojiPickerResults(), section: nil, entries: EmojiTable.search(wanted, limit: EmojiTable.entries.count))])
            grid.choose(index: grid.layout.items.isEmpty ? nil : 0)
        }
        noMatch.isHidden = !grid.layout.items.isEmpty
        scroll.contentView.scroll(to: .zero)
        needsLayout = true
        refreshActiveSection()
    }

    /// The field's edge: Slack's focus colour while it has the focus.
    func searchFocused(_ focused: Bool) {
        searchBox.edge = focused ? .composerFocusRing : .pickerSearchEdge
    }

    /// Shows `entry` in the footer, or nothing.
    private func preview(_ entry: EmojiEntry?) {
        previewGlyph.stringValue = entry.map { $0.drawn(in: grid.tone) } ?? ""
        previewName.stringValue = entry?.shortNames.first?.replacingOccurrences(of: "_", with: " ") ?? ""
        previewShortcode.stringValue = entry?.shortcode ?? ""
    }

    /// Draws the grid, Skin Tone and the preview in `tone`.
    func refreshTone(_ tone: EmojiSkinTone) {
        grid.tone = tone
        ComposerPickerText.showTone(
            tone.hand, glyphFont: FabricFont.font(size: ComposerEmojiFrames.toneGlyphSize, weight: .regular, design: .standard),
            title: L10n.emojiPickerSkinTone(), titleFont: FabricFont.font(size: ComposerPickerText.titleSize, weight: .bold, design: .standard),
            ink: FabricColor.color(.metaText), in: skinToneButton)
        preview(grid.chosenEntry ?? grid.hoveredEntry)
        needsLayout = true
    }

    /// A tab scrolls the grid to its section.
    @objc private func tabChosen(_ sender: NSButton) {
        guard let section = EmojiSection(rawValue: sender.tag) else {
            return
        }
        showCategory(section)
    }

    /// Shows an emoji category and clears the picker filter, as the category tab does.
    func showCategory(_ section: EmojiSection) {
        if !search.stringValue.isEmpty {
            search.stringValue = ""
            filter("")
        }
        scrollTo(section)
    }

    /// Scrolls the grid so `section`'s heading is at its top, and underlines its tab.
    package func scrollTo(_ section: EmojiSection) {
        layoutSubtreeIfNeeded()
        guard let top = grid.layout.top(of: section) else {
            return
        }
        let limit = max(grid.frame.height - scroll.contentSize.height, 0)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: min(top, limit)))
        scroll.reflectScrolledClipView(scroll.contentView)
        activeSection = section
        needsLayout = true
    }

    /// The underline follows the section at the grid's top.
    private func refreshActiveSection() {
        let shown = grid.layout.section(at: scroll.contentView.bounds.minY + 1) ?? activeSection
        if shown != activeSection {
            activeSection = shown
            needsLayout = true
        }
    }

    /// Skin Tone shows or hides the six hands.
    @objc func toggleToneChooser(_ sender: Any?) {
        toneChooser.isHidden.toggle()
    }

    /// A hand was picked.
    @objc private func toneChosen(_ sender: NSButton) {
        guard let tone = EmojiSkinTone(rawValue: sender.tag) else {
            return
        }
        pick(tone)
    }

    /// Picks `tone`, as its hand does: the grid draws in it, the boxes keep it, and the hands go.
    package func pick(_ tone: EmojiSkinTone) {
        toneChooser.isHidden = true
        refreshTone(tone)
        onTone(tone)
    }
}

/// One section of the grid: its heading and its emoji.
nonisolated package struct EmojiGridSection: Sendable, Equatable {
    /// The heading.
    package let title: String
    /// The section it is, or nil for search results.
    package let section: EmojiSection?
    /// Its emoji, in order.
    package let entries: [EmojiEntry]
}

/// Where the grid draws its headings and cells (`composer/033`, SM55): a 32 pt heading per section, then its emoji in rows
/// of 9 cells, 37 by 33 pt, from 14 pt in.
nonisolated package struct EmojiGridLayout: Sendable {
    /// Cells to a row.
    package static let columns = Int(metric(5))
    /// A cell's size.
    package static let cell = CGSize(width: metric(3), height: metric(4))
    /// A heading's height.
    package static let heading: CGFloat = 32
    /// The cells' and headings' inset from the leading edge.
    package static let inset = ComposerEmojiFrames.inset

    /// The `reactionPicker` token's number at `index`: width, height, strip, cell width, cell height, columns, glyph,
    /// footer.
    package static func metric(_ index: Int) -> CGFloat {
        let numbers = MetricToken.reactionPicker.numbers
        return numbers.indices.contains(index) ? numbers[index] : 0
    }

    /// One heading.
    package struct Heading: Sendable {
        /// Its text.
        package let title: String
        /// Its section, nil for search results.
        package let section: EmojiSection?
        /// Its frame.
        package let frame: CGRect
    }

    /// One cell.
    package struct Item: Sendable {
        /// Its emoji.
        package let entry: EmojiEntry
        /// Its frame.
        package let frame: CGRect
    }

    /// The headings, in order.
    package let headings: [Heading]
    /// The cells, in order.
    package let items: [Item]
    /// The grid's height.
    package let height: CGFloat

    /// The layout of `sections`.
    package init(_ sections: [EmojiGridSection]) {
        var headings: [Heading] = []
        var items: [Item] = []
        var y: CGFloat = 0
        let rowWidth = CGFloat(Self.columns) * Self.cell.width
        for section in sections {
            headings.append(Heading(title: section.title, section: section.section, frame: CGRect(x: Self.inset, y: y, width: rowWidth, height: Self.heading)))
            y += Self.heading
            for (index, entry) in section.entries.enumerated() {
                let origin = CGPoint(x: Self.inset + CGFloat(index % Self.columns) * Self.cell.width, y: y + CGFloat(index / Self.columns) * Self.cell.height)
                items.append(Item(entry: entry, frame: CGRect(origin: origin, size: Self.cell)))
            }
            y += CGFloat((section.entries.count + Self.columns - 1) / Self.columns) * Self.cell.height
        }
        self.headings = headings
        self.items = items
        height = y + 8
    }

    /// Every section of the table, in Slack's order.
    package static func sections() -> [EmojiGridSection] {
        let grouped = Dictionary(grouping: EmojiTable.entries, by: \.section)
        return EmojiSection.allCases.map { EmojiGridSection(title: $0.title, section: $0, entries: grouped[$0] ?? []) }
    }

    /// The index of the cell at `point`.
    package func index(at point: CGPoint) -> Int? {
        items.firstIndex { $0.frame.contains(point) }
    }

    /// The top of `section`'s heading.
    package func top(of section: EmojiSection) -> CGFloat? {
        headings.first { $0.section == section }?.frame.minY
    }

    /// The section whose heading or cells lie at `y`.
    package func section(at y: CGFloat) -> EmojiSection? {
        headings.last { $0.frame.minY <= y }?.section ?? headings.first?.section
    }
}

/// The grid: every heading in `pickerSection` and every emoji at Slack's 22 pt in its cell, the hovered or
/// pointer target on a lilac plate and the keyboard choice under a separate focus outline.
package final class ComposerEmojiGridView: ComposerFlippedView {
    /// What the grid shows.
    package private(set) var layout = EmojiGridLayout([])
    /// The tone emoji are drawn in.
    package var tone: EmojiSkinTone {
        didSet { needsDisplay = true }
    }
    /// The hovered cell.
    package private(set) var hovered: Int?
    /// The keyboard-chosen cell.
    package private(set) var chosen: Int?
    /// A native pointer press must release on the same entry.
    private var pressed: Int?
    /// Whether a dragged pointer still reaches the pressed entry.
    private var pressInside = false
    /// Called with the emoji clicked.
    var onChoose: @MainActor (EmojiEntry) -> Void = { _ in }
    /// Called with the emoji the footer previews.
    var onPreview: @MainActor (EmojiEntry?) -> Void = { _ in }
    /// Each cell's accessibility element, a button named by the emoji's name that chooses it when pressed, kept while
    /// the grid shows these cells (`PressableElement`).
    private var cellElements: [PressableElement] = []

    /// A grid drawing its emoji in `tone`.
    init(tone: EmojiSkinTone) {
        self.tone = tone
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.emojiPickerLabel())
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `sections`, nothing hovered or chosen.
    func show(_ sections: [EmojiGridSection]) {
        layout = EmojiGridLayout(sections)
        hovered = nil
        chosen = nil
        pressed = nil
        pressInside = false
        frame.size.height = layout.height
        cellElements = layout.items.indices.map { index in
            PressableElement(label: layout.items[index].entry.name, frame: layout.items[index].frame, in: self) { [weak self] in
                self?.click(index: index)
            }
        }
        needsDisplay = true
        onPreview(nil)
    }

    /// The emoji hovered.
    package var hoveredEntry: EmojiEntry? {
        hovered.flatMap { layout.items.indices.contains($0) ? layout.items[$0].entry : nil }
    }

    /// The emoji chosen with the keyboard.
    package var chosenEntry: EmojiEntry? {
        chosen.flatMap { layout.items.indices.contains($0) ? layout.items[$0].entry : nil }
    }

    /// Chooses the cell at `index` with the keyboard, scrolled into view, and previews it.
    package func choose(index: Int?) {
        chosen = index.flatMap { layout.items.indices.contains($0) ? $0 : nil }
        if let chosen {
            scrollToVisible(layout.items[chosen].frame.insetBy(dx: 0, dy: -EmojiGridLayout.heading))
        }
        needsDisplay = true
        onPreview(chosenEntry ?? hoveredEntry)
    }

    /// Moves the keyboard choice by `step` cells, from the first cell when none is chosen.
    func moveChoice(by step: Int) {
        guard !layout.items.isEmpty else {
            return
        }
        guard let chosen else {
            choose(index: 0)
            return
        }
        choose(index: min(max(chosen + step, 0), layout.items.count - 1))
    }

    /// The headings and the cells under `dirtyRect`.
    override package func draw(_ dirtyRect: NSRect) {
        let heading = FabricFont.font(.pickerSection)
        let headingInk = FabricColor.color(.bodyText)
        for item in layout.headings where item.frame.intersects(dirtyRect) {
            ComposerEmojiCell.drawHeading(item.title, in: item.frame, font: heading, ink: headingInk)
        }
        let glyph = FabricFont.font(size: EmojiGridLayout.metric(6), weight: .regular, design: .standard)
        let hoverInk = FabricColor.color(.pickerCellHover)
        let pressedInk = FabricColor.color(.suggestionPressed)
        let focusInk = FabricColor.color(.link)
        for (index, item) in layout.items.enumerated() where item.frame.intersects(dirtyRect) {
            ComposerEmojiCell.drawGlyph(
                item.entry.drawn(in: tone), font: glyph, in: item.frame, state: InteractionState(isHovered: hovered == index, isPressed: pressed == index && pressInside, isFocused: chosen == index),
                hoverInk: hoverInk, pressInk: pressedInk, focusInk: focusInk)
        }
    }

    /// Hover follows the pointer.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    /// The pointer moved over the grid: the cell under it is hovered and previewed.
    override package func mouseMoved(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
    }

    /// The pointer left the grid.
    override package func mouseExited(with event: NSEvent) {
        hover(at: nil)
    }

    /// Hovers the cell at `point`, or none.
    package func hover(at point: CGPoint?) {
        let index = point.flatMap(layout.index(at:))
        guard index != hovered else {
            return
        }
        hovered = index
        needsDisplay = true
        onPreview(chosenEntry ?? hoveredEntry)
    }

    /// A press displays its candidate while AppKit follows the pointer.
    override package func mouseDown(with event: NSEvent) {
        pressed = index(at: event)
        pressInside = pressed != nil
        needsDisplay = true
    }

    /// Releasing over a different cell cancels the original press.
    override package func mouseDragged(with event: NSEvent) {
        pressInside = pressed != nil && pressed == index(at: event)
        needsDisplay = true
    }

    /// A release over the same emoji chooses it. The keyboard selection is independent.
    override package func mouseUp(with event: NSEvent) {
        let accepted = pressed
        pressed = nil
        pressInside = false
        needsDisplay = true
        if let accepted, accepted == index(at: event) {
            click(index: accepted)
        }
    }

    /// Finds the measured cell at a native pointer event.
    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return visibleRect.contains(point) ? layout.index(at: point) : nil
    }

    /// The cells, as buttons VoiceOver reads by the emoji's names and presses to choose them.
    override package func accessibilityChildren() -> [Any]? {
        cellElements
    }

    /// Chooses the cell at `index`, as a click on it does.
    package func click(index: Int) {
        guard layout.items.indices.contains(index) else {
            return
        }
        onChoose(layout.items[index].entry)
    }
}
