package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout

/// Slack's emoji picker, opened by the message box's and the edit's Emoji, and for a reaction by the control it came from
/// (`Placement.reaction`), as a card drawn in the window, one at a time in each window: a strip of tabs
/// (search, then each section), a search field with the focus, Frequently Used (the account's recent emoji) and every
/// emoji under its section headings, and a footer previewing the hovered or keyboard-chosen emoji with its `:name:` beside
/// Skin Tone. Typing filters the grid to the emoji whose short names (or Unicode names) hold the text; ↓ and ↑ move the
/// choice a row, ← and → a cell, Return chooses, Escape or a click outside closes. A click on an emoji chooses it. Skin
/// Tone shows Slack's six hands; the tone picked is drawn in the grid and inserted, and kept as the boxes' one default.
///
/// Off screen (`SurfacePresentation.offscreen`) nothing is ordered and the recorder notes each show and close.
///
/// ```swift
/// let picker = EmojiPickerController(preferences: formatting, presentation: .onScreen)
/// picker.onChoose = { emoji in textView.insertText(emoji, replacementRange: textView.selectedRange()) }
/// picker.show(from: emojiButton)
/// ```
package final class EmojiPickerController: ProgrammaticViewController, NSTextFieldDelegate {
    /// Where the card goes.
    package enum Placement {
        /// Above the message box's Emoji, as Slack places it by its Emoji button.
        case composer
        /// By the reaction control it came from, or `rect` in its coordinates, below the window's toolbar.
        case reaction(rect: NSRect?)
        /// The status sheet is shorter than the picker, so give the grid a child panel.
        case status
    }

    /// The picker's size, Slack's.
    package static let size = ComposerEmojiFrames.size
    /// The picker showing on screen in each window.
    private static var shown: [ObjectIdentifier: EmojiPickerController] = [:]

    /// Where the skin tone is kept.
    package let preferences: ComposerFormattingPreference
    /// Whether the card goes on screen.
    private let presentation: SurfacePresentation
    /// Called with the emoji chosen, in the skin tone chosen; the picker closes first.
    package var onChoose: @MainActor (String) -> Void = { _ in }
    /// Called once the picker closed.
    package var onClose: @MainActor () -> Void = {}
    /// Called after `onClose` when the picker closed with nothing chosen.
    package var onCancel: @MainActor () -> Void = {}
    /// Whether the close under way is a choice's.
    private var choosing = false
    /// The click monitor that closes the card on a click outside it, while it shows on screen.
    private var outsideClicks: Any?
    /// Keeps a live search, selection and skin tone chooser inside a resized window.
    private var resizeObservation: NotificationObservation?
    /// What had the keyboard before the card took it, which gets it back when the card closes.
    package private(set) weak var previousResponder: NSResponder?
    /// Small dialogs cannot fit a full grid inside their content view.
    private weak var sheetPopover: CardPopover?
    package private(set) var isShown = false
    /// The picker's view, built with the controller.
    package let pickerView: ComposerEmojiPickerView

    /// A picker drawing in the tone `preferences` keep, offering `frequentlyUsed` first, shown as `presentation` says.
    package init(preferences: ComposerFormattingPreference, presentation: SurfacePresentation, frequentlyUsed: [String] = []) {
        self.preferences = preferences
        self.presentation = presentation
        pickerView = ComposerEmojiPickerView(tone: preferences.skinTone, frequentlyUsed: EmojiGridLayout.entries(of: frequentlyUsed))
        super.init()
        pickerView.search.delegate = self
        pickerView.search.target = self
        pickerView.search.action = #selector(searchConfirmed(_:))
        // Only Return or AXConfirm chooses; the field ending its editing as the picker closes does not.
        pickerView.search.cell?.sendsActionOnEndEditing = false
        pickerView.onChoose = { [weak self] entry in
            self?.choose(entry)
        }
        pickerView.onTone = { [weak self] tone in
            self?.preferences.skinTone = tone
        }
    }

    override package func loadView() {
        view = pickerView
    }

    /// The picker showing on screen in `window`, if one shows.
    package static func showing(in window: NSWindow?) -> EmojiPickerController? {
        window.flatMap { shown[ObjectIdentifier($0)] }
    }

    /// Shows the picker by `anchor` as `placement` places it, with the focus in its search field; another picker showing
    /// in the window closes first.
    package func show(from anchor: NSView, placement: Placement = .composer) {
        loadViewIfNeeded()
        isShown = true
        pickerView.shortcutAction = { [weak self] command in self?.action(for: command) }
        switch presentation {
        case .onScreen:
            guard let window = FormKit.window(of: anchor), let content = window.contentView else {
                isShown = false
                onClose()
                return
            }
            if let other = Self.showing(in: window), other !== self {
                other.close()
            }
            TimelineHoverPreview.shared.pause(in: window)
            pickerView.clearQuickReactions()
            if case .reaction = placement, let owner = window.windowController as? any RecentReactionsOwner {
                pickerView.offer(owner.recentReactions.quick) { [weak self] key in self?.choose(emoji: key) }
            }
            if case .status = placement {
                // Keep the sheet's field editor and its selection intact. The grid takes the keyboard
                // in a child panel and can extend beyond the dialog's short content area.
                preferredContentSize = Self.size
                let card = CardPopover(content: self, usesWindowShadow: true)
                card.cornerRadius = 8
                card.togglesFromAnchor = true
                card.onClose = { [weak self] in self?.close() }
                sheetPopover = card
                card.show(relativeTo: anchor.bounds, of: anchor, placement: .below)
                guard let panel = card.panel else {
                    close()
                    return
                }
                focusSearch(in: panel)
                return
            }
            let rect: CGRect? = if case .reaction(let source) = placement { source } else { nil }
            let original = anchor.convert(rect ?? anchor.bounds, to: nil)
            place(placement, from: original, in: content, window: window)
            resizeObservation = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: window, delivery: .duringPost) {
                [weak self, weak window, weak anchor] in
                guard let self, isShown, let window, let content = window.contentView else { return }
                window.layoutIfNeeded()
                // A transient message action bar can disappear as its row moves.
                let source = anchor.flatMap { FormKit.window(of: $0) === window ? $0.convert(rect ?? $0.bounds, to: nil) : nil }
                place(placement, from: source ?? original, in: content, window: window)
            }
            content.addSubview(pickerView, positioned: .above, relativeTo: nil)
            Self.shown[ObjectIdentifier(window)] = self
            previousResponder = window.firstResponder
            focusSearch(in: window)
            outsideClicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, event.windowNumber == window.windowNumber else {
                    return event
                }
                if self.pickerView.bounds.contains(self.pickerView.convert(event.locationInWindow, from: nil)) {
                    return event
                }
                // A click outside only closes the card, as the reaction and sticker pickers' do.
                self.close()
                return nil
            }
        case .offscreen(let recorder):
            recorder.recordShown(.emojiPicker)
        }
    }

    /// The content view includes the title bar in Fabric. Use window coordinates for both anchors
    /// and reserve the toolbar before fitting the scrollable grid.
    private func place(_ placement: Placement, from source: CGRect, in content: NSView, window: NSWindow) {
        let bounds = content.convert(content.bounds, to: nil)
        let toolbar = window is ShellWindow ? FabricMetric.toolbarBand : 0
        let frame: CGRect
        switch placement {
        case .composer:
            var area = bounds
            area.size.height = max(area.height - toolbar, 0)
            frame = ComposerEmojiFrames.placement(size: MenuCardViewport.fittedSize(Self.size, in: area), anchor: source, in: area)
        case .status:
            return
        case .reaction:
            frame = ReactionPickerPlacement.frame(of: Self.size, from: source, in: bounds, toolbarHeight: toolbar, flipped: false)
            pickerView.quickEdge = frame.midY < source.midY ? .top : .bottom
        }
        pickerView.frame = content.convert(frame, from: nil)
    }

    /// The search field takes the first keystroke in both an inline picker and a dialog's child panel.
    private func focusSearch(in window: NSWindow) {
        window.makeFirstResponder(pickerView.search)
        (pickerView.search.currentEditor() as? NSTextView)?.insertionPointColor = FabricColor.color(.pickerSearchText)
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
                guard let view = self?.pickerView else { return }
                view.toneChooser.isHidden = true
                FormKit.window(of: view)?.makeFirstResponder(view.search)
            }
        case ComposerPickerCommand.emojiUp.shortcut.id: return { grid.moveChoice(by: -EmojiGridLayout.columns) }
        case ComposerPickerCommand.emojiDown.shortcut.id: return { grid.moveChoice(by: EmojiGridLayout.columns) }
        case ComposerPickerCommand.emojiLeft.shortcut.id: return { grid.moveChoice(by: -1) }
        case ComposerPickerCommand.emojiRight.shortcut.id: return { grid.moveChoice(by: 1) }
        case ComposerPickerCommand.chooseEmoji.shortcut.id:
            guard let entry = grid.highlightedEntry else { return nil }
            return { [weak self] in self?.choose(entry) }
        case ComposerPickerCommand.emojiTones.shortcut.id: return { [weak self] in self?.pickerView.toggleToneChooser(nil) }
        case ComposerPickerCommand.closeEmoji.shortcut.id: return { [weak self] in self?.cancel() }
        default: return nil
        }
    }

    /// Chooses `entry`: closes, then hands it on in the skin tone kept.
    package func choose(_ entry: EmojiEntry) {
        choose(emoji: entry.drawn(in: preferences.skinTone))
    }

    private func choose(emoji: String) {
        guard isShown else { return }
        choosing = true
        close()
        choosing = false
        onChoose(emoji)
    }

    /// Escape backs out one level. A person changing their mind about the tone still has
    /// the same results, selection and insertion point.
    private func cancel() {
        if pickerView.toneChooser.isHidden {
            close()
        } else {
            pickerView.toneChooser.isHidden = true
        }
    }

    /// Closes the picker; nothing is chosen.
    package func close(restoringFocus: Bool = true) {
        guard isShown else {
            return
        }
        isShown = false
        pickerView.toneChooser.isHidden = true
        resizeObservation = nil
        switch presentation {
        case .onScreen:
            if let card = sheetPopover {
                sheetPopover = nil
                card.close()
                break
            }
            let window = FormKit.window(of: pickerView)
            if let window, Self.shown[ObjectIdentifier(window)] === self {
                Self.shown[ObjectIdentifier(window)] = nil
            }
            pickerView.removeFromSuperview()
            if let outsideClicks {
                NSEvent.removeMonitor(outsideClicks)
            }
            outsideClicks = nil
            if restoringFocus { window?.makeFirstResponder(previousResponder) }
        case .offscreen(let recorder):
            if recorder.isVisible(.emojiPicker) {
                recorder.recordHidden(.emojiPicker)
            }
        }
        onClose()
        if !choosing {
            onCancel()
        }
    }

    /// An Accessibility confirm in the search field does what Return does: chooses the emoji chosen.
    @objc private func searchConfirmed(_ sender: Any?) {
        if let entry = pickerView.grid.highlightedEntry {
            choose(entry)
        }
    }

    /// Each keystroke in the search field filters the grid.
    package func controlTextDidChange(_ notification: Notification) {
        pickerView.filter(pickerView.search.stringValue)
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
        case #selector(NSResponder.moveRight(_:)) where grid.highlightedEntry != nil: grid.moveChoice(by: 1)
        case #selector(NSResponder.moveLeft(_:)) where grid.highlightedEntry != nil: grid.moveChoice(by: -1)
        case #selector(NSResponder.insertNewline(_:)):
            if let entry = grid.highlightedEntry {
                choose(entry)
            }
        case #selector(NSResponder.cancelOperation(_:)): cancel()
        default: return false
        }
        return true
    }
}

/// The picker's card, laid out as Slack's (`ComposerEmojiFrames`): the tab strip, the search field, the list with its
/// pinned heading, the footer and Skin Tone's chooser.
package final class ComposerEmojiPickerView: ComposerPickerCard {
    /// The search field's corner radius, Slack's.
    package static let searchRadius = ComposerEmojiFrames.searchRadius

    /// One tab per place the strip shows: search first, then each section in order.
    package private(set) var tabs: [IconButton] = []
    /// The underline under the shown tab.
    package let tabUnderline = ComposerSurfacePlate(radius: 0) { (FabricColor.color(.pageTabBar), nil) }
    /// The search field's box, whose ring and halo the card draws.
    package let searchBox = ComposerFillView(fill: nil, radius: ComposerEmojiPickerView.searchRadius)
    package let search = AccessibleTextField(string: "")
    /// The grid's scroll view.
    package let scroll = NSScrollView()
    /// Where the pointer is in the window; nil reads the window's.
    package var pointerSource: (() -> CGPoint)?
    /// The grid's scrolling, which moves the tab underline and the pinned heading to the section at its top.
    private var scrollObservation: NotificationObservation?
    package let grid: ComposerEmojiGridView
    /// The pinned heading over the list's top.
    private let stickyHeading = ComposerFillView(fill: .pickerHeadingBand, radius: 0)
    /// The pinned heading's words.
    package let stickyTitle = ComposerPickerText.label(font: FabricFont.font(.pickerSection), ink: FabricColor.color(.bodyText))
    /// The footer band's contents; the card draws its fill.
    package let footer = ComposerFillView(fill: nil, radius: 0)
    /// The previewed emoji.
    package let previewGlyph = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerEmojiFrames.previewGlyphSize, weight: .regular, design: .standard), ink: FabricColor.color(.bodyText))
    /// The previewed emoji's name.
    package let previewName = ComposerPickerText.label(font: FabricFont.font(.pickerFooterName), ink: FabricColor.color(.metaText))
    /// The previewed emoji's `:name:`.
    package let previewShortcode = ComposerPickerText.label(font: FabricFont.font(.pickerFooterShortcode), ink: FabricColor.color(.metaText))
    /// Skin Tone: the toggle over its hand and title.
    package let skinToneButton = ContentButton(title: "", style: .plain)
    /// The toggle's hand in the tone kept.
    private let toneHand = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerEmojiFrames.toneGlyphSize, weight: .regular, design: .standard), ink: FabricColor.color(.bodyText))
    /// The toggle's title.
    private let toneLabel = ComposerPickerText.label(
        font: FabricFont.font(size: 14.4, weight: .bold, design: .standard), ink: FabricColor.color(.pickerSkinTone), text: L10n.emojiPickerSkinTone())
    /// Skin Tone's chooser: Slack's six hands over the footer.
    package let toneChooser = ComposerFillView(fill: .cardBackground, radius: ComposerEmojiFrames.chooserRadius, edge: .hairline)
    /// The chooser's title.
    private lazy var toneTitle = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerPickerText.detailSize, weight: .bold, design: .standard), ink: FabricColor.color(.bodyText),
        text: L10n.emojiPickerChooseSkinTone())
    /// The chooser's six hands, the default first.
    package private(set) var toneButtons: [NSButton] = []
    /// Shown in the grid's place when no emoji matches the search, as Slack's heading over the empty results.
    package let noMatch = ComposerPickerText.label(font: FabricFont.font(.pickerSection), ink: FabricColor.color(.bodyText), text: L10n.emojiPickerNoMatch())
    /// Sends an assigned key through the picker's controller.
    var shortcutAction: (ShortcutCommand) -> (() -> Void)? = { _ in nil }
    /// The emoji Frequently Used offers.
    private let frequentlyUsed: [EmojiEntry]

    /// Handles keys directly in the picker's window.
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
    /// The section whose tab is underlined; nil for the search tab, which stands for the list's top and search results.
    package private(set) var activeSection: EmojiSection?

    /// A picker drawing its emoji in `tone`, offering `frequentlyUsed` first.
    init(tone: EmojiSkinTone, frequentlyUsed: [EmojiEntry] = []) {
        grid = ComposerEmojiGridView(tone: tone)
        self.frequentlyUsed = frequentlyUsed
        super.init(
            size: ComposerEmojiFrames.size, shadow: MenuCardLayout.shadow(), radius: ComposerEmojiFrames.radius, edge: { FabricColor.color(.pickerRing) },
            edgeOutside: true
        ) { FabricColor.color(.cardBackground) }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.emojiPickerLabel())
        build()
        grid.show(EmojiGridLayout.sections(frequentlyUsed: frequentlyUsed))
        refreshTone(tone)
        refreshActiveSection()
    }

    /// A tab's glyph on a canvas that puts it at Slack's inset once the button centres the canvas in the tab.
    private static func tabImage(_ glyph: IconOutline) -> NSImage {
        let side = ComposerEmojiFrames.tabGlyph
        let inset = ComposerEmojiFrames.tabGlyphInset
        let tab = ComposerEmojiFrames.tabSize
        let source = glyph.image(side: side)
        let canvas = NSImage(size: CGSize(width: tab.width - 2 * inset.x, height: tab.height - 2 * inset.y), flipped: true) { _ in
            source.draw(in: CGRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            return true
        }
        canvas.isTemplate = true
        return canvas
    }

    /// The parts.
    private func build() {
        let places: [(IconOutline, String)] = [(.search, L10n.emojiPickerSearch())] + EmojiSection.allCases.map { (Self.glyph(of: $0), $0.title) }
        for (index, place) in places.enumerated() {
            let tab = IconButton(image: Self.tabImage(place.0), tint: .pickerTabGlyph, label: place.1, shape: .composer)
            tab.drawsPlate = false
            tab.tag = index
            tab.target = self
            tab.action = #selector(tabChosen(_:))
            tabs.append(tab)
            addSubview(tab)
        }
        addSubview(tabUnderline)
        ComposerPickerText.configureSearch(
            search, placeholder: L10n.emojiPickerSearch(), font: FabricFont.font(size: ComposerEmojiFrames.searchTextSize, weight: .regular, design: .standard),
            ink: FabricColor.color(.pickerSearchText), placeholderInk: FabricColor.color(.composerPlaceholder))
        search.keyboardChanged = { [weak self] _ in self?.needsDisplay = true }
        searchBox.addSubview(search)
        addSubview(searchBox)
        scroll.drawsBackground = false
        scroll.verticalScroller = ComposerEmojiScroller()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = grid
        scroll.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.refreshActiveSection()
            self?.grid.clearChoiceOutsideViewport()
            self?.hoverUnderPointer()
        }
        addSubview(scroll)
        stickyHeading.addSubview(stickyTitle)
        addSubview(stickyHeading)
        noMatch.isHidden = true
        addSubview(noMatch)
        addSubview(footer)
        [previewGlyph, previewName, previewShortcode, toneHand, toneLabel].forEach(footer.addSubview)
        skinToneButton.isBordered = false
        skinToneButton.title = ""
        skinToneButton.setVoiceOverLabel(L10n.emojiPickerSkinTone())
        toneHand.hideFromVoiceOver()
        toneLabel.hideFromVoiceOver()
        skinToneButton.target = self
        skinToneButton.action = #selector(toggleToneChooser(_:))
        footer.addSubview(skinToneButton)
        toneChooser.isHidden = true
        addSubview(toneChooser)
        grid.onChoose = { [weak self] entry in
            self?.onChoose(entry)
        }
        grid.onPreview = { [weak self] entry in
            self?.preview(entry)
        }
    }

    /// The tab glyph of `section`, Slack's.
    private static func glyph(of section: EmojiSection) -> IconOutline {
        switch section {
        case .smileysAndPeople: .emojiSmileys
        case .nature: .emojiNature
        case .foodAndDrink: .emojiFood
        case .travelAndPlaces: .emojiTravel
        case .activity: .emojiActivities
        case .objects: .emojiObjects
        case .symbols: .emojiSymbols
        case .flags: .emojiFlag
        }
    }

    /// The tab index of `section`, the search tab's for nil.
    private static func tabIndex(of section: EmojiSection?) -> Int {
        section.map { $0.rawValue + 1 } ?? 0
    }

    /// The frames for the shown tab.
    private var frames: ComposerEmojiFrames {
        ComposerEmojiFrames(size: bounds.size, categories: tabs.count, selected: Self.tabIndex(of: activeSection), tones: toneButtons.count,
                            quickEdge: quickButtons.isEmpty ? nil : quickEdge)
    }

    /// A stable target near the message even as the order in Frequently Used changes.
    /// Use the exact saved keys, including their chosen skin tones, like the toolbar.
    fileprivate var quickEdge: ComposerEmojiFrames.QuickEdge = .bottom {
        didSet {
            if oldValue != quickEdge { needsLayout = true; needsDisplay = true }
        }
    }
    private var quickTitle: NSTextField?
    package private(set) var quickButtons: [ContentButton] = []

    fileprivate func clearQuickReactions() {
        quickTitle?.removeFromSuperview()
        quickTitle = nil
        quickButtons.forEach { $0.removeFromSuperview() }
        quickButtons.removeAll()
        chooseQuick = nil
    }

    fileprivate func offer(_ reactions: QuickReactions, choose: @escaping (String) -> Void) {
        let title = ComposerPickerText.label(font: FabricFont.font(.pickerSection), ink: FabricColor.color(.metaText), text: L10n.emojiPickerQuickReactions())
        addSubview(title, positioned: .below, relativeTo: toneChooser)
        quickTitle = title
        for key in reactions.keys {
            let button = ContentButton(title: key, style: .plain, font: FabricFont.font(size: 22, weight: .regular, design: .standard))
            button.setVoiceOverLabel(L10n.actionsReactWith(key: key))
            button.activatesFocusedReturn = true
            button.target = self
            button.action = #selector(react(_:))
            quickButtons.append(button)
            addSubview(button, positioned: .below, relativeTo: toneChooser)
        }
        chooseQuick = choose
        needsLayout = true
    }

    private var chooseQuick: ((String) -> Void)?

    @objc private func react(_ sender: NSButton) {
        guard quickButtons.contains(where: { $0 === sender }) else { return }
        chooseQuick?(sender.title)
    }

    /// Places the strip, the field, the list, the footer and the chooser.
    override package func layout() {
        super.layout()
        let frames = frames
        for (index, (tab, rect)) in zip(tabs, frames.tabs).enumerated() {
            tab.frame = rect
            tab.tint = index == Self.tabIndex(of: activeSection) ? .pageTabSelected : .pickerTabGlyph
        }
        tabUnderline.frame = frames.activeTab
        searchBox.frame = frames.searchBox
        search.frame = frames.search
        if let quickTitle, let row = frames.quick {
            let start = floor(row.midX - 40)
            quickTitle.frame = CGRect(x: 18, y: row.midY - 9, width: max(0, start - 21), height: 18)
            for (index, item) in quickButtons.enumerated() {
                item.frame = CGRect(x: start + 52 * CGFloat(index), y: row.midY - 19, width: 48, height: 38)
            }
        }
        scroll.frame = frames.grid
        grid.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(grid.layout.height, scroll.contentSize.height))
        stickyHeading.frame = frames.stickyHeading
        stickyTitle.frame = frames.stickyTitle
        let headingInk = noMatch.intrinsicContentSize.height
        noMatch.frame = CGRect(
            x: frames.grid.minX + EmojiGridLayout.inset + ComposerEmojiGridView.headingText.x - 2, y: frames.grid.minY + EmojiGridLayout.top + ComposerEmojiGridView.headingText.y,
            width: frames.grid.width - 2 * EmojiGridLayout.inset, height: headingInk)
        footer.frame = frames.footer
        previewGlyph.frame = frames.glyph
        previewName.frame = frames.name
        previewShortcode.frame = frames.shortcode
        skinToneButton.frame = frames.tone
        toneHand.frame = frames.toneHand
        toneLabel.frame = frames.toneTitle
        toneChooser.frame = frames.chooser
        if !toneButtons.isEmpty { toneTitle.frame = frames.chooserTitle }
        for (button, rect) in zip(toneButtons, frames.toneChoices) { button.frame = rect }
    }

    /// The card, then the footer band, the strip's rule and the search field's ring, clipped to the card's corners.
    override package func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let frames = frames
        NSGraphicsContext.saveGraphicsState()
        outline.addClip()
        FabricColor.color(.pickerFooter).setFill()
        frames.footer.fill()
        FabricColor.color(.pickerFooterRule).setFill()
        CGRect(x: frames.footer.minX, y: frames.footer.minY, width: frames.footer.width, height: 1).fill(using: .sourceOver)
        FabricColor.color(.pickerTabRule).setFill()
        if let band = frames.quick {
            let y = band.minY == 0 ? band.maxY - 1 : band.minY
            CGRect(x: 0, y: y, width: band.width, height: 1).fill(using: .sourceOver)
        }
        frames.tabRule.fill(using: .sourceOver)
        drawPickerSearch(search, in: searchBox)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Filters the grid to the emoji `text` finds, the first one chosen; an empty text shows every section again.
    package func filter(_ text: String) {
        toneChooser.isHidden = true
        let wanted = text.trimmingCharacters(in: .whitespaces)
        if wanted.isEmpty {
            grid.show(EmojiGridLayout.sections(frequentlyUsed: frequentlyUsed))
        } else {
            let found = EmojiTable.pickerResults(for: wanted)
            grid.show(found.isEmpty ? [] : [EmojiGridSection(title: L10n.emojiPickerResults(), section: nil, entries: found)])
            grid.choose(index: grid.layout.items.isEmpty ? nil : 0)
        }
        noMatch.isHidden = !grid.layout.items.isEmpty
        scroll.contentView.scroll(to: .zero)
        needsLayout = true
        refreshActiveSection()
    }

    /// Shows `entry` in the footer, or nothing.
    private func preview(_ entry: EmojiEntry?) {
        previewGlyph.stringValue = entry.map { $0.drawn(in: grid.tone) } ?? ""
        let name = entry?.pickerName(in: grid.tone) ?? ""
        // Skin Tone sits beside the preview. Leave room for the specific tone and keep the full CLDR
        // name for assistive technology and for anyone hovering a shortened label.
        previewName.stringValue = name.replacingOccurrences(of: " skin tone", with: "")
        previewName.setAccessibilityLabel(name)
        previewName.toolTip = previewName.stringValue != name || previewName.intrinsicContentSize.width > previewName.frame.width ? name : nil
        previewShortcode.stringValue = entry?.shortcode ?? ""
    }

    /// Draws the grid, Skin Tone and the preview in `tone`.
    func refreshTone(_ tone: EmojiSkinTone) {
        grid.tone = tone
        toneHand.stringValue = tone.hand
        preview(grid.highlightedEntry)
        needsLayout = true
    }

    /// A tab scrolls the grid to its section; the search tab to the top, with the focus in the field.
    @objc private func tabChosen(_ sender: NSButton) {
        toneChooser.isHidden = true
        guard sender.tag > 0, let section = EmojiSection(rawValue: sender.tag - 1) else {
            grid.choose(index: nil)
            if !search.stringValue.isEmpty {
                search.stringValue = ""
                filter("")
            }
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
            FormKit.window(of: self)?.makeFirstResponder(search)
            return
        }
        showCategory(section)
    }

    /// Shows an emoji category and clears the picker filter, as the category tab does.
    func showCategory(_ section: EmojiSection) {
        toneChooser.isHidden = true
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
        grid.choose(index: nil)
        let limit = max(grid.frame.height - scroll.contentSize.height, 0)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: min(top, limit)))
        scroll.reflectScrolledClipView(scroll.contentView)
        activeSection = section
        needsLayout = true
    }

    /// A scroll under a resting pointer hovers the emoji now under it, unless the keyboard holds the choice.
    private func hoverUnderPointer() {
        guard grid.chosen == nil || grid.hovered != nil, let window = FormKit.window(of: self) else {
            return
        }
        let point: CGPoint
        if let pointerSource {
            point = pointerSource()
        } else {
            point = window.mouseLocationOutsideOfEventStream
        }
        grid.hover(at: grid.convert(point, from: nil))
    }

    /// The underline and the pinned heading follow the section at the grid's top.
    private func refreshActiveSection() {
        let heading = grid.layout.heading(at: scroll.contentView.bounds.minY + 1)
        stickyTitle.stringValue = heading?.title ?? ""
        stickyHeading.isHidden = heading == nil
        let shown = search.stringValue.isEmpty ? heading?.section : nil
        if shown != activeSection {
            activeSection = shown
            needsLayout = true
        }
    }

    /// Skin Tone shows or hides the six hands.
    @objc func toggleToneChooser(_ sender: Any?) {
        if toneButtons.isEmpty { buildToneButtons() }
        toneChooser.isHidden.toggle()
    }

    private func buildToneButtons() {
        toneChooser.addSubview(toneTitle)
        for tone in EmojiSkinTone.allCases {
            let button = ContentButton(
                title: tone.hand, style: .plain,
                font: FabricFont.font(size: ComposerEmojiFrames.toneChoiceSize, weight: .regular, design: .standard))
            button.target = self
            button.action = #selector(toneChosen(_:))
            button.setAccessibilityLabel(tone.label)
            button.cell?.setAccessibilityLabel(tone.label)
            button.tag = tone.rawValue
            toneButtons.append(button)
            toneChooser.addSubview(button)
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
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

/// Where the grid draws its headings and cells, as Slack's list: each section a heading row, then its emoji in rows of
/// nine cells, then a one-point gap.
nonisolated package struct EmojiGridLayout: Sendable {
    /// Cells to a row.
    package static let columns = 9
    package static let cell = CGSize(width: 35, height: 32)
    /// The distance from one cell to the next across a row.
    package static let pitch: CGFloat = 36
    package static let rowHeight: CGFloat = 33
    /// A heading row's height.
    package static let heading: CGFloat = 27
    /// The gap after each section.
    package static let sectionGap: CGFloat = 1
    /// The space above the first heading.
    package static let top: CGFloat = 1
    /// The cells' inset from the leading edge.
    package static let inset = ComposerEmojiFrames.cellsLeading
    /// Slack's cell fills, taken in turn across the grid's rows.
    package static let fills: [ColourRole] = [.pickerCellGreen, .pickerCellBlue, .pickerCellYellow, .pickerCellPink, .pickerCellOrange, .pickerCellLilac]

    /// One heading.
    package struct Heading: Sendable {
        /// Its text.
        package let title: String
        /// Its section, nil for Frequently Used and search results.
        package let section: EmojiSection?
        package let frame: CGRect
    }

    /// One cell.
    package struct Item: Sendable {
        package let entry: EmojiEntry
        package let frame: CGRect
        /// Which of Slack's fills it takes when hovered or chosen.
        package let fill: Int
    }

    /// The headings, in order.
    package let headings: [Heading]
    /// The cells, in order.
    package let items: [Item]
    package let height: CGFloat

    package init(_ sections: [EmojiGridSection]) {
        var headings: [Heading] = []
        var items: [Item] = []
        items.reserveCapacity(sections.reduce(0) { $0 + $1.entries.count })
        var y = Self.top
        var rows = 0
        for section in sections {
            headings.append(Heading(title: section.title, section: section.section, frame: CGRect(x: Self.inset, y: y, width: CGFloat(Self.columns) * Self.pitch, height: Self.heading)))
            y += Self.heading
            for (index, entry) in section.entries.enumerated() {
                let row = index / Self.columns
                let column = index % Self.columns
                let origin = CGPoint(x: Self.inset + CGFloat(column) * Self.pitch, y: y + CGFloat(row) * Self.rowHeight)
                items.append(Item(entry: entry, frame: CGRect(origin: origin, size: Self.cell), fill: ((rows + row) * Self.columns + column) % Self.fills.count))
            }
            let sectionRows = (section.entries.count + Self.columns - 1) / Self.columns
            rows += sectionRows
            y += CGFloat(sectionRows) * Self.rowHeight + Self.sectionGap
        }
        self.headings = headings
        self.items = items
        height = y + 8
    }

    private static let grouped = Dictionary(grouping: EmojiTable.entries, by: \.section)

    /// Frequently Used, when the account used any emoji, then every section of the table, in Slack's order.
    package static func sections(frequentlyUsed: [EmojiEntry] = []) -> [EmojiGridSection] {
        let recent = frequentlyUsed.isEmpty ? [] : [EmojiGridSection(title: L10n.emojiPickerFrequentlyUsed(), section: nil, entries: frequentlyUsed)]
        return recent + EmojiSection.allCases.map { EmojiGridSection(title: $0.title, section: $0, entries: grouped[$0] ?? []) }
    }

    /// The table's entries for the emoji `values`, in order, each once; values the table lacks are left out.
    package static func entries(of values: [String]) -> [EmojiEntry] {
        var seen: Set<String> = []
        return values.compactMap { value in
            guard let entry = EmojiTable.baseEntry(for: value), seen.insert(entry.emoji).inserted else { return nil }
            return entry
        }
    }

    /// The index of the cell at `point`.
    package func index(at point: CGPoint) -> Int? {
        items.firstIndex { $0.frame.contains(point) }
    }

    /// A section can end with a short row. Stay in the same column if the adjacent row has it.
    func adjacentRow(from index: Int, direction: Int) -> Int {
        let origin = items[index].frame.origin
        var next = index
        repeat {
            next += direction
            guard items.indices.contains(next) else { return index }
        } while items[next].frame.minY == origin.y
        let row = items[next].frame.minY
        while items.indices.contains(next + direction), items[next + direction].frame.minY == row,
              abs(items[next + direction].frame.minX - origin.x) < abs(items[next].frame.minX - origin.x) {
            next += direction
        }
        return next
    }

    /// The top of `section`'s heading.
    package func top(of section: EmojiSection) -> CGFloat? {
        headings.first { $0.section == section }?.frame.minY
    }

    /// The heading of the section whose heading or cells lie at `y`.
    package func heading(at y: CGFloat) -> Heading? {
        headings.last { $0.frame.minY <= y } ?? headings.first
    }

    /// The section whose heading or cells lie at `y`.
    package func section(at y: CGFloat) -> EmojiSection? {
        heading(at: y)?.section
    }
}

/// The grid: every heading in `pickerSection` and every emoji in its cell, the hovered or keyboard-chosen cell on its
/// own one of Slack's six fills.
package final class ComposerEmojiGridView: ComposerFlippedView {
    /// The emoji's point size.
    package static let glyphSize: CGFloat = 20
    /// A cell fill's corner radius.
    private static let fillRadius: CGFloat = 6
    /// Where a heading's words start in its row.
    static let headingText = CGPoint(x: 6, y: 5.8)
    package private(set) var layout = EmojiGridLayout([])
    /// The tone emoji are drawn in.
    package var tone: EmojiSkinTone {
        didSet {
            guard tone != oldValue else { return }
            if let cellElements {
                for (cell, item) in zip(cellElements, layout.items) where !item.entry.tones.isEmpty {
                    cell.setAccessibilityLabel(item.entry.pickerName(in: tone))
                }
            }
            needsDisplay = true
        }
    }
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
    /// Create the complete button list on the first accessibility request, with stable identities
    /// until the grid changes. An old button must never press the new occupant of its position.
    private var cellElements: [PressableElement]?
    private var revision = 0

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
        revision += 1
        cellElements = nil
        layout = EmojiGridLayout(sections)
        hovered = nil
        chosen = nil
        pressed = nil
        pressInside = false
        frame.size.height = layout.height
        needsDisplay = true
        onPreview(nil)
    }

    package var hoveredEntry: EmojiEntry? {
        hovered.flatMap { layout.items.indices.contains($0) ? layout.items[$0].entry : nil }
    }

    /// The emoji chosen with the keyboard.
    package var chosenEntry: EmojiEntry? {
        chosen.flatMap { layout.items.indices.contains($0) ? layout.items[$0].entry : nil }
    }

    /// Moving across cells temporarily previews them. Return must choose the same emoji as
    /// the footer and the highlight, including when the pointer moves back to the search box.
    var highlightedEntry: EmojiEntry? {
        hoveredEntry ?? chosenEntry
    }

    /// The cell whose emoji is previewed.
    private var lit: Int? {
        hovered ?? chosen
    }

    /// Highlight changes only affect the old and new cells. Avoid drawing the other emoji
    /// (including colour font rasterization) for every pointer or arrow movement.
    private func redrawCell(_ index: Int?) {
        if let index, layout.items.indices.contains(index) { setNeedsDisplay(layout.items[index].frame) }
    }

    /// Chooses the cell at `index` with the keyboard, scrolled into view, and previews it.
    package func choose(index: Int?) {
        let previous = lit
        hovered = nil
        chosen = index.flatMap { layout.items.indices.contains($0) ? $0 : nil }
        if let chosen {
            scrollToVisible(layout.items[chosen].frame.insetBy(dx: 0, dy: -EmojiGridLayout.heading))
        }
        redrawCell(previous)
        redrawCell(lit)
        onPreview(highlightedEntry)
    }

    /// The pinned heading covers the top of the scrolled grid. Its cells must not take input there.
    private var visibleCells: CGRect? {
        guard let viewport = enclosingScrollView?.documentVisibleRect, !viewport.isEmpty else { return nil }
        return viewport.divided(atDistance: ComposerEmojiFrames.pinnedHeadingHeight, from: .minYEdge).remainder
    }

    /// A wheel or scrollbar can take the selection behind the pinned heading or off the bottom.
    /// Return must never send a reaction the person can no longer see.
    func clearChoiceOutsideViewport() {
        guard let chosen, let viewport = visibleCells else { return }
        let centre = layout.items[chosen].frame.midY
        if centre < viewport.minY || centre >= viewport.maxY {
            choose(index: nil)
        }
    }

    /// Begin at the first visible row after scrolling or choosing a category.
    func moveChoice(by step: Int) {
        guard !layout.items.isEmpty else {
            return
        }
        guard let chosen = lit else {
            let top = visibleCells?.minY ?? 0
            choose(index: layout.items.firstIndex { $0.frame.minY >= top } ?? layout.items.indices.last)
            return
        }
        if abs(step) == EmojiGridLayout.columns {
            choose(index: layout.adjacentRow(from: chosen, direction: step.signum()))
        } else {
            choose(index: min(max(chosen + step, 0), layout.items.count - 1))
        }
    }

    /// The headings and the cells under `dirtyRect`.
    override package func draw(_ dirtyRect: NSRect) {
        let heading: [NSAttributedString.Key: Any] = [.font: FabricFont.font(.pickerSection), .foregroundColor: FabricColor.color(.bodyText)]
        for item in layout.headings where item.frame.intersects(dirtyRect) {
            NSAttributedString(string: item.title, attributes: heading)
                .draw(at: CGPoint(x: item.frame.minX + Self.headingText.x, y: item.frame.minY + Self.headingText.y))
        }
        let font = FabricFont.font(size: Self.glyphSize, weight: .regular, design: .standard)
        let context = NSGraphicsContext.current?.cgContext
        let images = context.flatMap { EmojiCellImages.matching($0) }
        let lit = lit
        for (index, item) in layout.items.enumerated() where item.frame.intersects(dirtyRect) && needsToDraw(item.frame) {
            if index == lit || (index == pressed && pressInside) {
                FabricColor.color(EmojiGridLayout.fills[item.fill]).setFill()
                NSBezierPath(roundedRect: item.frame, xRadius: Self.fillRadius, yRadius: Self.fillRadius).fill()
            }
            let emoji = item.entry.drawn(in: tone)
            if let context, let images {
                images.paint(emoji, font: font, in: item.frame, context: context)
            } else {
                EmojiCellImages.draw(emoji, font: font, in: item.frame)
            }
        }
    }

    /// Hover follows the pointer.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    /// The grid tracks the pointer from the moment it is in a window.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTrackingAreas()
    }

    /// The pointer moved over the grid: the cell under it is hovered and previewed.
    override package func mouseMoved(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
    }

    /// The pointer left the grid.
    override package func mouseExited(with event: NSEvent) {
        hover(at: nil)
    }

    /// Hovers the cell at `point`, or none; a pointer onto a new cell takes over from the keyboard's choice.
    package func hover(at point: CGPoint?) {
        let index = point.flatMap { cell(at: $0) }
        guard index != hovered else {
            return
        }
        let previous = lit
        hovered = index
        redrawCell(previous)
        redrawCell(lit)
        onPreview(highlightedEntry)
    }

    /// A press displays its candidate while AppKit follows the pointer.
    override package func mouseDown(with event: NSEvent) {
        pressed = index(at: event)
        pressInside = pressed != nil
        redrawCell(pressed)
    }

    /// Releasing over a different cell cancels the original press.
    override package func mouseDragged(with event: NSEvent) {
        let inside = pressed != nil && pressed == index(at: event)
        guard inside != pressInside else { return }
        pressInside = inside
        redrawCell(pressed)
    }

    /// A release over the same emoji chooses it. The keyboard selection is independent.
    override package func mouseUp(with event: NSEvent) {
        let accepted = pressed
        pressed = nil
        pressInside = false
        redrawCell(accepted)
        if let accepted, accepted == index(at: event) {
            click(index: accepted)
        }
    }

    /// The picker takes the first click on an emoji.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// Finds the measured cell at a native pointer event.
    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return visibleRect.contains(point) ? cell(at: point) : nil
    }

    private func cell(at point: CGPoint) -> Int? {
        if let visibleCells, !visibleCells.contains(point) { return nil }
        return layout.index(at: point)
    }

    /// The cells, as buttons VoiceOver reads by the emoji's names and presses to choose them.
    override package func accessibilityChildren() -> [Any]? {
        if let cellElements { return cellElements }
        let buttons = layout.items.indices.map { index in
            let item = layout.items[index]
            return PressableElement(label: item.entry.pickerName(in: tone), frame: item.frame, in: self) { [weak self, revision] in
                guard let self, self.revision == revision else { return }
                self.click(index: index)
            }
        }
        cellElements = buttons
        return buttons
    }

    /// Chooses the cell at `index`, as a click on it does.
    package func click(index: Int) {
        guard layout.items.indices.contains(index) else {
            return
        }
        onChoose(layout.items[index].entry)
    }
}

/// The list's scroller, drawn as Slack's: a track with an edge on its leading side and a narrow rounded knob.
package final class ComposerEmojiScroller: NSScroller {
    /// The track's width.
    private static let width: CGFloat = 15
    private static let knobWidth: CGFloat = 8
    /// The knob's inset from the track's ends.
    private static let knobEnd: CGFloat = 1
    /// The knob's shortest length.
    private static let knobLeast: CGFloat = 18

    /// Slack's track width.
    override package class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        width
    }

    /// The track and its leading edge.
    override package func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        FabricColor.color(.pickerScrollTrack).setFill()
        bounds.fill()
        FabricColor.color(.pickerScrollTrackEdge).setFill()
        CGRect(x: bounds.minX, y: bounds.minY, width: 1, height: bounds.height).fill()
    }

    /// The knob, centred across the track past its edge, its length the visible share of the list.
    override package func drawKnob() {
        let track = bounds.height - 2 * Self.knobEnd
        let length = min(max(knobProportion * track, Self.knobLeast), track)
        guard knobProportion < 1, track > 0 else { return }
        let y = bounds.minY + Self.knobEnd + CGFloat(doubleValue) * (track - length)
        let x = bounds.minX + 1 + (bounds.width - 1 - Self.knobWidth) / 2
        FabricColor.color(.pickerScrollKnob).setFill()
        NSBezierPath(roundedRect: CGRect(x: x, y: y, width: Self.knobWidth, height: length), xRadius: Self.knobWidth / 2, yRadius: Self.knobWidth / 2).fill()
    }
}
