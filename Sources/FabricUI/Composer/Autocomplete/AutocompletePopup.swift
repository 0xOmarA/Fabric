internal import FabricRichText
internal import FabricPresentation
package import FabricComponents
internal import FabricStrings
internal import FabricTextLayout
package import AppKit
package import FabricCore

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
    /// Whether the arrow keys have moved the choice yet: before, the chosen row is Slack's grey default with its Return
    /// keycap; after, it is the blue bar.
    package private(set) var engaged = false
    /// Whether the panel is ordered on screen or recorded.
    private let presentation: SurfacePresentation
    /// Told the index of a suggestion a click or an Accessibility press chose (VoiceOver, Voice Control, Switch Control),
    /// which accepts it as Tab or Return accepts the selected one.
    package var onChoose: (Int) -> Void = { _ in }
    /// Where a custom emoji row reads its pack image, held weakly as the composer's field holds it; none leaves the picture
    /// empty.
    package weak var images: (any InlineImageSource)? {
        didSet {
            if oldValue !== images {
                releaseImages(using: oldValue)
                table.reloadData()
            }
        }
    }
    /// The composer account's avatar source.
    weak var avatars: (any RoomAvatarImages)?
    /// The conversation where the mention is being composed.
    var room: RoomId?
    /// A source that stays in the results keeps its decoded image across edits to the query.
    private var packImages: [MxcUri: SuggestionPackBinding] = [:]
    /// The line under the list in an encrypted conversation while it lists pack images (C58), shown when set.
    package let footer = SuggestionFooter()
    /// The footer's text, nil when it does not show.
    package private(set) var footerText: String?
    /// The footer's height, its text wrapped at the panel's width.
    package private(set) var footerHeight: CGFloat = 0

    /// The list's lines in order: a section's label before its first suggestion (C-424), then the suggestions.
    package private(set) var lines: [AutocompleteLine] = []
    /// Covers the lower half of the list's last visible row with the panel's fill fading in while more of the list lies
    /// below it (C-424), so a list longer than its eight rows says so without a scroll bar.
    package let moreBelow = WindowFieldSurface.EdgeFade(edge: .bottom)
    /// The list's scrolling, which the fade follows.
    private var listScrolling: NotificationObservation?

    /// The titles shown.
    package var titles: [String] {
        suggestions.map(\.title)
    }

    /// The section labels shown, in order.
    package var sectionTitles: [String] {
        lines.compactMap { if case .section(let title) = $0 { title } else { nil } }
    }

    /// The table row that shows the suggestion at `index`, nil when it is not listed.
    package func row(ofSuggestion index: Int) -> Int? {
        lines.firstIndex(of: .suggestion(index))
    }

    /// A hidden popup, shown as `presentation` says, hidden while the app is inactive unless `hidesWhileInactive` is
    /// false (a test copy whose stand-in attends, `AttentionReading.hidesSurfacesWhileInactive`).
    package init(presentation: SurfacePresentation, hidesWhileInactive: Bool = true) {
        self.presentation = presentation
        panel = SuggestionPanel(
            contentRect: NSRect(x: 0, y: 0, width: SuggestionPlacement.width, height: SuggestionPlacement.initialHeight), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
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
        // Slack's list keeps a track beside its rows whenever they overflow.
        SlackScroller.install(in: list, tracked: true)
        list.scrollerStyle = .legacy
        list.drawsBackground = false
        list.autoresizingMask = [.width, .height]
        // Slack's space above the first row and below the last scrolls with the rows.
        list.automaticallyAdjustsContentInsets = false
        list.contentInsets = NSEdgeInsets(top: SuggestionPlacement.padding, left: 0, bottom: SuggestionPlacement.padding, right: 0)
        list.scrollerInsets = NSEdgeInsets(top: -SuggestionPlacement.padding, left: 0, bottom: -SuggestionPlacement.padding, right: 0)
        surface.layer?.masksToBounds = true
        surface.addSubview(list)
        footer.isHidden = true
        surface.addSubview(footer)
        moreBelow.isHidden = true
        moreBelow.useField(surface) { context, rect in
            context.setFillColor(FabricColor.color(.suggestionFill).cgColor)
            context.fill(rect)
        }
        surface.addSubview(moreBelow)
        list.contentView.postsBoundsChangedNotifications = true
        listScrolling = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: list.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.showMoreBelow()
        }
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
    package func show(
        _ suggestions: [AutocompleteSuggestion], typed: String, selected: Int, at placement: SuggestionPlacement,
        footer: String? = nil, kind: AutocompleteKind? = nil, engaged: Bool = false
    ) {
        let engagedChanged = self.engaged != engaged
        self.engaged = engaged
        let sameRows = self.suggestions == suggestions
        let retainedCount = lines.count
        let appending = !self.suggestions.isEmpty && !sameRows && self.typed == typed && suggestions.starts(with: self.suggestions)
        let origin = list.contentView.bounds.origin
        let label = switch kind {
        case .member: L10n.autocompletePeopleSuggestions()
        case .room: L10n.autocompleteRoomSuggestions()
        case .emoji: L10n.autocompleteEmojiSuggestions()
        case .command: L10n.autocompleteCommandSuggestions()
        case nil: L10n.searchPageSuggestions()
        }
        table.setAccessibilityLabel(label)
        let wantedImages: Set<MxcUri> = Set(suggestions.compactMap { suggestion in
            if case .packImage(let source) = suggestion.leading { return source }
            return nil
        })
        for source in packImages.keys.filter({ !wantedImages.contains($0) }) {
            if let token = packImages.removeValue(forKey: source)?.token {
                images?.release(token)
            }
        }
        footerHeight = footer.map { placement.footerHeight > 0 ? placement.footerHeight : SuggestionFooter.height(of: $0, width: panel.frame.width) } ?? 0
        self.suggestions = suggestions
        lines = Self.lines(for: suggestions)
        self.typed = typed
        footerText = footer
        self.footer.show(footer)
        if let frame = placement.frame, panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        layOutList()
        if sameRows {
            for row in lines.indices {
                (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SuggestionCell)?.showMatch(typed)
            }
            if engagedChanged { paintChosen() }
        } else if appending {
            table.insertRows(at: IndexSet(integersIn: retainedCount..<lines.count), withAnimation: [])
            table.tile()
            list.contentView.scroll(to: origin)
            list.reflectScrolledClipView(list.contentView)
        } else {
            table.reloadData()
            table.tile()
            table.scrollRowToVisible(0)
        }
        select(selected, reveal: !appending)
        showMoreBelow()
        switch presentation {
        case .onScreen:
            panel.orderFront(nil)
        case .offscreen(let recorder):
            recorder.recordShown(.autocompletePopup)
        }
    }

    /// The list fills the panel's surface, its one column as wide as the list.
    private func layOutList() {
        let footerHeight = footerText == nil ? 0 : self.footerHeight
        list.frame = CGRect(x: 0, y: 0, width: surface.bounds.width, height: max(surface.bounds.height - footerHeight, 0))
        footer.frame = CGRect(x: 0, y: surface.bounds.height - footerHeight, width: surface.bounds.width, height: footerHeight)
        table.sizeLastColumnToFit()
        let fade = min(SuggestionPlacement.rowHeight / 2, list.frame.height)
        moreBelow.frame = CGRect(x: 0, y: list.frame.maxY - fade, width: list.frame.width, height: fade)
        showMoreBelow()
    }

    /// The list's lines for `suggestions`: a section's label before the first suggestion of each section.
    package static func lines(for suggestions: [AutocompleteSuggestion]) -> [AutocompleteLine] {
        var lines: [AutocompleteLine] = []
        var current: String?
        for (index, suggestion) in suggestions.enumerated() {
            if let section = suggestion.section, section != current {
                lines.append(.section(section))
            }
            current = suggestion.section
            lines.append(.suggestion(index))
        }
        return lines
    }

    /// The number of section labels `suggestions` are listed under.
    package static func sectionCount(in suggestions: [AutocompleteSuggestion]) -> Int {
        lines(for: suggestions).count(where: { if case .section = $0 { true } else { false } })
    }

    /// Whether some of the list lies below its visible part.
    package var listsMoreBelow: Bool {
        let visible = list.contentView.documentVisibleRect
        return table.frame.height - visible.maxY > 0.5
    }

    /// Shows the fade over the list's foot while more of the list lies below.
    private func showMoreBelow() {
        moreBelow.isHidden = !listsMoreBelow
    }


    /// Ends the pack-image subscriptions of the rows shown.
    private func releaseImages(using source: (any InlineImageSource)?) {
        for binding in packImages.values {
            if let token = binding.token {
                source?.release(token)
            }
        }
        packImages.removeAll()
    }

    /// Chooses the row at `index`: its row draws the bar, the one chosen before draws plain again.
    package func select(_ index: Int, reveal: Bool = true) {
        guard suggestions.indices.contains(index), let chosenRow = row(ofSuggestion: index) else {
            return
        }
        let previous = row(ofSuggestion: selected)
        selected = index
        for row in [previous, chosenRow].compactMap(\.self) where row < table.numberOfRows {
            paint(row: row, chosen: row == chosenRow)
        }
        guard reveal else { return }
        // The first command of a section brings its label into view with it, and the chosen row never sits under the
        // fade at the list's foot: the list scrolls on by the fade's height while more lies below.
        var wanted = table.rect(ofRow: chosenRow)
        if chosenRow > 0, case .section = lines[chosenRow - 1] {
            wanted = wanted.union(table.rect(ofRow: chosenRow - 1))
        }
        wanted.size.height = min(wanted.height + moreBelow.frame.height, table.frame.height - wanted.minY)
        table.scrollToVisible(wanted)
    }

    /// The arrow keys took over the choice: the default row becomes the blue bar where it stands.
    package func engage() {
        guard !engaged else { return }
        engaged = true
        paintChosen()
    }

    /// Repaints the chosen row in the current engagement.
    private func paintChosen() {
        if let row = row(ofSuggestion: selected), row < table.numberOfRows {
            paint(row: row, chosen: true)
        }
    }

    /// Paints `row` chosen or not, as the default or the bar.
    private func paint(row: Int, chosen: Bool) {
        if let view = table.rowView(atRow: row, makeIfNecessary: false) as? AutocompleteRowView {
            view.soft = !engaged
            view.chosen = chosen
        }
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? SuggestionCell {
            cell.soft = !engaged
            cell.chosen = chosen
        }
    }

    /// Hides the popup.
    package func close() {
        releaseImages(using: images)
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

    /// The number of lines: the suggestions and their section labels.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        lines.count
    }

    /// A suggestion's row is Slack's 32 pt, a command's its two-line row; a section's label is 24 pt.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard lines.indices.contains(row) else { return SuggestionPlacement.rowHeight }
        switch lines[row] {
        case .section: return ComposerCompletionSectionHeader.height
        case .suggestion(let index):
            return suggestions.indices.contains(index) && suggestions[index].leading == .app ? CompactListRowVariant.command.height : SuggestionPlacement.rowHeight
        }
    }

    /// A row's view, which draws Slack's bar while the row is chosen.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = AutocompleteRowView()
        view.soft = !engaged
        view.chosen = lines.indices.contains(row) && lines[row] == .suggestion(selected)
        return view
    }

    /// A suggestion's cell, or a section's label.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard lines.indices.contains(row) else {
            return nil
        }
        let index: Int
        switch lines[row] {
        case .section(let title):
            return ComposerCompletionSectionHeader(
                title: title, font: FabricFont.font(size: ComposerCompletionSectionHeader.fontSize, weight: .semibold, design: .standard),
                ink: FabricColor.color(.metaText))
        case .suggestion(let listed):
            index = listed
        }
        guard suggestions.indices.contains(index) else {
            return nil
        }
        let cell = SuggestionCell(suggestion: suggestions[index], typed: typed, avatars: avatars, room: room)
        cell.soft = !engaged
        cell.chosen = index == selected
        if case .packImage(let source) = suggestions[index].leading, let images, let picture = cell.packImage {
            let binding: SuggestionPackBinding
            if let kept = packImages[source] {
                binding = kept
            } else {
                binding = SuggestionPackBinding()
                packImages[source] = binding
                let image = InlineImage(source: source, alt: UserText(suggestions[index].title), kind: .customEmote(title: nil))
                binding.token = images.subscribe(image, pixels: Int(SuggestionCell.picture * 2)) { [weak binding] loaded in
                    binding?.show(loaded)
                }
            }
            binding.attach(picture)
        }
        cell.onPress = { [weak self, weak cell] in
            guard let self, let cell, suggestions.indices.contains(index), table.view(atColumn: 0, row: row, makeIfNecessary: false) === cell else {
                return
            }
            onChoose(index)
        }
        return cell
    }
}

/// One line of the completion list (C-424).
nonisolated package enum AutocompleteLine: Sendable, Equatable {
    /// A section's label, before the section's first suggestion.
    case section(String)
    /// The suggestion at this index of the list's suggestions.
    case suggestion(Int)
}

/// One subscription follows the source while any current suggestion might display it.
private final class SuggestionPackBinding {
    /// The subscription held by the panel.
    var token: MediaInterestToken?
    /// The decoded image stays available when a visible cell is replaced or reordered.
    private var image: CGImage?
    /// Current image views are held by the table, not by the subscription.
    private let pictures = NSHashTable<StickerImageView>.weakObjects()

    /// Reuses a decoded image immediately when a result enters the viewport.
    func attach(_ picture: StickerImageView) {
        pictures.add(picture)
        picture.image = image
    }

    /// Updates every currently mounted use of the same image.
    func show(_ image: CGImage) {
        self.image = image
        for picture in pictures.allObjects {
            picture.image = image
        }
    }
}

/// A suggestion row's background: Slack's full-bleed `suggestionSelection` bar while the row is chosen with the keyboard,
/// nothing otherwise, whatever the panel's key state (the system's grey unemphasised selection never shows).
package final class AutocompleteRowView: NSTableRowView {
    /// Whether the row is the one chosen.
    package var chosen = false {
        didSet { needsDisplay = true }
    }
    /// Whether a chosen row is the default before the arrow keys move, Slack's grey plate.
    package var soft = false {
        didSet { if soft != oldValue { needsDisplay = true } }
    }

    /// The bar, edge to edge, while chosen.
    override package func drawBackground(in dirtyRect: NSRect) {
        guard chosen else {
            return
        }
        CompactListRowView.drawSelection(in: bounds, colour: FabricColor.color(soft ? .suggestionDefault : .suggestionSelection))
    }

    /// The table's own selection is never drawn.
    override package func drawSelection(in dirtyRect: NSRect) {}
}

/// One suggestion's row (Slack's `message-actions/060` and `composer/030`): the 20 pt emoji or avatar 16 pt in, the
/// title in 15 pt 8 pt after it, with the match in Slack's gold on its faint gold plate, or underlined in white on the
/// chosen row's bar. The secondary name uses `metaText`.
package final class SuggestionCell: NSView, PointerHoverable {
    /// The row's leading inset.
    package static let inset = CompactListRowVariant.completionInset
    /// The picture's side.
    package static let picture = CompactListRowVariant.pictureSide
    /// The picture to the title.
    package static let pictureGap = CompactListRowVariant.completionGap
    /// Slack's emoji row holds its keycap further from the trailing edge than a person's row.
    package static let emojiKeycapTrailing: CGFloat = 32
    /// The title to the detail.
    package static let detailGap = CompactListRowVariant.completionGap
    /// The title's font.
    package static let titleFont = FabricFont.font(size: SuggestionPlacement.titleSize, weight: .regular, design: .standard)
    /// A command's app name on its second line, bold as Slack sets it.
    package static let appNameFont = FabricFont.font(size: SuggestionPlacement.detailSize, weight: .bold, design: .standard)
    /// A mention's name, bold as Slack sets a member's or `@here`'s.
    package static let mentionTitleFont = FabricFont.font(size: SuggestionPlacement.titleSize, weight: .bold, design: .standard)
    /// The detail's font.
    package static let detailFont = FabricFont.font(size: SuggestionPlacement.detailSize, weight: .regular, design: .standard)

    /// The suggestion shown.
    package let suggestion: AutocompleteSuggestion
    /// The text typed, marked in the title.
    package private(set) var typed: String
    /// The title.
    package var label: NSTextField { content.title }
    /// The detail.
    package var detail: NSTextField { content.detail }
    /// The emoji, for an emoji row.
    package let emoji: NSTextField
    /// The shared compact list body measures and draws these labels and the leading slot.
    private let content: CompactListRowView
    /// The avatar, for a person's or a room's row.
    package let avatar: AvatarView?
    /// The pack image, for a custom emoji's row.
    package let packImage: StickerImageView?
    /// Whether the row is the one chosen.
    package var chosen = false {
        didSet {
            if chosen != oldValue {
                refresh()
                refreshPlate()
            }
        }
    }
    /// Whether a chosen row is the default before the arrow keys move: grey, the text as it rests, a Return keycap.
    package var soft = false {
        didSet {
            if soft != oldValue {
                refresh()
                refreshPlate()
            }
        }
    }
    /// The Return keycap Slack shows at the default row's trailing end.
    private let keycap = EnterKeycapView(
        title: L10n.composerSuggestionKeycap(), font: FabricFont.font(size: EnterKeycapView.standardSize, weight: .regular, design: .standard))
    /// Told when the row is clicked or pressed through Accessibility: the popup accepts its suggestion.
    package var onPress: () -> Void = {}
    /// Uses the same click-release contract as the transcript's actionable rows.
    private let click = RowClickTarget()
    /// The nonactivating suggestion panel never becomes key.
    private let hover = PointerHover(activity: .activeAlways)
    /// The hand identifies the full candidate target.
    private let pointer = PointerCursor()
    /// The row interaction plate sits beneath labels and pictures.
    private let plate = ComposerCompletionPlate()
    /// Whether the pointer can reach this candidate.
    private var pointerOver = false
    /// Whether a held press still reaches this suggestion.
    private var pointerPressed = false {
        didSet {
            if pointerPressed != oldValue { refreshPlate() }
        }
    }
    /// The element VoiceOver reads and presses for the suggestion (`RowPressTarget`): out of process AppKit serves this
    /// cell as the row's cell, and a press on the cell itself answers failure although it acts.
    package let pressTarget = RowPressTarget()

    /// A row showing `suggestion` with `typed` marked.
    package init(suggestion: AutocompleteSuggestion, typed: String, avatars: (any RoomAvatarImages)? = nil, room: RoomId? = nil) {
        self.suggestion = suggestion
        self.typed = typed
        let avatar: AvatarView?
        switch suggestion.leading {
        case .person, .room: avatar = AvatarView(side: Self.picture, surface: .card)
        case .none, .emoji, .packImage, .roomAccess, .megaphone, .app: avatar = nil
        }
        let glyph: String
        if case .emoji(let value) = suggestion.leading { glyph = value } else { glyph = "" }
        let packImage: StickerImageView? = if case .packImage = suggestion.leading { StickerImageView() } else { nil }
        let emoji = CompactListRowView.emoji(glyph, font: FabricFont.font(size: Self.picture, weight: .regular, design: .standard))
        let leading: NSView? = switch suggestion.leading {
        case .person, .room: avatar
        case .packImage: packImage
        case .emoji: emoji
        case .roomAccess(let access): Self.glyph(FabricSymbol.image(SymbolUse(access.sidebarSymbol, Self.roomGlyphSize, .regular)))
        case .megaphone: Self.glyph(SlackMentionGlyph.megaphone.image(side: Self.megaphoneSide))
        case .app: Self.appIcon()
        case .none: nil
        }
        self.avatar = avatar
        self.packImage = packImage
        self.emoji = emoji
        // Slack's megaphone stands in a slot its own width, so `@room`'s name starts closer than a person's.
        let narrow: CGFloat? = if case .megaphone = suggestion.leading { Self.megaphoneSide } else { nil }
        content = CompactListRowView(variant: suggestion.leading == .app ? .command : .completion, leading: leading, leadingWidth: narrow)
        super.init(frame: .zero)
        addSubview(plate)
        addSubview(content)
        plate.autoresizingMask = [.width, .height]
        switch suggestion.leading {
        case .person(let userID):
            if let user = try? UserId(userID) {
                avatar?.show(person: user, in: room, from: avatars)
            }
        case .room(let roomID, let name): avatar?.show(.roomMonogram(roomID: roomID, name: name))
        case .none, .emoji, .packImage, .roomAccess, .megaphone, .app: break
        }
        packImage?.hideFromVoiceOver()
        if case .person(let id) = suggestion.leading {
            detail.lineBreakMode = .byTruncatingHead
            toolTip = id
            setAccessibilityHelp(id)
        }
        detail.font = Self.detailFont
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
        addSubview(keycap)
        refresh()
        hover.install(on: self)
    }

    /// The # or lock's point size in a room's row.
    private static let roomGlyphSize: CGFloat = 18
    /// The megaphone's canvas in `@room`'s row.
    private static let megaphoneSide: CGFloat = 15

    /// The app's own icon in a command's picture slot, filling it as Slack's app icon does.
    private static func appIcon() -> NSImageView {
        let view = NSImageView()
        view.image = trimmedAppIcon
        view.imageScaling = .scaleProportionallyUpOrDown
        view.hideFromVoiceOver()
        return view
    }

    /// The app icon without the clear margin macOS icons carry around their art (824 of the canvas's 1024 points).
    private static let trimmedAppIcon: NSImage? = {
        guard let icon = NSApplication.shared.applicationIconImage else { return nil }
        let side = CompactListRowVariant.pictureSide
        let canvas = side * 1024 / 824
        return NSImage(size: CGSize(width: side, height: side), flipped: false) { _ in
            icon.draw(in: CGRect(x: (side - canvas) / 2, y: (side - canvas) / 2, width: canvas, height: canvas))
            return true
        }
    }()

    /// A template glyph in the row's text colour, centred in its slot.
    private static func glyph(_ image: NSImage?) -> NSImageView {
        let view = NSImageView()
        view.image = image
        view.contentTintColor = FabricColor.color(.composerText)
        view.imageScaling = .scaleNone
        view.imageAlignment = .alignCenter
        view.hideFromVoiceOver()
        return view
    }

    /// The popup's panel never becomes key, so the first click is the one that chooses.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// Holds the candidate until the matching release.
    override package func mouseDown(with event: NSEvent) {
        click.press(event, in: self)
        pointerPressed = click.pressed
    }

    /// A press dragged off the candidate drops the pressed face.
    override package func mouseDragged(with event: NSEvent) {
        pointerPressed = click.pressed && bounds.contains(convert(event.locationInWindow, from: nil))
    }

    /// A release over the same candidate accepts it, as Tab or Return does.
    override package func mouseUp(with event: NSEvent) {
        pointerPressed = false
        click.release(event, in: self, perform: onPress)
    }

    /// Tracks the full pointer target while keeping the keyboard's candidate selected.
    package func pointerHoverChanged(_ hovered: Bool) {
        pointerOver = hovered
        if hovered {
            pointer.follow(.pointingHand)
        } else {
            pointer.leave()
        }
        refreshPlate()
    }

    /// The transient pointer treatment is independent of the keyboard selection.
    private func refreshPlate() {
        plate.show(
            InteractionState(isHovered: pointerOver, isPressed: pointerPressed, selection: chosen && !soft ? .key : .unselected),
            ink: FabricColor.color(pointerPressed ? .suggestionPressed : .rowHover), duration: FormKit.window(of: self)?.isVisible == true ? MotionToken.quick.seconds : 0)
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

    /// The runs of `title` to mark for `typed`: its first match without case, else, when `scattered`, its letters at their
    /// first places in order, as Slack marks an emoji found that way; none when neither is there.
    package static func matches(of typed: String, in title: String, scattered: Bool) -> [NSRange] {
        if let whole = match(of: typed, in: title) {
            return [whole]
        }
        guard scattered, !typed.isEmpty else { return [] }
        let letters = Array(title)
        let indices = Array(title.indices)
        var runs: [NSRange] = []
        for offset in EmojiMatch.scatteredOffsets(of: Array(typed), in: letters) {
            let range = NSRange(indices[offset]..<title.index(after: indices[offset]), in: title)
            if let last = runs.last, NSMaxRange(last) == range.location {
                runs[runs.count - 1].length += range.length
            } else {
                runs.append(range)
            }
        }
        return runs
    }

    /// The title's colour: white on the chosen row's bar, the message text's otherwise.
    package var titleInk: ColourRole {
        chosen && !soft ? .onPrimary : .composerText
    }

    /// The detail's colour: white on the chosen row's bar, `metaText` otherwise.
    package var detailInk: ColourRole {
        chosen && !soft ? .onPrimary : .metaText
    }

    /// The title's font: bold for a member, a room, `@room` or a command, as Slack sets a mention's name and a command.
    package var titleFont: NSFont {
        switch suggestion.insertion {
        case _ where suggestion.leading == .app: Self.mentionTitleFont
        case .pill(.user, _), .pill(.roomNotification, _), .pill(.room, _): Self.mentionTitleFont
        default: Self.titleFont
        }
    }

    /// The title with its typed part marked, in the colours of the row's state.
    package func attributedTitle() -> NSAttributedString {
        let title = NSMutableAttributedString(string: suggestion.title, attributes: [.font: titleFont, .foregroundColor: FabricColor.color(titleInk)])
        let scattered = if case .emoji = suggestion.leading { true } else { false }
        for range in Self.matches(of: typed, in: suggestion.title, scattered: scattered) {
            if chosen && !soft {
                title.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            } else {
                title.addAttributes([.foregroundColor: FabricColor.color(.suggestionMatchText), .backgroundColor: FabricColor.color(.suggestionMatch)], range: range)
            }
        }
        if let presence = suggestion.presence {
            title.append(PresenceDot.text(presence, after: titleFont))
        }
        return title
    }

    /// The detail in the row's state's colour; a command's names the app first in bold, as Slack's second line does.
    package func attributedDetail() -> NSAttributedString {
        let ink = FabricColor.color(detailInk)
        let words = suggestion.detail ?? ""
        guard suggestion.leading == .app else {
            return NSAttributedString(string: words, attributes: [.font: Self.detailFont, .foregroundColor: ink])
        }
        let line = NSMutableAttributedString(string: L10n.composerCommandApp(), attributes: [.font: Self.appNameFont, .foregroundColor: ink])
        line.append(NSAttributedString(string: " \u{00B7} " + words, attributes: [.font: Self.detailFont, .foregroundColor: ink]))
        return line
    }

    /// A query edit changes match ink without recreating the row or its leading picture.
    package func showMatch(_ typed: String) {
        guard typed != self.typed else { return }
        self.typed = typed
        refresh()
    }

    /// The words in the row's state's colours.
    private func refresh() {
        keycap.isHidden = !(chosen && soft)
        keycap.colours = (FabricColor.color(.suggestionKeycap), FabricColor.color(.composerText), nil)
        label.attributedStringValue = attributedTitle()
        detail.attributedStringValue = attributedDetail()
        detail.textColor = FabricColor.color(detailInk)
        content.needsLayout = true
        needsLayout = true
    }

    /// The picture 16 pt in, the title after it and the detail after the title, laid out at whatever width the list gives.
    override package func layout() {
        super.layout()
        plate.frame = bounds
        content.frame = bounds
        let width = keycap.width
        let trailing = switch suggestion.leading {
        case .emoji, .packImage: Self.emojiKeycapTrailing
        default: EnterKeycapView.trailing
        }
        keycap.frame = CGRect(
            x: bounds.width - trailing - width, y: ((bounds.height - keycap.height) / 2).rounded(), width: width, height: keycap.height)
    }
}

/// The kit measures and anchors the composer's native completion panel.
package typealias SuggestionPlacement = ComposerCompletionPlacement

/// A panel that can never become the key window.
package final class SuggestionPanel: NSPanel {
    /// Never key: the composer keeps every key event.
    override package var canBecomeKey: Bool { false }
    /// Never main.
    override package var canBecomeMain: Bool { false }
}

/// Supplies the conversation's palette and warning symbol to the shared completion footer.
package final class SuggestionFooter: ComposerCompletionFooter {
    /// The text keeps the pane's measured typography.
    private static let font = FabricFont.font(size: ComposerCompletionFooter.fontSize, weight: .regular, design: .standard)

    /// Measures the same label that the panel draws.
    package static func height(of text: String, width: CGFloat) -> CGFloat {
        ComposerCompletionFooter.height(of: text, width: width, font: font)
    }

    /// A hidden explanation ready for a list of unencrypted custom emoji.
    init() {
        super.init(image: FabricSymbol.image(SymbolUse(.shieldSlash, Self.glyphSize)), font: Self.font, ink: FabricColor.color(.metaText)) {
            FabricColor.color(.hairline)
        }
    }

    /// The suggestion list assembles the footer in code.
    package required init?(coder: NSCoder) { nil }
}
