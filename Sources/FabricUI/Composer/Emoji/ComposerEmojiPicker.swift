package import AppKit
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
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = self
            popover.contentSize = Self.size
            popover.delegate = self
            self.popover = popover
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .minY : .maxY)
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
    package static let inset: CGFloat = 14
    /// The search field's height, Slack's.
    package static let searchHeight: CGFloat = 36
    /// The field's corner radius, Slack's.
    package static let searchRadius: CGFloat = 6
    /// The underline of the section the grid shows, the sheets' tab underline.
    package static let underline: CGFloat = FabricMetric[.tabUnderline]

    /// One tab per section, in order.
    package private(set) var tabs: [ComposerSymbolButton] = []
    /// The underline under the tab of the section shown.
    package let tabUnderline = EmojiTabUnderline()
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
    package let previewGlyph = NSTextField(labelWithString: "")
    /// The previewed emoji's name.
    package let previewName = NSTextField(labelWithString: "")
    /// The previewed emoji's `:name:`.
    package let previewShortcode = NSTextField(labelWithString: "")
    /// Skin Tone: the hand in the tone kept, then its title.
    package let skinToneButton = NSButton(title: "", target: nil, action: nil)
    /// Skin Tone's chooser: Slack's six hands over the footer.
    package let toneChooser = ComposerFillView(fill: .cardBackground, radius: 8, edge: .hairline)
    /// The chooser's title.
    private let toneTitle = NSTextField(labelWithString: L10n.emojiPickerChooseSkinTone())
    /// The chooser's six hands, the default first.
    package private(set) var toneButtons: [NSButton] = []
    /// Shown in the grid's place when no emoji matches the search.
    package let noMatch = NSTextField(labelWithString: L10n.emojiPickerNoMatch())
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
            let tab = ComposerSymbolButton(symbol: SymbolUse(Self.symbol(of: section), 16), tint: .composerGlyph, label: section.title)
            tab.tag = section.rawValue
            tab.target = self
            tab.action = #selector(tabChosen(_:))
            tabs.append(tab)
            addSubview(tab)
        }
        addSubview(stripRule)
        addSubview(tabUnderline)
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = FabricFont.font(size: 15, weight: .regular, design: .standard)
        search.textColor = FabricColor.color(.composerText)
        search.placeholderAttributedString = NSAttributedString(
            string: L10n.emojiPickerSearch(),
            attributes: [.font: FabricFont.font(size: 15, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.composerPlaceholder)])
        search.setVoiceOverLabel(L10n.emojiPickerSearch())
        search.cell?.isScrollable = true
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
        noMatch.font = FabricFont.font(.pickerFooterShortcode)
        noMatch.textColor = FabricColor.color(.metaText)
        noMatch.alignment = .center
        noMatch.isHidden = true
        addSubview(noMatch)
        addSubview(footer)
        previewGlyph.font = FabricFont.font(size: 28, weight: .regular, design: .standard)
        previewName.font = FabricFont.font(.pickerFooterName)
        previewName.textColor = FabricColor.color(.bodyText)
        previewShortcode.font = FabricFont.font(.pickerFooterShortcode)
        previewShortcode.textColor = FabricColor.color(.metaText)
        for label in [previewGlyph, previewName, previewShortcode] {
            label.lineBreakMode = .byTruncatingTail
            footer.addSubview(label)
        }
        skinToneButton.isBordered = false
        skinToneButton.target = self
        skinToneButton.action = #selector(toggleToneChooser(_:))
        footer.addSubview(skinToneButton)
        toneTitle.font = FabricFont.font(size: 12, weight: .bold, design: .standard)
        toneTitle.textColor = FabricColor.color(.bodyText)
        toneChooser.addSubview(toneTitle)
        for tone in EmojiSkinTone.allCases {
            let button = NSButton(title: tone.hand, target: self, action: #selector(toneChosen(_:)))
            button.isBordered = false
            button.font = FabricFont.font(size: 22, weight: .regular, design: .standard)
            button.tag = tone.rawValue
            button.setVoiceOverLabel(tone.label)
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
        let width = bounds.width
        let tabWidth = (width - 2 * Self.inset) / CGFloat(max(tabs.count, 1))
        for (index, tab) in tabs.enumerated() {
            tab.frame = CGRect(x: Self.inset + CGFloat(index) * tabWidth, y: 0, width: tabWidth, height: Self.stripHeight - Self.underline)
        }
        stripRule.frame = CGRect(x: 0, y: Self.stripHeight - 1, width: width, height: 1)
        let active = tabs[activeSection.rawValue].frame
        tabUnderline.frame = CGRect(x: active.minX, y: Self.stripHeight - Self.underline, width: active.width, height: Self.underline)
        searchBox.frame = CGRect(x: Self.inset, y: Self.stripHeight + Self.inset, width: width - 2 * Self.inset, height: Self.searchHeight)
        search.frame = CGRect(x: 12, y: (Self.searchHeight - 20) / 2, width: searchBox.frame.width - 24, height: 20)
        let gridTop = searchBox.frame.maxY + 10
        let footerTop = bounds.height - Self.footerHeight
        scroll.frame = CGRect(x: 0, y: gridTop, width: width, height: max(footerTop - gridTop, 0))
        grid.frame = CGRect(x: 0, y: 0, width: width, height: max(grid.layout.height, scroll.contentSize.height))
        noMatch.frame = CGRect(x: Self.inset, y: gridTop + 24, width: width - 2 * Self.inset, height: 18)
        footer.frame = CGRect(x: 0, y: footerTop, width: width, height: Self.footerHeight)
        let centre = Self.footerHeight / 2
        previewGlyph.frame = CGRect(x: Self.inset, y: centre - 17, width: 36, height: 34)
        let textLeading = Self.inset + 44
        let toneWidth = skinToneButton.attributedTitle.size().width.rounded(.up) + (skinToneButton.image?.size.width ?? 0) + 8
        skinToneButton.frame = CGRect(x: width - Self.inset - toneWidth, y: centre - 14, width: toneWidth, height: 28)
        let textWidth = max(skinToneButton.frame.minX - 8 - textLeading, 0)
        previewName.frame = CGRect(x: textLeading, y: centre - 19, width: textWidth, height: 20)
        previewShortcode.frame = CGRect(x: textLeading, y: centre + 1, width: textWidth, height: 17)
        let chooser = CGSize(width: CGFloat(toneButtons.count) * 34 + 24, height: 80)
        toneChooser.frame = CGRect(x: width - Self.inset - chooser.width, y: footerTop - chooser.height + 8, width: chooser.width, height: chooser.height)
        toneTitle.frame = CGRect(x: 12, y: 10, width: chooser.width - 24, height: 16)
        for (index, button) in toneButtons.enumerated() {
            button.frame = CGRect(x: 12 + CGFloat(index) * 34, y: 34, width: 34, height: 36)
        }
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

    /// `hand` drawn at 16 pt as Skin Tone's picture, followed by the space that used to stand between it and the title.
    static func handImage(_ hand: String) -> NSImage {
        let text = NSAttributedString(string: hand, attributes: [.font: FabricFont.font(size: 16, weight: .regular, design: .standard)])
        let size = text.size()
        let space = NSAttributedString(string: " ", attributes: [.font: FabricFont.font(size: 16, weight: .regular, design: .standard)]).size().width
        return NSImage(size: CGSize(width: (size.width + space).rounded(.up), height: size.height.rounded(.up)), flipped: false) { _ in
            text.draw(at: .zero)
            return true
        }
    }

    /// Draws the grid, Skin Tone and the preview in `tone`.
    func refreshTone(_ tone: EmojiSkinTone) {
        grid.tone = tone
        // The hand is the button's picture and "Skin Tone" its title, so VoiceOver reads the title it shows (3.32.3).
        skinToneButton.image = Self.handImage(tone.hand)
        skinToneButton.imagePosition = .imageLeading
        skinToneButton.attributedTitle = NSAttributedString(
            string: L10n.emojiPickerSkinTone(),
            attributes: [.font: FabricFont.font(size: 13, weight: .bold, design: .standard), .foregroundColor: FabricColor.color(.metaText)])
        skinToneButton.setVoiceOverLabel(L10n.emojiPickerSkinTone())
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

/// The 2 pt `tabUnderline` under the tab of the section the grid shows, as a sheet's tab takes it (C50, C67).
package final class EmojiTabUnderline: NSView {
    /// An underline.
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The layer draws the colour.
    override package var wantsUpdateLayer: Bool {
        true
    }

    /// Resolves the theme's underline in the view's appearance.
    override package func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = FabricColor.color(ThemeColourRole.tabUnderline).cgColor
        }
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
    package static let inset: CGFloat = 14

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
/// keyboard-chosen one on Slack's lilac (`pickerCellHover`, radius 8); a click chooses.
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
        let heading: [NSAttributedString.Key: Any] = [.font: FabricFont.font(.pickerSection), .foregroundColor: FabricColor.color(.bodyText)]
        for item in layout.headings where item.frame.intersects(dirtyRect) {
            NSAttributedString(string: item.title, attributes: heading).draw(at: CGPoint(x: item.frame.minX + 2, y: item.frame.minY + 8))
        }
        FabricColor.color(.pickerCellHover).setFill()
        for index in Set([hovered, chosen].compactMap(\.self)) where layout.items.indices.contains(index) {
            NSBezierPath(roundedRect: layout.items[index].frame.insetBy(dx: 1, dy: 0), xRadius: 8, yRadius: 8).fill()
        }
        let glyph: [NSAttributedString.Key: Any] = [.font: FabricFont.font(size: EmojiGridLayout.metric(6), weight: .regular, design: .standard)]
        for item in layout.items where item.frame.intersects(dirtyRect) {
            let text = NSAttributedString(string: item.entry.drawn(in: tone), attributes: glyph)
            let size = text.size()
            text.draw(at: CGPoint(x: item.frame.midX - size.width / 2, y: item.frame.midY - size.height / 2))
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
        onPreview(hoveredEntry ?? chosenEntry)
    }

    /// A click on an emoji chooses it.
    override package func mouseDown(with event: NSEvent) {
        guard let index = layout.index(at: convert(event.locationInWindow, from: nil)) else {
            return
        }
        onChoose(layout.items[index].entry)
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
