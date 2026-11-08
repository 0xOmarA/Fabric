package import AppKit
package import FabricPresentation
internal import FabricCore
internal import FabricStrings

/// The suggestions panel ([C63], DESIGN.md 3.6.2): dropped from the toolbar's search field as Slack's is, its leading
/// edge on the field's, 6 pt below it, as wide as the field but at least 560 pt, kept 8 pt inside the window, as tall as
/// its rows up to 480 pt, corner radius 12. It is opaque in every appearance (`floatingPillOpaque` with a 1 pt
/// `hairline` edge, the menu-style panel of 2.9.1 layer 4); rows are plain content, never vibrant. The selected row takes
/// the `accent` fill with white text. Rows are 32 pt with 12 pt insets; section headers 12 pt Semibold `metaText`, 24 pt.
///
/// The panel is a view over the window's content, above the cards, so it never becomes key: the field keeps focus and
/// ↑, ↓, Return and Escape reach the panel through the field's `doCommand(by:)`.
package final class SearchSuggestionsView: NSView {
    /// A row's height.
    package static let rowHeight: CGFloat = 32
    /// A section header's height.
    package static let headerHeight: CGFloat = 24
    /// The tallest the panel grows.
    package static let maximumHeight: CGFloat = 480
    /// The narrowest the panel is.
    package static let minimumWidth: CGFloat = 560
    /// The space between the field and the panel.
    package static let gap: CGFloat = 6
    /// The panel's corner radius.
    package static let radius: CGFloat = 12
    /// A recent photo's side.
    package static let photo: CGFloat = 72

    /// What the panel shows.
    package private(set) var content = SearchSuggestionsContent.hidden
    /// The selected row among the selectable ones.
    package private(set) var selection = 0
    /// The rows' views, top to bottom.
    private var rows: [NSView] = []
    /// The rounded, opaque surface the rows sit on; the view itself casts the menu's shadow around it.
    private let surface = FlippedClearView()
    /// The selectable rows' views, in order.
    private var selectable: [SuggestionRowView] = []
    /// Called when a selectable row is clicked, with its index.
    package var clicked: (Int) -> Void = { _ in }

    /// An empty panel.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.minimumWidth, height: 100))
        identifier = SearchIdentifier.suggestions
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowOpacity = 0.5
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        surface.wantsLayer = true
        surface.layer?.cornerRadius = Self.radius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.borderWidth = 1
        surface.layer?.masksToBounds = true
        addSubview(surface)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(L10n.searchSuggestionsLabel())
        refreshColours()
    }

    /// Panels are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The panel's height for its content.
    package var contentHeight: CGFloat {
        min(rows.reduce(0) { $0 + $1.frame.height } + 12, Self.maximumHeight)
    }

    /// Shows `content` with the row at `selection` selected.
    package func show(_ content: SearchSuggestionsContent, selection: Int) {
        self.content = content
        self.selection = selection
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        selectable = []
        switch content {
        case .hidden:
            isHidden = true
            return
        case .recents(let recents, let photos, _):
            if !recents.isEmpty {
                add(SuggestionHeaderView(title: L10n.searchRecentConversations(), trailing: nil))
                for conversation in recents {
                    addSelectable(SuggestionRowView(conversation: conversation, query: ""))
                }
            }
            if !photos.isEmpty {
                add(SuggestionHeaderView(title: L10n.searchRecentPhotos(), trailing: L10n.searchShowMore()))
                add(SuggestionPhotosView(photos: photos))
            }
        case .typing(let suggestions):
            var conversationsHeaded = false
            let query = suggestions.compactMap { if case .query(let text) = $0 { text } else { nil } }.first ?? ""
            for suggestion in suggestions {
                if case .conversation = suggestion, !conversationsHeaded {
                    add(SuggestionHeaderView(title: L10n.searchConversationsHeader(), trailing: nil))
                    conversationsHeaded = true
                }
                addSelectable(SuggestionRowView(suggestion: suggestion, query: query))
            }
        }
        isHidden = rows.isEmpty
        select(selection)
        needsLayout = true
    }

    /// Selects the selectable row at `index`.
    package func select(_ index: Int) {
        selection = index
        for (offset, row) in selectable.enumerated() {
            row.selected = offset == index
        }
    }

    /// Stacks the rows.
    override package func layout() {
        super.layout()
        surface.frame = bounds
        layer?.shadowPath = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).cgPath
        var y: CGFloat = 6
        for row in rows {
            row.frame = CGRect(x: 0, y: y, width: bounds.width, height: row.frame.height)
            y += row.frame.height
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The panel's fill and edge.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            surface.layer?.backgroundColor = FabricColor.color(.floatingPillOpaque).cgColor
            surface.layer?.borderColor = FabricColor.color(.hairline).cgColor
            layer?.shadowColor = FabricColor.color(.mediaDim).cgColor
        }
    }

    /// Adds a row.
    private func add(_ row: NSView) {
        rows.append(row)
        surface.addSubview(row)
    }

    /// Adds a selectable row.
    private func addSelectable(_ row: SuggestionRowView) {
        let index = selectable.count
        row.pressed = { [weak self] in
            self?.clicked(index)
        }
        selectable.append(row)
        add(row)
    }
}

/// A section header of the panel: 12 pt Semibold `metaText`, 24 pt tall, with a trailing link where one is offered.
final class SuggestionHeaderView: NSView {
    /// The title.
    private let title = searchLabel(FabricFont.font(size: 12, weight: .semibold, design: .standard))
    /// The trailing link.
    private let link = searchLabel(FabricFont.font(size: 12, weight: .semibold, design: .standard))

    /// A header titled `title` with `trailing` as its link.
    init(title text: String, trailing: String?) {
        super.init(frame: CGRect(x: 0, y: 0, width: 560, height: SearchSuggestionsView.headerHeight))
        title.stringValue = text
        title.textColor = FabricColor.color(.metaText)
        link.stringValue = trailing ?? ""
        link.textColor = FabricColor.color(.link)
        link.alignment = .right
        link.isHidden = trailing == nil
        addSubview(title)
        addSubview(link)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }

    /// Headers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Places the title and the link.
    override func layout() {
        super.layout()
        title.frame = CGRect(x: 12, y: 5, width: max(bounds.width / 2, 0), height: 16)
        link.frame = CGRect(x: bounds.width / 2, y: 5, width: max(bounds.width / 2 - 12, 0), height: 16)
    }
}

/// One selectable row of the panel: a 20 pt avatar or glyph tile, or a symbol, then its words; the selected row takes the
/// `accent` fill with white text.
final class SuggestionRowView: NSView {
    /// The tile behind a glyph.
    private let tile = NSView()
    /// The glyph or symbol.
    private let glyph = NSImageView()
    /// A person's or space's avatar.
    private let avatar = AvatarView(side: 20, surface: .card)
    /// The words.
    private let words = searchLabel(FabricFont.font(size: 13.5, weight: .regular, design: .standard))
    /// The hint after the query.
    private let hint = searchLabel(FabricFont.font(size: 13.5, weight: .regular, design: .standard))
    /// The words before marking, for redrawing in white.
    private var text = NSAttributedString()
    /// Whether the glyph sits on a tile.
    private var tiled = false
    /// Called when the row is clicked.
    var pressed: () -> Void = {}
    /// Whether the row is selected.
    var selected = false {
        didSet { refreshColours() }
    }

    /// A conversation row of the recents, or a typed suggestion's row.
    init(conversation: SearchConversation, query: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 560, height: SearchSuggestionsView.rowHeight))
        configure(conversation: conversation, query: query)
        finish()
    }

    /// The row of `suggestion` for `query`.
    init(suggestion: SearchSuggestion, query: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 560, height: SearchSuggestionsView.rowHeight))
        switch suggestion {
        case .conversation(let conversation):
            configure(conversation: conversation, query: query)
        case .openAddress(let alias):
            glyph.image = FabricSymbol.image(SymbolUse(.number, 14, .semibold))
            text = NSAttributedString(string: L10n.searchOpenAddress(address: alias.rawValue), attributes: [.font: Self.font])
        case .messagePerson(let user):
            glyph.image = FabricSymbol.image(SymbolUse(.bubbleLeft, 14))
            text = NSAttributedString(string: L10n.searchMessagePerson(user: user.rawValue), attributes: [.font: Self.font])
        case .query(let typed):
            glyph.image = FabricSymbol.image(SymbolUse(.magnifyingglass, 14, .semibold))
            text = NSAttributedString(string: typed, attributes: [.font: FabricFont.font(size: 13.5, weight: .semibold, design: .standard)])
            hint.stringValue = L10n.searchQueryRowHint()
        }
        finish()
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The words' font.
    private static let font = FabricFont.font(size: 13.5, weight: .regular, design: .standard)

    /// A conversation's tile and name.
    private func configure(conversation: SearchConversation, query: String) {
        switch conversation.mark {
        case .publicRoom, .privateRoom:
            tiled = true
            glyph.image = FabricSymbol.image(SymbolUse(conversation.mark == .privateRoom ? .lock : .number, 11, .semibold))
        case .person(let user):
            avatar.show(.personMonogram(userID: user.rawValue, name: conversation.name))
        case .space:
            avatar.show(.roomMonogram(roomID: conversation.room.rawValue, name: conversation.name))
        }
        text = SearchMarking.marked(conversation.name, marks: [query], attributes: [.font: Self.font], bold: Self.font)
    }

    /// Adds the parts.
    private func finish() {
        wantsLayer = true
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 5
        tile.isHidden = !tiled
        avatar.isHidden = !(glyph.image == nil)
        glyph.isHidden = glyph.image == nil
        hint.isHidden = hint.stringValue.isEmpty
        for view in [tile, avatar, glyph, words, hint] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        setAccessibilityLabel([text.string, hint.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
        refreshColours()
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Places the tile, the words and the hint.
    override func layout() {
        super.layout()
        let centre = bounds.height / 2
        let lead = CGRect(x: 12, y: centre - 10, width: 20, height: 20)
        tile.frame = lead
        avatar.frame = lead
        glyph.frame = tiled ? lead.insetBy(dx: 3, dy: 3) : lead
        let x = lead.maxX + 10
        words.sizeToFit()
        let wordsWidth = min(words.frame.width, max(bounds.width - x - 12, 0))
        words.frame = CGRect(x: x, y: centre - 9, width: wordsWidth, height: 18)
        hint.frame = CGRect(x: words.frame.maxX + 8, y: centre - 9, width: max(bounds.width - words.frame.maxX - 20, 0), height: 18)
    }

    /// The selected fill and the words' colours.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = selected ? FabricColor.color(.accent).cgColor : CGColor.clear
            tile.layer?.backgroundColor = FabricColor.color(.tileFill).cgColor
            let ink = selected ? FabricColor.color(.onPrimary) : FabricColor.color(.bodyText)
            glyph.contentTintColor = ink
            let shown = NSMutableAttributedString(attributedString: text)
            shown.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: shown.length))
            if selected {
                shown.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: shown.length))
            }
            words.attributedStringValue = shown
            hint.textColor = selected ? FabricColor.color(.onPrimary) : FabricColor.color(.metaText)
        }
    }

    /// Colours follow the appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// A click acts on the row.
    override func mouseDown(with event: NSEvent) {
        pressed()
    }
}

/// The Recent Photos row: up to six 72 pt square thumbnails (radius 8, 6 pt apart), each with the sender's 20 pt avatar
/// at its top trailing corner.
final class SuggestionPhotosView: NSView {
    /// The thumbnails and their avatars.
    private var tiles: [(NSView, AvatarView)] = []

    /// A row of `photos`.
    init(photos: [SearchPhoto]) {
        let rows = (photos.count + 5) / 6
        super.init(frame: CGRect(x: 0, y: 0, width: 560, height: CGFloat(rows) * (SearchSuggestionsView.photo + 6) + 4))
        for photo in photos {
            let tile = NSView()
            tile.wantsLayer = true
            tile.layer?.cornerRadius = 8
            let avatar = AvatarView(side: 20, surface: .card)
            if let user = photo.sender.user {
                avatar.show(.personMonogram(userID: user.rawValue, name: photo.sender.name))
            }
            addSubview(tile)
            addSubview(avatar)
            tiles.append((tile, avatar))
        }
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Places the thumbnails six to a row.
    override func layout() {
        super.layout()
        let side = SearchSuggestionsView.photo
        for (index, (tile, avatar)) in tiles.enumerated() {
            let x = 12 + CGFloat(index % 6) * (side + 6)
            let y = 2 + CGFloat(index / 6) * (side + 6)
            tile.frame = CGRect(x: x, y: y, width: side, height: side)
            avatar.frame = CGRect(x: tile.frame.maxX - 24, y: y + 4, width: 20, height: 20)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                tile.layer?.backgroundColor = FabricColor.color(.tileFill).cgColor
            }
        }
    }
}
