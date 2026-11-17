package import AppKit
internal import FabricCore

/// The autocomplete popup (C58, Slack's `message-actions/060` and `composer/005`): a borderless, non-activating panel in
/// `suggestionFill` at a 6 pt radius with a `hairline` edge, holding a list of 32 pt rows: the 20 pt emoji or avatar, the
/// title in 15 pt with the typed part on Slack's pale yellow, and a grey detail after it. The keyboard row is a
/// full-bleed `suggestionSelection` bar with white words, its typed part on the deeper yellow in dark blue, drawn by the
/// row itself, so it reads the same in a panel that is never key. The list never becomes key, so every key keeps going
/// to the composer, which forwards the popup's keys through `doCommand(by:)` (I18N-03). Off screen
/// (`SurfacePresentation.offscreen`) the panel is filled and sized but never ordered, and the recorder notes each show
/// and close.
package final class AutocompletePopup: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// The panel.
    package let panel: SuggestionPanel
    /// The list.
    package let table = NSTableView()
    /// The list's scroll view, filling the panel.
    private let list = NSScrollView()
    /// The panel's rounded surface.
    private let surface = ComposerFillView(fill: .suggestionFill, radius: SuggestionPlacement.radius, edge: .hairline)
    /// The suggestions shown.
    package private(set) var suggestions: [AutocompleteSuggestion] = []
    /// The text typed after the trigger, which each row marks in its title.
    package private(set) var typed = ""
    /// The row chosen with the keyboard.
    package private(set) var selected = 0
    /// Whether the panel is ordered on screen or recorded.
    private let presentation: SurfacePresentation
    /// Told the index of a suggestion a click or an Accessibility press chose (VoiceOver, Voice Control, Switch Control),
    /// which accepts it as Tab or Return accepts the selected one.
    package var onChoose: (Int) -> Void = { _ in }

    /// The titles shown.
    package var titles: [String] {
        suggestions.map(\.title)
    }

    /// A hidden popup, shown as `presentation` says, hidden while the app is inactive unless `hidesWhileInactive` is
    /// false (a test copy whose stand-in attends, `AttentionReading.hidesSurfacesWhileInactive`).
    package init(presentation: SurfacePresentation, hidesWhileInactive: Bool = true) {
        self.presentation = presentation
        panel = SuggestionPanel(
            contentRect: NSRect(x: 0, y: 0, width: SuggestionPlacement.width, height: 200), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: true)
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("title"))
        table.addTableColumn(column)
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.refusesFirstResponder = true
        table.rowHeight = SuggestionPlacement.rowHeight
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        column.resizingMask = .autoresizingMask
        list.documentView = table
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.drawsBackground = false
        list.autoresizingMask = [.width, .height]
        surface.layer?.masksToBounds = true
        surface.addSubview(list)
        panel.contentView = surface
        layOutList()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = hidesWhileInactive
        panel.level = .popUpMenu
    }

    /// Shows `suggestions` for the typed text `typed` with `selected` chosen, at `placement` (screen coordinates) when one
    /// is known.
    package func show(_ suggestions: [AutocompleteSuggestion], typed: String, selected: Int, at placement: SuggestionPlacement) {
        self.suggestions = suggestions
        self.typed = typed
        if let frame = placement.frame {
            panel.setFrame(frame, display: true)
        }
        layOutList()
        table.reloadData()
        select(selected)
        switch presentation {
        case .onScreen:
            panel.orderFront(nil)
        case .offscreen(let recorder):
            recorder.recordShown(.autocompletePopup)
        }
    }

    /// The list fills the panel's surface, its one column as wide as the list.
    private func layOutList() {
        list.frame = surface.bounds
        table.sizeLastColumnToFit()
    }

    /// Chooses the row at `index`: its row draws the bar, the one chosen before draws plain again.
    package func select(_ index: Int) {
        guard suggestions.indices.contains(index) else {
            return
        }
        let previous = selected
        selected = index
        for row in [previous, index] where row < table.numberOfRows {
            (table.rowView(atRow: row, makeIfNecessary: false) as? AutocompleteRowView)?.chosen = row == index
            (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SuggestionCell)?.chosen = row == index
        }
        table.scrollRowToVisible(index)
    }

    /// Hides the popup.
    package func close() {
        suggestions = []
        switch presentation {
        case .onScreen:
            panel.orderOut(nil)
        case .offscreen(let recorder):
            if recorder.isVisible(.autocompletePopup) {
                recorder.recordHidden(.autocompletePopup)
            }
        }
    }

    /// The number of suggestions.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        suggestions.count
    }

    /// A row's view, which draws Slack's bar while the row is chosen.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = AutocompleteRowView()
        view.chosen = row == selected
        return view
    }

    /// A suggestion's cell.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard suggestions.indices.contains(row) else {
            return nil
        }
        let cell = SuggestionCell(suggestion: suggestions[row], typed: typed)
        cell.chosen = row == selected
        cell.onPress = { [weak self] in
            self?.onChoose(row)
        }
        return cell
    }
}

/// A suggestion row's background: Slack's full-bleed `suggestionSelection` bar while the row is chosen with the keyboard,
/// nothing otherwise, whatever the panel's key state (the system's grey unemphasised selection never shows).
package final class AutocompleteRowView: NSTableRowView {
    /// Whether the row is the one chosen.
    package var chosen = false {
        didSet { needsDisplay = true }
    }

    /// The bar, edge to edge, while chosen.
    override package func drawBackground(in dirtyRect: NSRect) {
        guard chosen else {
            return
        }
        FabricColor.color(.suggestionSelection).setFill()
        bounds.fill()
    }

    /// The table's own selection is never drawn.
    override package func drawSelection(in dirtyRect: NSRect) {}
}

/// One suggestion's row (Slack's `message-actions/060` and `composer/030`): the 20 pt emoji or avatar 16 pt in, the
/// title in 15 pt 8 pt after it with the typed part on `suggestionMatch`, and the detail in 13 pt `metaText` 8 pt after
/// the title, cut first. While chosen the words are white and the typed part sits on `suggestionMatchSelected` in
/// `suggestionMatchSelectedText`.
package final class SuggestionCell: NSView {
    /// The row's leading inset.
    package static let inset: CGFloat = 16
    /// The picture's side.
    package static let picture: CGFloat = 20
    /// The picture to the title.
    package static let pictureGap: CGFloat = 8
    /// The title to the detail.
    package static let detailGap: CGFloat = 8
    /// The title's font.
    package static let titleFont = FabricFont.font(size: 15, weight: .regular, design: .standard)
    /// The detail's font.
    package static let detailFont = FabricFont.font(size: 13, weight: .regular, design: .standard)

    /// The suggestion shown.
    package let suggestion: AutocompleteSuggestion
    /// The text typed, marked in the title.
    package let typed: String
    /// The title.
    package let label = NSTextField(labelWithString: "")
    /// The detail.
    package let detail = NSTextField(labelWithString: "")
    /// The emoji, for an emoji row.
    package let emoji = NSTextField(labelWithString: "")
    /// The avatar, for a person's or a room's row.
    package let avatar: AvatarView?
    /// Whether the row is the one chosen.
    package var chosen = false {
        didSet { refresh() }
    }
    /// Told when the row is clicked or pressed through Accessibility: the popup accepts its suggestion.
    package var onPress: () -> Void = {}
    /// The element VoiceOver reads and presses for the suggestion (`RowPressTarget`): out of process AppKit serves this
    /// cell as the row's cell, and a press on the cell itself answers failure although it acts.
    package let pressTarget = RowPressTarget()

    /// A row showing `suggestion` with `typed` marked.
    package init(suggestion: AutocompleteSuggestion, typed: String) {
        self.suggestion = suggestion
        self.typed = typed
        switch suggestion.leading {
        case .person, .room: avatar = AvatarView(side: Self.picture, surface: .card)
        case .none, .emoji: avatar = nil
        }
        super.init(frame: .zero)
        switch suggestion.leading {
        case .person(let userID): avatar?.show((try? UserId(userID)).map { .defaultAvatar(userID: $0) } ?? .personNotKnown)
        case .room(let roomID, let name): avatar?.show(.roomMonogram(roomID: roomID, name: name))
        case .emoji(let glyph): emoji.stringValue = glyph
        case .none: break
        }
        emoji.font = FabricFont.font(size: 20, weight: .regular, design: .standard)
        emoji.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        detail.lineBreakMode = .byTruncatingTail
        detail.font = Self.detailFont
        for view in [emoji, label, detail] as [NSView] {
            addSubview(view)
        }
        if let avatar {
            addSubview(avatar)
        }
        emoji.isHidden = emoji.stringValue.isEmpty
        detail.isHidden = suggestion.detail == nil
        for part in [emoji, label, detail] as [NSView] {
            part.hideFromVoiceOver()
        }
        avatar?.setAccessibilityElement(false)
        let spoken = [suggestion.title, suggestion.detail].compactMap(\.self).joined(separator: ", ")
        pressTarget.install(in: self)
        pressTarget.role = .cell
        pressTarget.read = { spoken }
        pressTarget.press = { [weak self] in
            self?.onPress()
            return self != nil
        }
        refresh()
    }

    /// The popup's panel never becomes key, so the first click is the one that chooses.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// A click accepts the suggestion, as Tab or Return does.
    override package func mouseDown(with event: NSEvent) {
        onPress()
    }

    /// The parts draw the row; a click anywhere on it is the row's.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }



    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The range of the typed text in `title`, its first match without case; nil when it is not there.
    package static func match(of typed: String, in title: String) -> NSRange? {
        guard !typed.isEmpty else {
            return nil
        }
        let found = (title as NSString).range(of: typed, options: [.caseInsensitive])
        return found.location == NSNotFound ? nil : found
    }

    /// The title's colour: white on the chosen row's bar, the message text's otherwise.
    package var titleInk: ColourRole {
        chosen ? .onPrimary : .composerText
    }

    /// The fill behind the typed part: Slack's deeper yellow on the chosen row, its pale yellow otherwise.
    package var matchFill: ColourRole {
        chosen ? .suggestionMatchSelected : .suggestionMatch
    }

    /// The typed part's colour: Slack's dark blue on the chosen row's yellow, the title's otherwise.
    package var matchInk: ColourRole {
        chosen ? .suggestionMatchSelectedText : titleInk
    }

    /// The detail's colour: white on the chosen row's bar, `metaText` otherwise.
    package var detailInk: ColourRole {
        chosen ? .onPrimary : .metaText
    }

    /// The title with its typed part marked, in the colours of the row's state.
    package func attributedTitle() -> NSAttributedString {
        let title = NSMutableAttributedString(string: suggestion.title, attributes: [.font: Self.titleFont, .foregroundColor: FabricColor.color(titleInk)])
        if let range = Self.match(of: typed, in: suggestion.title) {
            title.addAttributes([.backgroundColor: FabricColor.color(matchFill), .foregroundColor: FabricColor.color(matchInk)], range: range)
        }
        return title
    }

    /// The words in the row's state's colours.
    private func refresh() {
        label.attributedStringValue = attributedTitle()
        detail.stringValue = suggestion.detail ?? ""
        detail.textColor = FabricColor.color(detailInk)
        needsLayout = true
    }

    /// The picture 16 pt in, the title after it and the detail after the title, laid out at whatever width the list gives.
    override package func layout() {
        super.layout()
        let centre = bounds.height / 2
        let hasPicture = suggestion.leading != .none
        let picture = CGRect(x: Self.inset, y: centre - Self.picture / 2, width: Self.picture, height: Self.picture)
        avatar?.frame = picture
        emoji.frame = picture.insetBy(dx: -4, dy: -3)
        let leading = hasPicture ? picture.maxX + Self.pictureGap : Self.inset
        let available = max(bounds.width - leading - Self.inset, 0)
        let titleWidth = min(label.attributedStringValue.size().width.rounded(.up) + 4, available)
        label.frame = CGRect(x: leading, y: centre - 10, width: titleWidth, height: 20)
        let detailLeading = label.frame.maxX + Self.detailGap
        detail.frame = CGRect(x: detailLeading, y: centre - 8.5, width: max(bounds.width - detailLeading - Self.inset, 0), height: 17)
    }
}

/// Where the autocomplete panel sits (DESIGN.md 3.11.9): its bottom edge 6 pt above the composer's glass, so it never
/// covers the composer; its leading edge 12 pt before the caret, kept inside the composer's width; 320 pt wide, or
/// 380 pt for commands, never wider than the composer; up to eight of Slack's 32 pt rows before it scrolls, edge to edge
/// with no padding, so the chosen row's bar is full-bleed. Without the composer's frame it hangs below the caret's line.
nonisolated package struct SuggestionPlacement: Sendable, Equatable {
    /// The panel's frame on screen, when the caret or the composer is known.
    package let frame: CGRect?

    /// The panel's width for people, conversations and emoji.
    package static let width: CGFloat = 320
    /// The panel's width for commands.
    package static let commandWidth: CGFloat = 380
    /// A row's height, Slack's: `composer/030` (2x) measures 64 px a row, and `message-actions/060` 57.6 px at the 1.76x
    /// its 15 pt `:large_blue_circle:` (204 px) gives.
    package static let rowHeight: CGFloat = 32
    /// The rows shown before the list scrolls.
    package static let visibleRows = 8
    /// The panel's corner radius, Slack's.
    package static let radius: CGFloat = 6
    /// The list's inset at the panel's top and bottom: none, Slack's rows run edge to edge.
    package static let padding: CGFloat = 0
    /// The panel's bottom edge above the composer's top edge.
    package static let gap: CGFloat = 6

    /// The placement for `rows` results with the caret at `caret` over a composer at `composer` (screen coordinates,
    /// y up).
    package init(caret: CGRect?, composer: CGRect?, rows: Int, commands: Bool) {
        let height = CGFloat(min(max(rows, 1), Self.visibleRows)) * Self.rowHeight + 2 * Self.padding
        let wanted = commands ? Self.commandWidth : Self.width
        if let composer {
            let width = min(wanted, composer.width)
            let leading = (caret?.minX ?? composer.minX + 12) - 12
            let x = min(max(leading, composer.minX), composer.maxX - width)
            frame = CGRect(x: x, y: composer.maxY + Self.gap, width: width, height: height)
        } else if let caret {
            frame = CGRect(x: caret.minX, y: caret.minY - height, width: wanted, height: height)
        } else {
            frame = nil
        }
    }
}

/// A panel that can never become the key window.
package final class SuggestionPanel: NSPanel {
    /// Never key: the composer keeps every key event.
    override package var canBecomeKey: Bool { false }
    /// Never main.
    override package var canBecomeMain: Bool { false }
}
